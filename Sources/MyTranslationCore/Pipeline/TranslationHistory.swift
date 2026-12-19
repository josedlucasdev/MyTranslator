import Foundation

/// One instance per channel. Register text before translation to keep adjacent
/// clauses available even if synthesis or translation finishes out of order.
struct TranslationHistory {
    private struct Entry {
        let id: UInt64
        let source: String
        let time: ContinuousClock.Instant
        var target: String = ""
    }
    private var entries: [Entry] = []

    mutating func begin(_ id: UInt64, source: String, at time: ContinuousClock.Instant = .now) {
        entries.append(Entry(id: id, source: source, time: time))
        entries.sort { $0.id < $1.id }
        if entries.count > 6 { entries.removeFirst(entries.count - 6) }
    }

    mutating func finish(_ id: UInt64, target: String) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].target = target
    }

    func before(_ id: UInt64, at time: ContinuousClock.Instant = .now) -> [ConversationPair] {
        entries.filter { $0.id < id && time - $0.time < .seconds(20) }
            .suffix(3).map { ConversationPair(source: $0.source, target: $0.target) }
    }
}
