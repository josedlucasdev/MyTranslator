import AVFAudio
import Foundation

public final class MiMoTTSProvider: VoiceSynthesisProvider, Sendable {
    public let providerID = "mimo.v2.5-tts"
    public let supportsStreaming = true
    private let client: MiMoAPIClient
    private let defaultVoiceProvider: @Sendable () -> String

    public init(
        client: MiMoAPIClient,
        defaultVoiceProvider: @escaping @Sendable () -> String = { "Milo" }
    ) {
        self.client = client
        self.defaultVoiceProvider = defaultVoiceProvider
    }

    public func prepare(profile: VoiceProfile, language: Locale.Language) async throws {
        await client.warmUp()
    }

    public func synthesize(_ request: SynthesisRequest) -> AsyncThrowingStream<SynthesisChunk, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                let start = ContinuousClock.now
                var ttfaMs: Double?
                let trimmed = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else {
                    continuation.yield(.completed(ttfaMs: 0, totalMs: 0, usedFallback: false, engineUsed: self.providerID))
                    continuation.finish()
                    return
                }

                let voiceName = request.voiceProfile.mimoPresetVoiceName ?? self.defaultVoiceProvider()
                let style = request.styleInstruction ?? self.defaultStyleInstruction(
                    language: request.language,
                    speechRate: request.speechRate
                )

                // Per Xiaomi MiMo TTS API contract: text to synthesize goes in assistant role,
                // style instructions go in user role.
                let payload = MiMoChatRequestPayload(
                    model: "mimo-v2.5-tts",
                    messages: [
                        MiMoChatMessagePayload(role: "user", text: style),
                        MiMoChatMessagePayload(role: "assistant", text: trimmed)
                    ],
                    stream: true,
                    audio: MiMoAudioConfigPayload(format: "pcm16", voice: voiceName)
                )

                do {
                    let stream = try await self.client.chatCompletionsStream(payload: payload, timeoutMs: 5000)
                    var emittedAny = false
                    for try await event in stream {
                        if Task.isCancelled { break }
                        if let b64 = event.audioBase64Delta,
                           let audioData = Data(base64Encoded: b64),
                           let buffer = PCMCodec.decodeAudioData(audioData, fallbackSampleRate: 24_000, fallbackChannels: 1) {
                            if ttfaMs == nil {
                                let d = start.duration(to: .now)
                                ttfaMs = Double(d.components.seconds) * 1000.0 +
                                    Double(d.components.attoseconds) / 1_000_000_000_000_000.0
                            }
                            emittedAny = true
                            continuation.yield(.audioBuffer(SendableAudioBuffer(owning: buffer)))
                        }
                        if event.isDone { break }
                    }

                    // Fallback to non-streaming WAV if stream returned no audio chunks
                    if !emittedAny && !Task.isCancelled {
                        let syncPayload = MiMoChatRequestPayload(
                            model: "mimo-v2.5-tts",
                            messages: payload.messages,
                            stream: false,
                            audio: MiMoAudioConfigPayload(format: "wav", voice: voiceName)
                        )
                        let data = try await self.client.chatCompletions(payload: syncPayload, timeoutMs: 5000)
                        if let buffer = Self.extractAudioBuffer(from: data) {
                            let d = start.duration(to: .now)
                            ttfaMs = Double(d.components.seconds) * 1000.0 +
                                Double(d.components.attoseconds) / 1_000_000_000_000_000.0
                            emittedAny = true
                            continuation.yield(.audioBuffer(SendableAudioBuffer(owning: buffer)))
                        }
                    }

                    guard emittedAny else {
                        throw MiMoAPIError.decodingError("No se recibió audio de mimo-v2.5-tts")
                    }

                    let totalDur = start.duration(to: .now)
                    let totalMs = Double(totalDur.components.seconds) * 1000.0 +
                        Double(totalDur.components.attoseconds) / 1_000_000_000_000_000.0
                    continuation.yield(.completed(
                        ttfaMs: ttfaMs ?? totalMs,
                        totalMs: totalMs,
                        usedFallback: false,
                        engineUsed: self.providerID
                    ))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public static func extractAudioBuffer(from responseData: Data) -> AVAudioPCMBuffer? {
        guard let json = try? JSONSerialization.jsonObject(with: responseData) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let first = choices.first,
              let message = first["message"] as? [String: Any],
              let audio = message["audio"] as? [String: Any],
              let b64 = audio["data"] as? String,
              let rawAudio = Data(base64Encoded: b64) else {
            return nil
        }
        return PCMCodec.decodeAudioData(rawAudio, fallbackSampleRate: 24_000, fallbackChannels: 1)
    }

    private func defaultStyleInstruction(language: Locale.Language, speechRate: Float) -> String {
        let langName = Locale.current.localizedString(forLanguageCode: language.minimalIdentifier) ?? language.minimalIdentifier
        let pace = speechRate >= 1.15 ? "slightly brisk" : (speechRate <= 0.92 ? "measured" : "natural")
        return "Speak clearly in \(langName) at a \(pace) conversational meeting pace."
    }
}
