import Foundation

public actor VoiceAssetStore {
    public let baseDirectoryURL: URL
    private var voicesIndexURL: URL { baseDirectoryURL.appendingPathComponent("voices.json") }
    private var voicesFolderURL: URL { baseDirectoryURL.appendingPathComponent("Voices", isDirectory: true) }

    private var cachedDataURIs: [UUID: String] = [:]

    public init(baseDirectoryURL: URL? = nil) {
        if let baseDirectoryURL {
            self.baseDirectoryURL = baseDirectoryURL
        } else {
            let appSupport = FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask
            ).first ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            self.baseDirectoryURL = appSupport.appendingPathComponent("MyTranslation", isDirectory: true)
        }
    }

    public func loadProfiles() -> [VoiceProfile] {
        var stored: [VoiceProfile] = []
        if FileManager.default.fileExists(atPath: voicesIndexURL.path),
           let data = try? Data(contentsOf: voicesIndexURL) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            if let decoded = try? decoder.decode([VoiceProfile].self, from: data) {
                stored = decoded
            }
        }

        // Ensure default MiMo preset voices exist
        var existingIDs = Set(stored.map(\.id))
        for preset in VoiceProfile.defaultMiMoPresets where !existingIDs.contains(preset.id) {
            stored.append(preset)
            existingIDs.insert(preset.id)
        }
        return stored
    }

    public func saveProfiles(_ profiles: [VoiceProfile]) throws {
        try FileManager.default.createDirectory(at: baseDirectoryURL, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(profiles)
        try data.write(to: voicesIndexURL, options: .atomic)
    }

    public func importTrainedModel(from source: URL, language: String) throws -> VoiceProfile {
        let ext = source.pathExtension.lowercased()
        guard ["onnx", "pth"].contains(ext), (try source.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else {
            throw ProviderError.synthesisFailed("Selecciona un modelo .onnx o .pth")
        }
        let piper = ext == "onnx"
        let companion = piper ? source.appendingPathExtension("json") : source.deletingPathExtension().appendingPathExtension("index")
        let exists = FileManager.default.fileExists(atPath: companion.path)
        if piper && !exists { throw ProviderError.synthesisFailed("Falta \(companion.lastPathComponent) junto al modelo") }
        let id = UUID()
        let modelName = "\(id).\(ext)"
        let auxName = piper ? "\(modelName).json" : "\(id).index"
        let profile = VoiceProfile(id: id, name: source.deletingPathExtension().lastPathComponent,
            kind: piper ? .piperONNX : .rvcModel, languageCode: language,
            modelFilename: modelName, companionFilename: exists ? auxName : nil)
        let fm = FileManager.default
        try fm.createDirectory(at: voicesFolderURL, withIntermediateDirectories: true)
        var copied = [URL]()
        do {
            for (src, name) in [(source, modelName), (companion, auxName)] where src == source || exists {
                let url = voicesFolderURL.appendingPathComponent(name)
                try fm.copyItem(at: src, to: url)
                copied.append(url)
            }
            try saveProfiles([profile] + loadProfiles())
            return profile
        } catch {
            for url in copied { try? fm.removeItem(at: url) }
            throw error
        }
    }

    public func importClonedVoiceFile(
        sourceURL: URL,
        displayName: String,
        kind: VoiceProfileKind = .localCloned,
        languageCode: String? = nil,
        referenceTranscript: String? = nil,
        styleInstruction: String? = nil,
        validationReport: VoiceValidationReport
    ) throws -> VoiceProfile {
        try FileManager.default.createDirectory(at: voicesFolderURL, withIntermediateDirectories: true)

        let id = UUID()
        let ext = sourceURL.pathExtension.isEmpty ? "wav" : sourceURL.pathExtension.lowercased()
        let filename = "\(id.uuidString).\(ext)"
        let destinationURL = voicesFolderURL.appendingPathComponent(filename)

        if FileManager.default.fileExists(atPath: destinationURL.path) {
            try FileManager.default.removeItem(at: destinationURL)
        }
        try FileManager.default.copyItem(at: sourceURL, to: destinationURL)

        let cleanedTranscript = referenceTranscript?.trimmingCharacters(in: .whitespacesAndNewlines)
        let profile = VoiceProfile(
            id: id,
            name: displayName,
            kind: kind,
            languageCode: languageCode,
            referenceAudioFilename: filename,
            referenceMimeType: validationReport.mimeType,
            referenceTranscript: cleanedTranscript?.isEmpty == true ? nil : cleanedTranscript,
            durationSeconds: validationReport.durationSeconds,
            fileSizeBytes: validationReport.fileSizeBytes,
            styleInstruction: styleInstruction ?? "Speak naturally in a clear, steady conversational tone for a live meeting."
        )

        var profiles = loadProfiles()
        profiles.insert(profile, at: 0)
        try saveProfiles(profiles)

        // Pre-warm RAM Data URI cache
        _ = try? dataURI(for: profile)
        return profile
    }

    public func updateProfile(_ updated: VoiceProfile) throws {
        var profiles = loadProfiles()
        if let idx = profiles.firstIndex(where: { $0.id == updated.id }) {
            profiles[idx] = updated
            try saveProfiles(profiles)
        }
    }

    public func exportPortableVoice(_ profile: VoiceProfile, to destinationURL: URL) throws {
        guard let url = fileURL(for: profile),
              FileManager.default.fileExists(atPath: url.path) else {
            throw NSError(domain: "VoiceAssetStore", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "No se encontró el archivo de audio de '\(profile.name)' para exportar."
            ])
        }
        let audioData = try Data(contentsOf: url)
        let ext = url.pathExtension.isEmpty ? "wav" : url.pathExtension.lowercased()
        let mime = profile.referenceMimeType ?? mimeTypeForExtension(ext)
        let archive = PortableVoiceArchive(
            name: profile.name,
            languageCode: profile.languageCode,
            referenceTranscript: profile.referenceTranscript,
            styleInstruction: profile.styleInstruction,
            mimeType: mime,
            fileExtension: ext,
            audioBase64: audioData.base64EncodedString(),
            durationSeconds: profile.durationSeconds
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(archive)
        try data.write(to: destinationURL, options: .atomic)
    }

    public func importPortableVoice(
        from sourceURL: URL,
        validator: VoiceSampleValidator
    ) throws -> VoiceProfile {
        let data = try Data(contentsOf: sourceURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let archive = try decoder.decode(PortableVoiceArchive.self, from: data)
        guard let audioData = Data(base64Encoded: archive.audioBase64), !audioData.isEmpty else {
            throw NSError(domain: "VoiceAssetStore", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "El archivo .myvoice no contiene datos de audio válidos."
            ])
        }

        let ext = archive.fileExtension.isEmpty ? "wav" : archive.fileExtension.lowercased()
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("import-\(UUID().uuidString).\(ext)")
        try audioData.write(to: tempURL, options: .atomic)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let report = validator.validate(fileURL: tempURL)
        guard report.isValid else {
            throw NSError(domain: "VoiceAssetStore", code: 4, userInfo: [
                NSLocalizedDescriptionKey: report.rejectionReason ?? "El audio dentro del archivo .myvoice no es válido."
            ])
        }

        return try importClonedVoiceFile(
            sourceURL: tempURL,
            displayName: archive.name,
            kind: .localCloned,
            languageCode: archive.languageCode,
            referenceTranscript: archive.referenceTranscript,
            styleInstruction: archive.styleInstruction,
            validationReport: report
        )
    }

    public func deleteProfile(id: UUID) throws {
        var profiles = loadProfiles()
        if let index = profiles.firstIndex(where: { $0.id == id }) {
            let removed = profiles.remove(at: index)
            for filename in [removed.referenceAudioFilename, removed.modelFilename, removed.companionFilename].compactMap({ $0 })
                where !filename.isEmpty && filename != ".." && filename != "." && !filename.contains("/") {
                let url = voicesFolderURL.appendingPathComponent(filename)
                try? FileManager.default.removeItem(at: url)
            }
            cachedDataURIs.removeValue(forKey: id)
            try saveProfiles(profiles)
        }
    }

    public func fileURL(for profile: VoiceProfile) -> URL? {
        guard let filename = profile.referenceAudioFilename else { return nil }
        return voicesFolderURL.appendingPathComponent(filename)
    }

    public func dataURI(for profile: VoiceProfile) throws -> String {
        if let cached = cachedDataURIs[profile.id] {
            return cached
        }
        guard let url = fileURL(for: profile) else {
            throw NSError(domain: "VoiceAssetStore", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "El perfil de voz no tiene archivo de referencia asociado."
            ])
        }
        let data = try Data(contentsOf: url)
        let mime = profile.referenceMimeType ?? mimeTypeForExtension(url.pathExtension)
        let uri = "data:\(mime);base64,\(data.base64EncodedString())"
        cachedDataURIs[profile.id] = uri
        return uri
    }

    public func preloadDataURI(for profile: VoiceProfile) {
        _ = try? dataURI(for: profile)
    }

    public func clearMemoryCache() {
        cachedDataURIs.removeAll()
    }

    private func mimeTypeForExtension(_ ext: String) -> String {
        switch ext.lowercased() {
        case "wav": return "audio/wav"
        case "mp3": return "audio/mpeg"
        case "m4a": return "audio/mp4"
        case "opus": return "audio/opus"
        case "webm": return "audio/webm"
        default: return "audio/wav"
        }
    }
}
