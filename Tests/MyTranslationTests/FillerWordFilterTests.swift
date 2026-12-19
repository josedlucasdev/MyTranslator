import Foundation
import Testing
@testable import MyTranslationCore

@Suite("FillerWordFilter & MiMo Filler Instruction")
struct FillerWordFilterTests {
    @Test("Removes English vocal hesitations, discourse fillers, and stutters while preserving capitalization")
    func removesEnglishFillersAndStutters() {
        let cleaned1 = FillerWordFilter.clean(
            "Um, like, you know, I I think we should, uh, launch tomorrow.",
            languageCode: "en"
        )
        #expect(cleaned1 == "I think we should launch tomorrow.")

        let cleaned2 = FillerWordFilter.clean(
            "Well, basically, we need to fix this, right?",
            languageCode: "en"
        )
        #expect(cleaned2 == "We need to fix this?")

        let pureFiller = FillerWordFilter.clean("Um, uh, you know...", languageCode: "en")
        #expect(pureFiller.isEmpty)
    }

    @Test("Preserves real English grammar when 'like', 'right', or 'you know' are syntactically meaningful")
    func preservesEnglishGrammar() {
        #expect(
            FillerWordFilter.clean("I like this idea very much.", languageCode: "en")
            == "I like this idea very much."
        )
        #expect(
            FillerWordFilter.clean("Turn right at the next street.", languageCode: "en")
            == "Turn right at the next street."
        )
        #expect(
            FillerWordFilter.clean("You know the answer well.", languageCode: "en")
            == "You know the answer well."
        )
    }

    @Test("Removes Spanish fillers and stutters while preserving demonstrative 'este' and noun 'tipo'")
    func removesSpanishFillersAndPreservesGrammar() {
        let cleaned1 = FillerWordFilter.clean(
            "Eh, este, o sea, yo yo creo que, pues, vamos a empezar.",
            languageCode: "es"
        )
        #expect(cleaned1 == "Yo creo que vamos a empezar.")

        let cleaned2 = FillerWordFilter.clean(
            "Bueno, digamos, el proyecto ya está listo, ¿verdad?",
            languageCode: "es"
        )
        #expect(cleaned2 == "El proyecto ya está listo?")

        let pureFiller = FillerWordFilter.clean("Ehh, este, o sea...", languageCode: "es")
        #expect(pureFiller.isEmpty)

        #expect(
            FillerWordFilter.clean("Este proyecto es muy bueno y de este tipo.", languageCode: "es")
            == "Este proyecto es muy bueno y de este tipo."
        )
    }

    @Test("Legacy AudioRoutingSettings JSON without removeFillerWords decodes cleanly with default true")
    func legacyAudioRoutingFillerDefault() throws {
        let json = """
        {
          "enableVoiceProcessing": true,
          "enableCallDucking": true,
          "dynamicDuckingEnabled": true,
          "originalDuckingVolume": 0.15,
          "originalIdleVolume": 1.0,
          "translatedPlaybackVolume": 1.0,
          "enableNoiseGate": true,
          "noiseGateThresholdDb": -40.0,
          "vadSensitivity": "medium",
          "endpointSilenceMs": 450,
          "maxClauseWords": 18,
          "pushToTalkEnabled": false
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(AudioRoutingSettings.self, from: json)
        #expect(decoded.removeFillerWords == true)
    }

    @Test("MiMoTranslationProvider includes filler omission rule only when removeFillerWords is enabled")
    func mimoPromptIncludesFillerRuleConditionally() throws {
        let store = KeychainStore()
        let client = MiMoAPIClient(secretStore: store, settingsProvider: { MiMoSettings() })
        let provider = MiMoTranslationProvider(client: client)

        let ctxEnabled = TranslationContext(
            sourceLanguage: Locale.Language(identifier: "en"),
            targetLanguage: Locale.Language(identifier: "es"),
            channel: .incoming,
            removeFillerWords: true
        )
        let payloadOn = provider.buildPayload(for: "Hello", context: ctxEnabled)
        let jsonOn = String(data: try JSONEncoder().encode(payloadOn), encoding: .utf8) ?? ""
        #expect(jsonOn.contains("Omit spoken filler words") == true)

        let ctxDisabled = TranslationContext(
            sourceLanguage: Locale.Language(identifier: "en"),
            targetLanguage: Locale.Language(identifier: "es"),
            channel: .incoming,
            removeFillerWords: false
        )
        let payloadOff = provider.buildPayload(for: "Hello", context: ctxDisabled)
        let jsonOff = String(data: try JSONEncoder().encode(payloadOff), encoding: .utf8) ?? ""
        #expect(jsonOff.contains("Omit spoken filler words") == false)
    }
}
