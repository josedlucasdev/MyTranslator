import AVFAudio
import Foundation
@preconcurrency import Speech

public protocol LocalSTTHTTPTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public final class URLSessionLocalSTTTransport: LocalSTTHTTPTransport, @unchecked Sendable {
    private let session: URLSession

    public init() {
        let config = URLSessionConfiguration.default
        config.httpMaximumConnectionsPerHost = 4
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 30
        self.session = URLSession(configuration: config)
    }

    public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ProviderError.synthesisFailed("Respuesta no HTTP del servidor local Parakeet MLX.")
        }
        return (data, http)
    }
}

/// Optional NVIDIA Parakeet TDT 0.6B v3 Speech-to-Text provider running locally on Apple Silicon M4 via MLX.
public actor LocalParakeetSTTProvider: SpeechToTextProvider {
    public nonisolated let providerID = "apple.m4.mlx.parakeet"

    private let serverManager: LocalVoiceServerManager
    private let transport: any LocalSTTHTTPTransport
    private let settingsProvider: @Sendable () -> LocalVoiceCloneSettings

    private var runTask: Task<Void, Never>?
    private var preRollBuffers: [AVAudioPCMBuffer] = []
    private var speechPCM = Data()
    private var isSpeaking = false
    private var frameCount = 0
    private var silentFrames = 0
    private var nextPartial = 6400
    private var worker: Task<Void, Never>?
    private var audioStart = ContinuousClock.now
    private var jobs: [(data: Data, final: Bool, start: ContinuousClock.Instant)] = []
    private var language = Locale.Language(identifier: "en")
    private let silenceFrames: Int
    private let report: @Sendable (String) -> Void
    private var useApple = false
    private var activeContinuation: AsyncThrowingStream<TranscriptionEvent, Error>.Continuation?
    private var activeChannel: PipelineChannel = .incoming

    public init(
        serverManager: LocalVoiceServerManager,
        silenceMs: Int = 320,
        report: @escaping @Sendable (String) -> Void = { _ in },
        transport: any LocalSTTHTTPTransport = URLSessionLocalSTTTransport(),
        settingsProvider: @escaping @Sendable () -> LocalVoiceCloneSettings
    ) {
        self.silenceFrames = max(250, silenceMs) * 16
        self.report = report
        self.serverManager = serverManager
        self.transport = transport
        self.settingsProvider = settingsProvider
    }

    public func prepare(language: Locale.Language) async throws {
        self.language = language
        useApple = false
        let settings = settingsProvider()
        if settings.autoStartServer {
            do { try await serverManager.warmUpSTTModel(settings: settings) }
            catch {
                try Task.checkCancellation()
                try await AppleSpeechAnalyzerProvider().prepare(language: language)
                useApple = true
                report("Parakeet no disponible. Se usará reconocimiento local de Apple.")
            }
        }
    }

    public nonisolated func startStream(
        audioStream: AsyncStream<SendableAudioBuffer>,
        channel: PipelineChannel,
        language: Locale.Language
    ) -> AsyncThrowingStream<TranscriptionEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                await self.runCapture(
                    audioStream: audioStream,
                    channel: channel,
                    language: language,
                    continuation: continuation
                )
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    private func runCapture(
        audioStream: AsyncStream<SendableAudioBuffer>,
        channel: PipelineChannel,
        language: Locale.Language,
        continuation: AsyncThrowingStream<TranscriptionEvent, Error>.Continuation
    ) async {
        await stop()
        self.language = language
        self.activeContinuation = continuation
        self.activeChannel = channel

        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16_000,
            channels: 1,
            interleaved: false
        ) else {
            continuation.finish()
            return
        }
        let resampler = AudioResampler(targetFormat: targetFormat)

        let task = Task {
            for await sendable in audioStream {
                if Task.isCancelled { break }
                let mono = AudioResampler.downmixToMono(sendable.buffer) ?? sendable.buffer
                guard let converted = resampler.convert(mono) else { continue }
                self.processConvertedBuffer(converted, capturedAt: sendable.capturedAt)
            }
            guard !Task.isCancelled else { return }
            self.flushFinalUtterance()
            await self.worker?.value
            continuation.finish()
        }
        self.runTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func processConvertedBuffer(_ buffer: AVAudioPCMBuffer, capturedAt: ContinuousClock.Instant) {
        let frames = Int(buffer.frameLength)
        let voiced = Self.computeRMS(buffer) > 0.008
        if !voiced && !isSpeaking {
            preRollBuffers.append(buffer)
            while preRollBuffers.reduce(0, { $0 + Int($1.frameLength) }) > 3200 {
                preRollBuffers.removeFirst()
            }
            return
        }
        if !isSpeaking {
            audioStart = capturedAt
            isSpeaking = true
            speechPCM = Self.encodePCM16LE(from: preRollBuffers)
            frameCount = speechPCM.count / 2
            preRollBuffers.removeAll(keepingCapacity: true)
        }
        speechPCM.append(Self.encodePCM16LE(from: [buffer]))
        frameCount += frames
        silentFrames = voiced ? 0 : silentFrames + frames
        // Prefer a short natural pause after four seconds, keep a hard safety limit.
        if silentFrames >= silenceFrames || (frameCount >= 64000 && silentFrames >= 1600) || frameCount >= 128000 {
            flushFinalUtterance()
        } else if voiced && !useApple && frameCount >= nextPartial && worker == nil {
            // Short windows are cheap. Increase spacing as the audio grows.
            let interval: Int
            switch frameCount {
            case ..<19200: interval = 1920   // 120 ms during onset
            case ..<32000: interval = 3200
            case ..<48000: interval = 4800
            default: interval = 6400
            }
            nextPartial = frameCount + interval
            schedule(final: false)
        }
    }

    public func finalizeCurrentUtterance() async {
        flushFinalUtterance()
    }

    public func stop() async {
        runTask?.cancel()
        worker?.cancel()
        worker = nil
        jobs.removeAll()
        runTask = nil
        preRollBuffers.removeAll()
        speechPCM = Data()
        isSpeaking = false
        frameCount = 0
        silentFrames = 0
        nextPartial = 6400
        activeContinuation?.finish()
        activeContinuation = nil
    }

    private func flushFinalUtterance() {
        if frameCount >= 800 { schedule(final: true) }
        speechPCM = Data()
        isSpeaking = false
        frameCount = 0
        silentFrames = 0
        nextPartial = 6400
    }

    private func schedule(final: Bool) {
        jobs.append((speechPCM, final, audioStart))
        guard worker == nil else { return }
        worker = Task {
            while !Task.isCancelled && !jobs.isEmpty {
                let job = jobs.removeFirst()
                do {
                    let text = try await recognize(job.data, final: job.final)
                    try Task.checkCancellation()
                    if !text.isEmpty {
                        activeContinuation?.yield(TranscriptionEvent(channel: activeChannel, text: text, isFinal: job.final, audioStart: job.start))
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    report("Error de reconocimiento local: \(error.localizedDescription)")
                }
            }
            if !Task.isCancelled { worker = nil }
        }
    }

    private func recognize(_ data: Data, final: Bool) async throws -> String {
        struct Result: Decodable { let text: String }
        if !useApple {
            let settings = settingsProvider()
            var request = try Self.buildTranscribeRequest(pcm16Data: data, sampleRate: 16000, settings: settings)
            request.timeoutInterval = final ? 3 : 1
            for attempt in 0..<(final ? 2 : 1) {
                do {
                    if attempt > 0 && settings.autoStartServer { try await serverManager.ensureRunning(settings: settings) }
                    let (body, http) = try await transport.data(for: request)
                    guard (200..<300).contains(http.statusCode) else { throw URLError(.badServerResponse) }
                    return try JSONDecoder().decode(Result.self, from: body).text.trimmingCharacters(in: .whitespacesAndNewlines)
                } catch {
                    try Task.checkCancellation()
                    if !final { throw error }
                    if attempt == 0 { try await Task.sleep(for: .milliseconds(80)) }
                }
            }
            report("Parakeet falló dos veces. Recuperando la frase con Apple.")
        }
        guard final else { return "" }
        let text = try await replayWithApple(data)
        try Task.checkCancellation()
        useApple = true
        return text
    }

    private func replayWithApple(_ data: Data) async throws -> String {
        guard let locale = await AppleSpeechAnalyzerProvider.recognitionLocale(for: Locale(identifier: language.minimalIdentifier)),
              let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: false),
              let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(data.count / 2)),
              let ptr = pcm.int16ChannelData?[0] else { throw ProviderError.unsupportedLanguage(language.minimalIdentifier) }
        pcm.frameLength = pcm.frameCapacity
        data.copyBytes(to: UnsafeMutableRawBufferPointer(start: ptr, count: data.count))
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [])
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        guard let target = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]),
              let converted = AudioResampler(targetFormat: target).convert(pcm) else { throw URLError(.cannotDecodeRawData) }
        let (stream, input) = AsyncStream<AnalyzerInput>.makeStream()
        input.yield(AnalyzerInput(buffer: converted))
        input.finish()
        let reader = Task {
            var words = [String]()
            for try await result in transcriber.results where result.isFinal { words.append(String(result.text.characters)) }
            return words.joined(separator: " ")
        }
        defer { reader.cancel() }
        _ = try await analyzer.analyzeSequence(stream)
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        return try await reader.value
    }

    public nonisolated static func encodePCM16LE(from buffers: [AVAudioPCMBuffer]) -> Data {
        let totalFrames = buffers.reduce(0) { $0 + Int($1.frameLength) }
        guard totalFrames > 0 else { return Data() }

        var data = Data(count: totalFrames * 2)
        data.withUnsafeMutableBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            var offset = 0
            for buffer in buffers {
                guard let channel = buffer.floatChannelData?[0] else { continue }
                for i in 0..<Int(buffer.frameLength) {
                    let value = channel[i].isFinite ? min(1, max(-1, channel[i])) : 0
                    samples[offset] = Int16(value * Float(Int16.max)).littleEndian
                    offset += 1
                }
            }
        }
        return data
    }

    public nonisolated static func buildTranscribeRequest(
        pcm16Data: Data,
        sampleRate: Int,
        settings: LocalVoiceCloneSettings
    ) throws -> URLRequest {
        var components = URLComponents()
        components.scheme = "http"
        components.host = "127.0.0.1"
        components.port = settings.serverPort
        components.path = "/v1/stt/transcribe"
        components.queryItems = [
            URLQueryItem(name: "sample_rate", value: String(sampleRate)),
            URLQueryItem(name: "model_id", value: settings.sttModelID)
        ]
        guard let url = components.url else {
            throw ProviderError.synthesisFailed("URL local inválida para Parakeet STT.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = max(12.0, Double(settings.timeoutMs) / 1000.0)
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.httpBody = pcm16Data
        return request
    }

    private nonisolated static func computeRMS(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let ch0 = buffer.floatChannelData?[0] else { return 0 }
        let count = Int(buffer.frameLength)
        guard count > 0 else { return 0 }
        var sum: Double = 0
        for i in 0..<count {
            let s = ch0[i]
            sum += Double(s * s)
        }
        return Float(sqrt(sum / Double(count)))
    }
}
