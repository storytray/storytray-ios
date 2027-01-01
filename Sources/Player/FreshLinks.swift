import Foundation

/// Picture and video links can stop working after some hours. This is what the lists and the player need to
/// put new ones in their place. It reads nothing out of a link.
enum FreshLinks {
    /// A list loaded this long ago is asked for again.
    static let staleAfter: TimeInterval = 6 * 60 * 60
    /// How often an app in front looks at the age of its lists.
    static let checkEvery: TimeInterval = 10 * 60

    /// What names a file: its address without the signature (`?e=…&s=…`). Any other query is part of the
    /// name, so two pictures that differ only there stay two pictures.
    static func file(_ url: URL) -> String {
        let text = url.absoluteString
        guard let mark = text.firstIndex(of: "?") else { return text }
        let query = text[text.index(after: mark)...].prefix { $0 != "#" }
        let names = Set(query.split(separator: "&").map { $0.prefix { $0 != "=" } })
        return names.contains("e") && names.contains("s") ? String(text[..<mark]) : text
    }

    static func sameFile(_ a: URL, _ b: URL) -> Bool { file(a) == file(b) }

    /// The picture of a story's circle, or nil when it has none.
    static func ringURL(_ story: Story) -> URL? {
        story.posterURL ?? (story.kind == .image ? story.mediaURL : nil)
    }

    /// The same part in a story of another list: by its id. A story without parts has no part id, so where one
    /// of the two has none, the same file counts.
    static func find(_ part: StoryPart, in story: Story) -> StoryPart? {
        let list = story.shownParts
        if let found = list.first(where: { $0.id == part.id }) { return found }
        guard part.id.isEmpty || list[0].id.isEmpty else { return nil }
        return list.first { sameFile($0.mediaURL, part.mediaURL) }
    }

    /// `shown` with the links of `fresh`: the same stories and parts in the same order, with their texts.
    /// Only the pictures and videos come from the new list.
    static func merge(_ shown: [Story], with fresh: [Story]) -> [Story] {
        let new = Dictionary(fresh.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return shown.map { old in
            guard let other = new[old.id] else { return old }
            var story = old
            if old.parts.isEmpty {
                guard let part = find(old.shownParts[0], in: other) else { return old }
                story.kind = part.kind
                story.mediaURL = part.mediaURL
                story.posterURL = part.posterURL
                story.width = part.width
                story.height = part.height
                story.sizeBytes = part.sizeBytes
                story.durationSeconds = part.durationSeconds
                return story
            }
            story.kind = other.kind
            story.mediaURL = other.mediaURL
            story.posterURL = other.posterURL
            story.width = other.width
            story.height = other.height
            story.sizeBytes = other.sizeBytes
            story.durationSeconds = other.durationSeconds
            story.parts = old.parts.map { part in
                guard let found = find(part, in: other) else { return part }
                var copy = part
                copy.kind = found.kind
                copy.mediaURL = found.mediaURL
                copy.posterURL = found.posterURL
                copy.width = found.width
                copy.height = found.height
                copy.sizeBytes = found.sizeBytes
                copy.durationSeconds = found.durationSeconds
                return copy
            }
            return story
        }
    }
}
