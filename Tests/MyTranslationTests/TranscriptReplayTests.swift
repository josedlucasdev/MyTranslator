import Testing
@testable import MyTranslationCore

@Suite("Cumulative speech revisions")
struct TranscriptReplayTests {
    let parts = [
        "well, that can take quite a bit of effort,",
        "So that's why I want",
        "to give Ao another way",
        "to log meals without having to search",
        "for every ingredient manually."
    ]
    let final = "Well, that can take quite a bit of effort, right? So that's why I want to give AVO another way to log meals without having to search for every ingredient manually."

    @Test func distinctAudioCanRepeatTheSameWords() {
        let s = ClauseSegmenter(mode: .simultaneous, listening: true)
        let phrase = "Please check again."
        for i in 0...1 {
            let start = Double(i)
            let output = s.processTranscription(text: phrase, isFinal: true, mediaRange: start..<(start + 1))
            #expect(output.count == 1)
        }
        _ = s.processTranscription(text: "We reviewed the contract", isFinal: false, mediaRange: 2..<3)
        let next = s.processTranscription(text: "We reviewed the contract and agreed", isFinal: false, mediaRange: 2..<4)
        guard case .finalizedClause(let item) = next.first else {
            Issue.record("Agreement must still work after an intentional repetition")
            return
        }
        #expect(item.text == "We reviewed the contract")
    }

    @Test func overlappingAudioWithChangedFinal() {
        let s = ClauseSegmenter(maxClauseWords: 10, mode: .simultaneous, listening: true)
        for (i, part) in parts.enumerated() {
            let start = Double(i) * 2
            _ = s.processTranscription(text: part, isFinal: true, mediaRange: start..<(start + 2))
        }
        let result = s.processTranscription(text: final + " Next step.", isFinal: true, mediaRange: 0..<12)
        guard case .finalizedClause(let item) = result.first else {
            Issue.record("Missing continuation")
            return
        }
        #expect(item.text == "Next step.")
        #expect(item.sequenceID == 6)
    }

    @Test func breaksThenCumulativeRevision() {
        let s = ClauseSegmenter(maxClauseWords: 10, mode: .simultaneous, listening: true)
        var cumulative = ""
        for (i, part) in parts.enumerated() {
            cumulative += " " + part
            _ = s.processTranscription(text: cumulative, isFinal: false, mediaRange: 0..<Double(i + 1))
            _ = s.flushVolatileOnSilence()
        }
        #expect(s.nextSequenceID == 6)
        #expect(s.processTranscription(text: final, isFinal: true, mediaRange: 0..<6).isEmpty)
        s.reset()
        #expect(s.processTranscription(text: final, isFinal: true, mediaRange: 0..<6).count == 1)
    }

    @Test func screenshot() {
        let s = ClauseSegmenter(maxClauseWords: 10, mode: .simultaneous, listening: true)
        for part in parts { _ = s.processTranscription(text: part, isFinal: true) }
        #expect(s.nextSequenceID == 6)
        #expect(s.processTranscription(text: final, isFinal: true).isEmpty)
        #expect(s.nextSequenceID == 6)
    }

    @Test func revisedPartialThenNewWords() {
        let s = ClauseSegmenter(maxClauseWords: 10, mode: .simultaneous, listening: true)
        for part in parts { _ = s.processTranscription(text: part, isFinal: true) }
        let extra = "Now we can start."
        let result = s.processTranscription(text: final + " " + extra, isFinal: false)
        #expect(result == [.volatileUpdate(sequenceID: 6, text: extra)])
        let clause = s.flushVolatileOnSilence()
        #expect(clause?.text == extra)
        #expect(s.processTranscription(text: final + " " + extra, isFinal: true).isEmpty)
    }
}
