import AVFAudio
import Foundation

/// Deep-copied AVAudioPCMBuffer wrapper safe to pass across Swift concurrency tasks.
public final class SendableAudioBuffer: @unchecked Sendable {
    public let capturedAt = ContinuousClock.now
    public let buffer: AVAudioPCMBuffer

    public init?(copying source: AVAudioPCMBuffer) {
        guard let copy = AVAudioPCMBuffer(
            pcmFormat: source.format,
            frameCapacity: source.frameLength
        ) else {
            return nil
        }
        copy.frameLength = source.frameLength

        let frameCount = Int(source.frameLength)
        let channelCount = Int(source.format.channelCount)

        if source.format.commonFormat == .pcmFormatFloat32,
           let srcChannels = source.floatChannelData,
           let dstChannels = copy.floatChannelData {
            if source.format.isInterleaved {
                memcpy(dstChannels[0], srcChannels[0], frameCount * channelCount * MemoryLayout<Float>.size)
            } else {
                for ch in 0..<channelCount {
                    memcpy(dstChannels[ch], srcChannels[ch], frameCount * MemoryLayout<Float>.size)
                }
            }
        } else if source.format.commonFormat == .pcmFormatInt16,
                  let srcChannels = source.int16ChannelData,
                  let dstChannels = copy.int16ChannelData {
            if source.format.isInterleaved {
                memcpy(dstChannels[0], srcChannels[0], frameCount * channelCount * MemoryLayout<Int16>.size)
            } else {
                for ch in 0..<channelCount {
                    memcpy(dstChannels[ch], srcChannels[ch], frameCount * MemoryLayout<Int16>.size)
                }
            }
        } else {
            // Fallback using AudioBufferList memcpy
            let srcList = UnsafeMutableAudioBufferListPointer(source.mutableAudioBufferList)
            let dstList = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
            let count = min(srcList.count, dstList.count)
            for i in 0..<count {
                if let srcData = srcList[i].mData, let dstData = dstList[i].mData {
                    let bytes = min(Int(srcList[i].mDataByteSize), Int(dstList[i].mDataByteSize))
                    memcpy(dstData, srcData, bytes)
                    dstList[i].mDataByteSize = UInt32(bytes)
                }
            }
        }

        self.buffer = copy
    }

    public init(owning buffer: AVAudioPCMBuffer) {
        self.buffer = buffer
    }
}

public enum PCMCodec {
    /// Encodes a Float32 PCM buffer (interleaved or non-interleaved) into 16-bit PCM WAV data.
    public static func encodeWAV(from buffer: AVAudioPCMBuffer) -> Data? {
        let frameCount = Int(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)
        let sampleRate = Int(buffer.format.sampleRate)
        guard frameCount > 0, channels > 0, sampleRate > 0 else { return nil }

        let pcmData: Data
        if buffer.format.commonFormat == .pcmFormatInt16, let int16Data = buffer.int16ChannelData {
            if buffer.format.isInterleaved {
                pcmData = Data(bytes: int16Data[0], count: frameCount * channels * 2)
            } else {
                var interleaved = [Int16](repeating: 0, count: frameCount * channels)
                for f in 0..<frameCount {
                    for c in 0..<channels {
                        interleaved[f * channels + c] = int16Data[c][f]
                    }
                }
                pcmData = interleaved.withUnsafeBufferPointer { Data(buffer: $0) }
            }
        } else if buffer.format.commonFormat == .pcmFormatFloat32, let floatData = buffer.floatChannelData {
            var interleaved = [Int16](repeating: 0, count: frameCount * channels)
            for f in 0..<frameCount {
                for c in 0..<channels {
                    let sample: Float = buffer.format.isInterleaved
                        ? floatData[0][f * channels + c]
                        : floatData[c][f]
                    let clamped = max(-1.0, min(1.0, sample))
                    interleaved[f * channels + c] = Int16(clamped * Float(Int16.max))
                }
            }
            pcmData = interleaved.withUnsafeBufferPointer { Data(buffer: $0) }
        } else {
            return nil
        }

        return wrapPCM16InWAV(pcmData: pcmData, sampleRate: sampleRate, channels: channels)
    }

    public static func wrapPCM16InWAV(pcmData: Data, sampleRate: Int, channels: Int) -> Data {
        var data = Data()
        let byteRate = UInt32(sampleRate * channels * 2)
        let blockAlign = UInt16(channels * 2)
        let subchunk2Size = UInt32(pcmData.count)
        let chunkSize = UInt32(36) + subchunk2Size

        data.append(contentsOf: "RIFF".utf8)
        appendLE(&data, chunkSize)
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        appendLE(&data, UInt32(16)) // PCM
        appendLE(&data, UInt16(1))  // Linear PCM
        appendLE(&data, UInt16(channels))
        appendLE(&data, UInt32(sampleRate))
        appendLE(&data, byteRate)
        appendLE(&data, blockAlign)
        appendLE(&data, UInt16(16)) // bits per sample
        data.append(contentsOf: "data".utf8)
        appendLE(&data, subchunk2Size)
        data.append(pcmData)
        return data
    }

    /// Decodes WAV or raw PCM16 data into a Float32 non-interleaved AVAudioPCMBuffer.
    public static func decodeAudioData(
        _ data: Data,
        fallbackSampleRate: Double = 24_000,
        fallbackChannels: AVAudioChannelCount = 1
    ) -> AVAudioPCMBuffer? {
        // Check if RIFF/WAVE header is present
        if data.count > 44,
           String(data: data.subdata(in: 0..<4), encoding: .ascii) == "RIFF",
           String(data: data.subdata(in: 8..<12), encoding: .ascii) == "WAVE" {
            // Try AVAudioFile via temporary memory-mapped or temp file for arbitrary WAV/MP3 codecs
            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("mytrans-\(UUID().uuidString).wav")
            do {
                try data.write(to: tempURL, options: .atomic)
                defer { try? FileManager.default.removeItem(at: tempURL) }
                let audioFile = try AVAudioFile(forReading: tempURL)
                let frameCount = AVAudioFrameCount(audioFile.length)
                guard frameCount > 0,
                      let outFormat = AVAudioFormat(
                          commonFormat: .pcmFormatFloat32,
                          sampleRate: audioFile.fileFormat.sampleRate,
                          channels: audioFile.fileFormat.channelCount,
                          interleaved: false
                      ),
                      let buffer = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: frameCount) else {
                    return nil
                }
                try audioFile.read(into: buffer)
                return buffer
            } catch {
                // Fall through to manual PCM16 parse if header non-standard
            }
        }

        // Raw PCM16 mono/stereo decode
        let sampleCount = data.count / MemoryLayout<Int16>.size
        let ch = max(1, Int(fallbackChannels))
        let frameCount = sampleCount / ch
        guard frameCount > 0,
              let format = AVAudioFormat(
                  commonFormat: .pcmFormatFloat32,
                  sampleRate: fallbackSampleRate,
                  channels: AVAudioChannelCount(ch),
                  interleaved: false
              ),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frameCount)),
              let floatChannels = buffer.floatChannelData else {
            return nil
        }

        buffer.frameLength = AVAudioFrameCount(frameCount)
        data.withUnsafeBytes { rawPtr in
            let samples = rawPtr.bindMemory(to: Int16.self)
            let scale = 1.0 / Float(Int16.max)
            for f in 0..<frameCount {
                for c in 0..<ch {
                    let s = Int16(littleEndian: samples[f * ch + c])
                    floatChannels[c][f] = Float(s) * scale
                }
            }
        }
        return buffer
    }

    private static func appendLE<T: FixedWidthInteger>(_ data: inout Data, _ value: T) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
}
