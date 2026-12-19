import Foundation

public struct GlossaryEntry: Codable, Identifiable, Equatable, Hashable, Sendable {
    public let id: UUID
    public var term: String
    public var preferredTranslation: String
    public var caseSensitive: Bool

    public init(
        id: UUID = UUID(),
        term: String,
        preferredTranslation: String,
        caseSensitive: Bool = false
    ) {
        self.id = id
        self.term = term
        self.preferredTranslation = preferredTranslation
        self.caseSensitive = caseSensitive
    }

    public var isDoNotTranslate: Bool {
        term.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ==
            preferredTranslation.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
