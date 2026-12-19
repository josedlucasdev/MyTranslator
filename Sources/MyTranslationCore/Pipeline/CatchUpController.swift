import Foundation

public struct CatchUpRecommendation: Equatable, Sendable {
    public let effectiveRateMultiplier: Float
    public let shouldCompactPending: Bool

    public init(effectiveRateMultiplier: Float, shouldCompactPending: Bool) {
        self.effectiveRateMultiplier = effectiveRateMultiplier
        self.shouldCompactPending = shouldCompactPending
    }
}

public struct CatchUpController: Sendable {
    public let mildThresholdSeconds: Double
    public let severeThresholdSeconds: Double

    public init(mildThresholdSeconds: Double = 2.5, severeThresholdSeconds: Double = 6.0) {
        self.mildThresholdSeconds = mildThresholdSeconds
        self.severeThresholdSeconds = severeThresholdSeconds
    }

    public func evaluate(queuedDurationSeconds: Double, baseRate: Float) -> CatchUpRecommendation {
        if queuedDurationSeconds >= severeThresholdSeconds {
            return CatchUpRecommendation(
                effectiveRateMultiplier: min(1.35, max(baseRate, 1.30)),
                shouldCompactPending: true
            )
        }
        if queuedDurationSeconds >= mildThresholdSeconds {
            return CatchUpRecommendation(
                effectiveRateMultiplier: min(1.35, max(baseRate, 1.22)),
                shouldCompactPending: false
            )
        }
        return CatchUpRecommendation(
            effectiveRateMultiplier: min(max(baseRate, 0.85), 1.35),
            shouldCompactPending: false
        )
    }
}
