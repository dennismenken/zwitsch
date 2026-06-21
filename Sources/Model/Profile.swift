import Foundation

/// A named CLAUDE.md profile.
///
/// `Profile` is metadata only. The literal Markdown content of a profile is
/// stored separately on disk (`profiles/<uuid>/current.md`) and treated as the
/// single source of truth; this type never carries the content itself.
struct Profile: Identifiable, Sendable, Codable, Hashable {
    let id: UUID
    var name: String
    var createdAt: Date
    var updatedAt: Date

    init(id: UUID = UUID(), name: String, createdAt: Date = Date(), updatedAt: Date = Date()) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}
