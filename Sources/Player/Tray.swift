import Foundation

/// Why a story did not open.
public enum ShowStoryReason: String, Equatable, Sendable {
    /// No live story with this id for this app and this user.
    case notFound
    /// No connection, or the server refused or did not answer.
    case requestFailed
    /// `StoryTray.initialize` was not called with an apiKey within 15 seconds.
    case notInitialized
    /// No window of the app was in front to show the story on within 15 seconds of the call.
    case noWindow
    /// Another story is already open.
    case busy
    /// Given up before it opened: `closeStory`, `clearUser`, another user or other settings, the app's window
    /// gone, or a newer call.
    case cancelled
    /// The player could not be put on screen.
    case notShown
}

/// What `StoryTray.showStory` answers.
public struct ShowStoryResult: Equatable, Sendable, CustomStringConvertible {
    /// Why nothing opened, or nil when the story is on screen.
    public let reason: ShowStoryReason?
    public var shown: Bool { reason == nil }

    public var description: String {
        reason.map { "ShowStoryResult(not shown: \($0.rawValue))" } ?? "ShowStoryResult(shown)"
    }
}

/// Where an app starts, says who its user is and opens stories. Every function can be called at any time,
/// from the main thread.
public enum StoryTray {
    /// Call once when the app starts. Without an `apiKey` nothing is loaded and `onError` is told once.
    /// Calling it again replaces every setting. The current user stays; use the other form, with `userId`,
    /// to say who the user is in the same call.
    ///
    /// - Parameters:
    ///   - apiKey: the app's key from the stories dashboard.
    ///   - label: a short label for the dashboard, for example "Guest 12". No emails, phone numbers or full
    ///     names. `setUser` falls back to it.
    ///   - groupTags: groups of the user, for example `["pro"]`, never for one person and never for anything
    ///     sensitive. `setUser` falls back to them.
    ///   - language: the language of titles and button texts, for example "pt-BR".
    ///   - engagement: the numbers watched to the end, button tapped and left early. Off unless set.
    ///   - linkSchemes: your own link types that get the story button, for example `["myapp"]`.
    ///   - apiBase: only for a local or preview server. It must be https; http works only for localhost,
    ///     127.0.0.1 and 10.0.2.2. With any other address nothing is sent and `onError` is told.
    ///   - defaultCtaText: the link button's text for a story without its own.
    ///   - onLink: open a story's link yourself. Default: the system opens it.
    ///   - onError: told about a list that could not load.
    @MainActor
    public static func initialize(apiKey: String, label: String? = nil, groupTags: [String] = [],
                                  language: String? = nil, engagement: Bool = false, linkSchemes: [String] = [],
                                  apiBase: String? = nil, defaultCtaText: String = "Open",
                                  onLink: ((Story) -> Void)? = nil, onError: ((Error) -> Void)? = nil) {
        TrayStore.shared.initialize(
            TrayOptions(apiKey: apiKey, label: label, groupTags: groupTags, language: language,
                        engagement: engagement, linkSchemes: linkSchemes, apiBase: apiBase,
                        defaultCtaText: defaultCtaText, onLink: onLink, onError: onError),
            userGiven: false, userID: nil)
    }

    /// The same, and says who the user is: `userId: account?.id`. Nil or an empty text mean nobody, so this
    /// signs an earlier user out.
    ///
    /// `userId` is a random id, or your own user id if that is random too: no counting numbers, emails, phone
    /// numbers or names. Without a user stories show, but nothing is counted.
    @MainActor
    public static func initialize(apiKey: String, userId: String?, label: String? = nil, groupTags: [String] = [],
                                  language: String? = nil, engagement: Bool = false, linkSchemes: [String] = [],
                                  apiBase: String? = nil, defaultCtaText: String = "Open",
                                  onLink: ((Story) -> Void)? = nil, onError: ((Error) -> Void)? = nil) {
        TrayStore.shared.initialize(
            TrayOptions(apiKey: apiKey, label: label, groupTags: groupTags, language: language,
                        engagement: engagement, linkSchemes: linkSchemes, apiBase: apiBase,
                        defaultCtaText: defaultCtaText, onLink: onLink, onError: onError),
            userGiven: true, userID: userId)
    }

    /// Who the user is now, for example after sign-in. It also works before `initialize`. Nil or an empty text
    /// mean nobody. Without `label` or `groupTags` those of `initialize` apply.
    @MainActor
    public static func setUser(_ userId: String?, label: String? = nil, groupTags: [String]? = nil) {
        TrayStore.shared.setUser(userId, label: label, groupTags: groupTags)
    }

    /// Sign-out: what was loaded for the user leaves the screen, and nothing more is counted for them.
    @MainActor
    public static func clearUser() {
        TrayStore.shared.clearUser()
    }

    /// Opens one story, full screen, by its id from the dashboard, from anywhere in the app. A call made
    /// before `initialize` or before the app has a window is kept for 15 seconds, and only the last one. A
    /// story that finishes loading while the app is in the background opens if the user is back within 15
    /// seconds of the call. The answer comes once the story is on screen, or says why it is not.
    @MainActor
    @discardableResult
    public static func showStory(_ storyId: String) async -> ShowStoryResult {
        await ShowStory.shared.show(storyId)
    }

    /// Closes the story that `showStory` opened, or gives up on one that is still on its way.
    @MainActor
    public static func closeStory() {
        ShowStory.shared.close()
    }

    /// The live stories for the current user, asked fresh from the server, for a design of your own.
    ///
    /// The one function here that can fail: with a `StoriesError` when `initialize` was not called, the request
    /// failed, or the user, key, groups or language changed on the way, so you never get the list of the person
    /// before. From no user to a first one is not such a change.
    @MainActor
    public static func getStories() async throws -> [Story] {
        guard let asked = TrayStore.shared.configuration else {
            throw StoriesError(message: "StoryTray.initialize has not been called with an apiKey", status: 0)
        }
        let answer: Result<[Story], Error>
        do {
            answer = .success(try await Transport.shared.fetchStories(asked, fresh: true))
        } catch {
            answer = .failure(error)
        }
        guard let now = TrayStore.shared.configuration, now.epoch == asked.epoch, now.apiKey == asked.apiKey,
              now.base == asked.base, now.cleanGroupTags == asked.cleanGroupTags,
              now.cleanLanguage == asked.cleanLanguage
        else {
            throw StoriesError(message: "The user or the settings changed while the stories were loading", status: 0)
        }
        return try answer.get()
    }

    /// Counts a story that your own design has put on screen, for the current user, and shows it as seen in
    /// rows. Once for each story and user while the app runs, also together with the player. True: counted, now
    /// or before. False: no `initialize`, no user, a bad id, or the request failed, and then you may call it
    /// again.
    @MainActor
    @discardableResult
    public static func markViewed(_ storyId: String) async -> Bool {
        let id = storyId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let configuration = TrayStore.shared.configuration, StoryPart.isUsableID(id), id != ".", id != ".."
        else { return false }
        TrayStore.shared.markSeen(id) // seen also without a user, as in the player
        return await ViewLedger.shared.count(configuration, storyID: id, again: true)
    }
}
