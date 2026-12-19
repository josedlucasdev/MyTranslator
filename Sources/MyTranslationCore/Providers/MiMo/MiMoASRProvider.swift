import AVFAudio
import Foundation

/// Optional Xiaomi MiMo ASR provider (`mimo-v2.5-asr`) operating on VAD-segmented utterances.
public actor MiMoASRProvider: SpeechToTextProvider {
    public nonisolated let providerID = "mimo.v2.5-asr"

    private let client: MiMoAPIClient
    private var runTask: Task<Void, Never>?
    private var bufferedSegments: [AVAudioPCMBuffer] = []
    private var lastSpeechTime: ContinuousClock.Instant?
    private var activeContinuation: AsyncThrowingStream<TranscriptionEvent, Error>.Continuation?
    private var activeChannel: PipelineChannel = .outgoing
    private var activeLanguage: Locale.Language = Locale.Language(identifier: "es")

    public init(client: MiMoAPIClient) {
        self.client = client
    }

    public func prepare(language: Locale.Language) async throws {
        await client.warmUp()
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
                Task { await self.stop() }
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
        self.activeContinuation = continuation
        self.activeChannel = channel
        self.activeLanguage = language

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

        runTask = Task {
            for await sendable in audioStream {
                if Task.isCancelled { break }
                let mono = AudioResampler.downmixToMono(sendable.buffer) ?? sendable.buffer
                if let converted = resampler.convert(mono) {
                    let rms = Self.computeRMS(converted)
                    if rms > 0.01 {
                        lastSpeechTime = .now
                        bufferedSegments.append(converted)
                    } else if !bufferedSegments.isEmpty {
                        bufferedSegments.append(converted)
                    }
                    // Safety cap ~10 seconds max before auto-flush
                    let totalFrames = bufferedSegments.reduce(0) { $0 + Int($1.frameLength) }
                    if totalFrames >= 160_000 {
                        await flushToASR()
                    }
                }
            }
            await flushToASR()
            continuation.finish()
        }
        await runTask?.value
    }

    public func finalizeCurrentUtterance() async {
        await flushToASR()
    }

    public func stop() async {
        runTask?.cancel()
        runTask = nil
        bufferedSegments.removeAll()
        activeContinuation = nil
    }

    private func flushToASR() async {
        guard !bufferedSegments.isEmpty else { return }
        let segments = bufferedSegments
        bufferedSegments.removeAll()

        guard let merged = Self.mergeBuffers(segments),
              let wavData = PCMCodec.encodeWAV(from: merged) else {
            return
        }

        let b64 = wavData.base64EncodedString()
        let langCode = activeLanguage.minimalIdentifier
        let payload = MiMoChatRequestPayload(
            model: "mimo-v2.5-asr",
            messages: [
                MiMoChatMessagePayload(
                    role: "user",
                    parts: [
                        .text("Transcribe the following \(langCode) speech accurately. Output only the spoken transcript."),
                        .audio(base64: b64, format: "wav")
                    ]
                )
            ],
            stream: false,
            temperature: 0.0,
            maxTokens: 256
        )

        do {
            let responseData = try await client.chatCompletions(payload: payload, timeoutMs: 4500)
            if let json = try? JSONSerialization.jsonObject(with: responseData) as? [String: Any],
               let choices = json["choices"] as? [[String: Any]],
               let first = choices.first,
               let message = first["message"] as? [String: Any],
               let content = message["content"] as? String {
                let text = content.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    activeContinuation?.yield(
                        TranscriptionEvent(channel: activeChannel, text: text, isFinal: true)
                    )
                }
            }
        } catch {
            // Skip failed chunk gracefully
        }
    }

    private static func computeRMS(_ buffer: AVAudioPCMBuffer) -> Float {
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

    private static func mergeBuffers(_ buffers: [AVAudioPCMBuffer]) -> AVAudioPCMBuffer? {
        guard let first = buffers.first else { return nil }
        let totalFrames = buffers.reduce(AVAudioFrameCount(0)) { $0 + $1.frameLength }
        guard totalFrames > 0,
              let merged = AVAudioPCMBuffer(pcmFormat: first.format, frameCapacity: totalFrames),
              let dst = merged.floatChannelData?[0] else {
            return nil
        }
        var offset = 0
        for buf in buffers {
            let frames = Int(buf.frameLength)
            if let src = buf.floatChannelData?[0] {
                dst.advanced(by: offset).update(from: src, count: frames)
                offset += frames
            }
        }
        merged.frameLength = AVAudioFrameCount(offset)
        return merged
    }
}
