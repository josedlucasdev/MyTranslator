import MyTranslationCore
import SwiftUI

struct SubtitleStreamView: View {
    let transcripts: [TranscriptSegment]
    let volatileOutgoing: String
    let volatileIncoming: String
    let userLanguage: String
    let remoteLanguage: String

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if transcripts.isEmpty && volatileOutgoing.isEmpty && volatileIncoming.isEmpty {
                        VStack(spacing: 6) {
                            Image(systemName: "waveform.and.mic")
                                .font(.title2)
                                .foregroundStyle(.secondary)
                            Text("Listo para traducir en vivo (\(userLanguage.uppercased()) ↔ \(remoteLanguage.uppercased()))")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            Text("Habla por tu headset o espera audio de la llamada.")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                    } else {
                        ForEach(transcripts) { seg in
                            segmentCard(seg)
                                .id(seg.id)
                        }

                        if !volatileOutgoing.isEmpty {
                            volatileCard(
                                title: "Tú (\(userLanguage.uppercased()))",
                                text: volatileOutgoing,
                                accent: .teal
                            )
                            .id("volatile-out")
                        }

                        if !volatileIncoming.isEmpty {
                            volatileCard(
                                title: "Llamada (\(remoteLanguage.uppercased()))",
                                text: volatileIncoming,
                                accent: .indigo
                            )
                            .id("volatile-in")
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }
            .onChange(of: transcripts.count) { _, _ in
                if let lastID = transcripts.last?.id {
                    withAnimation(.easeOut(duration: 0.15)) {
                        proxy.scrollTo(lastID, anchor: .bottom)
                    }
                }
            }
            .onChange(of: transcripts.last?.translatedText) { _, _ in
                if let lastID = transcripts.last?.id {
                    withAnimation(.easeOut(duration: 0.12)) {
                        proxy.scrollTo(lastID, anchor: .bottom)
                    }
                }
            }
            .onChange(of: volatileIncoming) { _, newValue in
                if !newValue.isEmpty {
                    proxy.scrollTo("volatile-in", anchor: .bottom)
                }
            }
        }
        .background(.background.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
    }

    private func segmentCard(_ seg: TranscriptSegment) -> some View {
        let isOutgoing = seg.channel == .outgoing
        let accent: Color = isOutgoing ? .teal : .indigo
        let badge = isOutgoing ? "Tú" : "Llamada"

        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text("\(badge) · \(seg.sourceLanguage.uppercased()) → \(seg.targetLanguage.uppercased())")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(accent)
                Spacer()
                if let metrics = seg.metrics {
                    if let wait = metrics.playbackWaitMs {
                        Text(String(format: "%.2f s total", metrics.totalEndToEndMs / 1000))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .help("Escucha y corte: \(Int(metrics.sttFinalizeMs)) ms · Procesamiento: \(Int(metrics.processingMs)) ms · Cola: \(Int(wait)) ms")
                    } else {
                        Text("Preparando voz…").font(.caption2).foregroundStyle(.secondary)
                    }
                    if metrics.usedFallback {
                        Image(systemName: "bolt.slash.fill")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                            .help("Fallback local aplicado")
                    }
                }
            }

            Text(seg.sourceText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)

            if !seg.translatedText.isEmpty {
                Text(seg.translatedText)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
    }

    private func volatileCard(title: String, text: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(title) · escuchando...")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(accent.opacity(0.8))
            Text(text)
                .font(.callout.italic())
                .foregroundStyle(.secondary)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(accent.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
    }
}
