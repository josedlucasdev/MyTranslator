import Foundation

public struct MiMoSSEEvent: Equatable, Sendable {
    public let textDelta: String?
    public let audioBase64Delta: String?
    public let audioFormat: String?
    public let isDone: Bool

    public init(
        textDelta: String? = nil,
        audioBase64Delta: String? = nil,
        audioFormat: String? = nil,
        isDone: Bool = false
    ) {
        self.textDelta = textDelta
        self.audioBase64Delta = audioBase64Delta
        self.audioFormat = audioFormat
        self.isDone = isDone
    }
}

public enum MiMoSSEParser {
    /// Parses a single `data: ...` SSE line from OpenAI-compatible / Xiaomi MiMo endpoints.
    public static func parseLine(_ line: String) -> MiMoSSEEvent? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("data:") else { return nil }
        let payload = trimmed.dropFirst(5).trimmingCharacters(in: .whitespacesAndNewlines)
        if payload == "[DONE]" {
            return MiMoSSEEvent(isDone: true)
        }
        guard let data = payload.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let first = choices.first else {
            return nil
        }

        let delta = first["delta"] as? [String: Any]
        let message = first["message"] as? [String: Any]

        let textDelta = (delta?["content"] as? String) ?? (message?["content"] as? String)
        let audioObj = (delta?["audio"] as? [String: Any]) ?? (message?["audio"] as? [String: Any])
        let audioData = audioObj?["data"] as? String
        let audioFormat = audioObj?["format"] as? String

        if textDelta == nil && audioData == nil {
            return nil
        }

        return MiMoSSEEvent(
            textDelta: textDelta,
            audioBase64Delta: audioData,
            audioFormat: audioFormat,
            isDone: false
        )
    }
}
