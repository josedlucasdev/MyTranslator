import AVFAudio
import CoreMedia
import Foundation
@preconcurrency import Speech

public actor AppleSpeechAnalyzerProvider: SpeechToTextProvider {
    public nonisolated let providerID = "apple.speechanalyzer"

    private var analyzer: SpeechAnalyzer?
    private var transcriber: SpeechTranscriber?
    private var detector: SpeechDetector?
    private var inputContinuation: AsyncStream<AnalyzerInput>.Continuation?
    private var timelineOrigin: ContinuousClock.Instant?
    private var feedTask: Task<Void, Never>?
    private var resultsTask: Task<Void, Never>?
    private var detectorTask: Task<Void, Never>?

    private let sensitivityLevel: SpeechDetector.SensitivityLevel

    public init(sensitivity: VADSensitivity = .medium) {
        switch sensitivity {
        case .low: self.sensitivityLevel = .low
        case .medium: self.sensitivityLevel = .medium
        case .high: self.sensitivityLevel = .high
        }
    }

    static func recognitionLocale(for requested: Locale) async -> Locale? {
        // Bare language tags can resolve to a different dialect on each launch.
        let code = requested.language.languageCode?.identifier
        let preferred = requested.region == nil && (code == "es" || code == "en")
            ? Locale(identifier: code == "es" ? "es-US" : "en-US") : requested
        return await SpeechTranscriber.supportedLocale(equivalentTo: preferred)
    }

    public static func ensureLanguageAssets(
        for locale: Locale,
        progressHandler: (@Sendable (Double) -> Void)? = nil
    ) async throws {
        guard let supportedLocale = await recognitionLocale(for: locale) else {
            throw ProviderError.unsupportedLanguage(locale.identifier)
        }
        let module = SpeechTranscriber(locale: supportedLocale, preset: .progressiveTranscription)
        let status = await AssetInventory.status(forModules: [module])
        if status == .installed {
            progressHandler?(1.0)
            return
        }
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            let observer = Task {
                while !Task.isCancelled && !request.progress.isFinished {
                    progressHandler?(request.progress.fractionCompleted)
                    try? await Task.sleep(for: .milliseconds(200))
                }
            }
            defer { observer.cancel() }
            try await request.downloadAndInstall()
            progressHandler?(1.0)
        }
    }

    public static func assetStatus(for locale: Locale) async -> AssetInventory.Status {
        guard let supportedLocale = await recognitionLocale(for: locale) else {
            return .unsupported
        }
        let module = SpeechTranscriber(locale: supportedLocale, preset: .progressiveTranscription)
        return await AssetInventory.status(forModules: [module])
    }

    public func prepare(language: Locale.Language) async throws {
        let locale = Locale(identifier: language.minimalIdentifier)
        try await Self.ensureLanguageAssets(for: locale)
    }

    public nonisolated func startStream(
        audioStream: AsyncStream<SendableAudioBuffer>,
        channel: PipelineChannel,
        language: Locale.Language
    ) -> AsyncThrowingStream<TranscriptionEvent, Error> {
        AsyncThrowingStream { continuation in
            let runner = Task {
                do {
                    try await self.runAnalysis(
                        audioStream: audioStream,
                        channel: channel,
                        language: language,
                        continuation: continuation
                    )
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                runner.cancel()
                Task {
                    await self.stop()
                }
            }
        }
    }

    private func runAnalysis(
        audioStream: AsyncStream<SendableAudioBuffer>,
        channel: PipelineChannel,
        language: Locale.Language,
        continuation: AsyncThrowingStream<TranscriptionEvent, Error>.Continuation
    ) async throws {
        await stop()

        let requestedLocale = Locale(identifier: language.minimalIdentifier)
        guard let supportedLocale = await Self.recognitionLocale(for: requestedLocale) else {
            throw ProviderError.unsupportedLanguage(language.minimalIdentifier)
        }

        let transcriber = SpeechTranscriber(
            locale: supportedLocale,
            transcriptionOptions: [.etiquetteReplacements],
            reportingOptions: [.volatileResults, .fastResults],
            attributeOptions: [.audioTimeRange, .transcriptionConfidence]
        )
        let detector = SpeechDetector(
            detectionOptions: .init(sensitivityLevel: sensitivityLevel),
            reportResults: true
        )

        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }

        guard let targetFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber, detector]) else {
            throw ProviderError.assetsNotInstalled("No hay un formato de audio compatible para SpeechAnalyzer.")
        }

        let (analyzerStream, analyzerContinuation) = AsyncStream<AnalyzerInput>.makeStream(
            bufferingPolicy: .bufferingNewest(64)
        )

        let options = SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .whileInUse)
        let analyzer = SpeechAnalyzer(modules: [transcriber, detector], options: options)

        self.analyzer = analyzer
        self.transcriber = transcriber
        self.detector = detector
        self.inputContinuation = analyzerContinuation

        try await analyzer.prepareToAnalyze(in: targetFormat)
        try await analyzer.start(inputSequence: analyzerStream)

        let resampler = AudioResampler(targetFormat: targetFormat)
        timelineOrigin = nil
        self.feedTask = Task {
            var suppliedSeconds = 0.0
            for await sendable in audioStream {
                if Task.isCancelled { break }
                let mono = AudioResampler.downmixToMono(sendable.buffer) ?? sendable.buffer
                if let converted = resampler.convert(mono) {
                    // Re-anchor the media clock after push-to-talk gaps.
                    timelineOrigin = sendable.capturedAt - .seconds(suppliedSeconds)
                    suppliedSeconds += Double(converted.frameLength) / converted.format.sampleRate
                    analyzerContinuation.yield(AnalyzerInput(buffer: converted))
                }
            }
            analyzerContinuation.finish()
            // A finite source may end without a silence callback. Drain its last words.
            guard !Task.isCancelled else { return }
            do { try await analyzer.finalizeAndFinishThroughEndOfInput() }
            catch {
                if !Task.isCancelled { continuation.finish(throwing: error) }
            }
        }

        self.detectorTask = Task {
            do {
                for try await detResult in detector.results {
                    if Task.isCancelled { break }
                    continuation.yield(
                        TranscriptionEvent(
                            channel: channel,
                            text: "",
                            isFinal: false,
                            speechDetected: detResult.speechDetected
                        )
                    )
                }
            } catch {
                // SpeechDetector stopping on cancel is expected
            }
        }

        self.resultsTask = Task {
            do {
                for try await result in transcriber.results {
                    if Task.isCancelled { break }
                    let start = result.range.start.seconds
                    let end = result.range.end.seconds
                    let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { continue }
                    continuation.yield(
                        TranscriptionEvent(
                            channel: channel,
                            text: text,
                            isFinal: result.isFinal,
                            audioStart: start.isFinite ? timelineOrigin.map { $0 + .seconds(start) } : nil,
                            mediaRange: start.isFinite && end.isFinite && end > start ? start..<end : nil
                        )
                    )
                }
                continuation.finish()
            } catch is CancellationError {
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }

        await resultsTask?.value
    }

    public func finalizeCurrentUtterance() async {
        // Intentional no-op: calling `analyzer.finalize(through: nil)` ends the active SpeechAnalyzer stream
        // on short pauses. ClauseSegmenter.flushVolatileOnSilence() commits pending volatile text safely.
    }

    public func stop() async {
        feedTask?.cancel()
        resultsTask?.cancel()
        detectorTask?.cancel()
        feedTask = nil
        resultsTask = nil
        detectorTask = nil

        inputContinuation?.finish()
        inputContinuation = nil

        if let analyzer {
            await analyzer.cancelAndFinishNow()
        }
        analyzer = nil
        transcriber = nil
        detector = nil
    }
}
