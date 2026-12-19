import AVFAudio
import AudioToolbox
import CoreAudio
import Foundation
import Synchronization

/// Captures audio from a specific macOS application (Zoom, Chrome/Meet, Safari, etc.)
/// using Core Audio Process Taps (`CATapDescription` + `AudioHardwareCreateProcessTap`).
public final class ProcessTapCaptureEngine: @unchecked Sendable {
    private var tapID: AudioObjectID = kAudioObjectUnknown
    private var aggregateDeviceID: AudioObjectID = kAudioObjectUnknown
    private var ioProcID: AudioDeviceIOProcID?
    private var isStarted = false

    private var tapFormat: AVAudioFormat?
    private let currentRmsDb = Atomic<UInt32>(Float(-90.0).bitPattern)

    private var mixerOriginalBusSink: SPSCRingBuffer?
    private var mixerBusSampleRate: Double = 48_000
    private var mixerResampler: AudioResampler?

    private let streamLock = NSLock()
    private var sttContinuation: AsyncStream<SendableAudioBuffer>.Continuation?

    private let processingQueue = DispatchQueue(label: "com.mytranslation.processtap.dispatch", qos: .userInteractive)

    private let paused = Atomic<Bool>(false)

    public func setRecognitionPaused(_ value: Bool) {
        paused.store(value, ordering: .relaxed)
    }

    public var onSilenceTimeout: (@Sendable () -> Void)?
    private let silenceThresholdDbAtomic = Atomic<UInt32>(Float(-46.0).bitPattern)
    private let silenceTimeoutMsAtomic = Atomic<Int>(320)
    private var firstVoiceTime = ContinuousClock.now
    private var speechActiveInUtterance = false
    private var lastVoiceActiveTime: ContinuousClock.Instant?

    public init() {}

    public func configureSilenceThreshold(endpointSilenceMs: Int, thresholdDb: Float = -46.0) {
        silenceTimeoutMsAtomic.store(min(max(endpointSilenceMs, 200), 1000), ordering: .relaxed)
        silenceThresholdDbAtomic.store(thresholdDb.bitPattern, ordering: .relaxed)
    }

    deinit {
        stop()
    }

    public var rmsLevelDb: Float {
        Float(bitPattern: currentRmsDb.load(ordering: .relaxed))
    }

    public func start(
        bundleID: String,
        fallbackProcessObjectIDs: [AudioObjectID],
        selfProcessObjectIDs: [AudioObjectID] = [],
        muteWhenTapped: Bool,
        originalBusRingBuffer: SPSCRingBuffer,
        originalBusFormat: AVAudioFormat
    ) throws -> AsyncStream<SendableAudioBuffer> {
        stop()

        self.mixerOriginalBusSink = originalBusRingBuffer
        self.mixerBusSampleRate = originalBusFormat.sampleRate
        self.mixerResampler = AudioResampler(targetFormat: originalBusFormat)

        let tapDescription = CATapDescription()
        tapDescription.name = "MyTranslation Call Tap"
        tapDescription.uuid = UUID()
        tapDescription.isPrivate = true
        tapDescription.isMixdown = true
        tapDescription.isMono = false
        tapDescription.isProcessRestoreEnabled = true
        tapDescription.muteBehavior = muteWhenTapped ? .mutedWhenTapped : .unmuted

        if bundleID == RunningAudioAppInfo.allSystemAudioBundleID {
            // Tap everything on the system EXCEPT MyTranslation itself (avoids any feedback loop)
            tapDescription.isExclusive = true
            let selfBid = Bundle.main.bundleIdentifier ?? "com.mytranslation.app"
            tapDescription.bundleIDs = [selfBid]
            if !selfProcessObjectIDs.isEmpty {
                tapDescription.processes = selfProcessObjectIDs
            }
        } else {
            tapDescription.isExclusive = false
            tapDescription.bundleIDs = AudioProcessDiscovery.expandedBundleIDs(for: bundleID)
            if !fallbackProcessObjectIDs.isEmpty {
                tapDescription.processes = fallbackProcessObjectIDs
            }
        }

        var createdTapID: AudioObjectID = kAudioObjectUnknown
        let tapStatus = AudioHardwareCreateProcessTap(tapDescription, &createdTapID)
        guard tapStatus == noErr, createdTapID != kAudioObjectUnknown else {
            throw NSError(domain: "ProcessTapCaptureEngine", code: Int(tapStatus), userInfo: [
                NSLocalizedDescriptionKey: "No se pudo crear el Process Tap para \(bundleID) (código \(tapStatus)). Verifica el permiso de captura de audio del sistema."
            ])
        }
        self.tapID = createdTapID

        // Query tap ASBD format
        var formatAddress = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var asbd = AudioStreamBasicDescription()
        var asbdSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard AudioObjectGetPropertyData(createdTapID, &formatAddress, 0, nil, &asbdSize, &asbd) == noErr,
              let resolvedFormat = AVAudioFormat(streamDescription: &asbd) else {
            cleanupTapResources()
            throw NSError(domain: "ProcessTapCaptureEngine", code: -1, userInfo: [
                NSLocalizedDescriptionKey: "No se pudo leer el formato de audio del Process Tap."
            ])
        }
        self.tapFormat = resolvedFormat

        // Create private Aggregate Device backed by the tap
        let aggregateUID = "com.mytranslation.aggregate.\(tapDescription.uuid.uuidString)"
        let tapEntry: [String: Any] = [
            kAudioSubTapUIDKey: tapDescription.uuid.uuidString,
            kAudioSubTapDriftCompensationKey: true
        ]
        let aggregateDesc: [String: Any] = [
            kAudioAggregateDeviceNameKey: "MyTranslation Tap Aggregate",
            kAudioAggregateDeviceUIDKey: aggregateUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [tapEntry]
        ]

        var createdAggID: AudioObjectID = kAudioObjectUnknown
        let aggStatus = AudioHardwareCreateAggregateDevice(aggregateDesc as CFDictionary, &createdAggID)
        guard aggStatus == noErr, createdAggID != kAudioObjectUnknown else {
            cleanupTapResources()
            throw NSError(domain: "ProcessTapCaptureEngine", code: Int(aggStatus), userInfo: [
                NSLocalizedDescriptionKey: "No se pudo crear el Aggregate Device del Process Tap (código \(aggStatus))."
            ])
        }
        self.aggregateDeviceID = createdAggID

        let (stream, continuation) = AsyncStream<SendableAudioBuffer>.makeStream(
            bufferingPolicy: .bufferingNewest(64)
        )
        streamLock.lock()
        self.sttContinuation = continuation
        streamLock.unlock()

        var createdIOProcID: AudioDeviceIOProcID?
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let procStatus = AudioDeviceCreateIOProcID(
            createdAggID,
            { _, _, inInputData, _, _, _, inClientData -> OSStatus in
                guard let inClientData else { return noErr }
                let engine = Unmanaged<ProcessTapCaptureEngine>.fromOpaque(inClientData).takeUnretainedValue()
                engine.handleIOProc(inputData: inInputData)
                return noErr
            },
            selfPtr,
            &createdIOProcID
        )
        guard procStatus == noErr, let createdIOProcID else {
            cleanupTapResources()
            throw NSError(domain: "ProcessTapCaptureEngine", code: Int(procStatus), userInfo: [
                NSLocalizedDescriptionKey: "No se pudo registrar IOProc en Process Tap (código \(procStatus))."
            ])
        }
        self.ioProcID = createdIOProcID

        let startStatus = AudioDeviceStart(createdAggID, createdIOProcID)
        guard startStatus == noErr else {
            cleanupTapResources()
            throw NSError(domain: "ProcessTapCaptureEngine", code: Int(startStatus), userInfo: [
                NSLocalizedDescriptionKey: "No se pudo iniciar captura del Process Tap (código \(startStatus))."
            ])
        }
        self.isStarted = true
        return stream
    }

    public func stop() {
        cleanupTapResources()
        streamLock.lock()
        sttContinuation?.finish()
        sttContinuation = nil
        streamLock.unlock()
        currentRmsDb.store(Float(-90.0).bitPattern, ordering: .relaxed)
    }

    private func cleanupTapResources() {
        if isStarted, aggregateDeviceID != kAudioObjectUnknown, let ioProcID {
            AudioDeviceStop(aggregateDeviceID, ioProcID)
        }
        isStarted = false

        if aggregateDeviceID != kAudioObjectUnknown, let ioProcID {
            AudioDeviceDestroyIOProcID(aggregateDeviceID, ioProcID)
        }
        ioProcID = nil

        if aggregateDeviceID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
            aggregateDeviceID = kAudioObjectUnknown
        }

        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = kAudioObjectUnknown
        }
    }

    /// Real-time audio callback: zero locks, zero Swift ARC allocations on heap beyond copying into ring buffer or dispatching safely.
    private func handleIOProc(inputData: UnsafePointer<AudioBufferList>) {
        guard let tapFormat else { return }
        let abl = UnsafePointer<AudioBufferList>(inputData)
        let bufferList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: abl))
        guard let first = bufferList.first, first.mDataByteSize > 0 else { return }

        let bytesPerFrame = max(1, Int(tapFormat.streamDescription.pointee.mBytesPerFrame))
        let frameCount = Int(first.mDataByteSize) / bytesPerFrame
        guard frameCount > 0 else { return }

        // Fast path: if format matches float32 stereo interleaved or non-interleaved, write directly to ring buffer
        if let mixerSink = mixerOriginalBusSink,
           tapFormat.commonFormat == .pcmFormatFloat32,
           abs(tapFormat.sampleRate - mixerBusSampleRate) < 1.0 {
            if tapFormat.isInterleaved && tapFormat.channelCount == 2,
               let ptr = first.mData?.assumingMemoryBound(to: Float.self) {
                mixerSink.writeInterleaved(ptr, frameCount: frameCount)
                computeFastRMSInterleaved(ptr, samples: frameCount * 2)
            } else if !tapFormat.isInterleaved && bufferList.count >= 2,
                      let ch0 = bufferList[0].mData?.assumingMemoryBound(to: Float.self),
                      let ch1 = bufferList[1].mData?.assumingMemoryBound(to: Float.self) {
                var ptrs: (UnsafeMutablePointer<Float>, UnsafeMutablePointer<Float>) = (ch0, ch1)
                _ = withUnsafeMutablePointer(to: &ptrs) { tuplePtr in
                    tuplePtr.withMemoryRebound(to: UnsafeMutablePointer<Float>.self, capacity: 2) { arrPtr in
                        mixerSink.writeNonInterleaved(arrPtr, frameCount: frameCount)
                    }
                }
                computeFastRMSNonInterleaved(ch0, ch1, frames: frameCount)
            }
        }

        // Copy into AVAudioPCMBuffer on non-RT queue for STT and fallback resampling
        guard let pcmCopy = AVAudioPCMBuffer(pcmFormat: tapFormat, frameCapacity: AVAudioFrameCount(frameCount)) else {
            return
        }
        pcmCopy.frameLength = AVAudioFrameCount(frameCount)
        let dstList = UnsafeMutableAudioBufferListPointer(pcmCopy.mutableAudioBufferList)
        let count = min(bufferList.count, dstList.count)
        for i in 0..<count {
            if let src = bufferList[i].mData, let dst = dstList[i].mData {
                let bytes = min(Int(bufferList[i].mDataByteSize), Int(dstList[i].mDataByteSize))
                memcpy(dst, src, bytes)
                dstList[i].mDataByteSize = UInt32(bytes)
            }
        }

        let sendable = SendableAudioBuffer(owning: pcmCopy)
        let needsResampleToMixer = (tapFormat.commonFormat != .pcmFormatFloat32 ||
                                    abs(tapFormat.sampleRate - mixerBusSampleRate) >= 1.0 ||
                                    tapFormat.channelCount != 2)

        processingQueue.async { [weak self] in
            guard let self else { return }
            if needsResampleToMixer,
               let mixerSink = self.mixerOriginalBusSink,
               let converted = self.mixerResampler?.convert(sendable.buffer),
               let fData = converted.floatChannelData {
                let frames = Int(converted.frameLength)
                if converted.format.isInterleaved {
                    mixerSink.writeInterleaved(fData[0], frameCount: frames)
                    self.computeFastRMSInterleaved(fData[0], samples: frames * Int(converted.format.channelCount))
                } else if converted.format.channelCount >= 2 {
                    mixerSink.writeNonInterleaved(fData, frameCount: frames)
                    self.computeFastRMSNonInterleaved(fData[0], fData[1], frames: frames)
                }
            }

            guard !self.paused.load(ordering: .relaxed) else {
                self.speechActiveInUtterance = false
                return
            }
            self.evaluateIncomingSilenceDetector()

            self.streamLock.lock()
            let cont = self.sttContinuation
            self.streamLock.unlock()
            cont?.yield(sendable)
        }
    }

    private func computeFastRMSInterleaved(_ ptr: UnsafePointer<Float>, samples: Int) {
        guard samples > 0 else { return }
        var sumSq: Double = 0
        let stride = max(1, samples / 128)
        var count = 0
        var i = 0
        while i < samples {
            let s = ptr[i]
            sumSq += Double(s * s)
            count += 1
            i += stride
        }
        let rms = Float(sqrt(sumSq / Double(max(1, count))))
        let db = rms > 1e-6 ? 20.0 * log10(rms) : -90.0
        currentRmsDb.store(max(-90.0, db).bitPattern, ordering: .relaxed)
    }

    private func computeFastRMSNonInterleaved(_ ch0: UnsafePointer<Float>, _ ch1: UnsafePointer<Float>, frames: Int) {
        guard frames > 0 else { return }
        var sumSq: Double = 0
        let stride = max(1, frames / 64)
        var count = 0
        var f = 0
        while f < frames {
            let s = 0.5 * (ch0[f] + ch1[f])
            sumSq += Double(s * s)
            count += 1
            f += stride
        }
        let rms = Float(sqrt(sumSq / Double(max(1, count))))
        let db = rms > 1e-6 ? 20.0 * log10(rms) : -90.0
        currentRmsDb.store(max(-90.0, db).bitPattern, ordering: .relaxed)
    }

    private func evaluateIncomingSilenceDetector() {
        let rmsDb = rmsLevelDb
        let thresholdDb = Float(bitPattern: silenceThresholdDbAtomic.load(ordering: .relaxed))
        let silenceMs = silenceTimeoutMsAtomic.load(ordering: .relaxed)
        let now = ContinuousClock.now

        if rmsDb >= thresholdDb {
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
    }
}
