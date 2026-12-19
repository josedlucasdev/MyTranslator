import AVFAudio
import AudioToolbox
import CoreAudio
import Foundation
import Synchronization

/// Smooth real-time noise gate DSP with hysteresis and hold time to mute room noise
/// below the user's speech threshold without chopping word endings.
public struct MicNoiseGateDSP: Sendable {
    public private(set) var currentGain: Float = 0.0
    public private(set) var isGateOpen: Bool = false
    private var holdRemainingSamples: Int = 0
    private let sampleRate: Double
    private let attackCoeff: Float
    private let releaseCoeff: Float
    private let holdTotalSamples: Int

    public init(
        sampleRate: Double = 48_000,
        attackMs: Double = 8.0,
        releaseMs: Double = 160.0,
        holdMs: Double = 260.0
    ) {
        let rate = max(8_000.0, sampleRate)
        self.sampleRate = rate
        self.attackCoeff = 1.0 - expf(-1.0 / Float(max(0.001, attackMs / 1000.0) * rate))
        self.releaseCoeff = 1.0 - expf(-1.0 / Float(max(0.001, releaseMs / 1000.0) * rate))
        self.holdTotalSamples = Int(max(0.0, holdMs / 1000.0) * rate)
    }

    public mutating func process(
        buffer: AVAudioPCMBuffer,
        rmsDb: Float,
        enabled: Bool,
        thresholdDb: Float
    ) {
        guard enabled else {
            isGateOpen = true
            currentGain = 1.0
            holdRemainingSamples = 0
            return
        }

        let frames = Int(buffer.frameLength)
        guard frames > 0,
              buffer.format.commonFormat == .pcmFormatFloat32,
              let floatData = buffer.floatChannelData else {
            return
        }

        let channels = Int(buffer.format.channelCount)
        let closeThresholdDb = thresholdDb - 4.0

        if rmsDb >= thresholdDb {
            isGateOpen = true
            holdRemainingSamples = holdTotalSamples
        } else if isGateOpen {
            if rmsDb >= closeThresholdDb {
                holdRemainingSamples = holdTotalSamples
            } else {
                holdRemainingSamples -= frames
                if holdRemainingSamples <= 0 {
                    holdRemainingSamples = 0
                    isGateOpen = false
                }
            }
        }

        let targetGain: Float = isGateOpen ? 1.0 : 0.0
        let coeff = targetGain > currentGain ? attackCoeff : releaseCoeff

        if buffer.format.isInterleaved {
            let ptr = floatData[0]
            for f in 0..<frames {
                currentGain += coeff * (targetGain - currentGain)
                if targetGain == 0.0 && currentGain < 1e-4 {
                    currentGain = 0.0
                }
                let base = f * channels
                for c in 0..<channels {
                    ptr[base + c] *= currentGain
                }
            }
        } else {
            for f in 0..<frames {
                currentGain += coeff * (targetGain - currentGain)
                if targetGain == 0.0 && currentGain < 1e-4 {
                    currentGain = 0.0
                }
                for c in 0..<channels {
                    floatData[c][f] *= currentGain
                }
            }
        }
    }
}

public final class MicrophoneCaptureEngine: @unchecked Sendable {
    public enum Mode: Sendable {
        case automaticVAD
        case pushToTalk(pressed: Bool)
        case passthrough
    }

    private var engine: AVAudioEngine?
    private let streamContinuationLock = NSLock()
    private var sttContinuation: AsyncStream<SendableAudioBuffer>.Continuation?

    private let currentRmsDb = Atomic<UInt32>(Float(-90.0).bitPattern)
    private let isMutedFlag = Atomic<Bool>(false)
    private let isPassthroughFlag = Atomic<Bool>(false)
    private let pttActiveFlag = Atomic<Bool>(false)
    private let pttModeEnabledFlag = Atomic<Bool>(false)

    private var passthroughSink: (any VirtualMicOutputSink)?
    private var passthroughResampler: AudioResampler?
    private var crossfadeRemainingSamples: Int = 0
    private var crossfadeFadingIn: Bool = false

    // Simple 1-pole high-pass filter @ 85 Hz state per channel (max 2)
    private var hpPrevIn: [Float] = [0, 0]
    private var hpPrevOut: [Float] = [0, 0]

    private let enableNoiseGateFlag = Atomic<Bool>(true)
    private let noiseGateThresholdAtomic = Atomic<UInt32>(Float(-40.0).bitPattern)
    private let endpointSilenceMsAtomic = Atomic<Int>(450)
    private let isGateOpenAtomic = Atomic<Bool>(false)
    private var noiseGateDSP = MicNoiseGateDSP(sampleRate: 48_000)

    private var lastVoiceActiveTime: ContinuousClock.Instant?
    private var firstVoiceTime = ContinuousClock.now
    private var speechActiveInUtterance = false
    public var onSilenceTimeout: (@Sendable () -> Void)?

    public init() {}

    public var rmsLevelDb: Float {
        Float(bitPattern: currentRmsDb.load(ordering: .relaxed))
    }

    public var isNoiseGateOpen: Bool {
        isGateOpenAtomic.load(ordering: .relaxed)
    }

    public func setMuted(_ muted: Bool) {
        isMutedFlag.store(muted, ordering: .relaxed)
    }

    public func setPassthrough(_ enabled: Bool, sink: (any VirtualMicOutputSink)?) {
        if let sink {
            passthroughSink = sink
            if passthroughResampler == nil {
                passthroughResampler = AudioResampler(targetFormat: sink.outputFormat)
            }
        }
        let wasEnabled = isPassthroughFlag.exchange(enabled, ordering: .acquiringAndReleasing)
        if wasEnabled != enabled {
            crossfadeFadingIn = enabled
            crossfadeRemainingSamples = Int(48_000 * 0.015) // 15 ms crossfade
        }
    }

    public func configure(
        enableNoiseGate: Bool,
        noiseGateThresholdDb: Float,
        endpointSilenceMs: Int,
        pushToTalkEnabled: Bool
    ) {
        self.enableNoiseGateFlag.store(enableNoiseGate, ordering: .relaxed)
        self.noiseGateThresholdAtomic.store(noiseGateThresholdDb.bitPattern, ordering: .relaxed)
        self.endpointSilenceMsAtomic.store(endpointSilenceMs, ordering: .relaxed)
        self.pttModeEnabledFlag.store(pushToTalkEnabled, ordering: .relaxed)
    }

    public func setPushToTalkPressed(_ pressed: Bool) {
        pttActiveFlag.store(pressed, ordering: .relaxed)
    }

    public func start(
        deviceID: AudioDeviceID?,
        enableVoiceProcessing: Bool,
        isBluetoothHFP: Bool
    ) throws -> AsyncStream<SendableAudioBuffer> {
        stop()

        let (stream, continuation) = AsyncStream<SendableAudioBuffer>.makeStream(
            bufferingPolicy: .bufferingNewest(64)
        )
        streamContinuationLock.lock()
        sttContinuation = continuation
        streamContinuationLock.unlock()

        let shouldTryVoiceProcessing = enableVoiceProcessing && !isBluetoothHFP
        do {
            try startEngine(
                deviceID: deviceID,
                enableVoiceProcessing: shouldTryVoiceProcessing,
                isBluetoothHFP: isBluetoothHFP
            )
            return stream
        } catch {
            guard shouldTryVoiceProcessing else {
                stop()
                throw error
            }
            // Retry cleanly without hardware VoiceProcessing if the audio topology rejects it (e.g. -10875)
            tearDownEngineOnly()
            do {
                try startEngine(
                    deviceID: deviceID,
                    enableVoiceProcessing: false,
                    isBluetoothHFP: isBluetoothHFP
                )
                return stream
            } catch {
                stop()
                throw error
            }
        }
    }

    private func startEngine(
        deviceID: AudioDeviceID?,
        enableVoiceProcessing: Bool,
        isBluetoothHFP: Bool
    ) throws {
        let audioEngine = AVAudioEngine()
        let inputNode = audioEngine.inputNode

        // Bind target Core Audio device BEFORE enabling VoiceProcessingIO; setting CurrentDevice
        // after setVoiceProcessingEnabled(true) corrupts outputNode/inputNode topology (-10875).
        if let deviceID, let audioUnit = inputNode.audioUnit {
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
                throw NSError(domain: "MicrophoneCaptureEngine", code: Int(status), userInfo: [
                    NSLocalizedDescriptionKey: "No se pudo enlazar el micrófono seleccionado (código \(status))."
                ])
            }
        }

        if enableVoiceProcessing {
            try inputNode.setVoiceProcessingEnabled(true)
        } else {
            try? inputNode.setVoiceProcessingEnabled(false)
        }

        let inputFormat = inputNode.outputFormat(forBus: 0)
        hpPrevIn = [0, 0]
        hpPrevOut = [0, 0]
        noiseGateDSP = MicNoiseGateDSP(sampleRate: inputFormat.sampleRate)
        isGateOpenAtomic.store(false, ordering: .relaxed)
        speechActiveInUtterance = false
        lastVoiceActiveTime = nil

        let bufferSize: AVAudioFrameCount = isBluetoothHFP ? 512 : 256
        inputNode.installTap(onBus: 0, bufferSize: bufferSize, format: inputFormat) { [weak self] buffer, _ in
            self?.handleIncomingTapBuffer(buffer)
        }

        audioEngine.prepare()
        do {
            try audioEngine.start()
            self.engine = audioEngine
        } catch {
            inputNode.removeTap(onBus: 0)
            audioEngine.stop()
            throw error
        }
    }

    private func tearDownEngineOnly() {
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
    }

    public func stop() {
        tearDownEngineOnly()

        streamContinuationLock.lock()
        sttContinuation?.finish()
        sttContinuation = nil
        streamContinuationLock.unlock()
    }

    private func handleIncomingTapBuffer(_ buffer: AVAudioPCMBuffer) {
        guard buffer.frameLength > 0 else { return }

        let muted = isMutedFlag.load(ordering: .relaxed)
        let passthrough = isPassthroughFlag.load(ordering: .relaxed)
        let pttMode = pttModeEnabledFlag.load(ordering: .relaxed)
        let pttPressed = pttActiveFlag.load(ordering: .relaxed)

        if muted {
            currentRmsDb.store(Float(-90.0).bitPattern, ordering: .relaxed)
            return
        }

        guard let copy = SendableAudioBuffer(copying: buffer) else { return }
        applyHighPassAndComputeRMS(copy.buffer)

        let rmsDb = rmsLevelDb
        let gateEnabled = enableNoiseGateFlag.load(ordering: .relaxed)
        let thresholdDb = Float(bitPattern: noiseGateThresholdAtomic.load(ordering: .relaxed))
        let silenceMs = endpointSilenceMsAtomic.load(ordering: .relaxed)

        noiseGateDSP.process(
            buffer: copy.buffer,
            rmsDb: rmsDb,
            enabled: gateEnabled,
            thresholdDb: thresholdDb
        )
        isGateOpenAtomic.store(noiseGateDSP.isGateOpen, ordering: .relaxed)

        if passthrough {
            if let sink = passthroughSink {
                if passthroughResampler == nil {
                    passthroughResampler = AudioResampler(targetFormat: sink.outputFormat)
                }
                if let converted = passthroughResampler?.convert(copy.buffer) {
                    applyCrossfadeIfNeeded(converted)
                    sink.enqueuePCM(converted)
                }
            }
            return
        }

        // In Push-to-Talk mode, only stream audio while key is held
        if pttMode && !pttPressed {
            if speechActiveInUtterance {
                speechActiveInUtterance = false
                onSilenceTimeout?()
            }
            return
        }

        // Noise gate + dual silence timer
        let now = ContinuousClock.now
        let isSpeechActive = rmsDb >= (gateEnabled && noiseGateDSP.isGateOpen ? thresholdDb - 4 : thresholdDb)
        if isSpeechActive {
            if !speechActiveInUtterance { firstVoiceTime = now }
            speechActiveInUtterance = true
            lastVoiceActiveTime = now
        } else if speechActiveInUtterance, let last = lastVoiceActiveTime {
            let elapsedMs = Int((now - last).components.seconds * 1000) +
                Int((now - last).components.attoseconds / 1_000_000_000_000_000)
            // Protect short answers and hesitate less after sustained speech.
            let endpoint = last - firstVoiceTime < .milliseconds(600) ? silenceMs + 80 : silenceMs
            if elapsedMs >= endpoint {
                speechActiveInUtterance = false
                onSilenceTimeout?()
            }
        }

        streamContinuationLock.lock()
        let cont = sttContinuation
        streamContinuationLock.unlock()
        cont?.yield(copy)
    }

    private func applyHighPassAndComputeRMS(_ buffer: AVAudioPCMBuffer) {
        guard buffer.format.commonFormat == .pcmFormatFloat32,
              let floatData = buffer.floatChannelData else {
            return
        }
        let frames = Int(buffer.frameLength)
        let channels = min(2, Int(buffer.format.channelCount))
        let sampleRate = Float(max(8_000.0, buffer.format.sampleRate))

        // RC high-pass alpha for 85 Hz
        let dt = 1.0 / sampleRate
        let rc = 1.0 / (2.0 * Float.pi * 85.0)
        let alpha = rc / (rc + dt)

        var sumSq: Double = 0
        var totalSamples = 0

        if buffer.format.isInterleaved {
            let ptr = floatData[0]
            for f in 0..<frames {
                for c in 0..<channels {
                    let x = ptr[f * channels + c]
                    let y = alpha * (hpPrevOut[c] + x - hpPrevIn[c])
                    hpPrevIn[c] = x
                    hpPrevOut[c] = y
                    ptr[f * channels + c] = y
                    sumSq += Double(y * y)
                    totalSamples += 1
                }
            }
        } else {
            for c in 0..<channels {
                let ptr = floatData[c]
                var prevIn = hpPrevIn[c]
                var prevOut = hpPrevOut[c]
                for f in 0..<frames {
                    let x = ptr[f]
                    let y = alpha * (prevOut + x - prevIn)
                    prevIn = x
                    prevOut = y
                    ptr[f] = y
                    sumSq += Double(y * y)
                }
                hpPrevIn[c] = prevIn
                hpPrevOut[c] = prevOut
                totalSamples += frames
            }
        }

        let meanSq = totalSamples > 0 ? sumSq / Double(totalSamples) : 0
        let rms = Float(sqrt(meanSq))
        let db = rms > 1e-6 ? 20.0 * log10(rms) : -90.0
        currentRmsDb.store(max(-90.0, db).bitPattern, ordering: .relaxed)
    }

    private func applyCrossfadeIfNeeded(_ buffer: AVAudioPCMBuffer) {
        guard crossfadeRemainingSamples > 0,
              buffer.format.commonFormat == .pcmFormatFloat32,
              let floatData = buffer.floatChannelData else {
            return
        }
        let frames = Int(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)
        let total = max(1, Int(buffer.format.sampleRate * 0.015))
        for f in 0..<frames {
            guard crossfadeRemainingSamples > 0 else { break }
            let progress = 1.0 - (Float(crossfadeRemainingSamples) / Float(total))
            let gain = crossfadeFadingIn ? progress : (1.0 - progress)
            for c in 0..<channels {
                if buffer.format.isInterleaved {
                    floatData[0][f * channels + c] *= gain
                } else {
                    floatData[c][f] *= gain
                }
            }
            crossfadeRemainingSamples -= 1
        }
    }
}
