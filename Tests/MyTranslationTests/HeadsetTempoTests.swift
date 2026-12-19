import AVFAudio
import Foundation
import Testing
@testable import MyTranslationCore

@Suite("Headset interpretation")
struct HeadsetTempoTests {
    @Test func piperPaddingPreservesInteriorPauseAndSoftEdges() throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8000))
        buffer.frameLength = 8000
        let samples = try #require(buffer.floatChannelData?[0])
        samples.update(repeating: 0.0001, count: 8000)
        trimPiperPadding(buffer)
        #expect(buffer.frameLength == 8000)
        samples[1900] = 0.002
        samples[2000] = -0.2
        samples[6000] = 0.2
        samples[6400] = 0.001
        trimPiperPadding(buffer)
        #expect(buffer.frameLength == 5281)
        #expect(samples[300] == 0.002)
        #expect(samples[400] == -0.2)
        #expect(samples[4400] == 0.2)
        #expect(samples[4800] == 0.001)
    }

    @Test func stableIncomingLimit() {
        let listener = ClauseSegmenter(maxClauseWords: 10, mode: .simultaneous, listening: true)
        let first = "We will meet tomorrow morning to discuss our next project"
        _ = listener.processTranscription(text: first, isFinal: false)
        let text = first + " with everyone"
        let result = listener.processTranscription(text: text, isFinal: false)
        guard case .finalizedClause(let clause) = result.first else {
            Issue.record("Expected the first stable fragment")
            return
        }
        #expect(clause.text == first)
        let rest = listener.processTranscription(text: text, isFinal: true)
        guard case .finalizedClause(let end) = rest.first else {
            Issue.record("Missing remainder")
            return
        }
        #expect(end.text == "with everyone")
    }

    @Test func pausesAcrossChunks() throws {
        let mixer = HeadsetMixerEngine()
        let input = try #require(AVAudioPCMBuffer(pcmFormat: mixer.outputFormat, frameCapacity: 24000))
        input.frameLength = 24000
        let data = try #require(input.floatChannelData)
        for channel in 0..<2 { data[channel].initialize(repeating: 0, count: 24000) }
        data[0][0] = 0.3
        mixer.enqueueTranslatedPCM(input)
        data[0][0] = 0
        data[1][23999] = 0.2
        mixer.enqueueTranslatedPCM(input)
        #expect(mixer.translatedBusRingBuffer.availableFramesToRead == 4802)
    }

    @Test func offlineTempoAndPitch() throws {
        let mixer = HeadsetMixerEngine()
        let engine = AVAudioEngine()
        let format = mixer.outputFormat
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 960)
        mixer.connectBuses(to: engine)
        let input = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 192000))
        input.frameLength = input.frameCapacity
        let channels = try #require(input.floatChannelData)
        for i in 0..<Int(input.frameLength) {
            channels[0][i] = 0.25 * sin(Float(i) * 2 * .pi * 440 / 48000)
            channels[1][i] = 0
        }
        mixer.enqueueTranslatedPCM(input)
        // Put the original call on the right for separate duration checks.
        for i in 0..<Int(input.frameLength) {
            channels[1][i] = channels[0][i]
            channels[0][i] = 0
        }
        mixer.originalBusRingBuffer.writeNonInterleaved(channels, frameCount: 96000)
        for _ in 0..<8 { mixer.updatePlaybackRate() }
        #expect(mixer.playbackRate > 1.20)
        try engine.start()
        defer { engine.stop() }
        let output = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 960))
        var previous: Float = 0
        var crossings = 0
        for block in 0..<50 {
            let status = try engine.renderOffline(960, to: output)
            try #require(status == .success)
            for i in 0..<Int(output.frameLength) {
                let value = output.floatChannelData![0][i]
                if block >= 10 && previous <= 0 && value > 0 { crossings += 1 }
                previous = value
            }
        }
        let hz = Double(crossings) / 0.8
        let consumed = 4 - mixer.queuedTranslatedDurationSeconds
        print("Headset 1s render: translated=\(consumed)s, pitch=\(hz)Hz, original=\(96000 - mixer.originalBusRingBuffer.availableFramesToRead) frames")
        #expect(abs(hz - 440) < 6)
        #expect(consumed > 1.15 && consumed < 1.35)
        #expect(mixer.originalBusRingBuffer.availableFramesToRead == 48000)
        mixer.translatedBusRingBuffer.reset()
        mixer.updatePlaybackRate()
        #expect(mixer.playbackRate == 1)
    }
}
