import AVFAudio
import Foundation

public actor ChannelOrchestrator {
    public let channel: PipelineChannel
    private let sttProvider: any SpeechToTextProvider
    private let translationProvider: any TranslationProvider
    private let fallbackTranslationProvider: (any TranslationProvider)?
    private let ttsProvider: any VoiceSynthesisProvider
    private let fallbackTTSProvider: (any VoiceSynthesisProvider)?

    private let segmenter: ClauseSegmenter
    private let playbackQueue: PlaybackQueue
    private let catchUpController = CatchUpController()
    private let latencyTracker: LatencyTracker

    private var audioStart: ContinuousClock.Instant?
    private var lastBoundary: ContinuousClock.Instant?
    private var pendingSilence: Task<Void, Never>?
    private var preview: Task<Void, Never>?
    private var preparedTranslations: [(id: UInt64, text: String, result: TranslationResult)] = []
    private var suspended = false
    private var history = TranslationHistory()
    private var streamTask: Task<Void, Never>?
    private var inFlightTasks: [UInt64: Task<Void, Never>] = [:]
    private var revision: UInt64 = 0
    private let maxConcurrentClauses = 3

    private var sourceLanguage: Locale.Language
    private var targetLanguage: Locale.Language
    private var voiceProfile: VoiceProfile
    private var speechRate: Float
    private var glossary: [GlossaryEntry]
    private var tone: TranslationTone
    private var autoFallbackToLocal: Bool
    private var removeFillerWords: Bool
    private let queuedDurationProvider: @Sendable () -> Double

    private let onTranscriptEvent: @Sendable (TranscriptSegment) -> Void
    private let onFallbackTriggered: @Sendable (String) -> Void

    public init(
        channel: PipelineChannel,
        sourceLanguage: Locale.Language,
        targetLanguage: Locale.Language,
        voiceProfile: VoiceProfile,
        speechRate: Float,
        glossary: [GlossaryEntry],
        tone: TranslationTone,
        maxClauseWords: Int,
        segmentationMode: SegmentationMode = .fullSentence,
        autoFallbackToLocal: Bool,
        removeFillerWords: Bool = true,
        sttProvider: any SpeechToTextProvider,
        translationProvider: any TranslationProvider,
        fallbackTranslationProvider: (any TranslationProvider)?,
        ttsProvider: any VoiceSynthesisProvider,
        fallbackTTSProvider: (any VoiceSynthesisProvider)?,
        latencyTracker: LatencyTracker,
        queuedDurationProvider: @escaping @Sendable () -> Double,
        onEmitAudio: @escaping @Sendable (SendableAudioBuffer) -> Void,
        onFlushOutput: @escaping @Sendable () -> Void,
        onTranscriptEvent: @escaping @Sendable (TranscriptSegment) -> Void,
        onFallbackTriggered: @escaping @Sendable (String) -> Void
    ) {
        self.channel = channel
        self.sourceLanguage = sourceLanguage
        self.targetLanguage = targetLanguage
        self.voiceProfile = voiceProfile
        self.speechRate = speechRate
        self.glossary = glossary
        self.tone = tone
        self.autoFallbackToLocal = autoFallbackToLocal
        self.removeFillerWords = removeFillerWords
        self.sttProvider = sttProvider
        self.translationProvider = translationProvider
        self.fallbackTranslationProvider = fallbackTranslationProvider
        self.ttsProvider = ttsProvider
        self.fallbackTTSProvider = fallbackTTSProvider
        self.latencyTracker = latencyTracker
        self.queuedDurationProvider = queuedDurationProvider
        self.onTranscriptEvent = onTranscriptEvent
        self.onFallbackTriggered = onFallbackTriggered
        self.segmenter = ClauseSegmenter(maxClauseWords: maxClauseWords, mode: segmentationMode, listening: channel == .incoming)
        self.playbackQueue = PlaybackQueue(
            startingSequenceID: 1,
            onEmitBuffer: onEmitAudio,
            onFlushSink: onFlushOutput
        )
    }

    public func updateSegmentationMode(_ mode: SegmentationMode) {
        segmenter.updateMode(mode)
    }

    public func updateRemoveFillerWords(_ enabled: Bool) {
        removeFillerWords = enabled
    }

    public func updateContext(
        glossary: [GlossaryEntry],
        tone: TranslationTone,
        speechRate: Float,
        voiceProfile: VoiceProfile
    ) {
        preview?.cancel()
        preparedTranslations.removeAll()
        self.glossary = glossary
        self.tone = tone
        self.speechRate = speechRate
        self.voiceProfile = voiceProfile
    }

    private var prepared = false

    public func prepare() async throws {
        guard !prepared else { return }

        try await sttProvider.prepare(language: sourceLanguage)
        try await translationProvider.prepare(from: sourceLanguage, to: targetLanguage)
        if let fallbackTranslationProvider {
            try? await fallbackTranslationProvider.prepare(from: sourceLanguage, to: targetLanguage)
        }
        await Self.prepareTTSWithTimeout(
            provider: ttsProvider,
            profile: voiceProfile,
            language: targetLanguage,
            timeoutSeconds: 15
        )

        prepared = true
    }

    public func start(audioStream: AsyncStream<SendableAudioBuffer>) async throws {
        await stop()
        suspended = false
        try await prepare()
        prepared = false
        let events = sttProvider.startStream(
            audioStream: audioStream,
            channel: channel,
            language: sourceLanguage
        )

        streamTask = Task { [weak self] in
            guard let self else { return }
            do {
                for try await event in events {
                    if Task.isCancelled { break }
                    await self.handleTranscriptionEvent(event)
                }
            } catch is CancellationError {
                // Normal shutdown
            } catch {
                await self.handleStreamError(error)
            }
        }
    }

    public func setSuspended(_ value: Bool) async {
        suspended = value
        if value { await flushPlayback() }
    }

    public func notifySilenceTimeout() async {
        guard !suspended else { return }
        await sttProvider.finalizeCurrentUtterance()
        if sttProvider is LocalParakeetSTTProvider { return }
        pendingSilence?.cancel()
        if let clause = segmenter.flushVolatileOnSilence(allowDanglingEnd: false) {
            await dispatchClause(clause)
        } else {
            // Give an unfinished phrase a little more time before a forced cut.
            pendingSilence = Task {
                do { try await Task.sleep(for: .milliseconds(320)) } catch { return }
                if let clause = segmenter.flushVolatileOnSilence() { await dispatchClause(clause) }
            }
        }
    }

    public func flushPlayback() async {
        for (_, task) in inFlightTasks {
            task.cancel()
        }
        inFlightTasks.removeAll()
        revision &+= 1
        history = TranslationHistory()
        preparedTranslations.removeAll()
        pendingSilence?.cancel()
        preview?.cancel()
        audioStart = nil
        lastBoundary = .now
        let next = segmenter.nextSequenceID
        segmenter.reset(startingSequenceID: next)
        await playbackQueue.reset(startingAt: next)
    }

    public func stop() async {
        streamTask?.cancel()
        streamTask = nil
        for (_, task) in inFlightTasks {
            task.cancel()
        }
        inFlightTasks.removeAll()
        revision &+= 1
        history = TranslationHistory()
        preparedTranslations.removeAll()
        pendingSilence?.cancel()
        preview?.cancel()
        audioStart = nil
        lastBoundary = nil
        await sttProvider.stop()
        segmenter.reset(startingSequenceID: 1)
        await playbackQueue.reset(startingAt: 1)
    }

    private func handleTranscriptionEvent(_ event: TranscriptionEvent) async {
        guard !suspended else { return }
        if let speechDetected = event.speechDetected, !speechDetected {
            // SpeechDetector signaled brief pause; flush only if it forms a complete phrase without dangling word
            if let clause = segmenter.flushVolatileOnSilence(allowDanglingEnd: false) {
                await dispatchClause(clause)
            }
            return
        }

        guard !event.text.isEmpty else { return }
        pendingSilence?.cancel()
        let now = ContinuousClock.now
        if audioStart == nil {
            let onset = min(event.audioStart ?? now, now)
            audioStart = max(onset, lastBoundary ?? onset)
        }
        let outputs = segmenter.processTranscription(text: event.text, isFinal: event.isFinal, mediaRange: event.mediaRange)
        if event.isFinal && outputs.isEmpty { audioStart = nil }
        for output in outputs {
            switch output {
            case .volatileUpdate(let seqID, let text):
                let displayText: String
                if removeFillerWords {
                    let cleaned = FillerWordFilter.clean(text, languageCode: sourceLanguage.minimalIdentifier)
                    displayText = cleaned.isEmpty ? text : cleaned
                } else {
                    displayText = text
                }
                preview?.cancel()
                if translationProvider is AppleTranslationProvider && displayText.split(separator: " ").count >= 3 {
                    let context = TranslationContext(sourceLanguage: sourceLanguage, targetLanguage: targetLanguage,
                        channel: channel, recentHistory: history.before(seqID), glossary: glossary, tone: tone)
                    let provider = translationProvider
                    let send = onTranscriptEvent
                    preview = Task {
                        do {
                            try await Task.sleep(for: .milliseconds(context.channel == .incoming ? 65 : 160))
                            let result = try await provider.translate(displayText, context: context)
                            try Task.checkCancellation()
                            if context.channel == .incoming {
                                preparedTranslations.append((seqID, displayText, result))
                                if preparedTranslations.count > 4 { preparedTranslations.removeFirst() }
                            }
                            send(TranscriptSegment(sequenceID: seqID, channel: context.channel,
                                sourceLanguage: context.sourceLanguage.minimalIdentifier,
                                targetLanguage: context.targetLanguage.minimalIdentifier, sourceText: displayText,
                                translatedText: result.translatedText, isFinal: false))
                        } catch { /* A provisional result is optional. */ }
                    }
                }
                onTranscriptEvent(
                    TranscriptSegment(
                        sequenceID: seqID,
                        channel: channel,
                        sourceLanguage: sourceLanguage.minimalIdentifier,
                        targetLanguage: targetLanguage.minimalIdentifier,
                        sourceText: displayText,
                        translatedText: "",
                        isFinal: false
                    )
                )
            case .finalizedClause(let clause):
                await dispatchClause(clause)
            }
        }
    }

    private func dispatchClause(_ clause: ClauseWorkItem) async {
        preview?.cancel()
        let ready = ContinuousClock.now
        let onset = audioStart ?? ready - .milliseconds(clause.sttElapsedMs)
        let sttMs = onset.duration(to: ready).millisecondsValue
        audioStart = nil
        lastBoundary = ready
        let seqID = clause.sequenceID
        let effectiveText = removeFillerWords
            ? FillerWordFilter.clean(clause.text, languageCode: sourceLanguage.minimalIdentifier)
            : clause.text

        // Never speak a speculative translation unless its exact source was committed.
        let prepared = preparedTranslations.last { $0.id == seqID && $0.text == effectiveText }?.result
        preparedTranslations.removeAll { $0.id <= seqID }
        if !effectiveText.isEmpty { history.begin(seqID, source: effectiveText, at: ready) }
        // Backpressure preserves speech order. Switch to fast synthesis under load.
        let epoch = revision
        let backlog = inFlightTasks.count >= maxConcurrentClauses
        while inFlightTasks.count >= maxConcurrentClauses {
            do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
        }
        guard epoch == revision, !suspended, !Task.isCancelled else { return }
        guard !effectiveText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            await playbackQueue.markSkipped(sequenceID: seqID)
            return
        }

        onTranscriptEvent(
            TranscriptSegment(
                sequenceID: seqID,
                channel: channel,
                sourceLanguage: sourceLanguage.minimalIdentifier,
                targetLanguage: targetLanguage.minimalIdentifier,
                sourceText: effectiveText,
                translatedText: "…",
                isFinal: true
            )
        )

        let context = TranslationContext(
            sourceLanguage: sourceLanguage,
            targetLanguage: targetLanguage,
            channel: channel,
            recentHistory: history.before(seqID, at: ready),
            glossary: glossary,
            tone: tone,
            removeFillerWords: removeFillerWords
        )

        let queuedSeconds = queuedDurationProvider()
        let catchUp = catchUpController.evaluate(queuedDurationSeconds: queuedSeconds, baseRate: speechRate)
        // Limit combined acceleration with the independent headset tempo control.
        let synthesisRate = channel == .incoming && queuedSeconds > 0.65
            ? min(1.35, speechRate + 0.07) : catchUp.effectiveRateMultiplier
        let profile = voiceProfile
        let tgtLang = targetLanguage
        let srcLang = sourceLanguage
        let fallbackAllowed = autoFallbackToLocal

        let fastVoice = fallbackAllowed && (backlog || catchUp.shouldCompactPending) ? fallbackTTSProvider : nil
        let selectedTTS = fastVoice ?? ttsProvider
        let task = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            var usedFallback = fastVoice != nil
            if usedFallback { self.onFallbackTriggered("Cola de audio larga. Usando voz rápida para recuperar el ritmo.") }
            var translationResult: TranslationResult

            do {
                if let prepared {
                    translationResult = prepared
                } else {
                    translationResult = try await self.translateWithTimeout(
                        provider: self.translationProvider,
                        text: effectiveText,
                        context: context,
                        timeoutSeconds: 6.0
                    )
                }
            } catch {
                if fallbackAllowed, let fb = self.fallbackTranslationProvider {
                    do {
                        let fbRes = try await self.translateWithTimeout(
                            provider: fb,
                            text: effectiveText,
                            context: context,
                            timeoutSeconds: 6.0
                        )
                        translationResult = TranslationResult(
                            sourceText: fbRes.sourceText,
                            translatedText: fbRes.translatedText,
                            latencyMs: fbRes.latencyMs,
                            usedFallback: true,
                            engineUsed: fbRes.engineUsed
                        )
                        usedFallback = true
                        self.onFallbackTriggered("Traducción cambió a modo local por error de red/API.")
                    } catch {
                        await self.playbackQueue.markSkipped(sequenceID: seqID)
                        await self.removeInFlightTask(seqID: seqID)
                        return
                    }
                } else {
                    await self.playbackQueue.markSkipped(sequenceID: seqID)
                    await self.removeInFlightTask(seqID: seqID)
                    return
                }
            }

            if Task.isCancelled {
                await self.playbackQueue.markSkipped(sequenceID: seqID)
                await self.removeInFlightTask(seqID: seqID)
                return
            }

            let translatedText = translationResult.translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !translatedText.isEmpty else {
                await self.playbackQueue.markSkipped(sequenceID: seqID)
                await self.removeInFlightTask(seqID: seqID)
                return
            }

            await self.recordTranslation(seqID, target: translatedText, epoch: epoch)

            // Emit translated text immediately to UI (~40-100ms) instead of waiting for TTS synthesis
            let partialMetrics = LatencyMetrics(
                sttFinalizeMs: sttMs,
                translationMs: translationResult.latencyMs,
                ttsTtfaMs: 0,
                totalEndToEndMs: onset.duration(to: .now).millisecondsValue,
                engineSummary: translationResult.engineUsed,
                usedFallback: usedFallback
            )
            self.onTranscriptEvent(
                TranscriptSegment(
                    sequenceID: seqID,
                    channel: self.channel,
                    sourceLanguage: srcLang.minimalIdentifier,
                    targetLanguage: tgtLang.minimalIdentifier,
                    sourceText: effectiveText,
                    translatedText: translatedText,
                    isFinal: true,
                    metrics: partialMetrics
                )
            )

            let synthRequest = SynthesisRequest(
                sequenceID: seqID,
                text: translatedText,
                language: tgtLang,
                voiceProfile: profile,
                speechRate: synthesisRate,
                styleInstruction: profile.styleInstruction
            )

            let ttsStart = ContinuousClock.now
            var emitted = false
            var engines = [selectedTTS]
            if fallbackAllowed, fastVoice == nil, let fallback = self.fallbackTTSProvider {
                engines.append(fallback)
            }
            for (index, engine) in engines.enumerated() {
                guard !Task.isCancelled else { return }
                if index > 0 {
                    usedFallback = true
                    self.onFallbackTriggered("Síntesis de voz cambió a modo local rápido.")
                }
                do {
                    let stream = engine.synthesize(synthRequest)
                    let limit: Duration = engine.providerID == TTSEngineKind.rvcVoiceConversion.rawValue ? .seconds(10) : .seconds(2)
                    let limited = index == 0 && engines.count > 1
                        ? Self.withFirstAudioDeadline(stream, deadline: limit) : stream
                    for try await chunk in limited {
                        guard !Task.isCancelled else { return }
                        guard case .audioBuffer(let buffer) = chunk, buffer.buffer.frameLength > 0 else { continue }
                        if !emitted {
                            emitted = true
                            let available = ContinuousClock.now
                            let ttfa = ttsStart.duration(to: available).millisecondsValue
                            let queued = self.queuedDurationProvider
                            let tracker = self.latencyTracker
                            let send = self.onTranscriptEvent
                            let channel = self.channel
                            let fallback = usedFallback
                            let result = translationResult
                            await self.playbackQueue.observeFirstEmission(sequenceID: seqID) {
                                let wait = available.duration(to: .now).millisecondsValue + max(0, queued()) * 1000
                                let total = onset.duration(to: available).millisecondsValue + wait
                                let metrics = LatencyMetrics(sttFinalizeMs: sttMs, translationMs: result.latencyMs,
                                    ttsTtfaMs: ttfa, totalEndToEndMs: total,
                                    engineSummary: "\(result.engineUsed) + \(engine.providerID)", usedFallback: fallback, playbackWaitMs: wait)
                                Task { await tracker.record(metrics) }
                                send(TranscriptSegment(sequenceID: seqID, channel: channel,
                                    sourceLanguage: srcLang.minimalIdentifier, targetLanguage: tgtLang.minimalIdentifier,
                                    sourceText: effectiveText, translatedText: translatedText, isFinal: true, metrics: metrics))
                            }
                        }
                        await self.playbackQueue.enqueueChunk(buffer, forSequence: seqID)
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    self.onFallbackTriggered("Error de voz: \(error.localizedDescription)")
                }
                // Never replay a phrase after the first audible chunk.
                if emitted { break }
            }
            guard !Task.isCancelled else { return }
            if emitted {
                await self.playbackQueue.markCompleted(sequenceID: seqID)
            } else {
                await self.playbackQueue.markSkipped(sequenceID: seqID)
            }
            await self.removeInFlightTask(seqID: seqID)
        }

        inFlightTasks[seqID] = task
    }

    static func withFirstAudioDeadline(
        _ source: AsyncThrowingStream<SynthesisChunk, Error>,
        deadline: Duration
    ) -> AsyncThrowingStream<SynthesisChunk, Error> {
        AsyncThrowingStream { output in
            let timer = Task {
                do { try await Task.sleep(for: deadline) } catch { return }
                output.finish(throwing: ProviderError.synthesisFailed("Tiempo de espera del primer audio agotado"))
            }
            let pump = Task {
                defer { timer.cancel() }
                do {
                    for try await chunk in source {
                        if case .audioBuffer(let buffer) = chunk, buffer.buffer.frameLength > 0 { timer.cancel() }
                        if case .terminated = output.yield(chunk) { return }
                    }
                    output.finish()
                } catch { output.finish(throwing: error) }
            }
            output.onTermination = { _ in timer.cancel(); pump.cancel() }
        }
    }

    private func translateWithTimeout(
        provider: any TranslationProvider,
        text: String,
        context: TranslationContext,
        timeoutSeconds: Double
    ) async throws -> TranslationResult {
        try await withThrowingTaskGroup(of: TranslationResult.self) { group in
            group.addTask {
                try await provider.translate(text, context: context)
            }
            group.addTask {
                try await Task.sleep(for: .milliseconds(Int(timeoutSeconds * 1000)))
                throw ProviderError.translationFailed("Timeout tras \(Int(timeoutSeconds))s en \(provider.providerID)")
            }
            guard let first = try await group.next() else {
                throw ProviderError.translationFailed("Timeout tras \(Int(timeoutSeconds))s en \(provider.providerID)")
            }
            group.cancelAll()
            return first
        }
    }

    private func recordTranslation(_ id: UInt64, target: String, epoch: UInt64) {
        guard epoch == revision else { return }
        history.finish(id, target: target)
    }

    private func removeInFlightTask(seqID: UInt64) {
        inFlightTasks.removeValue(forKey: seqID)
    }

    private func handleStreamError(_ error: Error) async {
        onFallbackTriggered("Error en STT (\(channel.displayName)): \(error.localizedDescription)")
    }

    private static func prepareTTSWithTimeout(
        provider: any VoiceSynthesisProvider,
        profile: VoiceProfile,
        language: Locale.Language,
        timeoutSeconds: Double
    ) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                try? await provider.prepare(profile: profile, language: language)
            }
            group.addTask {
                try? await Task.sleep(for: .milliseconds(Int(timeoutSeconds * 1000)))
            }
            _ = await group.next()
            group.cancelAll()
        }
    }
}

extension Duration {
    var millisecondsValue: Double {
        Double(components.seconds) * 1000 + Double(components.attoseconds) / 1e15
    }
}
