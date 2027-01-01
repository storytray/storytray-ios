import Combine
import Foundation

/// What `StoryTray.initialize` was given, apart from the user.
struct TrayOptions {
    var apiKey = ""
    var label: String?
    var groupTags: [String] = []
    var language: String?
    var engagement = false
    var linkSchemes: [String] = []
    var apiBase: String?
    var defaultCtaText = "Open"
    var onLink: ((Story) -> Void)?
    var onError: ((Error) -> Void)?
}

/// The one place for the settings and the user, in memory only. It tells the open players and then its
/// subscribers, at once, when the settings or what was seen has changed.
@MainActor
final class TrayStore {
    /// Replaced in tests.
    static var shared = TrayStore()

    private(set) var options = TrayOptions()
    private var user: (id: String, label: String?, groupTags: [String]?)?
    /// Goes up at each sign-out and each change from one user to another.
    private(set) var epoch = 0
    /// Nil until `initialize` was called with a key.
    private(set) var configuration: StoryConfiguration?
    /// Seen by the user of now, through `showStory`, the player or `markViewed`.
    private(set) var seen: Set<String> = []
    let changes = PassthroughSubject<Void, Never>()

    /// The epoch the subscribers were last told of.
    private var told = 0
    /// Who `seen` belongs to.
    private var owner: [String] = []
    private var keyReported = false

    /// For the app's own player, which works before `initialize` and then sends nothing.
    var configurationOrBlank: StoryConfiguration { configuration ?? StoryConfiguration(apiKey: "", epoch: epoch) }

    /// With `userGiven` false the current user stays.
    func initialize(_ options: TrayOptions, userGiven: Bool, userID: String?) {
        self.options = options
        if userGiven { change(userID) }
        apply()
        // New functions and texts are used at once, also when no setting changed.
        StoryPlayerViewController.following(self).forEach { $0.takeSettings() }
        if configuration != nil {
            keyReported = false
        } else if !keyReported {
            keyReported = true
            options.onError?(StoriesError(message: "apiKey is missing", status: 0))
        }
    }

    func setUser(_ userID: String?, label: String?, groupTags: [String]?) {
        change(userID, more: (label, groupTags))
        apply()
    }

    func clearUser() {
        guard user != nil else { return }
        change(nil)
        apply()
    }

    func markSeen(_ id: String) {
        if configuration != nil, seen.insert(id).inserted { changes.send() }
    }

    /// `more` comes with `setUser`. Without it the same user keeps their label and groups, and another one
    /// starts without any.
    private func change(_ userID: String?, more: (label: String?, groupTags: [String]?)? = nil) {
        let id = StoryConfiguration(apiKey: "", viewerId: userID).cleanViewerId
        if let user, user.id != id { epoch += 1 }
        if id.isEmpty {
            user = nil
        } else if let more {
            user = (id, more.label, more.groupTags)
        } else if user?.id != id {
            user = (id, nil, nil)
        }
    }

    private func apply() {
        var next: StoryConfiguration?
        if !options.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            next = StoryConfiguration(
                apiKey: options.apiKey, viewerId: user?.id, label: user?.label ?? options.label,
                apiBase: options.apiBase, engagement: options.engagement, linkSchemes: options.linkSchemes,
                groupTags: user?.groupTags ?? options.groupTags, language: options.language, epoch: epoch)
        }
        // The same again changes nothing. A sign-out before `initialize` changes no settings, and a story
        // that waits for it must hear of it all the same.
        if next == configuration && epoch == told { return }
        told = epoch
        let newOwner = next.map { [$0.apiKey, $0.cleanViewerId, $0.base, String($0.epoch)] } ?? []
        if newOwner != owner {
            owner = newOwner
            seen = []
        }
        configuration = next
        let players = StoryPlayerViewController.following(self)
        // A player that may not stay closes first, with the old settings, before any list changes. One that
        // stays takes the settings last, so that what it marks as seen is not cleared again.
        players.forEach { $0.closeIfDropped() }
        changes.send()
        players.forEach { $0.takeSettings() }
    }
}
