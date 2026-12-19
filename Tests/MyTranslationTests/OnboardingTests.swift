import Foundation
import Testing
@testable import MyTranslationCore

@Suite("First launch")
struct OnboardingTests {
    @Test func localDefaultsWithoutPersonalAudio() {
        var settings = AppSettings()
        settings.audio.inputMicUID = "selected"
        settings.configureFirstLaunch(cloneID: nil)
        #expect(settings.audio.inputMicUID == "selected")
        #expect(settings.incomingConfig.sttEngine == .localParakeetMLX)
        #expect(settings.incomingConfig.ttsEngine == .piperONNX)
        #expect(settings.incomingConfig.speechRate == 1.25)
        #expect(settings.outgoingConfig.ttsEngine == .piperONNX)
        #expect(settings.outgoingConfig.voiceProfileID == nil)
        #expect(settings.outgoingConfig.translationEngine == .appleTranslation)
        #expect(!settings.hasCompletedOnboarding)
    }

    @Test func localCloneOnlyAffectsOutgoing() {
        let id = UUID()
        var settings = AppSettings()
        settings.configureFirstLaunch(cloneID: id)
        #expect(settings.outgoingConfig.ttsEngine == .localVoiceClone)
        #expect(settings.outgoingConfig.voiceProfileID == id)
        #expect(settings.incomingConfig.ttsEngine == .piperONNX)
        settings.hasCompletedOnboarding = true
        let saved = settings
        settings.configureFirstLaunch(cloneID: nil)
        #expect(settings == saved)
    }

    @Test func absentPiperLanguagesUseSystemVoices() {
        var settings = AppSettings(userLanguageCode: "fr", remoteLanguageCode: "it")
        settings.configureFirstLaunch(cloneID: nil)
        #expect(settings.incomingConfig.ttsEngine == .appleSystem)
        #expect(settings.outgoingConfig.ttsEngine == .appleSystem)
        #expect(settings.incomingConfig.sttEngine == .appleSpeechAnalyzer)
    }
}
