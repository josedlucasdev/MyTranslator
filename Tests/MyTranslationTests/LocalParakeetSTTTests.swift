import AVFAudio
import Foundation
import Testing
@testable import MyTranslationCore

private final class MockLocalSTTTransport: LocalSTTHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [URLRequest] = []
    private let handler: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    init(handler: @escaping @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)) {
        self.handler = handler
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { requests.append(request) }
        return try await handler(request)
    }

    var callCount: Int {
        lock.withLock { requests.count }
    }
}

@Suite("LocalParakeetSTT & MLX STT Settings")
struct LocalParakeetSTTTests {
    @Test("encodePCM16LE accurately converts mono Float32 buffers to 16-bit signed LE bytes")
    func encodePCM16LEConversion() {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4)!
        buf.frameLength = 4
        let ptr = buf.floatChannelData![0]
        ptr[0] = 0.0
        ptr[1] = 1.0
        ptr[2] = -1.0
        ptr[3] = 0.5

        let encoded = LocalParakeetSTTProvider.encodePCM16LE(from: [buf])
        #expect(encoded.count == 8)

        let samples: [Int16] = encoded.withUnsafeBytes { raw in
            let typed = raw.bindMemory(to: Int16.self)
            return typed.map { Int16(littleEndian: $0) }
        }
        #expect(samples[0] == 0)
        #expect(samples[1] == Int16.max)
        #expect(samples[2] == -Int16.max)
        #expect(abs(Int(samples[3]) - Int(Int16.max / 2)) <= 1)
    }

    @Test("LocalParakeetSTTProvider streams voiced audio, POSTs /v1/stt/transcribe, and yields final transcript")
    func parakeetStreamsAndEmitsFinalTranscript() async throws {
        let transport = MockLocalSTTTransport { req in
            #expect(req.url?.path == "/v1/stt/transcribe")
            #expect(req.url?.query?.contains("sample_rate=16000") == true)
            #expect(req.httpBody != nil && req.httpBody!.count >= 1600)
            let json = #"{"text": "Hello from Parakeet.", "elapsed_ms": 42.0}"#.data(using: .utf8)!
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (json, resp)
        }

        let serverManager = LocalVoiceServerManager()
        let provider = LocalParakeetSTTProvider(
            serverManager: serverManager,
            transport: transport,
            settingsProvider: {
                LocalVoiceCloneSettings(autoStartServer: false)
            }
        )

        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        let (stream, continuation) = AsyncStream<SendableAudioBuffer>.makeStream()
        let events = provider.startStream(
            audioStream: stream,
            channel: .incoming,
            language: Locale.Language(identifier: "en")
        )

        // Feed 150 ms of voiced 440 Hz tone
        for _ in 0..<3 {
            let frames = 800 // 50 ms at 16 kHz
            let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
            buf.frameLength = AVAudioFrameCount(frames)
            let ptr = buf.floatChannelData![0]
            for i in 0..<frames {
                ptr[i] = 0.25 * sinf(2.0 * Float.pi * 440.0 * Float(i) / 16_000.0)
            }
            continuation.yield(SendableAudioBuffer(owning: buf))
        }
        continuation.finish()

        var emitted: [TranscriptionEvent] = []
        for try await ev in events {
            emitted.append(ev)
        }

        #expect(transport.callCount >= 1)
        #expect(emitted.count == 1)
        #expect(emitted[0].text == "Hello from Parakeet.")
        #expect(emitted[0].isFinal == true)
        #expect(emitted[0].channel == .incoming)
    }

    @Test("A slow partial cannot block capture or discard a following phrase")
    func delayedPartial() async throws {
        let transport = MockLocalSTTTransport { req in
            try await Task.sleep(for: .milliseconds(120))
            return (Data(#"{"text":"test"}"#.utf8), HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let provider = LocalParakeetSTTProvider(serverManager: LocalVoiceServerManager(), transport: transport,
            settingsProvider: { LocalVoiceCloneSettings(autoStartServer: false) })
        let (stream, input) = AsyncStream<SendableAudioBuffer>.makeStream(bufferingPolicy: .bufferingNewest(4))
        let events = provider.startStream(audioStream: stream, channel: .incoming, language: Locale.Language(identifier: "en"))
        let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        for level: Float in [0.1, 0, 0.2] {
            for _ in 0..<9 {
                let audio = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 800)!
                audio.frameLength = 800
                audio.floatChannelData![0].initialize(repeating: level, count: 800)
                if case .dropped = input.yield(SendableAudioBuffer(owning: audio)) { Issue.record("Capture stalled") }
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        input.finish()
        var finals = 0
        for try await event in events where event.isFinal { finals += 1 }
        #expect(finals == 2)
    }

    @Test("A failed final is retried with the same PCM")
    func retryFinal() async throws {
        actor Attempts {
            var first: Data?
            func handle(_ data: Data?) -> Int {
                if first == nil { first = data; return 503 }
                #expect(first == data)
                return 200
            }
        }
        let attempts = Attempts()
        let transport = MockLocalSTTTransport { req in
            let status = await attempts.handle(req.httpBody)
            return (Data(#"{"text":"recovered"}"#.utf8), HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
        let provider = LocalParakeetSTTProvider(serverManager: LocalVoiceServerManager(), transport: transport,
            settingsProvider: { LocalVoiceCloneSettings(autoStartServer: false) })
        let (stream, input) = AsyncStream<SendableAudioBuffer>.makeStream()
        let events = provider.startStream(audioStream: stream, channel: .incoming, language: Locale.Language(identifier: "en"))
        let audio = AVAudioPCMBuffer(pcmFormat: AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!, frameCapacity: 1600)!
        audio.frameLength = 1600
        audio.floatChannelData![0].initialize(repeating: 0.1, count: 1600)
        input.yield(SendableAudioBuffer(owning: audio))
        input.finish()
        var recovered = false
        for try await event in events { recovered = event.isFinal && event.text == "recovered" }
        #expect(recovered)
        #expect(transport.callCount == 2)
    }

    @Test("Legacy LocalVoiceCloneSettings without sttModelID decodes cleanly with default Parakeet TDT v3 model")
    func legacySettingsDecodeDefaultParakeetModel() throws {
        let legacyJSON = """
        {
          "modelID": "mlx-community/Qwen3-TTS-12Hz-0.6B-Base-bf16",
          "serverPort": 18421,
          "timeoutMs": 8000,
          "autoStartServer": true
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(LocalVoiceCloneSettings.self, from: legacyJSON)
        #expect(decoded.sttModelID == "mlx-community/parakeet-tdt-0.6b-v3")

        // Verify STTEngineKind round-trip
        let kindData = try JSONEncoder().encode(STTEngineKind.localParakeetMLX)
        let decodedKind = try JSONDecoder().decode(STTEngineKind.self, from: kindData)
        #expect(decodedKind == .localParakeetMLX)
        #expect(decodedKind.displayName.contains("Parakeet"))
    }
}
