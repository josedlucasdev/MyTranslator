import AVFAudio
import Foundation

public final class MiMoVoiceCloneProvider: VoiceSynthesisProvider, Sendable {
    public let providerID = "mimo.v2.5-tts-voiceclone"
    public let supportsStreaming = false

    private let client: MiMoAPIClient
    private let assetStore: VoiceAssetStore
    private let phraseCache: PhraseAudioCache
    private let timeoutMsProvider: @Sendable () -> Int
    private let cacheEnabledProvider: @Sendable () -> Bool

    public init(
        client: MiMoAPIClient,
        assetStore: VoiceAssetStore,
        phraseCache: PhraseAudioCache,
        timeoutMsProvider: @escaping @Sendable () -> Int = { 4000 },
        cacheEnabledProvider: @escaping @Sendable () -> Bool = { true }
    ) {
        self.client = client
        self.assetStore = assetStore
        self.phraseCache = phraseCache
        self.timeoutMsProvider = timeoutMsProvider
        self.cacheEnabledProvider = cacheEnabledProvider
    }

    public func prepare(profile: VoiceProfile, language: Locale.Language) async throws {
        await assetStore.preloadDataURI(for: profile)
        await client.warmUp()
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

                    if self.cacheEnabledProvider(),
                       let cached = await self.phraseCache.get(cacheKey),
                       let cachedBuf = PCMCodec.decodeAudioData(
                           cached.wavData,
                           fallbackSampleRate: cached.sampleRate,
                           fallbackChannels: AVAudioChannelCount(cached.channels)
                       ) {
                        let d = start.duration(to: .now)
                        let ms = Double(d.components.seconds) * 1000.0 +
                            Double(d.components.attoseconds) / 1_000_000_000_000_000.0
                        continuation.yield(.audioBuffer(SendableAudioBuffer(owning: cachedBuf)))
                        continuation.yield(.completed(ttfaMs: ms, totalMs: ms, usedFallback: false, engineUsed: "\(self.providerID)(cache)"))
                        continuation.finish()
                        return
                    }

                    let dataURI = try await self.assetStore.dataURI(for: request.voiceProfile)
                    let payload = self.buildPayload(
                        text: trimmed,
                        language: request.language,
                        speechRate: request.speechRate,
                        styleInstruction: request.styleInstruction,
                        voiceDataURI: dataURI
                    )

                    let responseData = try await self.client.chatCompletions(
                        payload: payload,
                        timeoutMs: self.timeoutMsProvider()
                    )

                    guard let rawAudioData = Self.extractRawAudioData(from: responseData),
                          let buffer = PCMCodec.decodeAudioData(rawAudioData, fallbackSampleRate: 24_000, fallbackChannels: 1) else {
                        throw MiMoAPIError.decodingError("La respuesta de mimo-v2.5-tts-voiceclone no contiene audio válido.")
                    }

                    if self.cacheEnabledProvider() {
                        await self.phraseCache.set(
                            CachedAudioPayload(
                                wavData: rawAudioData,
                                sampleRate: buffer.format.sampleRate,
                                channels: Int(buffer.format.channelCount)
                            ),
                            for: cacheKey
                        )
                    }

                    let d = start.duration(to: .now)
                    let ms = Double(d.components.seconds) * 1000.0 +
                        Double(d.components.attoseconds) / 1_000_000_000_000_000.0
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

    public func buildPayload(
        text: String,
        language: Locale.Language,
        speechRate: Float,
        styleInstruction: String?,
        voiceDataURI: String
    ) -> MiMoChatRequestPayload {
        let langName = Locale.current.localizedString(forLanguageCode: language.minimalIdentifier) ?? language.minimalIdentifier
        let pace = speechRate >= 1.15 ? "slightly brisk" : (speechRate <= 0.92 ? "measured" : "natural")
        let instruction = styleInstruction?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? styleInstruction!
            : "Speak naturally in \(langName) at a \(pace) conversational pace for a live meeting."

        return MiMoChatRequestPayload(
            model: "mimo-v2.5-tts-voiceclone",
            messages: [
                MiMoChatMessagePayload(role: "user", text: instruction),
                MiMoChatMessagePayload(role: "assistant", text: text)
            ],
            stream: false,
            audio: MiMoAudioConfigPayload(format: "wav", voice: voiceDataURI)
        )
    }

    public static func extractRawAudioData(from responseData: Data) -> Data? {
        guard let json = try? JSONSerialization.jsonObject(with: responseData) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let first = choices.first,
              let message = first["message"] as? [String: Any],
              let audio = message["audio"] as? [String: Any],
              let b64 = audio["data"] as? String else {
            return nil
        }
        return Data(base64Encoded: b64)
    }
}
