import Testing
@testable import MyTranslationCore

@Suite("SPSCRingBuffer")
struct SPSCRingBufferTests {
    @Test("Write and read interleaved samples accurately across wraparound")
    func writeReadInterleavedWraparound() {
        let ring = SPSCRingBuffer(capacityFramesPowerOfTwo: 8, channels: 2)
        let input1: [Float] = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10] // 5 frames
        let written1 = input1.withUnsafeBufferPointer {
            ring.writeInterleaved($0.baseAddress!, frameCount: 5)
        }
        #expect(written1 == 5)
        #expect(ring.availableFramesToRead == 5)

        var out1 = [Float](repeating: -1, count: 6) // read 3 frames
        let read1 = out1.withUnsafeMutableBufferPointer {
            ring.readInterleaved(into: $0.baseAddress!, frameCount: 3)
        }
        #expect(read1 == 3)
        #expect(out1 == [1, 2, 3, 4, 5, 6])
        #expect(ring.availableFramesToRead == 2)

        // Write 6 more frames (wraps around capacity 8)
        let input2: [Float] = [11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22]
        let written2 = input2.withUnsafeBufferPointer {
            ring.writeInterleaved($0.baseAddress!, frameCount: 6)
        }
        #expect(written2 == 6)
        #expect(ring.availableFramesToRead == 8)

        var out2 = [Float](repeating: -1, count: 16)
        let read2 = out2.withUnsafeMutableBufferPointer {
            ring.readInterleaved(into: $0.baseAddress!, frameCount: 8)
        }
        #expect(read2 == 8)
        #expect(out2 == [7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22])
        #expect(ring.overrunCount == 0)
    }

    @Test("Write non-interleaved and read non-interleaved with underrun zero-fill")
    func nonInterleavedAndZeroFill() {
        let ring = SPSCRingBuffer(capacityFramesPowerOfTwo: 8, channels: 2)
        var ch0: [Float] = [0.25, 0.5, 0.75]
        var ch1: [Float] = [-0.25, -0.5, -0.75]

        ch0.withUnsafeMutableBufferPointer { p0 in
            ch1.withUnsafeMutableBufferPointer { p1 in
                var ptrs: (UnsafeMutablePointer<Float>, UnsafeMutablePointer<Float>) = (p0.baseAddress!, p1.baseAddress!)
                withUnsafeMutablePointer(to: &ptrs) { tuplePtr in
                    tuplePtr.withMemoryRebound(to: UnsafeMutablePointer<Float>.self, capacity: 2) { arrPtr in
                        let w = ring.writeNonInterleaved(arrPtr, frameCount: 3)
                        #expect(w == 3)
                    }
                }
            }
        }

        var out0 = [Float](repeating: 99, count: 5)
        var out1 = [Float](repeating: 99, count: 5)
        out0.withUnsafeMutableBufferPointer { p0 in
            out1.withUnsafeMutableBufferPointer { p1 in
                var ptrs: (UnsafeMutablePointer<Float>, UnsafeMutablePointer<Float>) = (p0.baseAddress!, p1.baseAddress!)
                withUnsafeMutablePointer(to: &ptrs) { tuplePtr in
                    tuplePtr.withMemoryRebound(to: UnsafeMutablePointer<Float>.self, capacity: 2) { arrPtr in
                        let r = ring.readNonInterleaved(into: arrPtr, frameCount: 5, countUnderrunOnEmpty: true)
                        #expect(r == 3)
                    }
                }
            }
        }

        #expect(out0 == [0.25, 0.5, 0.75, 0, 0])
        #expect(out1 == [-0.25, -0.5, -0.75, 0, 0])
        #expect(ring.underrunCount == 1)
    }

    @Test("Flush with fade-out clears queued audio smoothly")
    func flushFadeOut() {
        let ring = SPSCRingBuffer(capacityFramesPowerOfTwo: 1024, channels: 2)
        let input = [Float](repeating: 1.0, count: 400) // 200 frames
        input.withUnsafeBufferPointer {
            _ = ring.writeInterleaved($0.baseAddress!, frameCount: 200)
        }
        ring.flushWithFadeOut(durationMs: 2.0, sampleRate: 48_000) // ~96 frames

        var out = [Float](repeating: -1, count: 400)
        _ = out.withUnsafeMutableBufferPointer {
            ring.readInterleaved(into: $0.baseAddress!, frameCount: 200)
        }
        #expect(out[0] > 0.9)
        #expect(ring.availableFramesToRead == 0)
    }
}
