import AVFAudio
import Foundation
import Testing
@testable import MyTranslationCore

@Suite("MicNoiseGateDSP & AudioRoutingSettings")
struct MicNoiseGateTests {
    private func makeToneBuffer(amplitude: Float, frames: Int = 480, sampleRate: Double = 48_000) -> AVAudioPCMBuffer {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)!
        let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        buf.frameLength = AVAudioFrameCount(frames)
        for i in 0..<frames {
            buf.floatChannelData![0][i] = amplitude * Float(sin(2.0 * Double.pi * 440.0 * Double(i) / sampleRate))
        }
        return buf
    }

    private func peakAmplitude(_ buf: AVAudioPCMBuffer) -> Float {
        let ptr = buf.floatChannelData![0]
        var peak: Float = 0
        for i in 0..<Int(buf.frameLength) {
            peak = max(peak, abs(ptr[i]))
        }
        return peak
    }

    @Test("Attenuates ambient noise below threshold to near-zero")
    func attenuatesAmbientNoiseBelowThreshold() {
        var gate = MicNoiseGateDSP(sampleRate: 48_000, attackMs: 8, releaseMs: 160, holdMs: 260)
        // -55 dB amplitude ~ 0.00178; threshold -38 dB
        let buf = makeToneBuffer(amplitude: 0.002, frames: 480)
        gate.process(buffer: buf, rmsDb: -55.0, enabled: true, thresholdDb: -38.0)

        #expect(gate.isGateOpen == false)
        #expect(peakAmplitude(buf) < 0.001)
    }

    @Test("Opens gate rapidly on speech above threshold and preserves signal")
    func opensGateOnLoudSpeech() {
        var gate = MicNoiseGateDSP(sampleRate: 48_000, attackMs: 5, releaseMs: 160, holdMs: 260)
        // Process ~30 ms of speech at -18 dB (threshold -38 dB)
        var lastPeak: Float = 0
        for _ in 0..<3 {
            let buf = makeToneBuffer(amplitude: 0.18, frames: 480) // 10 ms per buffer
            gate.process(buffer: buf, rmsDb: -18.0, enabled: true, thresholdDb: -38.0)
            lastPeak = peakAmplitude(buf)
        }

        #expect(gate.isGateOpen == true)
        #expect(lastPeak > 0.15)
    }

    @Test("Hold window keeps gate open during brief 100 ms pause then closes smoothly after hold expires")
    func holdWindowAndSmoothRelease() {
        var gate = MicNoiseGateDSP(sampleRate: 48_000, attackMs: 5, releaseMs: 100, holdMs: 260)

        // Open gate with speech
        for _ in 0..<4 {
            let speechBuf = makeToneBuffer(amplitude: 0.25, frames: 480)
            gate.process(buffer: speechBuf, rmsDb: -16.0, enabled: true, thresholdDb: -38.0)
        }
        #expect(gate.isGateOpen == true)

        // Brief 100 ms dip below threshold (10 * 10 ms = 100 ms < 260 ms hold) -> remains open
        for _ in 0..<10 {
            let pauseBuf = makeToneBuffer(amplitude: 0.05, frames: 480)
            gate.process(buffer: pauseBuf, rmsDb: -55.0, enabled: true, thresholdDb: -38.0)
        }
        #expect(gate.isGateOpen == true)

        // Another 250 ms below threshold (total 350 ms > 260 ms hold) -> gate closes and fades out
        for _ in 0..<25 {
            let silenceBuf = makeToneBuffer(amplitude: 0.01, frames: 480)
            gate.process(buffer: silenceBuf, rmsDb: -55.0, enabled: true, thresholdDb: -38.0)
        }
        #expect(gate.isGateOpen == false)

        // After ~400 ms more release, gain decays near zero
        var tailPeak: Float = 1.0
        for _ in 0..<40 {
            let tailBuf = makeToneBuffer(amplitude: 0.01, frames: 480)
            gate.process(buffer: tailBuf, rmsDb: -55.0, enabled: true, thresholdDb: -38.0)
            tailPeak = peakAmplitude(tailBuf)
        }
        #expect(tailPeak < 0.001)
    }

    @Test("Passes audio unattenuated when gate is disabled")
    func passesAudioWhenDisabled() {
        var gate = MicNoiseGateDSP(sampleRate: 48_000)
        let buf = makeToneBuffer(amplitude: 0.005, frames: 480)
        let originalPeak = peakAmplitude(buf)

        gate.process(buffer: buf, rmsDb: -60.0, enabled: false, thresholdDb: -30.0)
        #expect(gate.isGateOpen == true)
        #expect(abs(peakAmplitude(buf) - originalPeak) < 1e-5)
    }

    @Test("Legacy AudioRoutingSettings JSON without enableNoiseGate decodes cleanly with default true")
    func legacyAudioRoutingDecode() throws {
        let json = """
        {
          "enableVoiceProcessing": true,
          "enableCallDucking": true,
          "dynamicDuckingEnabled": true,
          "originalDuckingVolume": 0.15,
          "originalIdleVolume": 1.0,
          "translatedPlaybackVolume": 1.0,
          "noiseGateThresholdDb": -52.0,
          "vadSensitivity": "medium",
          "endpointSilenceMs": 450,
          "maxClauseWords": 18,
          "pushToTalkEnabled": false
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(AudioRoutingSettings.self, from: json)
        #expect(decoded.enableNoiseGate == true)
        #expect(decoded.noiseGateThresholdDb == -52.0)
    }
}
