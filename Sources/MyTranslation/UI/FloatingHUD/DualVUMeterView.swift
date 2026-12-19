import SwiftUI

struct DualVUMeterView: View {
    let micDb: Float
    let callDb: Float

    var body: some View {
        HStack(spacing: 10) {
            meterRow(label: "Mic", db: micDb, tint: .green)
            meterRow(label: "Llamada", db: callDb, tint: .blue)
        }
        .fixedSize()
    }

    private func meterRow(label: String, db: Float, tint: Color) -> some View {
        let normalized = normalizedLevel(db)
        return HStack(spacing: 4) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(.quaternary)
                    Capsule()
                        .fill(normalized > 0.85 ? .red : tint)
                        .frame(width: max(2, geo.size.width * normalized))
                }
            }
            .frame(width: 54, height: 6)
        }
    }

    private func normalizedLevel(_ db: Float) -> CGFloat {
        let clamped = min(max(db, -60.0), 0.0)
        return CGFloat((clamped + 60.0) / 60.0)
    }
}
