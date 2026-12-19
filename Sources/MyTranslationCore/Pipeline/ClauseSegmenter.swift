import Foundation

public struct ClauseWorkItem: Equatable, Sendable {
    public let sequenceID: UInt64
    public let text: String
    public let sttElapsedMs: Double

    public init(sequenceID: UInt64, text: String, sttElapsedMs: Double) {
        self.sequenceID = sequenceID
        self.text = text
        self.sttElapsedMs = sttElapsedMs
    }
}

public enum SegmenterOutput: Equatable, Sendable {
    case volatileUpdate(sequenceID: UInt64, text: String)
    case finalizedClause(ClauseWorkItem)
}

/// Segments continuous streaming transcription into fast, non-overlapping spoken clauses.
/// Supports both conservative `.fullSentence` mode and Smart Wait-k `.simultaneous` mode
/// using Local Agreement + syntactic boundary detection (punctuation, connectors, anti-dangling guards).
public final class ClauseSegmenter: @unchecked Sendable {
    private let lock = NSLock()
    private var maxClauseWords: Int
    private let listening: Bool
    private var mode: SegmentationMode
    private var currentSequenceID: UInt64 = 1
    private var committedPrefixWords: [String] = []
    private var previousPendingWords: [String] = []
    private var latestVolatileText: String = ""
    private var utteranceStartTime: ContinuousClock.Instant?
    private var lastEmittedNormalizedWords: [String] = []
    private var lastEmittedAt: ContinuousClock.Instant?
    private var recentSpeech: [(words: [String], time: ContinuousClock.Instant, range: Range<Double>?)] = []
    private var latestRange: Range<Double>?

    private static let strongPunctuation: Set<Character> = [".", "?", "!", "¿", "¡"]
    private static let softPunctuation: Set<Character> = [",", ";", ":"]

    // Prefer a syntactic break near the requested size. Do not split a
    // verb from a particle or two capitalized parts of a proper name.
    private static let phraseStarts: Set<String> = [
        "and", "or", "with", "for", "before", "after", "during", "without", "by",
        "y", "o", "con", "para", "antes", "después", "durante", "sin"
    ]
    private static let continuationStarts: Set<String> = [
        "to", "from", "in", "at", "on", "about", "during", "through", "until",
        "a", "desde", "en", "sobre", "hasta", "hacia", "entre"
    ]
    private static let linkedPairs: Set<String> = [
        "look into", "look up", "look for", "find out", "set up", "carry out",
        "listen to", "talk about", "depend on", "focus on", "agree on", "refer to",
        "look at", "believe in", "interested in", "based on", "according to", "used to",
        "follow up", "take care", "make sure", "turn off", "turn on", "work on",
        "tener en", "en cuenta", "llevar a", "a cabo", "dar cuenta", "por favor"
    ]

    /// Words that should never be left dangling at the end of an early simultaneous split.
    private static let danglingWords: Set<String> = [
        // English
        "the", "a", "an", "this", "that", "these", "those", "my", "your", "his", "her",
        "our", "their", "its", "of", "in", "on", "at", "to", "for", "from", "with", "by",
        "about", "into", "through", "during", "before", "after", "near", "under", "over",
        "around", "between", "behind", "beside", "beneath", "within", "without", "against",
        "toward", "towards", "across", "along", "among", "very", "really", "quite",
        "so", "too", "not", "no", "don't", "doesn't", "didn't", "won't", "can't", "is",
        "are", "was", "were", "will", "would", "could", "should", "have", "has", "had",
        "and", "but", "or", "because", "if", "when", "while", "although", "which", "who",
        "i", "we", "they", "he", "she", "you", "it", "yo", "nosotros", "ellos", "ella",
        "putting", "making", "taking", "giving", "getting", "having", "being", "doing",
        "saying", "going", "coming", "using", "trying", "looking",
        "favour", "favor", "front", "order", "terms",
        "artificial", "national", "new", "big", "small", "good", "bad", "more", "most",
        "other", "many", "much", "some", "any", "every", "all",
        // Spanish
        "el", "la", "los", "las", "un", "una", "unos", "unas", "este", "esta", "estos",
        "estas", "ese", "esa", "mi", "tu", "su", "nuestro", "nuestra", "de", "del", "en",
        "con", "por", "para", "sin", "sobre", "entre", "hacia", "desde", "muy", "más",
        "tan", "no", "y", "e", "o", "u", "pero", "porque", "aunque", "cuando", "donde",
        "si", "que", "es", "son", "fue", "era", "está", "están", "va", "van", "al"
    ]

    /// Genuine independent-clause boundaries where a simultaneous interpreter can split cleanly before the connector.
    private static let clauseStarters: Set<String> = [
        // English
        "but", "because", "however", "although", "though", "while", "whereas",
        "therefore", "otherwise", "unless", "since", "so", "when", "where",
        "if", "then", "until",
        // Spanish
        "pero", "porque", "aunque", "cuando", "donde", "si", "entonces",
        "así", "mientras", "sino", "además"
    ]

    public init(maxClauseWords: Int = 18, mode: SegmentationMode = .fullSentence, listening: Bool = false) {
        self.listening = listening
        self.maxClauseWords = max(6, maxClauseWords)
        self.mode = mode
    }

    public func updateMaxClauseWords(_ count: Int) {
        lock.lock()
        maxClauseWords = max(6, count)
        lock.unlock()
    }

    public func updateMode(_ newMode: SegmentationMode) {
        lock.lock()
        mode = newMode
        lock.unlock()
    }

    public var nextSequenceID: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return currentSequenceID
    }

    public func reset(startingSequenceID: UInt64 = 1) {
        lock.lock()
        committedPrefixWords = []
        previousPendingWords = []
        latestVolatileText = ""
        utteranceStartTime = nil
        lastEmittedNormalizedWords = []
        lastEmittedAt = nil
        recentSpeech.removeAll()
        latestRange = nil
        currentSequenceID = startingSequenceID
        lock.unlock()
    }

    public func processTranscription(text: String, isFinal: Bool, mediaRange: Range<Double>? = nil) -> [SegmenterOutput] {
        lock.lock()
        defer { lock.unlock() }

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let words = sanitizeWords(from: trimmed)
        guard !words.isEmpty else {
            if isFinal {
                committedPrefixWords = []
                previousPendingWords = []
                latestVolatileText = ""
                utteranceStartTime = nil
            }
            return []
        }

        if utteranceStartTime == nil {
            utteranceStartTime = .now
        }

        // A real repetition at a later audio position must remain audible.
        if let mediaRange, let old = latestRange, !mediaRange.overlaps(old) {
            committedPrefixWords.removeAll()
            previousPendingWords.removeAll()
            lastEmittedNormalizedWords.removeAll()
        }
        latestRange = mediaRange
        let overlap = replayedPrefix(in: words, range: mediaRange)
        let pendingWords = overlap > 0 ? Array(words.dropFirst(overlap)) : extractPendingWords(from: words)
        guard !pendingWords.isEmpty else {
            if isFinal {
                committedPrefixWords = []
                previousPendingWords = []
                latestVolatileText = ""
                utteranceStartTime = nil
            } else if overlap > 0 {
                latestVolatileText = ""
                previousPendingWords.removeAll()
            }
            return []
        }

        var outputs: [SegmenterOutput] = []

        if isFinal {
            let finalWords = trimOrSuppressRecentRevision(pendingWords)
            let elapsed = elapsedMsSinceStart()
            committedPrefixWords = []
            previousPendingWords = []
            latestVolatileText = ""
            utteranceStartTime = nil

            guard !finalWords.isEmpty else {
                return []
            }

            let item = ClauseWorkItem(
                sequenceID: currentSequenceID,
                text: finalWords.joined(separator: " "),
                sttElapsedMs: elapsed
            )
            currentSequenceID += 1
            recordEmittedWords(finalWords)
            outputs.append(.finalizedClause(item))
            return outputs
        }

        let pendingJoined = pendingWords.joined(separator: " ")
        let stableCount = computeStablePrefixCount(previous: previousPendingWords, current: pendingWords)
        latestVolatileText = pendingJoined

        let splitCount: Int?
        switch mode {
        case .simultaneous:
            splitCount = findSimultaneousSplitCount(in: pendingWords, stablePrefixCount: stableCount)
        case .fullSentence:
            splitCount = findEarlyClauseSplitCount(in: pendingWords)
        }

        if let splitCount {
            let rawClauseWords = Array(pendingWords.prefix(splitCount))
            let clauseWords = trimOrSuppressRecentRevision(rawClauseWords)
            if !clauseWords.isEmpty {
                let item = ClauseWorkItem(
                    sequenceID: currentSequenceID,
                    text: clauseWords.joined(separator: " "),
                    sttElapsedMs: elapsedMsSinceStart()
                )
                currentSequenceID += 1
                recordEmittedWords(clauseWords)
                outputs.append(.finalizedClause(item))
            }

            committedPrefixWords = Array(words.prefix(words.count - (pendingWords.count - splitCount)))
            if committedPrefixWords.count > 40 {
                committedPrefixWords = Array(committedPrefixWords.suffix(40))
            }
            utteranceStartTime = .now

            let remainingWords = Array(pendingWords.dropFirst(splitCount))
            previousPendingWords = remainingWords
            let remaining = remainingWords.joined(separator: " ")
            latestVolatileText = remaining
            if !remaining.isEmpty {
                outputs.append(.volatileUpdate(sequenceID: currentSequenceID, text: remaining))
            }
        } else {
            previousPendingWords = pendingWords
            outputs.append(.volatileUpdate(sequenceID: currentSequenceID, text: pendingJoined))
        }

        return outputs
    }

    /// Called when VAD detects silence >= endpointSilenceMs or PTT key is released.
    public func flushVolatileOnSilence(allowDanglingEnd: Bool = true) -> ClauseWorkItem? {
        lock.lock()
        defer { lock.unlock() }

        let words = sanitizeWords(from: latestVolatileText)
        guard !words.isEmpty else {
            latestVolatileText = ""
            previousPendingWords = []
            utteranceStartTime = nil
            return nil
        }

        if !allowDanglingEnd {
            if words.count < 2 || isDanglingWord(words[words.count - 1]) {
                return nil
            }
        }

        let dedupedWords = trimOrSuppressRecentRevision(words)
        let elapsed = elapsedMsSinceStart()
        committedPrefixWords.append(contentsOf: words)
        if committedPrefixWords.count > 40 {
            committedPrefixWords = Array(committedPrefixWords.suffix(40))
        }
        previousPendingWords = []
        latestVolatileText = ""
        utteranceStartTime = nil

        guard !dedupedWords.isEmpty else {
            return nil
        }

        let item = ClauseWorkItem(
            sequenceID: currentSequenceID,
            text: dedupedWords.joined(separator: " "),
            sttElapsedMs: elapsed
        )
        currentSequenceID += 1
        recordEmittedWords(dedupedWords)
        return item
    }

    private func sanitizeWords(from text: String) -> [String] {
        let rawTokens = text.split(whereSeparator: \.isWhitespace).map(String.init)
        var cleaned: [String] = []
        let strayLeadingChars = CharacterSet(charactersIn: ",.;:-—–")

        for token in rawTokens {
            if normalizeWord(token).isEmpty {
                continue
            }
            if cleaned.isEmpty {
                var trimmedStart = token
                while let firstScalar = trimmedStart.unicodeScalars.first,
                      strayLeadingChars.contains(firstScalar) {
                    trimmedStart.removeFirst()
                }
                if !normalizeWord(trimmedStart).isEmpty {
                    cleaned.append(trimmedStart)
                }
            } else {
                cleaned.append(token)
            }
        }
        return cleaned
    }

    private func extractPendingWords(from fullWords: [String]) -> [String] {
        guard !committedPrefixWords.isEmpty else { return fullWords }
        let committed = committedPrefixWords.map(normalizeWord).filter { !$0.isEmpty }
        guard !committed.isEmpty else { return fullWords }

        let incoming = fullWords.map(normalizeWord)
        let prefixCount = committed.count
        let maxMismatches = prefixCount >= 3 ? max(1, prefixCount / 4) : 0

        if incoming.count >= prefixCount {
            // The committed buffer retains only 40 words. A cumulative result
            // can still contain the entire utterance before that suffix.
            if prefixCount == 40, incoming.count > 43 {
                for start in stride(from: incoming.count - prefixCount, through: 4, by: -1) {
                    if incoming[start..<(start + prefixCount)].elementsEqual(committed) {
                        return Array(fullWords.dropFirst(start + prefixCount))
                    }
                }
            }
            let maxOffset = min(3, incoming.count - prefixCount)
            for offset in 0...maxOffset {
                var mismatches = 0
                for i in 0..<prefixCount {
                    if incoming[offset + i] != committed[i] {
                        mismatches += 1
                        if mismatches > maxMismatches { break }
                    }
                }
                if mismatches <= maxMismatches {
                    return Array(fullWords.dropFirst(offset + prefixCount))
                }
            }
        } else if incoming.count >= 3 {
            // Only suppress a shorter incoming utterance if it directly matches the trailing contiguous words just committed.
            let tail = Array(committed.suffix(incoming.count))
            if tail.count == incoming.count {
                let tailMaxMismatches = max(1, tail.count / 4)
                var mismatches = 0
                for i in 0..<tail.count {
                    if incoming[i] != tail[i] {
                        mismatches += 1
                        if mismatches > tailMaxMismatches { break }
                    }
                }
                if mismatches <= tailMaxMismatches {
                    return []
                }
            }
        }

        return fullWords
    }

    private func trimOrSuppressRecentRevision(_ words: [String]) -> [String] {
        guard !words.isEmpty,
              !lastEmittedNormalizedWords.isEmpty,
              let lastAt = lastEmittedAt else {
            return words
        }

        let elapsed = elapsedSeconds(since: lastAt)
        guard elapsed < 4.0 else {
            return words
        }

        let cand = words.map(normalizeWord).filter { !$0.isEmpty }
        guard !cand.isEmpty else { return [] }

        if cand == lastEmittedNormalizedWords && elapsed < 1.2 {
            return []
        }

        let prevCount = lastEmittedNormalizedWords.count
        guard cand.count >= 3 && prevCount >= 3 else {
            return words
        }

        // A short addition can change the meaning of an otherwise identical phrase.
        if cand.count > prevCount && cand.starts(with: lastEmittedNormalizedWords) {
            return Array(words.dropFirst(prevCount))
        }
        let negatives = ["not", "never", "no", "nunca", "sin", "cannot", "can't", "won't", "don't", "didn't"]
        let significant: (String) -> Bool = { negatives.contains($0) || $0.contains(where: \.isNumber) }
        if cand.filter(significant) != lastEmittedNormalizedWords.filter(significant) { return words }

        let fullLCS = Self.longestCommonSubsequenceLength(lastEmittedNormalizedWords, cand)
        if Double(fullLCS) / Double(cand.count) >= 0.72 &&
            Double(fullLCS) / Double(prevCount) >= 0.65 {
            return []
        }

        if cand.count > prevCount {
            let prefixLen = min(cand.count, prevCount + 2)
            let candPrefix = Array(cand.prefix(prefixLen))
            let prefixLCS = Self.longestCommonSubsequenceLength(lastEmittedNormalizedWords, candPrefix)
            if Double(prefixLCS) / Double(prevCount) >= 0.75 {
                let maxMismatches = max(1, prevCount / 4)
                let maxOffset = min(3, cand.count - prevCount)
                for offset in 0...maxOffset {
                    var mismatches = 0
                    for i in 0..<prevCount {
                        if cand[offset + i] != lastEmittedNormalizedWords[i] {
                            mismatches += 1
                            if mismatches > maxMismatches { break }
                        }
                    }
                    if mismatches <= maxMismatches {
                        return Array(words.dropFirst(offset + prevCount))
                    }
                }
                if let lastMatchIdx = candPrefix.lastIndex(of: lastEmittedNormalizedWords.last!) {
                    return Array(words.dropFirst(lastMatchIdx + 1))
                }
                return Array(words.dropFirst(prevCount))
            }
        }

        return words
    }

    private func recordEmittedWords(_ words: [String]) {
        lastEmittedNormalizedWords = words.map(normalizeWord).filter { !$0.isEmpty }
        let now = ContinuousClock.now
        lastEmittedAt = now
        recentSpeech.append((Array(lastEmittedNormalizedWords.suffix(128)), now, latestRange))
        if recentSpeech.count > 16 { recentSpeech.removeFirst() }
    }

    /// Match the beginning of a revised transcript to the tail of several
    /// spoken clauses. A bounded edit distance tolerates insertions such as
    /// "right?" and revised names without consuming the new continuation.
    private func replayedPrefix(in words: [String], range: Range<Double>?) -> Int {
        guard words.count >= 6, recentSpeech.count >= 2 else { return 0 }
        let now = ContinuousClock.now
        let relevant = recentSpeech.filter { item in
            if let range, let prior = item.range { return range.overlaps(prior) }
            return now - item.time < .seconds(18)
        }
        guard relevant.count >= 2 else { return 0 }
        let old = Array(relevant.flatMap(\.words).suffix(128))
        let incoming = words.prefix(144).map(normalizeWord)
        guard old.count >= 6 else { return 0 }
        let anchor = old.suffix(2)
        guard incoming.indices.dropFirst().contains(where: { incoming[($0 - 1)...$0].elementsEqual(anchor) }) else { return 0 }
        // Free start in history, fixed start in the new transcript.
        var previous = Array(repeating: 0, count: old.count + 1)
        var current = previous
        var best = 0
        var bestCost = Int.max
        for i in 1...incoming.count {
            current[0] = i
            for j in 1...old.count {
                let difference = incoming[i - 1] == old[j - 1] ? 0 : 1
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + difference)
            }
            swap(&current, &previous)
            let cost = previous[old.count]
            guard i >= 6, cost <= i / 6, cost < bestCost,
                  incoming[(i - 2)..<i].elementsEqual(anchor) else { continue }
            // Preserve corrections to quantities and polarity.
            let significant: (String) -> Bool = {
                $0.contains(where: \.isNumber) || ["not", "never", "no", "nunca", "sin", "cannot", "can't", "won't", "don't", "didn't"].contains($0)
            }
            let source = incoming.prefix(i)
            let starts = max(0, old.count - i - cost)...min(old.count - 1, old.count - i + cost)
            guard starts.contains(where: { start in
                old[start] == source.first && old[start...].filter(significant) == source.filter(significant)
            }) else { continue }
            best = i
            bestCost = cost
            if cost == 0 { break }
        }
        return best
    }

    private static func longestCommonSubsequenceLength(_ a: [String], _ b: [String]) -> Int {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        var prev = Array(repeating: 0, count: b.count + 1)
        var curr = Array(repeating: 0, count: b.count + 1)
        for i in 0..<a.count {
            for j in 0..<b.count {
                if a[i] == b[j] {
                    curr[j + 1] = prev[j] + 1
                } else {
                    curr[j + 1] = max(prev[j + 1], curr[j])
                }
            }
            swap(&prev, &curr)
            for k in 0..<curr.count { curr[k] = 0 }
        }
        return prev[b.count]
    }

    private func computeStablePrefixCount(previous: [String], current: [String]) -> Int {
        let limit = min(previous.count, current.count)
        var matched = 0
        for i in 0..<limit {
            if normalizeWord(previous[i]) == normalizeWord(current[i]) {
                matched += 1
            } else {
                break
            }
        }
        return matched
    }

    /// Smart Wait-k segmentation: commits stable syntactic chunks of 5–10 words while the speaker continues.
    private func findSimultaneousSplitCount(in words: [String], stablePrefixCount: Int) -> Int? {
        let stableLimit = min(stablePrefixCount, words.count)
        if listening {
            // Read only an agreed prefix. Leave the next words with the recognizer.
            // Prefer a short complete phrase to waiting for a distant period.
            let top = min(stableLimit, words.count - 1, maxClauseWords)
            if top >= 3 {
                for count in stride(from: top, through: 3, by: -1) {
                    let last = words[count - 1]
                    let next = normalizeWord(words[count])
                    let punctuation = last.last.map { Self.softPunctuation.contains($0) || Self.strongPunctuation.contains($0) } ?? false
                    let connector = Self.clauseStarters.contains(next) || Self.phraseStarts.contains(next)
                    let continuation = count >= 5 && Self.continuationStarts.contains(next)
                    guard punctuation || connector || continuation else { continue }
                    // Once the spoken words agree, one clear conjunction is enough.
                    let strongLink = ["and", "but", "because", "however", "y", "pero", "porque", "aunque"].contains(next)
                    guard count >= 4 || punctuation || strongLink else { continue }
                    guard punctuation || strongLink || count < stableLimit || words.count >= count + 2 else { continue }
                    if canSeparate(words, after: count - 1) { return count }
                }
            }
        }

        // 1. Strong sentence punctuation after >= 3 words when followed by next word or verified stable
        if words.count >= 3 {
            for idx in 2..<words.count {
                if let last = words[idx].last, Self.strongPunctuation.contains(last) {
                    if idx < stablePrefixCount || (!listening && idx + 1 < words.count) {
                        return idx + 1
                    }
                }
            }
        }

        // 2. Comma / semicolon / colon inside stable prefix (>= 6 words) where the preceding word isn't dangling
        if stableLimit >= 6 {
            for idx in 5..<stableLimit {
                if let last = words[idx].last, Self.softPunctuation.contains(last) {
                    if !isDanglingWord(words[idx]) {
                        return idx + 1
                    }
                }
            }
        }

        // 3. Genuine independent-clause connector inside stable prefix
        if stableLimit >= 6 {
            for idx in 5..<stableLimit {
                let norm = normalizeWord(words[idx])
                if Self.clauseStarters.contains(norm) && !isDanglingWord(words[idx - 1]) {
                    return idx
                }
            }
        }

        // For headset interpretation, honor the configured limit after local agreement.
        let emergencyCap = listening ? min(8, maxClauseWords) : max(16, maxClauseWords)
        if words.count >= emergencyCap + 2 && stableLimit >= emergencyCap {
            let searchTop = min(stableLimit, emergencyCap) - 1
            let lower = listening ? 5 : 8
            if listening && searchTop >= lower {
                for idx in stride(from: searchTop, through: lower, by: -1) {
                    let next = normalizeWord(words[idx + 1])
                    if Self.phraseStarts.contains(next) && canSeparate(words, after: idx) { return idx + 1 }
                }
            }
            if searchTop >= lower {
                for idx in stride(from: searchTop, through: lower, by: -1) {
                    if canSeparate(words, after: idx) {
                        return idx + 1
                    }
                }
            }
            return listening ? nil : min(stableLimit, emergencyCap)
        }

        return nil
    }

    private func canSeparate(_ words: [String], after index: Int) -> Bool {
        guard !isDanglingWord(words[index]) else { return false }
        let next = words[index + 1]
        if words[index].first?.isUppercase == true && next.first?.isUppercase == true { return false }
        let pair = normalizeWord(words[index]) + " " + normalizeWord(next)
        return !Self.linkedPairs.contains(pair)
    }

    private func findEarlyClauseSplitCount(in words: [String]) -> Int? {
        // 1. Strong sentence punctuation after at least 3 words
        if words.count >= 3 {
            for idx in 2..<words.count {
                if let last = words[idx].last, Self.strongPunctuation.contains(last) {
                    return idx + 1
                }
            }
        }

        // 2. Exceeded maxClauseWords: split at last soft punctuation or after maxClauseWords - 2 words
        if words.count >= maxClauseWords {
            for idx in stride(from: words.count - 2, through: max(4, maxClauseWords / 2), by: -1) {
                if let last = words[idx].last, Self.softPunctuation.contains(last) {
                    return idx + 1
                }
            }
            return max(6, words.count - 2)
        }
        return nil
    }

    private func isDanglingWord(_ word: String) -> Bool {
        Self.danglingWords.contains(normalizeWord(word))
    }

    private func normalizeWord(_ word: String) -> String {
        word.lowercased().trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
    }

    private func elapsedSeconds(since start: ContinuousClock.Instant) -> Double {
        let dur = start.duration(to: .now)
        return Double(dur.components.seconds) +
            Double(dur.components.attoseconds) / 1_000_000_000_000_000_000.0
    }

    private func elapsedMsSinceStart() -> Double {
        guard let start = utteranceStartTime else { return 0 }
        let dur = start.duration(to: .now)
        return Double(dur.components.seconds) * 1000.0 +
            Double(dur.components.attoseconds) / 1_000_000_000_000_000.0
    }
}
