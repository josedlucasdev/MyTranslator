import Foundation

public actor LatencyTracker {
    private let maxEntries: Int
    private var entries: [LatencyMetrics] = []

    public init(maxEntries: Int = 50) {
        self.maxEntries = max(1, maxEntries)
    }

    public func record(_ metrics: LatencyMetrics) {
        entries.append(metrics)
        if entries.count > maxEntries {
            entries.removeFirst(entries.count - maxEntries)
        }
    }

    public func recent() -> [LatencyMetrics] {
        entries
    }

    public func latestTotalMs() -> Double? {
        entries.last?.totalEndToEndMs
    }

    public func p50TotalMs() -> Double? {
        guard !entries.isEmpty else { return nil }
        let sorted = entries.map(\.totalEndToEndMs).sorted()
        return sorted[sorted.count / 2]
    }

    public func clear() {
        entries.removeAll()
    }
}
