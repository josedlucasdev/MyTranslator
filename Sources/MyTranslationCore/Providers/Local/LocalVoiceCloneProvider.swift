import AVFAudio
import Foundation

// Only use on a complete Piper utterance, never on streaming chunks.
func trimPiperPadding(_ buffer: AVAudioPCMBuffer) {
    guard buffer.format.channelCount == 1, let samples = buffer.floatChannelData?[0] else { return }
    let count = Int(buffer.frameLength)
    let indices = 0..<count
    guard let first = indices.first(where: { abs(samples[$0]) > 0.004 }),
          let last = indices.last(where: { abs(samples[$0]) > 0.004 }) else { return }
    // Keep quiet consonants and a short pause at clause boundaries.
    let rate = buffer.format.sampleRate
    let start = max(0, first - Int(rate * 0.025))
    let end = min(count, last + 1 + Int(rate * 0.055))
    if start > 0 {
        memmove(samples, samples + start, (end - start) * MemoryLayout<Float>.stride)
    }
    buffer.frameLength = AVAudioFrameCount(end - start)
}

public protocol LocalVoiceHTTPTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public final class URLSessionLocalVoiceTransport: LocalVoiceHTTPTransport, @unchecked Sendable {
    fileprivate let session: URLSession

    public init() {
        let config = URLSessionConfiguration.default
        config.httpMaximumConnectionsPerHost = 4
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 180
        self.session = URLSession(configuration: config)
    }

    public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ProviderError.synthesisFailed("Respuesta no HTTP del servidor local MLX.")
        }
        return (data, http)
    }
}

public struct LocalSynthesizePayload: Encodable, Sendable {
    public let text: String
    public let language: String
    public let refAudioPath: String
    public let refText: String?
    public let speed: Float
    public let modelID: String

    enum CodingKeys: String, CodingKey {
        case text
        case language
        case refAudioPath = "ref_audio_path"
        case refText = "ref_text"
        case speed
        case modelID = "model_id"
    }

    public init(
        text: String,
        language: String,
        refAudioPath: String,
        refText: String?,
        speed: Float,
        modelID: String
    ) {
        self.text = text
        self.language = language
        self.refAudioPath = refAudioPath
        self.refText = refText
        self.speed = speed
        self.modelID = modelID
    }
}

/// Offline, zero-cost Apple Silicon MLX voice cloning provider (Qwen3-TTS Base via local sidecar).
public final class LocalVoiceCloneProvider: VoiceSynthesisProvider, Sendable {
    private let engine: TTSEngineKind
    public var providerID: String { engine == .localVoiceClone ? "apple.m4.mlx.voiceclone" : engine.rawValue }
    public var supportsStreaming: Bool { engine == .localVoiceClone }

    private let serverManager: LocalVoiceServerManager
    private let assetStore: VoiceAssetStore
    private let phraseCache: PhraseAudioCache
    private let transport: any LocalVoiceHTTPTransport
    private let settingsProvider: @Sendable () -> LocalVoiceCloneSettings
    private let cacheEnabledProvider: @Sendable () -> Bool

    public init(
        engine: TTSEngineKind = .localVoiceClone,
        serverManager: LocalVoiceServerManager,
        assetStore: VoiceAssetStore,
        phraseCache: PhraseAudioCache,
        transport: any LocalVoiceHTTPTransport = URLSessionLocalVoiceTransport(),
        settingsProvider: @escaping @Sendable () -> LocalVoiceCloneSettings,
        cacheEnabledProvider: @escaping @Sendable () -> Bool = { true }
    ) {
        self.engine = engine
        self.serverManager = serverManager
        self.assetStore = assetStore
        self.phraseCache = phraseCache
        self.transport = transport
        self.settingsProvider = settingsProvider
        self.cacheEnabledProvider = cacheEnabledProvider
    }

    public func prepare(profile: VoiceProfile, language: Locale.Language) async throws {
        let localSettings = settingsProvider()
        if localSettings.autoStartServer {
            if engine == .localVoiceClone {
                try await serverManager.warmUpModel(settings: localSettings)
                // Prime the reference encoder and first streaming decode off the playback path.
                if profile.isClonedSampleProfile, transport is URLSessionLocalVoiceTransport {
                    let warmup = SynthesisRequest(sequenceID: 0, text: "OK.", language: language, voiceProfile: profile)
                    for try await _ in synthesize(warmup) { try Task.checkCancellation() }
                }
            } else {
                try await serverManager.ensureRunning(settings: localSettings)
            }
        }
        if engine == .piperONNX, transport is URLSessionLocalVoiceTransport {
            // Load the target language voice, including ONNX initialization, before capture.
            let warmup = SynthesisRequest(sequenceID: 0, text: "OK.", language: language, voiceProfile: profile)
            for try await _ in synthesize(warmup) { try Task.checkCancellation() }
        }
    }

    public func synthesize(_ request: SynthesisRequest) -> AsyncThrowingStream<SynthesisChunk, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                let start = ContinuousClock.now
                let trimmed = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else {
                    continuation.yield(.completed(ttfaMs: 0, totalMs: 0, usedFallback: false, engineUsed: self.providerID))
                    continuation.finish()
                    return
                }

                do {
                    let cacheKey = PhraseCacheKey(
                        voiceProfileID: request.voiceProfile.id,
                        languageCode: request.language.minimalIdentifier,
                        speechRate: request.speechRate,
                        text: trimmed
                    )

                    if request.sequenceID != 0, self.cacheEnabledProvider(),
                       let cached = await self.phraseCache.get(cacheKey),
                       let cachedBuf = PCMCodec.decodeAudioData(
                           cached.wavData,
                           fallbackSampleRate: cached.sampleRate,
                           fallbackChannels: AVAudioChannelCount(cached.channels)
                       ) {
                        let d = start.duration(to: .now)
                        let ms = Double(d.components.seconds) * 1000.0 +
                            Double(d.components.attoseconds) / 1_000_000_000_000_000.0
                        if self.engine == .piperONNX { trimPiperPadding(cachedBuf) }
                        continuation.yield(.audioBuffer(SendableAudioBuffer(owning: cachedBuf)))
                        continuation.yield(.completed(ttfaMs: ms, totalMs: ms, usedFallback: false, engineUsed: "\(self.providerID)(cache)"))
                        continuation.finish()
                        return
                    }

                    let refPath: String
                    if engine == .localVoiceClone {
                        guard let url = await assetStore.fileURL(for: request.voiceProfile),
                              FileManager.default.fileExists(atPath: url.path) else {
                            throw ProviderError.missingVoiceReferenceFile
                        }
                        refPath = url.path
                    } else {
                        refPath = request.voiceProfile.modelFilename ?? ""
                    }

                    let localSettings = self.settingsProvider()
                    if localSettings.autoStartServer {
                        try await self.serverManager.ensureRunning(settings: localSettings)
                    }

                    let payload = LocalSynthesizePayload(
                        text: trimmed,
                        language: request.language.minimalIdentifier,
                        refAudioPath: refPath,
                        refText: request.voiceProfile.referenceTranscript,
                        speed: request.speechRate,
                        modelID: engine == .localVoiceClone ? localSettings.modelID : engine.rawValue
                    )

                    var req = try self.buildHTTPRequest(payload: payload, settings: localSettings)
                    if engine != .localVoiceClone {
                        req.url = URL(string: "http://127.0.0.1:\(localSettings.serverPort)/v1/trained/synthesize")
                    }
                    if engine == .localVoiceClone, let live = transport as? URLSessionLocalVoiceTransport {
                        var streaming = req
                        streaming.url = URL(string: "http://127.0.0.1:\(localSettings.serverPort)/v1/clone/stream")
                        var first: Double?
                        var cachedPCM = Data()
                        let cacheStream = request.sequenceID != 0 && cacheEnabledProvider() && trimmed.count <= 90
                        do {
                            let (bytes, response) = try await live.session.bytes(for: streaming)
                            guard (response as? HTTPURLResponse)?.statusCode == 200,
                                  response.mimeType == "application/x-pcm16-lines" else {
                                throw ProviderError.synthesisFailed("Streaming MLX no disponible")
                            }
                            for try await line in bytes.lines {
                                try Task.checkCancellation()
                                let ms = start.duration(to: .now).millisecondsValue
                                if line == "END", let first {
                                    if cacheStream {
                                        let wav = PCMCodec.wrapPCM16InWAV(pcmData: cachedPCM, sampleRate: 24000, channels: 1)
                                        await phraseCache.set(CachedAudioPayload(wavData: wav, sampleRate: 24000, channels: 1), for: cacheKey)
                                    }
                                    continuation.yield(.completed(ttfaMs: first, totalMs: ms, usedFallback: false, engineUsed: providerID))
                                    continuation.finish()
                                    return
                                }
                                guard let data = Data(base64Encoded: line), !data.isEmpty, data.count.isMultiple(of: 2),
                                      let pcm = PCMCodec.decodeAudioData(data, fallbackSampleRate: 24000, fallbackChannels: 1) else {
                                    throw ProviderError.synthesisFailed("Fragmento MLX inválido")
                                }
                                if cacheStream { cachedPCM.append(data) }
                                first = first ?? ms
                                continuation.yield(.audioBuffer(SendableAudioBuffer(owning: pcm)))
                            }
                            throw ProviderError.synthesisFailed("Flujo MLX incompleto")
                        } catch {
                            if first != nil || Task.isCancelled { throw error }
                            // Older servers only implement the single WAV endpoint.
                        }
                    }
                    let (wavData, http) = try await self.transport.data(for: req)

                    guard (200..<300).contains(http.statusCode) else {
                        let msg = String(data: wavData, encoding: .utf8) ?? "HTTP \(http.statusCode)"
                        throw ProviderError.synthesisFailed("Motor local MLX devolvió \(http.statusCode): \(msg)")
                    }

                    guard let buffer = PCMCodec.decodeAudioData(wavData, fallbackSampleRate: 24_000, fallbackChannels: 1) else {
                        throw ProviderError.synthesisFailed("El servidor local MLX devolvió audio WAV inválido.")
                    }

                    if request.sequenceID != 0 && self.cacheEnabledProvider() {
                        await self.phraseCache.set(
                            CachedAudioPayload(
                                wavData: wavData,
                                sampleRate: buffer.format.sampleRate,
                                channels: Int(buffer.format.channelCount)
                            ),
                            for: cacheKey
                        )
                    }

                    let d = start.duration(to: .now)
                    let ms = Double(d.components.seconds) * 1000.0 +
                        Double(d.components.attoseconds) / 1_000_000_000_000_000.0
                    if self.engine == .piperONNX { trimPiperPadding(buffer) }
                    continuation.yield(.audioBuffer(SendableAudioBuffer(owning: buffer)))
                    continuation.yield(.completed(ttfaMs: ms, totalMs: ms, usedFallback: false, engineUsed: self.providerID))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func buildHTTPRequest(
        payload: LocalSynthesizePayload,
        settings: LocalVoiceCloneSettings
    ) throws -> URLRequest {
        guard let url = URL(string: "http://127.0.0.1:\(settings.serverPort)/v1/clone/synthesize") else {
            throw ProviderError.synthesisFailed("URL local inválida")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        let baseTimeout = Double(max(1500, settings.timeoutMs)) / 1000.0
        let lengthBasedTimeout = min(90.0, Double(payload.text.count) * 0.15 + 12.0)
        request.timeoutInterval = max(baseTimeout, lengthBasedTimeout)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(payload)
        return request
    }
}
