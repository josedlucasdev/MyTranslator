import AVFAudio
import AudioToolbox
import CoreAudio
import Foundation
import Synchronization

/// Deterministic DSP kernel for real-time stereo ducking and soft limiting.
/// Exposed as a pure value type for thorough unit testing without hardware.
public struct DuckingMixerDSP: Sendable {
    public private(set) var currentOriginalGain: Float
    private let sampleRate: Double
    private let attackCoeff: Float
    private let releaseCoeff: Float

    public init(sampleRate: Double = 48_000, initialGain: Float = 1.0) {
        self.sampleRate = max(8_000, sampleRate)
        self.currentOriginalGain = initialGain
        // 30 ms attack, 350 ms release exponential smoothing
        self.attackCoeff = 1.0 - expf(-1.0 / Float(0.030 * self.sampleRate))
        self.releaseCoeff = 1.0 - expf(-1.0 / Float(0.350 * self.sampleRate))
    }

    public mutating func mixFrame(
        originalLeft: Float,
        originalRight: Float,
        translatedLeft: Float,
        translatedRight: Float,
        isDuckingActive: Bool,
        dynamicDuckingEnabled: Bool,
        duckingTargetVolume: Float,
        idleTargetVolume: Float,
        translatedVolume: Float
    ) -> (left: Float, right: Float) {
        let targetGain: Float
        if !dynamicDuckingEnabled {
            targetGain = duckingTargetVolume
        } else {
            targetGain = isDuckingActive ? duckingTargetVolume : idleTargetVolume
        }

        let coeff = targetGain < currentOriginalGain ? attackCoeff : releaseCoeff
        currentOriginalGain += coeff * (targetGain - currentOriginalGain)

        let rawL = originalLeft * currentOriginalGain + translatedLeft * translatedVolume
        let rawR = originalRight * currentOriginalGain + translatedRight * translatedVolume

        return (Self.softClip(rawL), Self.softClip(rawR))
    }

    @inline(__always)
    public static func softClip(_ sample: Float) -> Float {
        let absVal = abs(sample)
        if absVal <= 0.92 {
            return sample
        }
        return tanhf(sample)
    }
}

/// Mixes Bus 1 (original call audio captured via Process Tap) and Bus 2 (translated TTS audio)
/// directly to the user's headset output device.
public final class HeadsetMixerEngine: @unchecked Sendable {
    public private(set) var outputFormat: AVAudioFormat
    public let originalBusRingBuffer: SPSCRingBuffer
    public let translatedBusRingBuffer: SPSCRingBuffer

    private var engine: AVAudioEngine?
    private var tempo: AVAudioUnitTimePitch?
    public private(set) var playbackRate: Float = 1

    // Called off the audio thread. The rate applies to already queued translations.
    public func updatePlaybackRate() {
        guard let tempo else { return }
        let seconds = queuedTranslatedDurationSeconds
        let target = 1 + Float(min(1, max(0, (seconds - 0.30) / 1.7))) * 0.24
        let next = seconds < 0.08 ? 1 : playbackRate + min(0.04, max(-0.02, target - playbackRate))
        if abs(next - playbackRate) > 0.001 {
            tempo.rate = next
            playbackRate = next
        }
    }
    private var silentFrames = 0
    private var translatedResampler: AudioResampler
    private let enqueueLock = NSLock()

    // Lock-free mixer parameters read in RT audio callback
    private let dynamicDuckingAtomic = Atomic<Bool>(true)
    private let duckingVolumeAtomic = Atomic<UInt32>(Float(0.15).bitPattern)
    private let idleVolumeAtomic = Atomic<UInt32>(Float(1.0).bitPattern)
    private let translatedVolumeAtomic = Atomic<UInt32>(Float(1.0).bitPattern)
    private let holdRemainingFrames = Atomic<Int>(0)

    private var dsp: DuckingMixerDSP

    public init(sampleRate: Double = 48_000) {
        let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 2,
            interleaved: false
        )!
        self.outputFormat = format
        self.originalBusRingBuffer = SPSCRingBuffer(capacityFramesPowerOfTwo: 1 << 17, channels: 2) // ~2.7s low-latency bus
        self.translatedBusRingBuffer = SPSCRingBuffer(capacityFramesPowerOfTwo: 1 << 21, channels: 2) // ~43.6s queued TTS
        self.translatedResampler = AudioResampler(targetFormat: format)
        silentFrames = 0
        self.dsp = DuckingMixerDSP(sampleRate: sampleRate, initialGain: 1.0)
    }

    public var queuedTranslatedDurationSeconds: Double {
        Double(translatedBusRingBuffer.availableFramesToRead) / max(1.0, outputFormat.sampleRate)
    }

    public var originalUnderruns: Int { originalBusRingBuffer.underrunCount }
    public var translatedUnderruns: Int { translatedBusRingBuffer.underrunCount }

    public func updateMixParameters(
        dynamicDuckingEnabled: Bool,
        originalDuckingVolume: Float,
        originalIdleVolume: Float,
        translatedVolume: Float
    ) {
        dynamicDuckingAtomic.store(dynamicDuckingEnabled, ordering: .relaxed)
        duckingVolumeAtomic.store(min(max(originalDuckingVolume, 0), 1).bitPattern, ordering: .relaxed)
        idleVolumeAtomic.store(min(max(originalIdleVolume, 0), 1).bitPattern, ordering: .relaxed)
        translatedVolumeAtomic.store(min(max(translatedVolume, 0), 1.5).bitPattern, ordering: .relaxed)
    }

    public func start(deviceID: AudioDeviceID, sampleRate: Double) throws {
        stop()

        let resolvedRate = sampleRate > 0 ? sampleRate : 48_000
        let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: resolvedRate,
            channels: 2,
            interleaved: false
        )!
        self.outputFormat = format
        self.translatedResampler = AudioResampler(targetFormat: format)
        self.dsp = DuckingMixerDSP(sampleRate: resolvedRate, initialGain: 1.0)
        originalBusRingBuffer.reset()
        translatedBusRingBuffer.reset()

        let audioEngine = AVAudioEngine()
        let outputNode = audioEngine.outputNode
        if deviceID != kAudioObjectUnknown, let audioUnit = outputNode.audioUnit {
            var devID = deviceID
            let status = AudioUnitSetProperty(
                audioUnit,
                kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global,
                0,
                &devID,
                UInt32(MemoryLayout<AudioDeviceID>.size)
            )
            if status != noErr {
                throw NSError(domain: "HeadsetMixerEngine", code: Int(status), userInfo: [
                    NSLocalizedDescriptionKey: "No se pudo configurar la salida de audífonos (código \(status))."
                ])
            }
        }

        connectBuses(to: audioEngine)
        audioEngine.connect(audioEngine.mainMixerNode, to: outputNode, format: nil)
        audioEngine.prepare()
        try audioEngine.start()
        self.engine = audioEngine
    }

    func connectBuses(to audioEngine: AVAudioEngine) {
        let format = outputFormat
        let hold = Int(format.sampleRate * 0.22)
        let original = AVAudioSourceNode(format: format) { [weak self] _, _, count, buffers in
            self?.renderBus(translated: false, frames: Int(count), buffers: buffers, hold: hold) ?? noErr
        }
        let translation = AVAudioSourceNode(format: format) { [weak self] _, _, count, buffers in
            self?.renderBus(translated: true, frames: Int(count), buffers: buffers, hold: hold) ?? noErr
        }
        let speed = AVAudioUnitTimePitch()
        speed.pitch = 0
        speed.rate = 1
        playbackRate = 1
        tempo = speed
        let mixer = audioEngine.mainMixerNode
        audioEngine.attach(original)
        audioEngine.attach(translation)
        audioEngine.attach(speed)
        audioEngine.connect(original, to: mixer, fromBus: 0, toBus: 0, format: format)
        audioEngine.connect(translation, to: speed, format: format)
        audioEngine.connect(speed, to: mixer, fromBus: 0, toBus: 1, format: format)
    }

    public func stop() {
        engine?.stop()
        engine = nil
        tempo = nil
        playbackRate = 1
        holdRemainingFrames.store(0, ordering: .relaxed)
        originalBusRingBuffer.reset()
        translatedBusRingBuffer.reset()
    }

    public func enqueueTranslatedPCM(_ buffer: AVAudioPCMBuffer) {
        enqueueLock.lock()
        defer { enqueueLock.unlock() }

        guard let converted = translatedResampler.convert(buffer) else { return }
        let frames = Int(converted.frameLength)
        guard frames > 0, let floatData = converted.floatChannelData else { return }

        // The resampler targets non-interleaved stereo. Retain natural short
        // gaps, but do not queue long runs of digital silence between clauses.
        let limit = Int(outputFormat.sampleRate * 0.10)
        var start = 0
        func write(until end: Int) {
            guard end > start else { return }
            var pointers = (floatData[0] + start, floatData[1] + start)
            withUnsafeMutablePointer(to: &pointers) { ptr in
                ptr.withMemoryRebound(to: UnsafeMutablePointer<Float>.self, capacity: 2) {
                    _ = translatedBusRingBuffer.writeNonInterleaved($0, frameCount: end - start)
                }
            }
        }
        for i in 0..<frames {
            if abs(floatData[0][i]) < 0.00001 && abs(floatData[1][i]) < 0.00001 {
                silentFrames += 1
                if silentFrames > limit {
                    if silentFrames == limit + 1 { write(until: i) }
                    start = i + 1
                }
            } else {
                silentFrames = 0
            }
        }
        write(until: frames)
    }

    public func flushTranslatedWithFadeOut(durationMs: Double = 10.0) {
        translatedBusRingBuffer.flushWithFadeOut(durationMs: durationMs, sampleRate: outputFormat.sampleRate)
    }

    /// Enqueues a pleasant two-tone sine chime directly onto the headset translated bus for audible testing.
    public func playTestChime() {
        let sampleRate = outputFormat.sampleRate
        let partDuration = 0.32
        let partFrames = Int(sampleRate * partDuration)
        let totalFrames = partFrames * 2
        guard let buffer = AVAudioPCMBuffer(
            pcmFormat: outputFormat,
            frameCapacity: AVAudioFrameCount(totalFrames)
        ),
        let floatData = buffer.floatChannelData else {
            return
        }
        buffer.frameLength = AVAudioFrameCount(totalFrames)

        let fadeFrames = max(1, Int(sampleRate * 0.025))
        let freqs = [523.25, 659.25] // C5 -> E5
        for part in 0..<2 {
            let freq = freqs[part]
            let offset = part * partFrames
            for f in 0..<partFrames {
                var env: Float = 1.0
                if f < fadeFrames {
                    env = Float(f) / Float(fadeFrames)
                } else if f > partFrames - fadeFrames {
                    env = Float(partFrames - f) / Float(fadeFrames)
                }
                let phase = 2.0 * Double.pi * freq * Double(f) / sampleRate
                let sample = Float(sin(phase)) * 0.25 * env
                floatData[0][offset + f] = sample
                floatData[1][offset + f] = sample
            }
        }
        enqueueTranslatedPCM(buffer)
    }

    // Each source has one ring consumer. Only the original bus owns the ducking envelope.
    private func renderBus(translated: Bool, frames: Int,
                           buffers: UnsafeMutablePointer<AudioBufferList>, hold: Int) -> OSStatus {
        let abl = UnsafeMutableAudioBufferListPointer(buffers)
        guard abl.count >= 2,
              let left = abl[0].mData?.assumingMemoryBound(to: Float.self),
              let right = abl[1].mData?.assumingMemoryBound(to: Float.self) else { return kAudio_ParamError }
        let ring = translated ? translatedBusRingBuffer : originalBusRingBuffer
        var pointers = (left, right)
        let read = withUnsafeMutablePointer(to: &pointers) { ptr in
            ptr.withMemoryRebound(to: UnsafeMutablePointer<Float>.self, capacity: 2) {
                ring.readNonInterleaved(into: $0, frameCount: frames)
            }
        }
        if translated {
            if read > 0 { holdRemainingFrames.store(hold, ordering: .relaxed) }
            let gain = Float(bitPattern: translatedVolumeAtomic.load(ordering: .relaxed))
            for i in 0..<read {
                left[i] = DuckingMixerDSP.softClip(left[i] * gain)
                right[i] = DuckingMixerDSP.softClip(right[i] * gain)
            }
            return noErr
        }
        let remaining = holdRemainingFrames.load(ordering: .relaxed)
        if remaining > 0 {
            _ = holdRemainingFrames.compareExchange(expected: remaining, desired: max(0, remaining - frames), ordering: .relaxed)
        }
        let ducking = remaining > 0 || translatedBusRingBuffer.availableFramesToRead > 0
        let dynamic = dynamicDuckingAtomic.load(ordering: .relaxed)
        let duck = Float(bitPattern: duckingVolumeAtomic.load(ordering: .relaxed))
        let idle = Float(bitPattern: idleVolumeAtomic.load(ordering: .relaxed))
        for i in 0..<frames {
            let mixed = dsp.mixFrame(originalLeft: left[i], originalRight: right[i],
                translatedLeft: 0, translatedRight: 0, isDuckingActive: ducking,
                dynamicDuckingEnabled: dynamic, duckingTargetVolume: duck,
                idleTargetVolume: idle, translatedVolume: 0)
            left[i] = mixed.left
            right[i] = mixed.right
        }
        return noErr
    }
}
