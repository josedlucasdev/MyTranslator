@preconcurrency import AVFAudio
import Foundation
import Synchronization

public final class AudioResampler: @unchecked Sendable {
    private var converter: AVAudioConverter?
    private var lastInputFormat: AVAudioFormat?
    private let targetFormat: AVAudioFormat

    public init(targetFormat: AVAudioFormat) {
        self.targetFormat = targetFormat
    }

    public func convert(_ inputBuffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard inputBuffer.frameLength > 0 else { return nil }
        if inputBuffer.format == targetFormat {
            return inputBuffer
        }

        if converter == nil || lastInputFormat != inputBuffer.format {
            converter = AVAudioConverter(from: inputBuffer.format, to: targetFormat)
            lastInputFormat = inputBuffer.format
        }
        guard let converter else { return nil }

        let ratio = targetFormat.sampleRate / max(1.0, inputBuffer.format.sampleRate)
        let estimatedFrames = AVAudioFrameCount(Double(inputBuffer.frameLength) * ratio) + 64
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: estimatedFrames) else {
            return nil
        }

        var error: NSError?
        let consumed = Atomic<Bool>(false)
        let box = SendableAudioBuffer(owning: inputBuffer)
        let status = converter.convert(to: outputBuffer, error: &error) { _, outStatus in
            if consumed.exchange(true, ordering: .relaxed) {
                outStatus.pointee = .noDataNow
                return nil
            }
            outStatus.pointee = .haveData
            return box.buffer
        }

        if status == .error || error != nil {
            return nil
        }
        return outputBuffer.frameLength > 0 ? outputBuffer : nil
    }

    /// Creates a mono Float32 buffer by averaging channels, useful before STT conversion.
    public static func downmixToMono(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let frames = Int(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)
        guard frames > 0 else { return nil }
        if channels == 1 && buffer.format.commonFormat == .pcmFormatFloat32 && !buffer.format.isInterleaved {
            return buffer
        }

        guard let monoFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: buffer.format.sampleRate,
            channels: 1,
            interleaved: false
        ),
        let monoBuffer = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: buffer.frameLength),
        let dst = monoBuffer.floatChannelData?[0] else {
            return nil
        }
        monoBuffer.frameLength = buffer.frameLength

        if buffer.format.commonFormat == .pcmFormatFloat32, let src = buffer.floatChannelData {
            if buffer.format.isInterleaved {
                let ptr = src[0]
                let inv = 1.0 / Float(max(1, channels))
                for f in 0..<frames {
                    var sum: Float = 0
                    for c in 0..<channels {
                        sum += ptr[f * channels + c]
                    }
                    dst[f] = sum * inv
                }
            } else {
                let inv = 1.0 / Float(max(1, channels))
                for f in 0..<frames {
                    var sum: Float = 0
                    for c in 0..<channels {
                        sum += src[c][f]
                    }
                    dst[f] = sum * inv
                }
            }
            return monoBuffer
        }

        return nil
    }
}
