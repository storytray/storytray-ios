import Foundation

/// One picture or video of a story that has several.
public struct StoryPart: Identifiable, Equatable, Sendable {
    public var id: String
    public var kind: Story.Kind
    public var mediaURL: URL
    public var posterURL: URL?
    public var width: Int?
    public var height: Int?
    public var sizeBytes: Int?
    /// Pictures: how long to show it. Videos: the clip length.
    public var durationSeconds: Double?
    public var deepLink: String?
    /// Text for the link button; nil means use your own default.
    public var ctaText: String?

    public init(id: String, kind: Story.Kind = .image, mediaURL: URL, posterURL: URL? = nil, width: Int? = nil,
                height: Int? = nil, sizeBytes: Int? = nil, durationSeconds: Double? = nil, deepLink: String? = nil,
                ctaText: String? = nil) {
        self.id = id
        self.kind = kind
        self.mediaURL = mediaURL
        self.posterURL = posterURL
        self.width = width
        self.height = height
        self.sizeBytes = sizeBytes
        self.durationSeconds = durationSeconds
        self.deepLink = deepLink
        self.ctaText = ctaText
    }

    /// The web link that gets a button, as `Story.linkURL`.
    public var linkURL: URL? { AddressRules.linkURL(deepLink) }

    static func isUsableID(_ id: String) -> Bool { !id.isEmpty && id.utf16.count <= 128 }

    /// The id, kind, media and link of a story or of one of its parts, or nil if it cannot be shown.
    init?(json: Any, linkSchemes: [String]) {
        guard let o = json as? [String: Any],
              let id = o["id"] as? String, Self.isUsableID(id),
              let kind = (o["kind"] as? String).flatMap(Story.Kind.init(rawValue:)),
              let media = AddressRules.mediaURL(o["mediaUrl"])
        else { return nil }
        let link = o["deepLink"] as? String
        self.init(
            id: id,
            kind: kind,
            mediaURL: media,
            posterURL: AddressRules.mediaURL(o["posterUrl"]),
            width: Story.whole(o["width"]),
            height: Story.whole(o["height"]),
            sizeBytes: Story.whole(o["sizeBytes"]),
            durationSeconds: Story.number(o["durationSeconds"]),
            deepLink: AddressRules.buttonURL(link, schemes: linkSchemes) == nil ? nil : link,
            ctaText: (o["ctaText"] as? String).map { Story.cut($0, to: Story.maxButtonText) }
        )
    }
}

/// So that the story type is `Story`, and also `StoryTray.Story` in an app that has a `Story` of its own.
public typealias Story = StoryTray.Story

extension StoryTray {
    /// One story, as `GET /api/v1/stories` returns it.
    public struct Story: Identifiable, Equatable, Sendable {
        public enum Kind: String, Sendable { case image, video }

        public var id: String
        public var title: String
        public var kind: Kind
        public var mediaURL: URL
        public var posterURL: URL?
        public var width: Int?
        public var height: Int?
        public var sizeBytes: Int?
        /// Pictures: how long to show it. Videos: the clip length.
        public var durationSeconds: Double?
        public var deepLink: String?
        /// Text for the link button; nil means use your own default.
        public var ctaText: String?
        public var startsAt: String?
        public var endsAt: String?
        public var sortOrder: Int
        public var updatedAt: String
        /// Only present when a viewer id was sent.
        public var seen: Bool?
        public var seenAt: String?
        /// The pictures and videos of a story that has several, shown one after another in this order. Empty: the
        /// story's own `mediaURL` and link are all there is. The player shows at most 30.
        public var parts: [StoryPart]

        public init(id: String, title: String = "", kind: Kind = .image, mediaURL: URL, posterURL: URL? = nil,
                    width: Int? = nil, height: Int? = nil, sizeBytes: Int? = nil, durationSeconds: Double? = nil,
                    deepLink: String? = nil, ctaText: String? = nil, startsAt: String? = nil, endsAt: String? = nil,
                    sortOrder: Int = 0, updatedAt: String = "", seen: Bool? = nil, seenAt: String? = nil,
                    parts: [StoryPart] = []) {
            self.id = id
            self.title = title
            self.kind = kind
            self.mediaURL = mediaURL
            self.posterURL = posterURL
            self.width = width
            self.height = height
            self.sizeBytes = sizeBytes
            self.durationSeconds = durationSeconds
            self.deepLink = deepLink
            self.ctaText = ctaText
            self.startsAt = startsAt
            self.endsAt = endsAt
            self.sortOrder = sortOrder
            self.updatedAt = updatedAt
            self.seen = seen
            self.seenAt = seenAt
            self.parts = parts
        }

        /// Longer texts from the server are cut before they are shown.
        static let maxTitle = 200
        static let maxButtonText = 80
        /// More parts than this are not kept for one story.
        static let maxParts = 30

        /// At most `limit` UTF-16 units, the way the server counts. A character is never cut in half.
        static func cut(_ text: String, to limit: Int) -> String {
            guard text.utf16.count > limit else { return text }
            var out = String.UnicodeScalarView()
            var used = 0
            for scalar in text.unicodeScalars {
                used += UTF16.width(scalar)
                if used > limit { break }
                out.append(scalar)
            }
            return String(out)
        }

        /// The web link: http or https with a website name and nothing before an `@`. It is nil for a link into
        /// your app (the `linkSchemes` given to `StoryTray.initialize`); read `deepLink` for that.
        public var linkURL: URL? { AddressRules.linkURL(deepLink) }

        /// What the story shows, one after another: its parts, or the story itself as the only one (with an empty
        /// id). A list the app made itself is checked too.
        var shownParts: [StoryPart] {
            var ids = Set<String>()
            var kept: [StoryPart] = []
            for part in parts where kept.count < Self.maxParts {
                if StoryPart.isUsableID(part.id), ids.insert(part.id).inserted { kept.append(part) }
            }
            if !kept.isEmpty { return kept }
            return [StoryPart(id: "", kind: kind, mediaURL: mediaURL, posterURL: posterURL, width: width,
                              height: height, sizeBytes: sizeBytes, durationSeconds: durationSeconds,
                              deepLink: deepLink, ctaText: ctaText)]
        }

        /// The same story with the link of the part on screen.
        func withLink(of part: StoryPart) -> Story {
            var copy = self
            copy.deepLink = part.deepLink
            copy.ctaText = part.ctaText
            return copy
        }

        static func number(_ value: Any?) -> Double? {
            if let n = value as? NSNumber { return n.doubleValue }
            return (value as? String).flatMap(Double.init)
        }

        static func whole(_ value: Any?) -> Int? {
            number(value).flatMap { $0.isFinite && abs($0) < 1e15 ? Int($0) : nil }
        }

        /// Reads one entry of the story list. An entry the player cannot use gives nil; it never fails the whole list.
        init?(json: Any, linkSchemes: [String] = []) {
            guard let o = json as? [String: Any], let own = StoryPart(json: o, linkSchemes: linkSchemes)
            else { return nil }
            // An entry that cannot be shown, or repeats an id, is left out.
            var ids = Set<String>()
            var parts: [StoryPart] = []
            for entry in o["parts"] as? [Any] ?? [] where parts.count < Story.maxParts {
                if let part = StoryPart(json: entry, linkSchemes: linkSchemes), ids.insert(part.id).inserted {
                    parts.append(part)
                }
            }
            self.init(
                id: own.id,
                title: Story.cut(o["title"] as? String ?? "", to: Story.maxTitle),
                kind: own.kind,
                mediaURL: own.mediaURL,
                posterURL: own.posterURL,
                width: own.width,
                height: own.height,
                sizeBytes: own.sizeBytes,
                durationSeconds: own.durationSeconds,
                deepLink: own.deepLink,
                ctaText: own.ctaText,
                startsAt: o["startsAt"] as? String,
                endsAt: o["endsAt"] as? String,
                sortOrder: Story.whole(o["sortOrder"]) ?? 0,
                updatedAt: o["updatedAt"] as? String ?? "",
                seen: o["seen"] as? Bool,
                seenAt: o["seenAt"] as? String,
                parts: parts
            )
        }
    }
}
