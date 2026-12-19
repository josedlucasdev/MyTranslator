import Testing
@testable import MyTranslationCore

@Suite("ClauseSegmenter & CatchUpController")
struct ClauseSegmenterTests {
    @Test("Splits continuous volatile transcription at punctuation and avoids duplicate translation on final")
    func earlyPunctuationAndDeduplication() {
        let segmenter = ClauseSegmenter(maxClauseWords: 18)

        let out1 = segmenter.processTranscription(text: "Hola equipo.", isFinal: false)
        // Only 2 words so waits for >=3 words before strong punctuation split
        #expect(out1 == [.volatileUpdate(sequenceID: 1, text: "Hola equipo.")])

        let out2 = segmenter.processTranscription(text: "Hola equipo, ¿cómo están todos?", isFinal: false)
        #expect(out2.count == 1)
        if case .finalizedClause(let item) = out2[0] {
            #expect(item.sequenceID == 1)
            #expect(item.text == "Hola equipo, ¿cómo están todos?")
        } else {
            Issue.record("Expected finalizedClause")
        }

        // Subsequent volatile continuation should NOT repeat already committed words
        let out3 = segmenter.processTranscription(text: "Hola equipo, ¿cómo están todos? Vamos a empezar", isFinal: false)
        #expect(out3 == [.volatileUpdate(sequenceID: 2, text: "Vamos a empezar")])

        // Finalizing emits only the remaining words
        let out4 = segmenter.processTranscription(text: "Hola equipo, ¿cómo están todos? Vamos a empezar ahora", isFinal: true)
        #expect(out4.count == 1)
        if case .finalizedClause(let item2) = out4[0] {
            #expect(item2.sequenceID == 2)
            #expect(item2.text == "Vamos a empezar ahora")
        } else {
            Issue.record("Expected finalizedClause")
        }
    }

    @Test("Splits long monologue without punctuation when exceeding maxClauseWords")
    func maxClauseWordsSplit() {
        let segmenter = ClauseSegmenter(maxClauseWords: 8)
        let text = "uno dos tres cuatro cinco, seis siete ocho nueve diez"
        let outputs = segmenter.processTranscription(text: text, isFinal: false)
        #expect(outputs.count == 2)
        if case .finalizedClause(let item) = outputs[0] {
            #expect(item.text == "uno dos tres cuatro cinco,")
        } else {
            Issue.record("Expected soft-punctuation split")
        }
        if case .volatileUpdate(_, let remaining) = outputs[1] {
            #expect(remaining == "seis siete ocho nueve diez")
        } else {
            Issue.record("Expected trailing volatile update")
        }
    }

    @Test("Flush on VAD silence emits pending volatile text once")
    func flushOnSilence() {
        let segmenter = ClauseSegmenter(maxClauseWords: 18)
        _ = segmenter.processTranscription(text: "Buenos días", isFinal: false)
        let flushed = segmenter.flushVolatileOnSilence()
        #expect(flushed?.text == "Buenos días")
        #expect(segmenter.flushVolatileOnSilence() == nil)
    }

    @Test("CatchUpController scales rate smoothly at thresholds")
    func catchUpThresholds() {
        let controller = CatchUpController()
        let normal = controller.evaluate(queuedDurationSeconds: 0.5, baseRate: 1.0)
        #expect(normal.effectiveRateMultiplier == 1.0)
        #expect(!normal.shouldCompactPending)

        let mild = controller.evaluate(queuedDurationSeconds: 3.0, baseRate: 1.0)
        #expect(mild.effectiveRateMultiplier == 1.22)
        #expect(!mild.shouldCompactPending)

        let severe = controller.evaluate(queuedDurationSeconds: 6.5, baseRate: 1.0)
        #expect(severe.effectiveRateMultiplier == 1.30)
        #expect(severe.shouldCompactPending)
    }

    @Test("Simultaneous Smart Wait-k waits for Local Agreement and splits before connector without dangling words")
    func simultaneousLocalAgreementConnectorSplit() {
        let segmenter = ClauseSegmenter(maxClauseWords: 18, mode: .simultaneous)

        // First volatile sighting: unstable, must NOT split yet
        let out1 = segmenter.processTranscription(
            text: "We should launch the update on Friday because the team",
            isFinal: false
        )
        #expect(out1 == [.volatileUpdate(sequenceID: 1, text: "We should launch the update on Friday because the team")])

        // Second volatile sighting confirms prefix through 'because' -> splits cleanly right before 'because'
        let out2 = segmenter.processTranscription(
            text: "We should launch the update on Friday because the team needs more time",
            isFinal: false
        )
        #expect(out2.count == 2)
        if case .finalizedClause(let item) = out2[0] {
            #expect(item.sequenceID == 1)
            #expect(item.text == "We should launch the update on Friday")
        } else {
            Issue.record("Expected early simultaneous split before 'because'")
        }
        if case .volatileUpdate(let seq2, let rem) = out2[1] {
            #expect(seq2 == 2)
            #expect(rem == "because the team needs more time")
        } else {
            Issue.record("Expected remaining volatile clause starting with 'because'")
        }

        // Final event only emits the tail, never repeating the first clause
        let out3 = segmenter.processTranscription(
            text: "We should launch the update on Friday because the team needs more time.",
            isFinal: true
        )
        #expect(out3.count == 1)
        if case .finalizedClause(let tail) = out3[0] {
            #expect(tail.sequenceID == 2)
            #expect(tail.text == "because the team needs more time.")
        } else {
            Issue.record("Expected finalized tail")
        }
    }

    @Test("Simultaneous Smart Wait-k splits at comma in stable prefix and avoids ending on dangling articles")
    func simultaneousCommaAndAntiDanglingGuard() {
        let segmenter = ClauseSegmenter(maxClauseWords: 18, mode: .simultaneous)

        // 1. Comma split after stable agreement
        _ = segmenter.processTranscription(
            text: "In general, when you live in a big city, things move fast",
            isFinal: false
        )
        let out = segmenter.processTranscription(
            text: "In general, when you live in a big city, things move fast and loud",
            isFinal: false
        )
        #expect(out.count == 2)
        if case .finalizedClause(let item) = out[0] {
            #expect(item.text == "In general, when you live in a big city,")
        } else {
            Issue.record("Expected comma boundary split")
        }

        // 2. Anti-dangling guard when hitting emergency run-on cap (>= 18 words ending on 'the')
        segmenter.reset(startingSequenceID: 10)
        _ = segmenter.processTranscription(
            text: "Yesterday afternoon at the library I happened to meet my very old college friend slowly walking near the",
            isFinal: false
        )
        let outCap = segmenter.processTranscription(
            text: "Yesterday afternoon at the library I happened to meet my very old college friend slowly walking near the central train station",
            isFinal: false
        )
        #expect(outCap.count == 2)
        if case .finalizedClause(let capped) = outCap[0] {
            // Should step back before 'near' or 'the' rather than ending on 'the'
            #expect(!capped.text.lowercased().hasSuffix(" the"))
            #expect(!capped.text.lowercased().hasSuffix(" near"))
        } else {
            Issue.record("Expected length-capped non-dangling split")
        }
    }

    @Test("Full-sentence mode does not split early at connectors under maxClauseWords")
    func fullSentenceConservative() {
        let segmenter = ClauseSegmenter(maxClauseWords: 18, mode: .fullSentence)
        _ = segmenter.processTranscription(
            text: "We should launch on Friday because the team is ready",
            isFinal: false
        )
        let out2 = segmenter.processTranscription(
            text: "We should launch on Friday because the team is ready now",
            isFinal: false
        )
        #expect(out2.count == 1)
        if case .volatileUpdate = out2[0] {
            // Expected
        } else {
            Issue.record("Full-sentence mode should wait until final or maxClauseWords")
        }
    }

    @Test("Suppresses duplicate final when Apple SpeechTranscriber prepends ', ..' and revises a word")
    func suppressesDuplicateWithLeadingPunctuationAndWordRevision() {
        let segmenter = ClauseSegmenter(maxClauseWords: 18, mode: .fullSentence)

        let out1 = segmenter.processTranscription(
            text: "Please welcome the legend Jackie Chang.",
            isFinal: false
        )
        #expect(out1.count == 1)
        if case .finalizedClause(let first) = out1[0] {
            #expect(first.sequenceID == 1)
            #expect(first.text == "Please welcome the legend Jackie Chang.")
        } else {
            Issue.record("Expected finalizedClause on sentence boundary")
        }

        // Apple later finalizes the same utterance with stray ', ..' and Chang -> Chan
        let out2 = segmenter.processTranscription(
            text: ", .. Please welcome the legend Jackie Chan.",
            isFinal: true
        )
        #expect(out2.isEmpty)
    }

    @Test("Suppresses back-to-back final repetitions within short revision window")
    func suppressesBackToBackRevisedFinals() {
        let segmenter = ClauseSegmenter(maxClauseWords: 18, mode: .simultaneous)

        let out1 = segmenter.processTranscription(
            text: "Please welcome the legend Jackie Chang.",
            isFinal: true
        )
        #expect(out1.count == 1)

        let out2 = segmenter.processTranscription(
            text: ", .. Please welcome the legend Jackie Chan.",
            isFinal: true
        )
        #expect(out2.isEmpty)
    }

    @Test("Sanitizes stray leading punctuation and drops punctuation-only utterances")
    func sanitizesStrayPunctuation() {
        let segmenter = ClauseSegmenter(maxClauseWords: 18)

        let empty = segmenter.processTranscription(text: ", .. ...", isFinal: true)
        #expect(empty.isEmpty)

        let clean = segmenter.processTranscription(text: ", .. Wait.", isFinal: true)
        #expect(clean.count == 1)
        if case .finalizedClause(let item) = clean[0] {
            #expect(item.text == "Wait.")
        } else {
            Issue.record("Expected cleaned 'Wait.' clause")
        }
    }

    @Test("Strips revised committed prefix and emits only newly appended trailing sentence")
    func stripsRevisedPrefixAndEmitsTrailingSentence() {
        let segmenter = ClauseSegmenter(maxClauseWords: 18, mode: .fullSentence)

        let out1 = segmenter.processTranscription(
            text: "Please welcome the legend Jackie Chang.",
            isFinal: false
        )
        #expect(out1.count == 1)

        let out2 = segmenter.processTranscription(
            text: ", .. So please welcome the legend Jackie Chan. Thank you all.",
            isFinal: true
        )
        #expect(out2.count == 1)
        if case .finalizedClause(let second) = out2[0] {
            #expect(second.sequenceID == 2)
            #expect(second.text == "Thank you all.")
        } else {
            Issue.record("Expected only 'Thank you all.' without repeating Jackie Chan sentence")
        }
    }

    @Test("Does not swallow short new utterances that happen to share words from a long prior clause")
    func doesNotSwallowShortNewUtteranceSharingCommonWords() {
        let segmenter = ClauseSegmenter(maxClauseWords: 18, mode: .fullSentence)

        // Long prior utterance committed via early split + silence flush
        _ = segmenter.processTranscription(
            text: "First I want to thank the entire engineering team for the hard work today and tomorrow.",
            isFinal: false
        )
        let flushed = segmenter.flushVolatileOnSilence()
        #expect(flushed != nil || segmenter.nextSequenceID == 2)

        // New unrelated short utterance reusing common words ('I', 'the', 'team')
        let shortNew = segmenter.processTranscription(text: "I think the team", isFinal: true)
        #expect(shortNew.count == 1)
        if case .finalizedClause(let item) = shortNew[0] {
            #expect(item.text == "I think the team")
        } else {
            Issue.record("Short utterance 'I think the team' must not be swallowed")
        }
    }

    @Test("Simultaneous mode does not chop relative clauses before 'that'")
    func simultaneousDoesNotChopRelativeThatClause() {
        let segmenter = ClauseSegmenter(maxClauseWords: 18, mode: .simultaneous)

        _ = segmenter.processTranscription(
            text: "The movie that we watched yesterday",
            isFinal: false
        )
        let out2 = segmenter.processTranscription(
            text: "The movie that we watched yesterday was amazing",
            isFinal: false
        )
        #expect(out2.count == 1)
        if case .volatileUpdate(_, let text) = out2[0] {
            #expect(text == "The movie that we watched yesterday was amazing")
        } else {
            Issue.record("Should keep relative 'that' clause intact instead of splitting before 'that'")
        }
    }

    @Test("flushVolatileOnSilence respects allowDanglingEnd flag on brief pauses vs true timeout")
    func flushRespectsAllowDanglingEndFlag() {
        let segmenter = ClauseSegmenter(maxClauseWords: 18, mode: .simultaneous)

        _ = segmenter.processTranscription(text: "We are going to the", isFinal: false)
        #expect(segmenter.flushVolatileOnSilence(allowDanglingEnd: false) == nil)

        let forced = segmenter.flushVolatileOnSilence(allowDanglingEnd: true)
        #expect(forced?.text == "We are going to the")
    }

    @Test("Simultaneous mode keeps 9-15 word sentences intact without splitting adjectives or prepositional objects")
    func keepsSingleSentenceIntactForScreenshotCases() {
        let cases: [(partial: String, complete: String)] = [
            (
                "We need to rein in unlimited development of artificial",
                "We need to rein in unlimited development of artificial intelligence."
            ),
            (
                "The American people have spoken loudly in favour",
                "The American people have spoken loudly in favour of aggressive action."
            ),
            (
                "years boosting the profits of his company by putting",
                "years boosting the profits of his company by putting America's national security at risk."
            )
        ]

        // Even with a low legacy maxClauseWords of 10, simultaneous mode must NOT chop these
        let segmenter = ClauseSegmenter(maxClauseWords: 10, mode: .simultaneous)
        for (idx, pair) in cases.enumerated() {
            segmenter.reset(startingSequenceID: UInt64(idx + 1))
            let mid = segmenter.processTranscription(text: pair.partial, isFinal: false)
            #expect(mid.count == 1)
            if case .finalizedClause = mid[0] {
                Issue.record("Should not split mid-sentence at '\(pair.partial)'")
            }

            let fin = segmenter.processTranscription(text: pair.complete, isFinal: true)
            #expect(fin.count == 1)
            if case .finalizedClause(let item) = fin[0] {
                #expect(item.text == pair.complete)
            } else {
                Issue.record("Expected single cohesive finalized clause for '\(pair.complete)'")
            }
        }
    }
}
