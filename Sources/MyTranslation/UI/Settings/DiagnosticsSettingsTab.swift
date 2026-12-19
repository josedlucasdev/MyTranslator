import MyTranslationCore
import SwiftUI

struct DiagnosticsSettingsTab: View {
    @Bindable var coordinator: AppCoordinator
    @State private var exportNotice: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                statCard(title: "Última latencia", value: coordinator.latestLatencyMs.map { "\(Int($0)) ms" } ?? "—")
                statCard(title: "Latencia P50", value: coordinator.p50LatencyMs.map { "\(Int($0)) ms" } ?? "—")
                statCard(title: "Frases sesión", value: "\(coordinator.transcripts.filter(\.isFinal).count)")
                Spacer()
                Button("Reiniciar Audio") {
                    Task { await coordinator.restartAudioSubsystem() }
                }
                Button("Exportar Transcripción") {
                    exportMarkdown()
                }
                Button("Exportar Diagnóstico JSON") {
                    exportJSON()
                }
            }

            Text(String(format: "Audífonos · %.2f s en cola · ajuste de reproducción %.2f×", coordinator.headsetQueueSeconds, coordinator.headsetTempo))
                .font(.caption.monospacedDigit())
            if let exportNotice {
                Text(exportNotice)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Text("Latencia estimada desde el inicio de voz hasta el primer audio, incluida la cola. Excluye el retardo físico del dispositivo.")
                .font(.caption).foregroundStyle(.secondary)
            GroupBox("Latencias Recientes por Frase") {
                List(Array(coordinator.recentLatencies.enumerated().reversed()), id: \.offset) { _, m in
                    HStack {
                        Text(m.engineSummary)
                            .font(.caption.monospaced())
                        if m.usedFallback {
                            Text("FALLBACK").font(.caption2.bold()).foregroundStyle(.orange)
                        }
                        Spacer()
                        VStack(alignment: .trailing) {
                            Text("Escucha \(Int(m.sttFinalizeMs)) · Proceso \(Int(m.processingMs)) · Cola \(Int(m.playbackWaitMs ?? 0)) · Total \(Int(m.totalEndToEndMs)) ms")
                            Text("Traducción \(Int(m.translationMs)) ms · Primer audio \(Int(m.ttsTtfaMs)) ms")
                                .foregroundStyle(.secondary)
                        }
                        .font(.caption.monospacedDigit())
                    }
                }
                .frame(minHeight: 140)
            }

            GroupBox("Registro del Sistema") {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(coordinator.recentLogs.reversed(), id: \.self) { line in
                            Text(line)
                                .font(.caption2.monospaced())
                                .textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 110)
            }
        }
        .padding()
    }

    private func statCard(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.title3.monospacedDigit().bold())
        }
        .padding(8)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }

    private func exportMarkdown() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "MyTranslation-Transcript.md"
        if panel.runModal() == .OK, let url = panel.url {
            let content = coordinator.exportTranscriptMarkdown()
            try? content.write(to: url, atomically: true, encoding: .utf8)
            exportNotice = "Transcripción exportada a \(url.lastPathComponent)."
        }
    }

    private func exportJSON() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "MyTranslation-Diagnostics.json"
        if panel.runModal() == .OK, let url = panel.url, let data = coordinator.buildDiagnosticsJSON() {
            try? data.write(to: url, options: .atomic)
            exportNotice = "Diagnóstico exportado a \(url.lastPathComponent)."
        }
    }
}
