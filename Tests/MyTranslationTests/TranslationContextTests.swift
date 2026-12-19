import Foundation
import Testing
@testable import MyTranslationCore

@Suite("Continuity across speech boundaries")
struct TranslationContextTests {
    @Test func concurrentClauses() {
        var history = TranslationHistory()
        let now = ContinuousClock.now
        history.begin(1, source: "We reviewed the order", at: now)
        history.begin(2, source: "and accepted it", at: now)
        #expect(history.before(2, at: now).map(\.source) == ["We reviewed the order"])
        history.finish(2, target: "y lo aceptamos")
        history.finish(1, target: "Revisamos el pedido")
        #expect(history.before(3, at: now).map(\.target) == ["Revisamos el pedido", "y lo aceptamos"])
        #expect(history.before(3, at: now + .seconds(21)).isEmpty)
    }

    @Test func boundaryMustBeUnambiguous() {
        let marker = ContextBoundary.marker
        let current = "and send 42 items"
        let continuation = "y enviar 42 artículos"
        #expect(ContextBoundary.continuation(in: "Ayer \(marker) \(continuation)", current: current) == continuation)
        for invalid in ["Ayer", "Ayer \(marker)", "Ayer \(marker) 42 \(marker) dos", "Ayer 42 \(marker) artículos"] {
            #expect(ContextBoundary.continuation(in: invalid, current: current) == nil)
        }
    }

    @Test func avoidBreakingPhrasalVerb() {
        let segmenter = ClauseSegmenter(maxClauseWords: 8, mode: .simultaneous, listening: true)
        let source = "We agreed yesterday that our team should look into this matter"
        _ = segmenter.processTranscription(text: source, isFinal: false)
        let result = segmenter.processTranscription(text: source, isFinal: false)
        guard case .finalizedClause(let first) = result.first,
              case .volatileUpdate(_, let rest) = result.last else {
            Issue.record("Missing continuation")
            return
        }
        #expect(rest.contains("look into"))
        #expect(first.text + " " + rest == source)
    }

    @Test func preserveNegationAndNumbers() {
        let segmenter = ClauseSegmenter()
        for phrase in ["We can ship 20 units", "We can ship 30 units", "We can not ship 30 units"] {
            let result = segmenter.processTranscription(text: phrase, isFinal: true)
            guard case .finalizedClause(let item) = result.first else {
                Issue.record("Missing changed meaning")
                return
            }
            #expect(item.text == phrase)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["LOCAL_TEST_PORT"] != nil))
    func appleContinuations() async throws {
        for (source, target, previous, current) in [
            ("en", "es", "We discussed the contract with the client", "and agreed to sign it tomorrow."),
            ("es", "en", "Hablamos del contrato con el cliente", "y acordamos firmarlo mañana.")
        ] {
            let context = TranslationContext(sourceLanguage: Locale.Language(identifier: source),
                targetLanguage: Locale.Language(identifier: target), channel: .incoming,
                recentHistory: [ConversationPair(source: previous, target: "")])
            let result = try await AppleTranslationProvider().translate(current, context: context)
            print("CONTEXT \(source) → \(target) \(result.translatedText)")
            #expect(!result.translatedText.contains("⟦"))
            #expect(!result.translatedText.lowercased().contains("client"))
            #expect(result.translatedText.lowercased().contains(target == "es" ? "mañana" : "tomorrow"))
        }
    }
}
