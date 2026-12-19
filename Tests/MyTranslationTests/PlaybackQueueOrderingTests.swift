import AVFAudio
import Synchronization
import Testing
@testable import MyTranslationCore

@Suite("PlaybackQueue")
struct PlaybackQueueOrderingTests {
    @Test("Plays buffers strictly in ascending sequenceID order even when #2 finishes before #1")
    func strictSequenceOrdering() async {
        final class Recorder: @unchecked Sendable {
            private let lock = NSLock()
            private var values: [Float] = []
            func append(_ v: Float) {
                lock.lock(); values.append(v); lock.unlock()
            }
            func snapshot() -> [Float] {
                lock.lock(); defer { lock.unlock() }; return values
            }
        }

        let recorder = Recorder()
        let queue = PlaybackQueue(
            startingSequenceID: 1,
            onEmitBuffer: { buf in
                if let sample = buf.buffer.floatChannelData?[0][0] {
                    recorder.append(sample)
                }
            },
            onFlushSink: {}
        )

        let buf1 = makeTagBuffer(tag: 1.0)
        let buf2 = makeTagBuffer(tag: 2.0)
        let buf3 = makeTagBuffer(tag: 3.0)

        // Sequence #2 arrives and completes BEFORE #1
        await queue.enqueueChunk(buf2, forSequence: 2)
        await queue.markCompleted(sequenceID: 2)
        #expect(recorder.snapshot().isEmpty)

        // Sequence #3 arrives
        await queue.enqueueChunk(buf3, forSequence: 3)

        // Sequence #1 arrives and completes -> #1 and #2 must flush in order, #3 waits for completion
        await queue.enqueueChunk(buf1, forSequence: 1)
        await queue.markCompleted(sequenceID: 1)
        #expect(recorder.snapshot() == [1.0, 2.0, 3.0])

        await queue.markCompleted(sequenceID: 3)
        #expect(recorder.snapshot() == [1.0, 2.0, 3.0])
    }

    @Test("Skipped failed sequence unblocks subsequent sequences")
    func skippedSequenceUnblocksNext() async {
        final class Recorder: @unchecked Sendable {
            private let lock = NSLock()
            private var values: [Float] = []
            func append(_ v: Float) {
                lock.lock(); values.append(v); lock.unlock()
            }
            func snapshot() -> [Float] {
                lock.lock(); defer { lock.unlock() }; return values
            }
        }

        let recorder = Recorder()
        let queue = PlaybackQueue(
            startingSequenceID: 1,
            onEmitBuffer: { buf in
                if let sample = buf.buffer.floatChannelData?[0][0] {
                    recorder.append(sample)
                }
            },
            onFlushSink: {}
        )

        await queue.enqueueChunk(makeTagBuffer(tag: 2.0), forSequence: 2)
        await queue.markCompleted(sequenceID: 2)
        #expect(recorder.snapshot().isEmpty)

        await queue.markSkipped(sequenceID: 1)
        #expect(recorder.snapshot() == [2.0])
    }

    @Test("ChannelOrchestrator emits TTS audio buffers immediately after start and after flushPlayback")
    func orchestratorEmitsAudioAfterStartAndFlush() async throws {
        final class MockSTT: SpeechToTextProvider, @unchecked Sendable {
            let providerID = "mock.stt"
            private let lock = NSLock()
            private var continuation: AsyncThrowingStream<TranscriptionEvent, Error>.Continuation?

            func prepare(language: Locale.Language) async throws {}

            func startStream(
                audioStream: AsyncStream<SendableAudioBuffer>,
                channel: PipelineChannel,
                language: Locale.Language
            ) -> AsyncThrowingStream<TranscriptionEvent, Error> {
                AsyncThrowingStream { cont in
                    lock.lock()
                    self.continuation = cont
                    lock.unlock()
                }
            }

            func emitFinal(_ text: String, channel: PipelineChannel) {
                lock.lock()
                let cont = self.continuation
                lock.unlock()
                cont?.yield(TranscriptionEvent(channel: channel, text: text, isFinal: true))
            }

            func finalizeCurrentUtterance() async {}
            func stop() async {
                let cont = lock.withLock { () -> AsyncThrowingStream<TranscriptionEvent, Error>.Continuation? in
                    let c = continuation
                    continuation = nil
                    return c
                }
                cont?.finish()
            }
        }

        final class MockTranslation: TranslationProvider, @unchecked Sendable {
            let providerID = "mock.trans"
            func prepare(from source: Locale.Language, to target: Locale.Language) async throws {}
            func translate(_ text: String, context: TranslationContext) async throws -> TranslationResult {
                TranslationResult(sourceText: text, translatedText: "TR:\(text)", latencyMs: 5, usedFallback: false, engineUsed: providerID)
            }
        }

        final class MockTTS: VoiceSynthesisProvider, @unchecked Sendable {
            let providerID = "mock.tts"
            let supportsStreaming = true
            func prepare(profile: VoiceProfile, language: Locale.Language) async throws {}
            func synthesize(_ request: SynthesisRequest) -> AsyncThrowingStream<SynthesisChunk, Error> {
                AsyncThrowingStream { cont in
                    let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false)!
                    let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 128)!
                    buf.frameLength = 128
                    buf.floatChannelData![0][0] = Float(request.sequenceID)
                    cont.yield(.audioBuffer(SendableAudioBuffer(owning: buf)))
                    cont.yield(.completed(ttfaMs: 10, totalMs: 10, usedFallback: false, engineUsed: providerID))
                    cont.finish()
                }
            }
        }

        final class AudioCollector: @unchecked Sendable {
            private let lock = NSLock()
            private var tags: [Float] = []
            func append(_ buf: SendableAudioBuffer) {
                lock.lock()
                tags.append(buf.buffer.floatChannelData?[0][0] ?? -1)
                lock.unlock()
            }
            func snapshot() -> [Float] {
                lock.lock(); defer { lock.unlock() }; return tags
            }
        }

        let mockSTT = MockSTT()
        let collector = AudioCollector()
        let tracker = LatencyTracker()
        let orchestrator = ChannelOrchestrator(
            channel: .incoming,
            sourceLanguage: Locale.Language(identifier: "en"),
            targetLanguage: Locale.Language(identifier: "es"),
            voiceProfile: VoiceProfile(name: "Test", kind: .appleSystem),
            speechRate: 1.0,
            glossary: [],
            tone: .professional,
            maxClauseWords: 18,
            autoFallbackToLocal: false,
            sttProvider: mockSTT,
            translationProvider: MockTranslation(),
            fallbackTranslationProvider: nil,
            ttsProvider: MockTTS(),
            fallbackTTSProvider: nil,
            latencyTracker: tracker,
            queuedDurationProvider: { 0 },
            onEmitAudio: { collector.append($0) },
            onFlushOutput: {},
            onTranscriptEvent: { _ in },
            onFallbackTriggered: { _ in }
        )

        let (audioStream, audioCont) = AsyncStream<SendableAudioBuffer>.makeStream()
        try await orchestrator.start(audioStream: audioStream)

        mockSTT.emitFinal("Hello world", channel: .incoming)
        try await Task.sleep(for: .milliseconds(120))
        #expect(collector.snapshot() == [1.0])

        await orchestrator.flushPlayback()
        mockSTT.emitFinal("Second phrase", channel: .incoming)
        try await Task.sleep(for: .milliseconds(120))
        #expect(collector.snapshot() == [1.0, 2.0])

        audioCont.finish()
        await orchestrator.stop()
    }

    private func makeTagBuffer(tag: Float) -> SendableAudioBuffer {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false)!
        let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4)!
        buf.frameLength = 4
        buf.floatChannelData![0][0] = tag
        return SendableAudioBuffer(owning: buf)
    }
}
