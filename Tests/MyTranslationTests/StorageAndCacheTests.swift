import Foundation
import Testing
@testable import MyTranslationCore

@Suite("Storage, Presets & PhraseAudioCache")
struct StorageAndCacheTests {
    @Test("SettingsStore persists and reloads AppSettings atomically")
    func settingsRoundTrip() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("mt-settings-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = SettingsStore(baseDirectoryURL: tempDir)
        var settings = AppSettings().applying(preset: .clonedVoice)
        settings.userLanguageCode = "es"
        settings.remoteLanguageCode = "en"
        settings.audio.originalDuckingVolume = 0.20
        settings.glossary = [GlossaryEntry(term: "Antigravity", preferredTranslation: "Antigravity", caseSensitive: true)]

        try store.save(settings)
        let reloaded = store.load()
        #expect(reloaded == settings)
        #expect(reloaded.outgoingConfig.ttsEngine == .mimoVoiceClone)
        #expect(reloaded.incomingConfig.ttsEngine == .appleSystem)
    }

    @Test("PhraseAudioCache evicts least recently used items when exceeding capacity")
    func phraseCacheLRU() async {
        let cache = PhraseAudioCache(maxEntries: 2)
        let k1 = PhraseCacheKey(voiceProfileID: nil, languageCode: "en", speechRate: 1.0, text: "Hello")
        let k2 = PhraseCacheKey(voiceProfileID: nil, languageCode: "en", speechRate: 1.0, text: "Yes")
        let k3 = PhraseCacheKey(voiceProfileID: nil, languageCode: "en", speechRate: 1.0, text: "Thanks")

        let payload = CachedAudioPayload(wavData: Data([1, 2, 3]), sampleRate: 24_000, channels: 1)
        await cache.set(payload, for: k1)
        await cache.set(payload, for: k2)
        _ = await cache.get(k1) // touch k1 so k2 becomes LRU
        await cache.set(payload, for: k3)

        #expect(await cache.count == 2)
        #expect(await cache.get(k1) != nil)
        #expect(await cache.get(k2) == nil)
        #expect(await cache.get(k3) != nil)
    }
}
