import AVFAudio
import Foundation
import Testing
@testable import MyTranslationCore

@Suite("Natural Voice Ranking & ChannelPipelineConfig")
struct NaturalVoiceSelectionTests {
    @Test("naturalVoiceOptions excludes novelty FX and robotic Eloquence voices and ranks neural voices first")
    func excludesNoveltyAndRanksNaturalVoicesFirst() {
        for lang in ["es", "en"] {
            let options = AppleTTSProvider.naturalVoiceOptions(for: lang)
            #expect(!options.isEmpty)
            #expect(options.allSatisfy {
                !$0.id.hasPrefix("com.apple.speech.synthesis.voice.") &&
                !$0.id.hasPrefix("com.apple.eloquence.")
            })

            // If any neural/natural voice is installed on this Mac, it must appear first
            if options.contains(where: \.isNaturalNeural) {
                #expect(options.first?.isNaturalNeural == true)
            }
        }
    }

    @Test("bestNaturalVoice prefers Siri Natural / Latin American Spanish when available")
    func bestNaturalVoiceForSpanish() {
        let best = AppleTTSProvider.bestNaturalVoice(for: "es")
        #expect(best != nil)
        if let best {
            #expect(!best.identifier.hasPrefix("com.apple.speech.synthesis.voice."))
            #expect(!best.identifier.hasPrefix("com.apple.eloquence."))
            if AppleTTSProvider.naturalVoiceOptions(for: "es").contains(where: { $0.id == "com.apple.siri.natural.Carmen" }) {
                #expect(best.identifier == "com.apple.siri.natural.Carmen")
            }
        }
    }

    @Test("Legacy ChannelPipelineConfig JSON without preferredSystemVoiceIdentifier decodes cleanly")
    func legacyChannelConfigDecodesSafely() throws {
        let json = """
        {
          "sttEngine": "appleSpeechAnalyzer",
          "translationEngine": "appleTranslation",
          "ttsEngine": "appleSystem",
          "speechRate": 1.0,
          "segmentationMode": "simultaneous"
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(ChannelPipelineConfig.self, from: json)
        #expect(decoded.preferredSystemVoiceIdentifier == nil)
        #expect(decoded.segmentationMode == .simultaneous)
    }
}
