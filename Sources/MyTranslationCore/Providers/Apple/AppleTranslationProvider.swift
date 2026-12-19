import Foundation
@preconcurrency import Translation

public actor AppleTranslationProvider: TranslationProvider {
    public nonisolated let providerID = "apple.translation"

    private var cachedSession: TranslationSession?
    private var cachedPair: (source: String, target: String)?

    public init() {}

    public static func availability(from source: Locale.Language, to target: Locale.Language) async -> LanguageAvailability.Status {
        let availability = LanguageAvailability()
        return await availability.status(from: source, to: target)
    }

    public func prepare(from source: Locale.Language, to target: Locale.Language) async throws {
        let status = await Self.availability(from: source, to: target)
        if status == .unsupported {
            throw ProviderError.unsupportedLanguage("\(source.minimalIdentifier) -> \(target.minimalIdentifier)")
        }
        if status != .installed {
            throw ProviderError.assetsNotInstalled(
                "Descarga el paquete de traducción \(source.minimalIdentifier) ↔ \(target.minimalIdentifier) desde el Asistente o Ajustes."
            )
        }
        let active = try await session(from: source, to: target)
        // Loading an installed session alone leaves the first inference cold.
        _ = try? await active.translate("OK")
    }

    public func translate(_ text: String, context: TranslationContext) async throws -> TranslationResult {
        let start = ContinuousClock.now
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

        let (protectedText, restorations) = GlossaryTextProcessor.protectTerms(in: trimmed, glossary: context.glossary)
        let activeSession = try await session(from: context.sourceLanguage, to: context.targetLanguage)
        var translation: String?
        if let input = ContextBoundary.input(history: context.recentHistory, current: protectedText) {
            let combined = try? await activeSession.translate(input)
            try Task.checkCancellation()
            if let combined {
                translation = ContextBoundary.continuation(in: combined.targetText, current: protectedText)
            }
        }
        // Never send the combined translation to the HUD or speech synthesizer.
        let current: String
        if let translation {
            current = translation
        } else {
            current = try await activeSession.translate(protectedText).targetText
        }
        let restored = GlossaryTextProcessor.restoreTerms(in: current, restorations: restorations)

        let elapsed = start.duration(to: .now)
        let ms = Double(elapsed.components.seconds) * 1000.0 +
            Double(elapsed.components.attoseconds) / 1_000_000_000_000_000.0

        return TranslationResult(
            sourceText: trimmed,
            translatedText: restored,
            latencyMs: ms,
            usedFallback: false,
            engineUsed: providerID
        )
    }

    private func session(from source: Locale.Language, to target: Locale.Language) async throws -> TranslationSession {
        let pair = (source.minimalIdentifier, target.minimalIdentifier)
        if let cachedSession, let cachedPair, cachedPair == pair, await cachedSession.isReady {
            return cachedSession
        }

        let status = await Self.availability(from: source, to: target)
        guard status == .installed else {
            throw ProviderError.assetsNotInstalled(
                "El paquete \(pair.0) → \(pair.1) no está instalado localmente."
            )
        }

        let newSession = TranslationSession(installedSource: source, target: target)
        cachedSession = newSession
        cachedPair = pair
        return newSession
    }
}

enum ContextBoundary {
    static let marker = "⟦17⟧"

    static func input(history: [ConversationPair], current: String) -> String? {
        let previous = history.suffix(2).map(\.source).joined(separator: " ")
        let prefix = previous.split(whereSeparator: \.isWhitespace).suffix(32).joined(separator: " ")
        guard !prefix.isEmpty, !prefix.contains(marker), !current.contains(marker) else { return nil }
        return prefix + " " + marker + " " + current
    }

    static func continuation(in translated: String, current: String) -> String? {
        let parts = translated.components(separatedBy: marker)
        guard parts.count == 2, !parts[0].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let suffix = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !suffix.isEmpty, !suffix.contains("⟦"), !suffix.contains("⟧"),
              suffix.rangeOfCharacter(from: .alphanumerics) != nil else { return nil }
        // A moved boundary can strand numbers or glossary tokens in the old phrase.
        for word in current.split(whereSeparator: \.isWhitespace) {
            let token = word.trimmingCharacters(in: CharacterSet(charactersIn: ".,:;!?"))
            if token.hasPrefix("__MTGLOSS") || (!token.isEmpty && token.allSatisfy(\.isNumber)) {
                guard suffix.localizedCaseInsensitiveContains(token) else { return nil }
            }
        }
        return suffix
    }
}

public enum GlossaryTextProcessor {
    public struct Restoration: Sendable {
        public let token: String
        public let replacement: String
    }

    public static func protectTerms(in text: String, glossary: [GlossaryEntry]) -> (String, [Restoration]) {
        guard !glossary.isEmpty else { return (text, []) }
        var output = text
        var restorations: [Restoration] = []

        for (index, entry) in glossary.enumerated() {
            let term = entry.term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty else { continue }
            let token = "__MTGLOSS\(index)__"
            let options: String.CompareOptions = entry.caseSensitive ? [] : [.caseInsensitive]
            if output.range(of: term, options: options) != nil {
                output = output.replacingOccurrences(of: term, with: token, options: options)
                restorations.append(Restoration(token: token, replacement: entry.preferredTranslation))
            }
        }
        return (output, restorations)
    }

    public static func restoreTerms(in text: String, restorations: [Restoration]) -> String {
        var output = text
        for item in restorations {
            output = output.replacingOccurrences(of: item.token, with: item.replacement, options: [.caseInsensitive])
        }
        return output
    }
}
