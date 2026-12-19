import Testing
@testable import MyTranslationCore

@Suite("DuckingMixerDSP")
struct HeadsetMixerDuckingTests {
    @Test("Dynamic ducking attenuates original audio toward target volume during active TTS and releases smoothly")
    func dynamicDuckingEnvelope() {
        var dsp = DuckingMixerDSP(sampleRate: 48_000, initialGain: 1.0)

        // Simulate 150 ms of active translated speech (7200 frames @ 48 kHz) -> should converge near 0.15
        for _ in 0..<7200 {
            _ = dsp.mixFrame(
                originalLeft: 1.0,
                originalRight: 1.0,
                translatedLeft: 0.2,
                translatedRight: 0.2,
                isDuckingActive: true,
                dynamicDuckingEnabled: true,
                duckingTargetVolume: 0.15,
                idleTargetVolume: 1.0,
                translatedVolume: 1.0
            )
        }
        #expect(abs(dsp.currentOriginalGain - 0.15) < 0.02)

        // Simulate 1.2 s of silence -> should release back toward 1.0
        for _ in 0..<57_600 {
            _ = dsp.mixFrame(
                originalLeft: 1.0,
                originalRight: 1.0,
                translatedLeft: 0.0,
                translatedRight: 0.0,
                isDuckingActive: false,
                dynamicDuckingEnabled: true,
                duckingTargetVolume: 0.15,
                idleTargetVolume: 1.0,
                translatedVolume: 1.0
            )
        }
        #expect(dsp.currentOriginalGain > 0.95)
    }

    @Test("Soft clipper limits combined hot signals below 1.0")
    func softClipperProtectsPeaks() {
        var dsp = DuckingMixerDSP(sampleRate: 48_000, initialGain: 1.0)
        let mixed = dsp.mixFrame(
            originalLeft: 1.0,
            originalRight: -1.0,
            translatedLeft: 1.2,
            translatedRight: -1.2,
            isDuckingActive: false,
            dynamicDuckingEnabled: false,
            duckingTargetVolume: 1.0,
            idleTargetVolume: 1.0,
            translatedVolume: 1.0
        )
        #expect(mixed.left < 1.0 && mixed.left > 0.92)
        #expect(mixed.right > -1.0 && mixed.right < -0.92)
    }
}
