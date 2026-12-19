import AVFAudio
import Foundation
import Synchronization
import Testing
@testable import MyTranslationCore

@Suite("Simultaneous voice")
struct SimultaneousVoiceTests {
    @Test func speakBeforeFinalWithContext() {
        let segmenter = ClauseSegmenter(maxClauseWords: 10, mode: .simultaneous, listening: true)
        let first = "We reviewed the contract"
        let second = "and agreed to sign it tomorrow"
        let rest = "before the meeting"
        let initial = segmenter.processTranscription(text: first, isFinal: false)
        #expect(initial == [.volatileUpdate(sequenceID: 1, text: first)])
        let partial = segmenter.processTranscription(text: first + " and agreed", isFinal: false)
        guard case .finalizedClause(let item) = partial.first else {
            Issue.record("Expected an early speech fragment")
            return
        }
        #expect(item.text == first)
        let throughSecond = first + " " + second
        _ = segmenter.processTranscription(text: throughSecond, isFinal: false)
        let full = throughSecond + " " + rest
        let more = segmenter.processTranscription(text: full, isFinal: false)
        let final = segmenter.processTranscription(text: full, isFinal: true)
        let fragments = (partial + more + final).compactMap { output -> String? in
            if case .finalizedClause(let clause) = output { return clause.text }
            return nil
        }
        #expect(fragments == [first, second, rest])
    }

    @Test func oneConnectorAfterStablePrefix() {
        let s = ClauseSegmenter(maxClauseWords: 10, mode: .simultaneous, listening: true)
        _ = s.processTranscription(text: "We finished yesterday", isFinal: false)
        let result = s.processTranscription(text: "We finished yesterday and", isFinal: false)
        guard case .finalizedClause(let item) = result.first else {
            Issue.record("Missing early fragment")
            return
        }
        #expect(item.text == "We finished yesterday")
        #expect(result.last == .volatileUpdate(sequenceID: 2, text: "and"))
    }

    @Test func correctionIsNotSpoken() {
        let segmenter = ClauseSegmenter(maxClauseWords: 10, mode: .simultaneous, listening: true)
        _ = segmenter.processTranscription(text: "We will ship today", isFinal: false)
        let changed = segmenter.processTranscription(text: "We will ship tomorrow and notify", isFinal: false)
        #expect(changed == [.volatileUpdate(sequenceID: 1, text: "We will ship tomorrow and notify")])
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["LOCAL_TEST_PORT"] != nil))
    func realtimeAppleVoice() async throws {
        let port = try #require(Int(ProcessInfo.processInfo.environment["LOCAL_TEST_PORT"] ?? ""))
        let settings = LocalVoiceCloneSettings(serverPort: port, autoStartServer: false)
        let piper = LocalVoiceCloneProvider(engine: .piperONNX, serverManager: LocalVoiceServerManager(),
            assetStore: VoiceAssetStore(), phraseCache: PhraseAudioCache(), settingsProvider: { settings })
        let english = Locale.Language(identifier: "en")
        let spanish = Locale.Language(identifier: "es")
        let sentence = "We reviewed the contract and agreed to sign it tomorrow before the meeting because the team needs more time to prepare the documents and discuss the final details with the client."
        let request = SynthesisRequest(sequenceID: 1, text: sentence, language: english,
            voiceProfile: VoiceProfile(name: "Piper", kind: .piperONNX))
        var source: SendableAudioBuffer?
        for try await chunk in piper.synthesize(request) {
            if case .audioBuffer(let buffer) = chunk { source = buffer }
        }
        // Reuse a synthetic recording across latency runs to eliminate Piper timing variance.
        if let path = ProcessInfo.processInfo.environment["SIM_FIXTURE"] {
            let url = URL(fileURLWithPath: path)
            if !FileManager.default.fileExists(atPath: path) {
                let generated = try #require(source)
                try #require(PCMCodec.encodeWAV(from: generated.buffer)).write(to: url, options: .withoutOverwriting)
            }
            let pcm = try #require(PCMCodec.decodeAudioData(Data(contentsOf: url)))
            source = SendableAudioBuffer(owning: pcm)
        }
        let audio = try #require(source).buffer
        let duration = Double(audio.frameLength) / audio.format.sampleRate
        let mixer = HeadsetMixerEngine()
        let engine = AVAudioEngine()
        try engine.enableManualRenderingMode(.offline, format: mixer.outputFormat, maximumFrameCount: 960)
        mixer.connectBuses(to: engine)
        let rendered = try #require(AVAudioPCMBuffer(pcmFormat: mixer.outputFormat, frameCapacity: 960))
        try engine.start()
        defer { engine.stop() }
        var blocks = 0
        var firstSignal: Double?
        var lastSignal = 0.0
        var maxQueue = 0.0
        func renderThrough(_ seconds: Double) throws {
            while Double(blocks) * 0.02 < seconds {
                maxQueue = max(maxQueue, mixer.queuedTranslatedDurationSeconds)
                if blocks.isMultiple(of: 4) { mixer.updatePlaybackRate() }
                let status = try engine.renderOffline(960, to: rendered)
                try #require(status == .success)
                if let samples = rendered.floatChannelData?[0],
                   (0..<Int(rendered.frameLength)).contains(where: { abs(samples[$0]) > 0.002 }) {
                    firstSignal = firstSignal ?? Double(blocks) * 0.02
                    lastSignal = Double(blocks + 1) * 0.02
                }
                blocks += 1
            }
        }
        let spoken = Mutex<[UInt64: String]>([:])
        let start = Mutex(ContinuousClock.now)
        let firstAudio = Mutex<ContinuousClock.Instant?>(nil)
        let fastSTT = ProcessInfo.processInfo.environment["SIM_PARAKEET"] == "1"
        let fastTTS = ProcessInfo.processInfo.environment["SIM_PIPER"] == "1"
        let manager = LocalVoiceServerManager()
        if fastSTT { try await manager.warmUpSTTModel(settings: settings) }
        let recognizer: any SpeechToTextProvider = fastSTT
            ? LocalParakeetSTTProvider(serverManager: manager, settingsProvider: { settings })
            : AppleSpeechAnalyzerProvider()
        let voice: any VoiceSynthesisProvider = fastTTS ? piper : AppleTTSProvider()
        let orchestrator = ChannelOrchestrator(channel: .incoming, sourceLanguage: english, targetLanguage: spanish,
            voiceProfile: VoiceProfile(name: "Spanish", kind: .appleSystem, languageCode: "es"),
            speechRate: 1.25, glossary: [], tone: .professional, maxClauseWords: 10,
            segmentationMode: .simultaneous, autoFallbackToLocal: false, sttProvider: recognizer,
            translationProvider: AppleTranslationProvider(), fallbackTranslationProvider: nil, ttsProvider: voice,
            fallbackTTSProvider: nil, latencyTracker: LatencyTracker(), queuedDurationProvider: { mixer.queuedTranslatedDurationSeconds },
            onEmitAudio: { output in
                let pcm = output.buffer
                mixer.enqueueTranslatedPCM(pcm)
                let voiced: Bool
                if let floats = pcm.floatChannelData?[0] {
                    voiced = (0..<Int(pcm.frameLength)).contains { abs(floats[$0]) > 0.002 }
                } else if let ints = pcm.int16ChannelData?[0] {
                    voiced = (0..<Int(pcm.frameLength)).contains { abs(Int(ints[$0])) > 64 }
                } else { voiced = false }
                if voiced { firstAudio.withLock { if $0 == nil { $0 = .now } } }
            }, onFlushOutput: {}, onTranscriptEvent: { segment in
                if ProcessInfo.processInfo.environment["SIM_TRACE"] != nil && segment.sequenceID <= 2 {
                    print("TRACE", Int(start.withLock { $0.duration(to: .now).millisecondsValue }), segment.sourceText, segment.translatedText, segment.metrics?.ttsTtfaMs ?? -1)
                }
                if segment.isFinal, let metrics = segment.metrics, metrics.ttsTtfaMs > 0 {
                    spoken.withLock { $0[segment.sequenceID] = segment.sourceText }
                    print("SIM", Int(metrics.totalEndToEndMs), Int(metrics.playbackWaitMs ?? 0), "\(segment.sourceText) → \(segment.translatedText)") }
            }, onFallbackTriggered: { print("SIM error", $0) })
        let (stream, input) = AsyncStream<SendableAudioBuffer>.makeStream()
        try await orchestrator.start(audioStream: stream)
        let begin = ContinuousClock.now
        start.withLock { $0 = begin }
        let step = Int(audio.format.sampleRate * 0.04)
        let samples = try #require(audio.floatChannelData?[0])
        for offset in stride(from: 0, to: Int(audio.frameLength), by: step) {
            let n = min(step, Int(audio.frameLength) - offset)
            let frame = try #require(AVAudioPCMBuffer(pcmFormat: audio.format, frameCapacity: UInt32(n)))
            frame.frameLength = UInt32(n)
            frame.floatChannelData![0].update(from: samples + offset, count: n)
            try renderThrough(Double(offset) / audio.format.sampleRate)
            input.yield(SendableAudioBuffer(owning: frame))
            try await Task.sleep(until: begin + .seconds(Double(offset + n) / audio.format.sampleRate), clock: .continuous)
        }
        input.finish()
        for _ in 0..<150 {
            try await Task.sleep(for: .milliseconds(40))
            let elapsed = begin.duration(to: .now).millisecondsValue / 1000
            try renderThrough(elapsed)
            if spoken.withLock({ $0.values.contains { $0.lowercased().contains("client") } }),
               mixer.queuedTranslatedDurationSeconds == 0, lastSignal > 0, elapsed - lastSignal > 0.35 { break }
        }
        print("MIX first=\(firstSignal ?? -1) last=\(lastSignal) tail=\(lastSignal - duration) peakQueue=\(maxQueue)")
        #expect((firstSignal ?? duration) < duration)
        await orchestrator.stop()
        let first = try #require(firstAudio.withLock { $0 })
        let delay = begin.duration(to: first).millisecondsValue / 1000
        print("SIM first audio=\(delay)s input=\(duration)s")
        #expect(delay < duration)
        let text = spoken.withLock { $0.sorted { $0.key < $1.key }.map(\.value).joined(separator: " ").lowercased() }
        if ProcessInfo.processInfo.environment["SIM_FIXTURE"] != nil && ProcessInfo.processInfo.environment["SIM_PARAKEET"] == "1" {
            #expect(text.contains("more time"))
        }
        #expect(text.contains("client"))
        #expect(text.components(separatedBy: "contract").count == 2)
    }
}
