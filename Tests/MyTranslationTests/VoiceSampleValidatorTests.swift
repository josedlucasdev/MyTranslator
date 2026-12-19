import AVFAudio
import Foundation
import Testing
@testable import MyTranslationCore

@Suite("VoiceSampleValidator")
struct VoiceSampleValidatorTests {
    @Test("Rejects clips shorter than 2 seconds and accepts 5 second valid WAV")
    func validateDurationAndFormat() throws {
        let validator = VoiceSampleValidator()
        let tempDir = FileManager.default.temporaryDirectory
        let shortURL = tempDir.appendingPathComponent("short-\(UUID().uuidString).wav")
        let validURL = tempDir.appendingPathComponent("valid-\(UUID().uuidString).wav")
        defer {
            try? FileManager.default.removeItem(at: shortURL)
            try? FileManager.default.removeItem(at: validURL)
        }

        try writeSineWAV(url: shortURL, durationSeconds: 0.8)
        let shortReport = validator.validate(fileURL: shortURL)
        #expect(!shortReport.isValid)
        #expect(shortReport.rejectionReason != nil)

        try writeSineWAV(url: validURL, durationSeconds: 5.0)
        let validReport = validator.validate(fileURL: validURL)
        #expect(validReport.isValid)
        #expect(validReport.durationSeconds >= 4.9)
        #expect(validReport.mimeType == "audio/wav")
    }

    @Test("Rejects unsupported extensions")
    func rejectUnsupportedExtension() throws {
        let validator = VoiceSampleValidator()
        let txtURL = FileManager.default.temporaryDirectory.appendingPathComponent("bad-\(UUID().uuidString).txt")
        try Data("hello".utf8).write(to: txtURL)
        defer { try? FileManager.default.removeItem(at: txtURL) }

        let report = validator.validate(fileURL: txtURL)
        #expect(!report.isValid)
    }

    private func writeSineWAV(url: URL, durationSeconds: Double) throws {
        let sampleRate: Double = 24_000
        let frames = Int(sampleRate * durationSeconds)
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        buffer.frameLength = AVAudioFrameCount(frames)
        let ptr = buffer.floatChannelData![0]
        for i in 0..<frames {
            ptr[i] = Float(sin(2.0 * Double.pi * 220.0 * Double(i) / sampleRate)) * 0.25
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }
}
