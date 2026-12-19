import Foundation

public struct PhraseCacheKey: Hashable, Sendable {
    public let voiceProfileID: UUID?
    public let languageCode: String
    public let speechRateBucket: Int
    public let normalizedText: String

    public init(voiceProfileID: UUID?, languageCode: String, speechRate: Float, text: String) {
        self.voiceProfileID = voiceProfileID
        self.languageCode = languageCode.lowercased()
        self.speechRateBucket = Int((speechRate * 20).rounded()) // 0.05 steps
        self.normalizedText = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }
}

public struct CachedAudioPayload: Sendable {
    public let wavData: Data
    public let sampleRate: Double
    public let channels: Int

    public init(wavData: Data, sampleRate: Double, channels: Int) {
        self.wavData = wavData
        self.sampleRate = sampleRate
        self.channels = channels
    }
}

public actor PhraseAudioCache {
    private let maxEntries: Int
    private var storage: [PhraseCacheKey: CachedAudioPayload] = [:]
    private var lruOrder: [PhraseCacheKey] = []

    public init(maxEntries: Int = 50) {
        self.maxEntries = max(1, maxEntries)
    }

    public func get(_ key: PhraseCacheKey) -> CachedAudioPayload? {
        guard let value = storage[key] else { return nil }
        touch(key)
        return value
    }

    public func set(_ payload: CachedAudioPayload, for key: PhraseCacheKey) {
        // Avoid caching very long sentences (> 90 chars) to keep memory small
        guard key.normalizedText.count <= 90 else { return }
        storage[key] = payload
        touch(key)
        while lruOrder.count > maxEntries {
            let evicted = lruOrder.removeFirst()
            storage.removeValue(forKey: evicted)
        }
    }

    public func clear() {
        storage.removeAll()
        lruOrder.removeAll()
    }

    public var count: Int {
        storage.count
    }

    private func touch(_ key: PhraseCacheKey) {
        if let idx = lruOrder.firstIndex(of: key) {
            lruOrder.remove(at: idx)
        }
        lruOrder.append(key)
    }
}
