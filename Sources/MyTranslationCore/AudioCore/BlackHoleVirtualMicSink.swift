import AVFAudio
import AudioToolbox
import CoreAudio
import Foundation

/// Virtual microphone output sink feeding BlackHole 2ch (or compatible HAL virtual mic)
/// via a lock-free SPSC ring buffer.
public final class BlackHoleVirtualMicSink: VirtualMicOutputSink, @unchecked Sendable {
    public private(set) var deviceID: AudioDeviceID = kAudioObjectUnknown
    public private(set) var outputFormat: AVAudioFormat

    private var engine: AVAudioEngine?
    private var sourceNode: AVAudioSourceNode?
    private var ringBuffer: SPSCRingBuffer
    private var resampler: AudioResampler
    private let enqueueLock = NSLock()

    public init(sampleRate: Double = 48_000) {
        let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sampleRate,
            channels: 2,
            interleaved: false
        )!
        self.outputFormat = format
        // 2^21 = 2,097,152 frames (~43.6 seconds @ 48 kHz)
        self.ringBuffer = SPSCRingBuffer(capacityFramesPowerOfTwo: 1 << 21, channels: 2)
        self.resampler = AudioResampler(targetFormat: format)
    }

    public var queuedDurationSeconds: Double {
        Double(ringBuffer.availableFramesToRead) / max(1.0, outputFormat.sampleRate)
    }

    public var underrunCount: Int { ringBuffer.underrunCount }
    public var overrunCount: Int { ringBuffer.overrunCount }

    public func start(deviceID: AudioDeviceID, sampleRate: Double = 48_000) throws {
        stop()

        let targetRate = sampleRate > 0 ? sampleRate : 48_000
        let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: targetRate,
            channels: 2,
            interleaved: false
        )!
        self.outputFormat = format
        self.deviceID = deviceID
        self.ringBuffer = SPSCRingBuffer(capacityFramesPowerOfTwo: 1 << 21, channels: 2)
        self.resampler = AudioResampler(targetFormat: format)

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
                throw NSError(domain: "BlackHoleVirtualMicSink", code: Int(status), userInfo: [
                    NSLocalizedDescriptionKey: "No se pudo abrir el micrófono virtual (código \(status))."
                ])
            }
        }

        let ring = self.ringBuffer
        let node = AVAudioSourceNode(format: format) { _, _, frameCount, audioBufferList -> OSStatus in
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            let frames = Int(frameCount)
            if abl.count >= 2,
               let ch0 = abl[0].mData?.assumingMemoryBound(to: Float.self),
               let ch1 = abl[1].mData?.assumingMemoryBound(to: Float.self) {
                var ptrs: (UnsafeMutablePointer<Float>, UnsafeMutablePointer<Float>) = (ch0, ch1)
                withUnsafeMutablePointer(to: &ptrs) { tuplePtr in
                    tuplePtr.withMemoryRebound(to: UnsafeMutablePointer<Float>.self, capacity: 2) { arrPtr in
                        _ = ring.readNonInterleaved(into: arrPtr, frameCount: frames, countUnderrunOnEmpty: false)
                    }
                }
            }
            return noErr
        }

        let mixer = audioEngine.mainMixerNode
        audioEngine.attach(node)
        audioEngine.connect(node, to: mixer, format: format)
        audioEngine.connect(mixer, to: outputNode, format: nil)
        audioEngine.prepare()
        try audioEngine.start()

        self.sourceNode = node
        self.engine = audioEngine
    }

    public func stop() {
        if let engine {
            engine.stop()
            if let sourceNode {
                engine.detach(sourceNode)
            }
        }
        sourceNode = nil
        engine = nil
        ringBuffer.reset()
        deviceID = kAudioObjectUnknown
    }

    public func enqueuePCM(_ buffer: AVAudioPCMBuffer) {
        enqueueLock.lock()
        defer { enqueueLock.unlock() }

        guard let converted = resampler.convert(buffer) else { return }
        let frames = Int(converted.frameLength)
        guard frames > 0, let floatData = converted.floatChannelData else { return }

        if converted.format.isInterleaved {
            ringBuffer.writeInterleaved(floatData[0], frameCount: frames)
        } else {
            ringBuffer.writeNonInterleaved(floatData, frameCount: frames)
        }
    }

    public func flushWithFadeOut(durationMs: Double = 10.0) {
        ringBuffer.flushWithFadeOut(durationMs: durationMs, sampleRate: outputFormat.sampleRate)
    }

    public func playTestTone(frequencyHz: Double = 523.25, durationSeconds: Double = 0.6) {
        let sampleRate = outputFormat.sampleRate
        let frames = Int(sampleRate * durationSeconds)
        guard let buffer = AVAudioPCMBuffer(
            pcmFormat: outputFormat,
            frameCapacity: AVAudioFrameCount(frames)
        ),
        let floatData = buffer.floatChannelData else {
            return
        }
        buffer.frameLength = AVAudioFrameCount(frames)

        let fadeFrames = max(1, Int(sampleRate * 0.02))
        for f in 0..<frames {
            var env: Float = 1.0
            if f < fadeFrames {
                env = Float(f) / Float(fadeFrames)
            } else if f > frames - fadeFrames {
                env = Float(frames - f) / Float(fadeFrames)
            }
            let phase = 2.0 * Double.pi * frequencyHz * Double(f) / sampleRate
            let sample = Float(sin(phase)) * 0.22 * env
            floatData[0][f] = sample
            floatData[1][f] = sample
        }
        enqueuePCM(buffer)
    }
}
