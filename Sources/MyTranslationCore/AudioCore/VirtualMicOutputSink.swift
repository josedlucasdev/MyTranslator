import AVFAudio
import CoreAudio
import Foundation

public protocol VirtualMicOutputSink: AnyObject, Sendable {
    var deviceID: AudioDeviceID { get }
    var outputFormat: AVAudioFormat { get }
    var queuedDurationSeconds: Double { get }
    var underrunCount: Int { get }
    var overrunCount: Int { get }

    func start(deviceID: AudioDeviceID, sampleRate: Double) throws
    func stop()
    func enqueuePCM(_ buffer: AVAudioPCMBuffer)
    func flushWithFadeOut(durationMs: Double)
    func playTestTone(frequencyHz: Double, durationSeconds: Double)
}
