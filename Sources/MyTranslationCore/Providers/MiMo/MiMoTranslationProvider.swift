import Foundation

public final class MiMoTranslationProvider: TranslationProvider, Sendable {
    public let providerID: String
    private let modelID: String
    private let client: MiMoAPIClient
    private let timeoutMsProvider: @Sendable () -> Int

    public init(
        modelID: String = "mimo-v2.6-flash",
        client: MiMoAPIClient,
        timeoutMsProvider: @escaping @Sendable () -> Int = { 2500 }
    ) {
        self.modelID = modelID
        self.providerID = "mimo.\(modelID)"
        self.client = client
        self.timeoutMsProvider = timeoutMsProvider
    }

    public func prepare(from source: Locale.Language, to target: Locale.Language) async throws {
        // Warm up keep-alive pool in background without blocking if offline
        Task { await client.warmUp() }
    }

    public func translate(_ text: String, context: TranslationContext) async throws -> TranslationResult {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return TranslationResult(
                sourceText: text,
                translatedText: "",
                latencyMs: 0,
                usedFallback: false,
                engineUsed: providerID
            )
        }

        let start = ContinuousClock.now
        let payload = buildPayload(for: trimmed, context: context)
        let timeoutMs = timeoutMsProvider()

        let stream = try await client.chatCompletionsStream(payload: payload, timeoutMs: timeoutMs)
        var accumulated = ""
        for try await event in stream {
            if let delta = event.textDelta {
                accumulated += delta
            }
            if event.isDone { break }
        }

        let cleaned = accumulated
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"“”"))

        guard !cleaned.isEmpty else {
            throw MiMoAPIError.decodingError("Traducción vacía recibida de \(modelID)")
        }

        let dur = start.duration(to: .now)
        let ms = Double(dur.components.seconds) * 1000.0 +
            Double(dur.components.attoseconds) / 1_000_000_000_000_000.0

        return TranslationResult(
            sourceText: trimmed,
            translatedText: cleaned,
            latencyMs: ms,
            usedFallback: false,
            engineUsed: providerID
        )
    }

    public func buildPayload(for text: String, context: TranslationContext) -> MiMoChatRequestPayload {
        let srcName = Locale.current.localizedString(forLanguageCode: context.sourceLanguage.minimalIdentifier)
            ?? context.sourceLanguage.minimalIdentifier
        let tgtName = Locale.current.localizedString(forLanguageCode: context.targetLanguage.minimalIdentifier)
            ?? context.targetLanguage.minimalIdentifier

        let glossaryJSON: String
        if context.glossary.isEmpty {
            glossaryJSON = "[]"
        } else {
            let pairs = context.glossary.map { ["term": $0.term, "translation": $0.preferredTranslation] }
            if let data = try? JSONSerialization.data(withJSONObject: pairs),
               let str = String(data: data, encoding: .utf8) {
                glossaryJSON = str
            } else {
                glossaryJSON = "[]"
            }
        }

        let toneText: String
        switch context.tone {
        case .professional: toneText = "professional, clear, natural meeting register"
        case .casual: toneText = "casual, friendly, conversational"
        case .technical: toneText = "precise, concise, technical"
        }

        let fillerRule = context.removeFillerWords
            ? "\n        5. Omit spoken filler words, hesitations, and stutters (e.g., \"um\", \"uh\", \"like\", \"you know\", \"este\", \"eh\", \"o sea\", \"pues\") so the translated speech sounds crisp and natural."
            : ""

        let systemPrompt = """
        You are a real-time simultaneous voice interpreter translating spoken \(srcName) into natural, idiomatic spoken \(tgtName) during a live video meeting.
        Rules:
        1. Output ONLY the translated spoken text. Never add quotes, explanations, notes, or markdown.
        2. Keep the exact tone (\(toneText)), first/second person perspective, and conversational rhythm suitable for text-to-speech.
        3. Preserve technical terms and follow this glossary strictly: \(glossaryJSON).
        4. Use the recent conversation context only to resolve pronouns and meaning; do NOT re-translate the context.\(fillerRule)
        """

        var messages: [MiMoChatMessagePayload] = [
            MiMoChatMessagePayload(role: "system", text: systemPrompt)
        ]

        let completed = context.recentHistory.filter { !$0.target.isEmpty }
        if !completed.isEmpty {
            let historyBlock = completed
                .map { "- \($0.source) => \($0.target)" }
                .joined(separator: "\n")
            messages.append(MiMoChatMessagePayload(
                role: "user",
                text: "Recent context (reference only, do not translate):\n\(historyBlock)"
            ))
            messages.append(MiMoChatMessagePayload(
                role: "assistant",
                text: "Understood."
            ))
        }

        messages.append(MiMoChatMessagePayload(role: "user", text: text))

        return MiMoChatRequestPayload(
            model: modelID,
            messages: messages,
            stream: true,
            temperature: 0.2,
            maxTokens: 256,
            audio: nil
        )
    }
}
