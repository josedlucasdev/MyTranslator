import AVFAudio
import Foundation

public final class VoiceSampleValidator: Sendable {
    public static let maxAllowedFileSizeBytes = 10 * 1024 * 1024 // 10 MB
    public static let supportedExtensions: Set<String> = ["wav", "mp3", "m4a", "opus", "webm"]

    public init() {}

    public func validate(fileURL: URL) -> VoiceValidationReport {
        let ext = fileURL.pathExtension.lowercased()
        let mime = mimeType(forExtension: ext)

        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return rejectedReport(mime: mime, reason: "El archivo seleccionado no existe.")
        }

        let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        let fileSize = (attrs?[.size] as? NSNumber)?.intValue ?? 0

        guard Self.supportedExtensions.contains(ext) else {
            return rejectedReport(
                mime: mime,
                fileSize: fileSize,
                reason: "Formato .\(ext) no soportado. Usa .wav, .mp3, .m4a, .opus o .webm."
            )
        }

        guard fileSize > 0 else {
            return rejectedReport(mime: mime, fileSize: 0, reason: "El archivo está vacío.")
        }

        guard fileSize <= Self.maxAllowedFileSizeBytes else {
            return rejectedReport(
                mime: mime,
                fileSize: fileSize,
                reason: "El archivo supera el límite de 10 MB para voz clonada (\(String(format: "%.1f", Double(fileSize) / 1_048_576.0)) MB)."
            )
        }

        var warnings: [String] = []
        if fileSize > 8 * 1024 * 1024 {
            warnings.append("El archivo pesa más de 8 MB; considera recortarlo a 8–15 segundos para menor latencia.")
        }

        // For webm/opus where AVAudioFile might not open natively on all systems, fall back gracefully
        do {
            let audioFile = try AVAudioFile(forReading: fileURL)
            let sampleRate = audioFile.fileFormat.sampleRate
            let channels = Int(audioFile.fileFormat.channelCount)
            let totalFrames = audioFile.length
            let duration = sampleRate > 0 ? Double(totalFrames) / sampleRate : 0

            if duration < 2.0 {
                return VoiceValidationReport(
                    isValid: false,
                    durationSeconds: duration,
                    sampleRate: sampleRate,
                    channels: channels,
                    fileSizeBytes: fileSize,
                    rmsDb: -90,
                    peakAmplitude: 0,
                    clippingRatio: 0,
                    mimeType: mime,
                    warnings: [],
                    rejectionReason: "La muestra dura menos de 2 segundos (\(String(format: "%.1f", duration)) s). Graba entre 5 y 15 segundos de voz clara."
                )
            }

            if duration > 30.0 {
                warnings.append("La muestra dura \(String(format: "%.1f", duration)) s; se recomienda entre 5 y 20 s para máxima velocidad.")
            }

            let stats = analyzeEnergy(audioFile: audioFile)
            if stats.rmsDb < -45.0 {
                warnings.append("El volumen de la grabación es muy bajo (\(Int(stats.rmsDb)) dBFS). Acércate más al micrófono si notas poca fidelidad.")
            }
            if stats.clippingRatio > 0.01 {
                warnings.append("Se detectó saturación (clipping) en el audio de referencia.")
            }

            return VoiceValidationReport(
                isValid: true,
                durationSeconds: duration,
                sampleRate: sampleRate,
                channels: channels,
                fileSizeBytes: fileSize,
                rmsDb: stats.rmsDb,
                peakAmplitude: stats.peak,
                clippingRatio: stats.clippingRatio,
                mimeType: mime,
                warnings: warnings,
                rejectionReason: nil
            )
        } catch {
            if ext == "opus" || ext == "webm" {
                warnings.append("Validación de forma de onda omitida para .\(ext); el archivo cumple formato y tamaño.")
                return VoiceValidationReport(
                    isValid: true,
                    durationSeconds: 0,
                    sampleRate: 0,
                    channels: 1,
                    fileSizeBytes: fileSize,
                    rmsDb: -18,
                    peakAmplitude: 0.7,
                    clippingRatio: 0,
                    mimeType: mime,
                    warnings: warnings,
                    rejectionReason: nil
                )
            }
            return rejectedReport(
                mime: mime,
                fileSize: fileSize,
                reason: "No se pudo leer el archivo de audio: \(error.localizedDescription)"
            )
        }
    }

    private func analyzeEnergy(audioFile: AVAudioFile) -> (rmsDb: Float, peak: Float, clippingRatio: Float) {
        let format = audioFile.processingFormat
        let chunkFrames: AVAudioFrameCount = 8192
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunkFrames) else {
            return (-20, 0.5, 0)
        }

        audioFile.framePosition = 0
        var sumSq: Double = 0
        var totalSamples = 0
        var peak: Float = 0
        var clippedSamples = 0

        while audioFile.framePosition < audioFile.length {
            do {
                try audioFile.read(into: buffer)
                let frames = Int(buffer.frameLength)
                guard frames > 0, let floatData = buffer.floatChannelData else { break }
                let channels = Int(format.channelCount)
                for c in 0..<channels {
                    let ptr = floatData[c]
                    for f in 0..<frames {
                        let s = abs(ptr[f])
                        sumSq += Double(s * s)
                        if s > peak { peak = s }
                        if s >= 0.99 { clippedSamples += 1 }
                    }
                    totalSamples += frames
                }
            } catch {
                break
            }
        }

        let rms = totalSamples > 0 ? Float(sqrt(sumSq / Double(totalSamples))) : 0
        let rmsDb = rms > 1e-6 ? 20.0 * log10(rms) : -90.0
        let clipRatio = totalSamples > 0 ? Float(clippedSamples) / Float(totalSamples) : 0
        return (rmsDb, peak, clipRatio)
    }

    private func rejectedReport(mime: String, fileSize: Int = 0, reason: String) -> VoiceValidationReport {
        VoiceValidationReport(
            isValid: false,
            durationSeconds: 0,
            sampleRate: 0,
            channels: 0,
            fileSizeBytes: fileSize,
            rmsDb: -90,
            peakAmplitude: 0,
            clippingRatio: 0,
            mimeType: mime,
            warnings: [],
            rejectionReason: reason
        )
    }

    private func mimeType(forExtension ext: String) -> String {
        switch ext {
        case "wav": return "audio/wav"
        case "mp3": return "audio/mpeg"
        case "m4a": return "audio/mp4"
        case "opus": return "audio/opus"
        case "webm": return "audio/webm"
        default: return "audio/wav"
        }
    }
}
