import AVFAudio
import Speech
import Foundation
import Synchronization
import Testing
@testable import MyTranslationCore

@Suite("Local realtime")
struct LocalRealtimeTests {
    @Test func slowFirstAudioTriggersFallback() async {
        let (source, input) = AsyncThrowingStream<SynthesisChunk, Error>.makeStream()
        defer { input.finish() }
        await #expect(throws: ProviderError.self) {
            for try await _ in ChannelOrchestrator.withFirstAudioDeadline(source, deadline: .milliseconds(30)) {}
        }
    }

    @Test func localPresets() {
        for preset in [EnginePreset.fastLocal, .precisionLocal, .convertedLocal] {
            let settings = AppSettings().applying(preset: preset)
            for config in [settings.incomingConfig, settings.outgoingConfig] {
                #expect(config.segmentationMode == .simultaneous)
                #expect(config.translationEngine == .appleTranslation)
                #expect(config.sttEngine == (preset == .precisionLocal ? .localParakeetMLX : .appleSpeechAnalyzer))
            }
            if preset == .convertedLocal { #expect(settings.outgoingConfig.ttsEngine == .rvcVoiceConversion) }
            if preset == .fastLocal { #expect(settings.outgoingConfig.ttsEngine == .piperONNX) }
        }
    }

    @Test func importAndRemovePiper() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = VoiceAssetStore(baseDirectoryURL: root)
        let model = root.appendingPathComponent("example.onnx")
        try Data([1]).write(to: model)
        await #expect(throws: ProviderError.self) { try await store.importTrainedModel(from: model, language: "es") }
        try Data("{}".utf8).write(to: model.appendingPathExtension("json"))
        let profile = try await store.importTrainedModel(from: model, language: "es")
        #expect(profile.kind == .piperONNX)
        let folder = root.appendingPathComponent("Voices")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 2)
        try await store.deleteProfile(id: profile.id)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        #expect(FileManager.default.fileExists(atPath: model.path))
    }

    @Test func firstAudioFollowsPlaybackOrder() async throws {
        let count = Mutex(0)
        let queue = PlaybackQueue(onEmitBuffer: { _ in }, onFlushSink: {})
        let buffer = SendableAudioBuffer(owning: try #require(PCMCodec.decodeAudioData(Data([1, 0]))))
        await queue.observeFirstEmission(sequenceID: 2) { count.withLock { $0 += 1 } }
        await queue.enqueueChunk(buffer, forSequence: 2)
        await queue.enqueueChunk(buffer, forSequence: 2)
        #expect(count.withLock { $0 } == 0)
        await queue.markSkipped(sequenceID: 1)
        #expect(count.withLock { $0 } == 1)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["LOCAL_TEST_PORT"] != nil))
    func liveSidecar() async throws {
        let port = try #require(Int(ProcessInfo.processInfo.environment["LOCAL_TEST_PORT"] ?? ""))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("Voices")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = VoiceAssetStore(baseDirectoryURL: root)
        let manager = LocalVoiceServerManager()
        let settings = LocalVoiceCloneSettings(serverPort: port, autoStartServer: false)
        let english = Locale.Language(identifier: "en")
        let spanish = Locale.Language(identifier: "es")
        let sentence = "We need to confirm the meeting tomorrow morning."
        let piper = LocalVoiceCloneProvider(engine: .piperONNX, serverManager: manager,
            assetStore: store, phraseCache: PhraseAudioCache(), settingsProvider: { settings })
        let request = SynthesisRequest(sequenceID: 1, text: sentence, language: english,
            voiceProfile: VoiceProfile(name: "Piper", kind: .piperONNX))
        var reference: SendableAudioBuffer?
        for try await chunk in piper.synthesize(request) {
            if case .audioBuffer(let buffer) = chunk { reference = buffer }
        }
        let audio = try #require(reference)
        let wav = try #require(PCMCodec.encodeWAV(from: audio.buffer))
        try wav.write(to: folder.appendingPathComponent("synthetic.wav"))
        let provider = LocalVoiceCloneProvider(serverManager: manager, assetStore: store,
            phraseCache: PhraseAudioCache(), settingsProvider: { settings })
        let clone = SynthesisRequest(sequenceID: 2, text: "Hello, can you hear me clearly?", language: english,
            voiceProfile: VoiceProfile(name: "Synthetic", kind: .localCloned, referenceAudioFilename: "synthetic.wav",
                referenceTranscript: sentence))
        for pass in 0...1 {
            var frames = 0
            var parts = 0
            for try await chunk in provider.synthesize(clone) {
                switch chunk {
                case .audioBuffer(let audio):
                    parts += 1
                    frames += Int(audio.buffer.frameLength)
                case .completed(let first, let total, _, let engine):
                    print("LOCAL Qwen pass=\(pass) chunks=\(parts) first=\(first) total=\(total) engine=\(engine)")
                    #expect(pass == 0 ? parts > 1 : engine.contains("cache"))
                }
            }
            #expect(frames > 0)
        }
        try await manager.warmUpSTTModel(settings: settings)
        let stt = LocalParakeetSTTProvider(serverManager: manager, settingsProvider: { settings })
        let (input, continuation) = AsyncStream<SendableAudioBuffer>.makeStream()
        let events = stt.startStream(audioStream: input, channel: .incoming, language: english)
        continuation.yield(audio)
        continuation.finish()
        var transcript = ""
        for try await event in events where event.isFinal { transcript = event.text }
        print("LOCAL Parakeet \(transcript)")
        #expect(transcript.lowercased().contains("meeting"))
        if await SpeechTranscriber.installedLocales.contains(where: { $0.language.languageCode?.identifier == "en" }) {
            struct Offline: LocalSTTHTTPTransport {
                func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                    throw URLError(.cannotConnectToHost)
                }
            }
            let recovery = LocalParakeetSTTProvider(serverManager: manager, transport: Offline(), settingsProvider: { settings })
            let (replay, send) = AsyncStream<SendableAudioBuffer>.makeStream()
            let recovered = recovery.startStream(audioStream: replay, channel: .incoming, language: english)
            send.yield(audio)
            send.finish()
            var finalText = ""
            for try await event in recovered where event.isFinal { finalText = event.text }
            print("LOCAL Apple fallback \(finalText)")
            #expect(finalText.lowercased().contains("meeting"))
        }
        let translator = AppleTranslationProvider()
        try await translator.prepare(from: english, to: spanish)
        for _ in 0..<3 {
            let result = try await translator.translate(transcript, context: TranslationContext(
                sourceLanguage: english, targetLanguage: spanish, channel: .incoming))
            print("LOCAL Apple \(result.latencyMs) ms: \(result.translatedText)")
            #expect(!result.translatedText.isEmpty)
            let spanishRequest = SynthesisRequest(sequenceID: 3, text: result.translatedText, language: spanish,
                voiceProfile: VoiceProfile(name: "Piper ES", kind: .piperONNX))
            var spoken = false
            for try await chunk in piper.synthesize(spanishRequest) {
                if case .audioBuffer(let buffer) = chunk { spoken = buffer.buffer.frameLength > 0 }
            }
            #expect(spoken)
        }
        try await translator.prepare(from: spanish, to: english)
        let reverse = try await translator.translate("Necesitamos confirmar la reunión de mañana.",
            context: TranslationContext(sourceLanguage: spanish, targetLanguage: english, channel: .outgoing))
        print("LOCAL Apple ES→EN \(reverse.latencyMs) ms: \(reverse.translatedText)")
        #expect(!reverse.translatedText.isEmpty)
    }
}
