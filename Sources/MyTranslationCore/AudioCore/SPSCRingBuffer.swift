import Foundation
import Synchronization

/// Lock-free Single-Producer Single-Consumer ring buffer storing interleaved Float samples.
/// Safe to read from Core Audio real-time threads without locks or allocations.
public final class SPSCRingBuffer: @unchecked Sendable {
    public let channels: Int
    public let capacityFrames: Int
    private let capacitySamples: Int
    private let mask: Int
    private let storage: UnsafeMutablePointer<Float>

    private let writeIndex = Atomic<Int>(0)
    private let readIndex = Atomic<Int>(0)
    private let underrunCounter = Atomic<Int>(0)
    private let overrunCounter = Atomic<Int>(0)
    private let fadeOutRemainingSamples = Atomic<Int>(0)
    private let fadeOutTotalSamples = Atomic<Int>(0)

    public init(capacityFramesPowerOfTwo: Int, channels: Int) {
        precondition(capacityFramesPowerOfTwo > 0 && (capacityFramesPowerOfTwo & (capacityFramesPowerOfTwo - 1)) == 0,
                     "capacityFramesPowerOfTwo must be a power of two")
        precondition(channels > 0)
        self.channels = channels
        self.capacityFrames = capacityFramesPowerOfTwo
        self.capacitySamples = capacityFramesPowerOfTwo * channels
        self.mask = capacitySamples - 1
        self.storage = UnsafeMutablePointer<Float>.allocate(capacity: capacitySamples)
        self.storage.initialize(repeating: 0, count: capacitySamples)
    }

    deinit {
        storage.deinitialize(count: capacitySamples)
        storage.deallocate()
    }

    public var availableFramesToRead: Int {
        let w = writeIndex.load(ordering: .acquiring)
        let r = readIndex.load(ordering: .relaxed)
        return max(0, (w - r) / channels)
    }

    public var availableFramesToWrite: Int {
        capacityFrames - availableFramesToRead
    }

    public var underrunCount: Int {
        underrunCounter.load(ordering: .relaxed)
    }

    public var overrunCount: Int {
        overrunCounter.load(ordering: .relaxed)
    }

    /// Producer side: writes interleaved Float frames. Drops excess if buffer is full (increments overrunCount).
    @discardableResult
    public func writeInterleaved(_ source: UnsafePointer<Float>, frameCount: Int) -> Int {
        guard frameCount > 0 else { return 0 }
        let w = writeIndex.load(ordering: .relaxed)
        let r = readIndex.load(ordering: .acquiring)

        let freeSamples = capacitySamples - (w - r)
        let requestedSamples = frameCount * channels
        let samplesToWrite = min(requestedSamples, freeSamples)
        if samplesToWrite < requestedSamples {
            overrunCounter.add(1, ordering: .relaxed)
        }
        guard samplesToWrite > 0 else { return 0 }

        let startOffset = w & mask
        let firstPart = min(samplesToWrite, capacitySamples - startOffset)
        storage.advanced(by: startOffset).update(from: source, count: firstPart)
        let secondPart = samplesToWrite - firstPart
        if secondPart > 0 {
            storage.update(from: source.advanced(by: firstPart), count: secondPart)
        }

        writeIndex.store(w + samplesToWrite, ordering: .releasing)
        return samplesToWrite / channels
    }

    /// Producer side: writes non-interleaved channel pointers by interleaving into ring storage.
    @discardableResult
    public func writeNonInterleaved(_ channelPtrs: UnsafePointer<UnsafeMutablePointer<Float>>, frameCount: Int) -> Int {
        guard frameCount > 0 else { return 0 }
        let w = writeIndex.load(ordering: .relaxed)
        let r = readIndex.load(ordering: .acquiring)

        let freeSamples = capacitySamples - (w - r)
        let requestedSamples = frameCount * channels
        let framesToWrite = min(frameCount, freeSamples / channels)
        if framesToWrite < frameCount {
            overrunCounter.add(1, ordering: .relaxed)
        }
        guard framesToWrite > 0 else { return 0 }

        var cursor = w
        for f in 0..<framesToWrite {
            for c in 0..<channels {
                storage[cursor & mask] = channelPtrs[c][f]
                cursor += 1
            }
        }
        writeIndex.store(w + framesToWrite * channels, ordering: .releasing)
        _ = requestedSamples
        return framesToWrite
    }

    /// Consumer side (RT audio thread): reads interleaved Float frames. Fills shortfall with 0.0.
    @discardableResult
    public func readInterleaved(into destination: UnsafeMutablePointer<Float>, frameCount: Int, countUnderrunOnEmpty: Bool = false) -> Int {
        guard frameCount > 0 else { return 0 }
        let r = readIndex.load(ordering: .relaxed)
        let w = writeIndex.load(ordering: .acquiring)

        let availableSamples = w - r
        let requestedSamples = frameCount * channels
        let samplesToRead = min(requestedSamples, availableSamples)

        if samplesToRead > 0 {
            let startOffset = r & mask
            let firstPart = min(samplesToRead, capacitySamples - startOffset)
            destination.update(from: storage.advanced(by: startOffset), count: firstPart)
            let secondPart = samplesToRead - firstPart
            if secondPart > 0 {
                destination.advanced(by: firstPart).update(from: storage, count: secondPart)
            }
            readIndex.store(r + samplesToRead, ordering: .releasing)
        }

        if samplesToRead < requestedSamples {
            destination.advanced(by: samplesToRead).initialize(repeating: 0, count: requestedSamples - samplesToRead)
            if countUnderrunOnEmpty && availableSamples > 0 {
                underrunCounter.add(1, ordering: .relaxed)
            }
        }

        // Apply pending fade-out if flushed mid-playback
        let fadeRem = fadeOutRemainingSamples.load(ordering: .relaxed)
        if fadeRem > 0 {
            let total = max(1, fadeOutTotalSamples.load(ordering: .relaxed))
            var rem = fadeRem
            for i in 0..<samplesToRead {
                let gain = Float(rem) / Float(total)
                destination[i] *= max(0, gain)
                if rem > 0 { rem -= 1 }
            }
            if samplesToRead < requestedSamples {
                rem = 0
            }
            fadeOutRemainingSamples.store(rem, ordering: .relaxed)
            if rem == 0 {
                // Skip remaining queued samples cleanly after fade completes
                let latestW = writeIndex.load(ordering: .acquiring)
                readIndex.store(latestW, ordering: .releasing)
                if samplesToRead > 0 {
                    // Zero out any trailing samples after fade point
                }
            }
        }

        return samplesToRead / channels
    }

    /// Consumer side (RT audio thread): reads into non-interleaved channel buffers.
    @discardableResult
    public func readNonInterleaved(
        into channelPtrs: UnsafePointer<UnsafeMutablePointer<Float>>,
        frameCount: Int,
        countUnderrunOnEmpty: Bool = false
    ) -> Int {
        guard frameCount > 0 else { return 0 }
        let r = readIndex.load(ordering: .relaxed)
        let w = writeIndex.load(ordering: .acquiring)

        let availableFrames = (w - r) / channels
        let framesToRead = min(frameCount, availableFrames)

        var cursor = r
        var fadeRem = fadeOutRemainingSamples.load(ordering: .relaxed)
        let fadeTotal = max(1, fadeOutTotalSamples.load(ordering: .relaxed))

        if framesToRead > 0 {
            for f in 0..<framesToRead {
                let gain: Float
                if fadeRem > 0 {
                    gain = Float(fadeRem) / Float(fadeTotal)
                    fadeRem -= 1
                } else {
                    gain = 1.0
                }
                for c in 0..<channels {
                    channelPtrs[c][f] = storage[cursor & mask] * gain
                    cursor += 1
                }
            }
            readIndex.store(r + framesToRead * channels, ordering: .releasing)
        }

        if fadeOutRemainingSamples.load(ordering: .relaxed) > 0 {
            fadeOutRemainingSamples.store(fadeRem, ordering: .relaxed)
            if fadeRem == 0 {
                let latestW = writeIndex.load(ordering: .acquiring)
                readIndex.store(latestW, ordering: .releasing)
            }
        }

        if framesToRead < frameCount {
            for c in 0..<channels {
                channelPtrs[c].advanced(by: framesToRead).initialize(repeating: 0, count: frameCount - framesToRead)
            }
            if countUnderrunOnEmpty && availableFrames > 0 {
                underrunCounter.add(1, ordering: .relaxed)
            }
        }
        return framesToRead
    }

    /// Requests a smooth fade-out and flush across the next `durationMs` milliseconds.
    public func flushWithFadeOut(durationMs: Double, sampleRate: Double) {
        let frames = max(1, Int((durationMs / 1000.0) * sampleRate))
        let available = availableFramesToRead
        if available == 0 { return }
        let fadeFrames = min(frames, available)
        fadeOutTotalSamples.store(fadeFrames, ordering: .relaxed)
        fadeOutRemainingSamples.store(fadeFrames, ordering: .releasing)
    }

    /// Immediate reset (only call when producer & consumer are stopped).
    public func reset() {
        writeIndex.store(0, ordering: .relaxed)
        readIndex.store(0, ordering: .relaxed)
        fadeOutRemainingSamples.store(0, ordering: .relaxed)
        fadeOutTotalSamples.store(0, ordering: .relaxed)
    }
}
