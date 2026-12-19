import AVFAudio
import Foundation
import Testing
@testable import MyTranslationCore

private final class MockLocalVoiceTransport: LocalVoiceHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var callCount = 0
    private let handler: @Sendable (URLRequest, Int) async throws -> (Data, HTTPURLResponse)

    init(handler: @escaping @Sendable (URLRequest, Int) async throws -> (Data, HTTPURLResponse)) {
        self.handler = handler
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let count = lock.withLock {
            callCount += 1
            return callCount
        }
        return try await handler(request, count)
    }

    var totalCalls: Int {
        lock.withLock { callCount }
    }
}

@Suite("LocalVoiceClone & Portable Voice Archive")
struct LocalVoiceCloneTests {
    @Test("Exports a cloned voice to .myvoice and re-imports it with transcript and audio intact")
    func portableVoiceExportAndReimportRoundTrip() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("local-vc-store-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let store = VoiceAssetStore(baseDirectoryURL: tempDir)
        let validator = VoiceSampleValidator()

        // Create a valid 3-second WAV file
        let refURL = tempDir.appendingPathComponent("sample.wav")
        let sampleRate: Double = 24_000
        let frames = Int(sampleRate * 3.0)
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)!
        let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        buf.frameLength = AVAudioFrameCount(frames)
        for i in 0..<frames {
            buf.floatChannelData![0][i] = Float(sin(2.0 * Double.pi * 220.0 * Double(i) / sampleRate)) * 0.25
        }
        do {
            let file = try AVAudioFile(forWriting: refURL, settings: format.settings)
            try file.write(from: buf)
        }

        let report = validator.validate(fileURL: refURL)
        #expect(report.isValid)

        let imported = try await store.importClonedVoiceFile(
            sourceURL: refURL,
            displayName: "Mi Voz Portable",
            kind: .localCloned,
            languageCode: "es",
            referenceTranscript: "Hola, esta es una muestra de mi voz.",
            validationReport: report
        )
        #expect(imported.referenceTranscript == "Hola, esta es una muestra de mi voz.")

        let archiveURL = tempDir.appendingPathComponent("MiVoz.myvoice")
        try await store.exportPortableVoice(imported, to: archiveURL)
        #expect(FileManager.default.fileExists(atPath: archiveURL.path))

        // Delete original and re-import from .myvoice
        try await store.deleteProfile(id: imported.id)
        let restored = try await store.importPortableVoice(from: archiveURL, validator: validator)

        #expect(restored.id != imported.id)
        #expect(restored.name == "Mi Voz Portable")
        #expect(restored.referenceTranscript == "Hola, esta es una muestra de mi voz.")
        #expect(restored.isClonedSampleProfile)

        let restoredAudioURL = await store.fileURL(for: restored)
        #expect(restoredAudioURL != nil)
        #expect(FileManager.default.fileExists(atPath: restoredAudioURL!.path))
    }

    @Test("LocalVoiceCloneProvider encodes payload, decodes WAV response, and hits PhraseAudioCache on repeat")
    func localVoiceProviderSynthesizesAndCaches() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("local-vc-prov-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let store = VoiceAssetStore(baseDirectoryURL: tempDir)
        let refURL = tempDir.appendingPathComponent("ref.wav")
        let wavRef = PCMCodec.wrapPCM16InWAV(pcmData: Data(repeating: 0, count: 4800), sampleRate: 24_000, channels: 1)
        try wavRef.write(to: refURL)

        let report = VoiceValidationReport(
            isValid: true, durationSeconds: 4.0, sampleRate: 24_000, channels: 1,
            fileSizeBytes: wavRef.count, rmsDb: -18, peakAmplitude: 0.4, clippingRatio: 0,
            mimeType: "audio/wav", warnings: [], rejectionReason: nil
        )
        let profile = try await store.importClonedVoiceFile(
            sourceURL: refURL,
            displayName: "Voz M4",
            kind: .localCloned,
            referenceTranscript: "Buenos días",
            validationReport: report
        )

        let responseWAV = PCMCodec.wrapPCM16InWAV(pcmData: Data(repeating: 2, count: 4800), sampleRate: 24_000, channels: 1)
        let transport = MockLocalVoiceTransport { req, _ in
            let body = try JSONSerialization.jsonObject(with: req.httpBody!) as! [String: Any]
            #expect(body["text"] as? String == "Hello team")
            #expect(body["language"] as? String == "en")
            #expect(body["ref_text"] as? String == "Buenos días")
            #expect((body["ref_audio_path"] as? String)?.hasSuffix(".wav") == true)
            #expect(body["model_id"] as? String == "mlx-community/Qwen3-TTS-12Hz-0.6B-Base-bf16")
            return (responseWAV, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }

        let cache = PhraseAudioCache(maxEntries: 10)
        let serverManager = LocalVoiceServerManager()
        let provider = LocalVoiceCloneProvider(
            serverManager: serverManager,
            assetStore: store,
            phraseCache: cache,
            transport: transport,
            settingsProvider: {
                LocalVoiceCloneSettings(
                    modelID: "mlx-community/Qwen3-TTS-12Hz-0.6B-Base-bf16",
                    serverPort: 18421,
                    timeoutMs: 8000,
                    autoStartServer: false
                )
            }
        )

        let req = SynthesisRequest(
            sequenceID: 1,
            text: "Hello team",
            language: Locale.Language(identifier: "en"),
            voiceProfile: profile,
            speechRate: 1.0
        )

        var firstBuffers = 0
        for try await chunk in provider.synthesize(req) {
            if case .audioBuffer(let buf) = chunk {
                #expect(buf.buffer.frameLength > 0)
                firstBuffers += 1
            }
        }
        #expect(firstBuffers == 1)
        #expect(transport.totalCalls == 1)

        // Second synthesis of same phrase should hit RAM PhraseAudioCache (0 HTTP calls)
        var secondBuffers = 0
        for try await chunk in provider.synthesize(req) {
            if case .audioBuffer = chunk {
                secondBuffers += 1
            }
        }
        #expect(secondBuffers == 1)
        #expect(transport.totalCalls == 1)
    }

    @Test("AppSettings applies localClonedVoice preset and decodes legacy JSON safely")
    func localPresetAndLegacyDecode() throws {
        let presetSettings = AppSettings().applying(preset: .localClonedVoice)
        #expect(presetSettings.outgoingConfig.ttsEngine == .localVoiceClone)
        #expect(presetSettings.outgoingConfig.translationEngine == .appleTranslation)
        #expect(presetSettings.incomingConfig.ttsEngine == .appleSystem)

        // Minimal JSON missing `localVoice` and `segmentationMode`
        let legacyJSON = """
        {
          "userLanguageCode": "es",
          "remoteLanguageCode": "en",
          "activePreset": "turboLocal",
          "outgoingConfig": {
            "sttEngine": "appleSpeechAnalyzer",
            "translationEngine": "appleTranslation",
            "ttsEngine": "appleSystem",
            "speechRate": 1.0
          },
          "incomingConfig": {
            "sttEngine": "appleSpeechAnalyzer",
            "translationEngine": "appleTranslation",
            "ttsEngine": "appleSystem",
            "speechRate": 1.1
          }
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(AppSettings.self, from: legacyJSON)
        #expect(decoded.localVoice.modelID == "mlx-community/Qwen3-TTS-12Hz-0.6B-Base-bf16")
        #expect(decoded.outgoingConfig.segmentationMode == .fullSentence)
    }

    @Test("splitPreviewSentences splits multi-sentence paragraphs and subdivides oversized unpunctuated strings")
    func splitPreviewSentencesBehavior() {
        let paragraph = "Good morning everyone, thank you all for joining today's call. Before we dive into the details, I want to give you a quick update on where we stand with the project. Over the past two weeks, the team completed the core integration, resolved three critical performance issues, and reduced response latency by nearly forty percent. Next week, we'll focus on final testing and preparing the release for our first group of users. Does anyone have any questions or feedback before we move on to the timeline?"
        let sentences = AppCoordinator.splitPreviewSentences(paragraph)
        #expect(sentences.count == 5)
        #expect(sentences.allSatisfy { !$0.isEmpty })

        let longUnpunctuated = Array(repeating: "word", count: 95).joined(separator: " ")
        #expect(longUnpunctuated.count >= 450)
        let chunks = AppCoordinator.splitPreviewSentences(longUnpunctuated, maxChunkChars: 200)
        #expect(chunks.count >= 3)
        #expect(chunks.allSatisfy { $0.count <= 200 && !$0.isEmpty })
    }

    @Test("LocalVoiceCloneProvider scales HTTP timeout up for long text payloads")
    func localVoiceLongPayloadTimeoutScaling() throws {
        let store = VoiceAssetStore()
        let cache = PhraseAudioCache(maxEntries: 5)
        let serverManager = LocalVoiceServerManager()
        let provider = LocalVoiceCloneProvider(
            serverManager: serverManager,
            assetStore: store,
            phraseCache: cache,
            settingsProvider: {
                LocalVoiceCloneSettings(timeoutMs: 8000, autoStartServer: false)
            }
        )

        let longText = String(repeating: "a ", count: 225) // 450 chars
        let payload = LocalSynthesizePayload(
            text: longText,
            language: "en",
            refAudioPath: "/tmp/ref.wav",
            refText: nil,
            speed: 1.0,
            modelID: "mlx-community/Qwen3-TTS-12Hz-0.6B-Base-bf16"
        )
        let settings = LocalVoiceCloneSettings(timeoutMs: 8000, autoStartServer: false)
        let request = try provider.buildHTTPRequest(payload: payload, settings: settings)
        #expect(request.timeoutInterval >= 45.0)
    }
}
