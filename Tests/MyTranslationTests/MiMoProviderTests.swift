import AVFAudio
import Foundation
import Testing
@testable import MyTranslationCore

private final class InMemorySecretStore: SecretStoring, @unchecked Sendable {
    var key: String? = "test-mimo-key"
    func saveAPIKey(_ key: String) throws { self.key = key }
    func loadAPIKey() throws -> String? { key }
    func deleteAPIKey() throws { key = nil }
}

private final class MockMiMoTransport: MiMoHTTPTransport, @unchecked Sendable {
    let dataHandler: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    let linesHandler: @Sendable (URLRequest) async throws -> (AsyncThrowingStream<String, Error>, HTTPURLResponse)

    init(
        dataHandler: @escaping @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse) = { req in
            (Data(), HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        },
        linesHandler: @escaping @Sendable (URLRequest) async throws -> (AsyncThrowingStream<String, Error>, HTTPURLResponse) = { req in
            let stream = AsyncThrowingStream<String, Error> { $0.finish() }
            return (stream, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    ) {
        self.dataHandler = dataHandler
        self.linesHandler = linesHandler
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await dataHandler(request)
    }

    func lines(for request: URLRequest) async throws -> (AsyncThrowingStream<String, Error>, HTTPURLResponse) {
        try await linesHandler(request)
    }
}

@Suite("Xiaomi MiMo Providers")
struct MiMoProviderTests {
    @Test("SSE parser extracts text deltas, audio chunks, and DONE sentinel")
    func sseParserTest() {
        let textLine = #"data: {"choices":[{"delta":{"content":"Hello "}}]}"#
        let audioLine = #"data: {"choices":[{"delta":{"audio":{"data":"AAAA","format":"pcm16"}}}]}"#
        let doneLine = "data: [DONE]"

        #expect(MiMoSSEParser.parseLine(textLine) == MiMoSSEEvent(textDelta: "Hello "))
        #expect(MiMoSSEParser.parseLine(audioLine) == MiMoSSEEvent(audioBase64Delta: "AAAA", audioFormat: "pcm16"))
        #expect(MiMoSSEParser.parseLine(doneLine) == MiMoSSEEvent(isDone: true))
        #expect(MiMoSSEParser.parseLine(": keepalive") == nil)
    }

    @Test("MiMoTranslationProvider builds prompt with glossary and streams translation")
    func mimoTranslationStreaming() async throws {
        let transport = MockMiMoTransport(linesHandler: { req in
            #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer test-mimo-key")
            let stream = AsyncThrowingStream<String, Error> { cont in
                cont.yield(#"data: {"choices":[{"delta":{"content":"Hello "}}]}"#)
                cont.yield(#"data: {"choices":[{"delta":{"content":"Kubernetes team."}}]}"#)
                cont.yield("data: [DONE]")
                cont.finish()
            }
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (stream, resp)
        })

        let client = MiMoAPIClient(secretStore: InMemorySecretStore(), transport: transport) { MiMoSettings() }
        let provider = MiMoTranslationProvider(client: client)

        let ctx = TranslationContext(
            sourceLanguage: Locale.Language(identifier: "es"),
            targetLanguage: Locale.Language(identifier: "en"),
            channel: .outgoing,
            recentHistory: [ConversationPair(source: "Hola", target: "Hello")],
            glossary: [GlossaryEntry(term: "Kubernetes", preferredTranslation: "Kubernetes")],
            tone: .professional
        )

        let result = try await provider.translate("Hola equipo de Kubernetes.", context: ctx)
        #expect(result.translatedText == "Hello Kubernetes team.")
        #expect(!result.usedFallback)
        #expect(result.engineUsed == "mimo.mimo-v2.6-flash")
    }

    @Test("MiMoVoiceCloneProvider encodes Data URI voice clone payload and decodes returned WAV")
    func voiceClonePayloadAndDecode() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("mimo-vc-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = VoiceAssetStore(baseDirectoryURL: tempDir)
        let refWavURL = tempDir.appendingPathComponent("ref.wav")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let samplePCM = Data(repeating: 0, count: 2400) // tiny 16-bit PCM
        let wavBytes = PCMCodec.wrapPCM16InWAV(pcmData: samplePCM, sampleRate: 24_000, channels: 1)
        try wavBytes.write(to: refWavURL)

        let report = VoiceSampleValidator().validate(fileURL: refWavURL)
        // Use synthetic valid report for short test sample
        let okReport = VoiceValidationReport(
            isValid: true, durationSeconds: 5.0, sampleRate: 24_000, channels: 1,
            fileSizeBytes: wavBytes.count, rmsDb: -18, peakAmplitude: 0.4, clippingRatio: 0,
            mimeType: "audio/wav", warnings: [], rejectionReason: nil
        )
        _ = report

        let profile = try await store.importClonedVoiceFile(
            sourceURL: refWavURL,
            displayName: "Mi Voz",
            validationReport: okReport
        )

        let responseWAV = PCMCodec.wrapPCM16InWAV(pcmData: Data(repeating: 1, count: 4800), sampleRate: 24_000, channels: 1)
        let responseJSON: [String: Any] = [
            "choices": [[
                "message": [
                    "audio": [
                        "data": responseWAV.base64EncodedString(),
                        "format": "wav"
                    ]
                ]
            ]]
        ]
        let responseData = try JSONSerialization.data(withJSONObject: responseJSON)

        let transport = MockMiMoTransport(dataHandler: { req in
            let bodyJSON = try JSONSerialization.jsonObject(with: req.httpBody!) as! [String: Any]
            #expect(bodyJSON["model"] as? String == "mimo-v2.5-tts-voiceclone")
            let audioObj = bodyJSON["audio"] as? [String: Any]
            #expect((audioObj?["voice"] as? String)?.hasPrefix("data:audio/wav;base64,") == true)
            let msgs = bodyJSON["messages"] as! [[String: Any]]
            #expect(msgs[1]["role"] as? String == "assistant")
            #expect(msgs[1]["content"] as? String == "Hello world.")

            return (responseData, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })

        let client = MiMoAPIClient(secretStore: InMemorySecretStore(), transport: transport) { MiMoSettings() }
        let cache = PhraseAudioCache(maxEntries: 10)
        let vcProvider = MiMoVoiceCloneProvider(client: client, assetStore: store, phraseCache: cache)

        let req = SynthesisRequest(
            sequenceID: 1,
            text: "Hello world.",
            language: Locale.Language(identifier: "en"),
            voiceProfile: profile,
            speechRate: 1.0
        )

        var bufferCount = 0
        for try await chunk in vcProvider.synthesize(req) {
            if case .audioBuffer(let buf) = chunk {
                #expect(buf.buffer.frameLength > 0)
                bufferCount += 1
            }
        }
        #expect(bufferCount == 1)
        #expect(await cache.count == 1)
    }

    @Test("HTTP 429 from MiMo maps cleanly to rateLimited error")
    func rateLimitErrorMapping() async {
        let transport = MockMiMoTransport(linesHandler: { req in
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 429,
                httpVersion: nil,
                headerFields: ["Retry-After": "12"]
            )!
            let stream = AsyncThrowingStream<String, Error> { $0.finish() }
            return (stream, resp)
        })

        let client = MiMoAPIClient(secretStore: InMemorySecretStore(), transport: transport) { MiMoSettings() }
        let provider = MiMoTranslationProvider(client: client)
        let ctx = TranslationContext(
            sourceLanguage: Locale.Language(identifier: "es"),
            targetLanguage: Locale.Language(identifier: "en"),
            channel: .outgoing
        )

        do {
            _ = try await provider.translate("Hola", context: ctx)
            Issue.record("Expected rateLimited error")
        } catch let err as MiMoAPIError {
            if case .rateLimited(let retry) = err {
                #expect(retry == 12)
            } else {
                Issue.record("Unexpected MiMoAPIError: \(err)")
            }
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }
}
