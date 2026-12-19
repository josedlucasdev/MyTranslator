@preconcurrency import AVFAudio
import Foundation

public final class AppleTTSProvider: VoiceSynthesisProvider, @unchecked Sendable {
    public struct SystemVoiceOption: Identifiable, Equatable, Sendable {
        public let id: String
        public let displayName: String
        public let language: String
        public let isNaturalNeural: Bool

        public init(id: String, displayName: String, language: String, isNaturalNeural: Bool) {
            self.id = id
            self.displayName = displayName
            self.language = language
            self.isNaturalNeural = isNaturalNeural
        }
    }

    public let providerID = "apple.avspeechsynthesizer"
    public let supportsStreaming = true

    public init() {}

    public static func availableSystemVoices(for languageCode: String? = nil) -> [AVSpeechSynthesisVoice] {
        let all = AVSpeechSynthesisVoice.speechVoices()
        let langFiltered: [AVSpeechSynthesisVoice]
        if let languageCode {
            let prefix = languageCode.lowercased().split(separator: "-").first.map(String.init) ?? languageCode.lowercased()
            langFiltered = all.filter { $0.language.lowercased().hasPrefix(prefix) }
        } else {
            langFiltered = all
        }

        let naturalHuman = langFiltered.filter { voice in
            let id = voice.identifier
            return !id.hasPrefix("com.apple.speech.synthesis.voice.") && !id.hasPrefix("com.apple.eloquence.")
        }
        let basePool = naturalHuman.isEmpty ? langFiltered : naturalHuman

        var bestByKey: [String: AVSpeechSynthesisVoice] = [:]
        for voice in basePool {
            let key = "\(voice.name.lowercased())|\(voice.language.lowercased())"
            if let existing = bestByKey[key] {
                if voiceNaturalRank(voice, languagePrefix: languageCode) > voiceNaturalRank(existing, languagePrefix: languageCode) {
                    bestByKey[key] = voice
                }
            } else {
                bestByKey[key] = voice
            }
        }

        return bestByKey.values.sorted { lhs, rhs in
            let rankL = voiceNaturalRank(lhs, languagePrefix: languageCode)
            let rankR = voiceNaturalRank(rhs, languagePrefix: languageCode)
            if rankL != rankR {
                return rankL > rankR
            }
            return lhs.name < rhs.name
        }
    }

    public static func bestNaturalVoice(for languageCode: String) -> AVSpeechSynthesisVoice? {
        availableSystemVoices(for: languageCode).first ?? AVSpeechSynthesisVoice(language: languageCode)
    }

    public static func naturalVoiceOptions(for languageCode: String) -> [SystemVoiceOption] {
        availableSystemVoices(for: languageCode).map { voice in
            let id = voice.identifier
            let isNeural = voice.quality.rawValue >= 2 ||
                id.contains(".siri.natural.") ||
                id.contains(".premium.") ||
                id.contains(".enhanced.")

            let friendlyBase: String
            if let range = id.range(of: "com.apple.siri.natural.") {
                let tail = String(id[range.upperBound...])
                if !tail.isEmpty && !tail.contains("-") {
                    friendlyBase = "Siri Natural · \(tail)"
                } else {
                    friendlyBase = "Siri Natural · \(voice.name)"
                }
            } else if id.contains(".premium.") {
                friendlyBase = "\(voice.name) · Premium"
            } else if id.contains(".enhanced.") {
                friendlyBase = "\(voice.name) · Mejorada"
            } else {
                friendlyBase = voice.name
            }

            let genderTag: String
            switch voice.gender {
            case .male: genderTag = " · Hombre"
            case .female: genderTag = " · Mujer"
            default: genderTag = ""
            }

            return SystemVoiceOption(
                id: id,
                displayName: "\(friendlyBase) (\(voice.language)\(genderTag))",
                language: voice.language,
                isNaturalNeural: isNeural
            )
        }
    }

    private static func voiceNaturalRank(_ voice: AVSpeechSynthesisVoice, languagePrefix: String?) -> Int {
        let id = voice.identifier.lowercased()
        let lang = voice.language.lowercased()
        var score = voice.quality.rawValue * 100
        if id.contains(".premium.") {
            score += 40
        } else if id.contains(".siri.natural.") || id.contains(".enhanced.") {
            score += 30
        }
        if !id.contains("super-compact") {
            score += 15
        }
        let targetPrefix = languagePrefix?.lowercased().split(separator: "-").first.map(String.init) ?? ""
        if targetPrefix == "es" || lang.hasPrefix("es") {
            if lang.hasPrefix("es-mx") || lang.hasPrefix("es-419") || lang.hasPrefix("es-us") {
                score += 10
            }
        } else if targetPrefix == "en" || lang.hasPrefix("en") {
            if lang.hasPrefix("en-us") {
                score += 10
            }
        }
        return score
    }

    public static func requestPersonalVoiceAuthorization() async -> AVSpeechSynthesizer.PersonalVoiceAuthorizationStatus {
        await withCheckedContinuation { continuation in
            AVSpeechSynthesizer.requestPersonalVoiceAuthorization { status in
                continuation.resume(returning: status)
            }
        }
    }

    public func prepare(profile: VoiceProfile, language: Locale.Language) async throws {
        // Warm up AVSpeechSynthesizer off-screen with a tiny silent write
        let synthesizer = AVSpeechSynthesizer()
        let utterance = AVSpeechUtterance(string: " ")
        utterance.voice = resolveVoice(profile: profile, language: language)
        utterance.volume = 0.0
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let state = CompletionBox()
            synthesizer.write(utterance) { buffer in
                if let pcm = buffer as? AVAudioPCMBuffer, pcm.frameLength == 0 {
                    state.finish { cont.resume() }
                }
            }
            // Failsafe timeout for warm-up
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) {
                state.finish { cont.resume() }
            }
        }
    }

    public func synthesize(_ request: SynthesisRequest) -> AsyncThrowingStream<SynthesisChunk, Error> {
        AsyncThrowingStream { continuation in
            let startTime = ContinuousClock.now
            let trimmed = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                continuation.yield(.completed(ttfaMs: 0, totalMs: 0, usedFallback: false, engineUsed: self.providerID))
                continuation.finish()
                return
            }

            let synthesizer = SendableSynthesizerBox(AVSpeechSynthesizer())
            let utterance = AVSpeechUtterance(string: trimmed)
            utterance.voice = self.resolveVoice(profile: request.voiceProfile, language: request.language)
            utterance.rate = self.mapSpeechRate(request.speechRate)
            utterance.pitchMultiplier = min(max(request.pitchMultiplier, 0.75), 1.35)
            utterance.postUtteranceDelay = 0.02

            let completionBox = CompletionBox()
            let ttfaBox = TTFABox()
            let progressBox = SynthesisProgressBox()

            let finishSynthesis: @Sendable () -> Void = {
                progressBox.cancelTimer()
                completionBox.finish {
                    let elapsed = startTime.duration(to: .now)
                    let totalMs = Double(elapsed.components.seconds) * 1000.0 +
                        Double(elapsed.components.attoseconds) / 1_000_000_000_000_000.0
                    continuation.yield(.completed(
                        ttfaMs: ttfaBox.value ?? totalMs,
                        totalMs: totalMs,
                        usedFallback: false,
                        engineUsed: self.providerID
                    ))
                    continuation.finish()
                }
            }

            let delegate = SynthesizerDelegateBridge {
                finishSynthesis()
            }
            synthesizer.value.delegate = delegate

            let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
            timer.schedule(deadline: .now() + .milliseconds(500), repeating: .milliseconds(500))
            timer.setEventHandler {
                let state = progressBox.snapshot()
                let now = ContinuousClock.now
                let elapsedTotal = self.elapsedSeconds(from: startTime, to: now)
                let idleSinceLast = self.elapsedSeconds(from: state.lastBufferTime, to: now)
                let shouldAbort = (!state.receivedAudio && elapsedTotal >= 5.0) ||
                    (state.receivedAudio && idleSinceLast >= 1.8)
                if shouldAbort {
                    if synthesizer.value.isSpeaking {
                        synthesizer.value.stopSpeaking(at: .immediate)
                    }
                    finishSynthesis()
                }
            }
            progressBox.setTimer(timer)
            timer.resume()

            // Retain synthesizer & delegate until completion
            synthesizer.value.write(utterance) { buffer in
                _ = delegate
                _ = synthesizer
                guard let pcm = buffer as? AVAudioPCMBuffer else { return }
                if pcm.frameLength == 0 {
                    finishSynthesis()
                    return
                }

                progressBox.markBufferReceived()
                if ttfaBox.value == nil {
                    let elapsed = startTime.duration(to: .now)
                    let ms = Double(elapsed.components.seconds) * 1000.0 +
                        Double(elapsed.components.attoseconds) / 1_000_000_000_000_000.0
                    ttfaBox.setIfNil(ms)
                }

                if let sendable = SendableAudioBuffer(copying: pcm) {
                    continuation.yield(.audioBuffer(sendable))
                }
            }

            continuation.onTermination = { _ in
                progressBox.cancelTimer()
                if synthesizer.value.isSpeaking {
                    synthesizer.value.stopSpeaking(at: .immediate)
                }
            }
        }
    }

    private func resolveVoice(profile: VoiceProfile, language: Locale.Language) -> AVSpeechSynthesisVoice? {
        if let identifier = profile.systemVoiceIdentifier,
           let explicit = AVSpeechSynthesisVoice(identifier: identifier) {
            return explicit
        }
        if profile.kind == .applePersonalVoice {
            if let personal = AVSpeechSynthesisVoice.speechVoices().first(where: {
                $0.voiceTraits.contains(.isPersonalVoice)
            }) {
                return personal
            }
        }
        let code = language.minimalIdentifier
        if let best = Self.bestNaturalVoice(for: code) {
            return best
        }
        return AVSpeechSynthesisVoice(language: code) ?? AVSpeechSynthesisVoice(language: "en-US")
    }

    private func mapSpeechRate(_ factor: Float) -> Float {
        // AVSpeechUtteranceDefaultSpeechRate is ~0.5 on macOS; scale 0.85..1.35 around default
        let clamped = min(max(factor, 0.85), 1.35)
        let scaled = AVSpeechUtteranceDefaultSpeechRate * clamped
        return min(max(scaled, AVSpeechUtteranceMinimumSpeechRate), AVSpeechUtteranceMaximumSpeechRate)
    }

    private func elapsedSeconds(from start: ContinuousClock.Instant, to end: ContinuousClock.Instant) -> Double {
        let dur = start.duration(to: end)
        return Double(dur.components.seconds) +
            Double(dur.components.attoseconds) / 1_000_000_000_000_000_000.0
    }
}

private final class SynthesisProgressBox: @unchecked Sendable {
    private let lock = NSLock()
    private var receivedAudio = false
    private var lastBufferTime = ContinuousClock.now
    private var timer: DispatchSourceTimer?

    func markBufferReceived() {
        lock.lock()
        receivedAudio = true
        lastBufferTime = .now
        lock.unlock()
    }

    func setTimer(_ newTimer: DispatchSourceTimer) {
        lock.lock()
        timer = newTimer
        lock.unlock()
    }

    func cancelTimer() {
        lock.lock()
        let active = timer
        timer = nil
        lock.unlock()
        active?.cancel()
    }

    func snapshot() -> (receivedAudio: Bool, lastBufferTime: ContinuousClock.Instant) {
        lock.lock()
        defer { lock.unlock() }
        return (receivedAudio, lastBufferTime)
    }
}

private final class SendableSynthesizerBox: @unchecked Sendable {
    let value: AVSpeechSynthesizer
    init(_ value: AVSpeechSynthesizer) { self.value = value }
}

private final class CompletionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var completed = false

    func finish(_ action: () -> Void) {
        lock.lock()
        let shouldRun = !completed
        completed = true
        lock.unlock()
        if shouldRun {
            action()
        }
    }
}

private final class TTFABox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Double?

    var value: Double? {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func setIfNil(_ val: Double) {
        lock.lock()
        if stored == nil {
            stored = val
        }
        lock.unlock()
    }
}

private final class SynthesizerDelegateBridge: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    private let onFinish: () -> Void

    init(onFinish: @escaping () -> Void) {
        self.onFinish = onFinish
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        onFinish()
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        onFinish()
    }
}
