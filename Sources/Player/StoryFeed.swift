import Combine
import Foundation

/// The live stories of the current user and what was seen, for a row or a design of your own. It follows
/// `StoryTray`: made before `initialize`, it is empty and loads once that is called.
@MainActor
public final class StoryFeed: ObservableObject {
    @Published public private(set) var stories: [Story] = []
    @Published public private(set) var isLoading = false
    /// Why the last load failed.
    @Published public private(set) var error: Error?
    /// What the list is asked with. Nil while there is no key.
    @Published private(set) var configuration: StoryConfiguration?
    @Published private(set) var seenIDs: Set<String> = []
    /// Seen through `showStory`, `markViewed` or an app's own player.
    @Published private var trayIDs: Set<String> = []
    /// Who is told of a failed load: the row that shows this feed.
    var report: ((Error) -> Void)?

    let store: TrayStore?
    private let transport: Transport
    private var subscription: AnyCancellable?
    private var generation = 0
    private(set) var task: Task<Void, Never>?
    /// The list was loaded before the app knew the user, so what it says about "seen" is not about them.
    private var stayed = false
    /// When the list on screen was last loaded. Nil while there is none.
    private var loadedAt: Date?
    /// The list is being asked again without a sign of it.
    private var quietCall: Task<[Story]?, Never>?
    /// True while such a list is published: an open player then takes its links and nothing else.
    private(set) var isQuiet = false
    /// The circle pictures that did not load, and when the list was asked for again because of each.
    private var pictureAsks: [String: Date] = [:]
    private var watch: AnyCancellable?
    // Replaced in tests.
    var now: () -> Date = Date.init
    var isAppInFront: () -> Bool = { AppFront.isInFront }

    public convenience init() {
        self.init(store: .shared)
    }

    init(store: TrayStore, transport: Transport = .shared) {
        self.store = store
        self.transport = transport
        subscription = store.changes.sink { [weak self] in self?.follow() }
        follow()
        watchAge()
    }

    /// A feed with fixed settings, for tests.
    init(configuration: StoryConfiguration, transport: Transport = .shared) {
        store = nil
        self.transport = transport
        update(configuration)
        watchAge()
    }

    deinit {
        task?.cancel()
        quietCall?.cancel()
    }

    private func watchAge() {
        watch = AppFront.watch(every: FreshLinks.checkEvery) { [weak self] in self?.checkAge() }
    }

    private func follow() {
        guard let store else { return }
        update(store.configuration)
        if trayIDs != store.seen { trayIDs = store.seen }
    }

    /// Another key, viewer, server, list of link types, set of group tags or language loads the list again.
    /// Another label does not. At a sign-out and for new group tags or a new language the stories on screen are
    /// removed at once. A first user keeps them.
    func update(_ new: StoryConfiguration?) {
        let old = configuration
        guard new != old else { return }
        configuration = new
        // Who "seen" belongs to. Another user, key or server starts with a clean slate.
        if owner(new) != owner(old) { seenIDs = [] }
        guard let new else {
            task?.cancel()
            cancelQuiet()
            generation += 1
            loadedAt = nil
            stories = []
            error = nil
            isLoading = false
            return
        }
        // Stories chosen for another viewer or other tags, or texts in another language, must not stay.
        let dropped = old.map { new.dropsStories(of: $0) } ?? false
        if dropped {
            loadedAt = nil
            stories = []
            error = nil
        } else if let old, old.cleanViewerId.isEmpty, !new.cleanViewerId.isEmpty {
            stayed = true
        }
        if dropped || old == nil || new.apiKey != old?.apiKey || new.viewerId != old?.viewerId
            || new.apiBase != old?.apiBase || new.linkSchemes != old?.linkSchemes { reload() }
    }

    /// Fetch the list again, for example on pull to refresh.
    public func reload() {
        guard let configuration else { return }
        task?.cancel()
        cancelQuiet()
        generation += 1
        let mine = generation
        let transport = self.transport
        isLoading = true
        task = Task { [weak self] in
            let result: Result<[Story], Error>
            do {
                guard !configuration.apiKey.isEmpty else { throw StoriesError(message: "apiKey is missing", status: 0) }
                result = .success(try await transport.fetchStories(configuration))
            } catch {
                result = .failure(error)
            }
            guard let self, mine == self.generation, !Task.isCancelled else { return }
            switch result {
            case .success(let list):
                self.stayed = false
                self.loadedAt = self.now()
                self.stories = list
                self.error = nil
                self.isLoading = false
            case .failure(let failure):
                // Also with a bad group tag or a stopped package version, nothing stays on screen.
                let status = (failure as? StoriesError)?.status
                if configuration.apiKey.isEmpty || status == 400 || status == 426 {
                    self.loadedAt = nil
                    self.stories = []
                }
                self.error = failure
                self.isLoading = false
                self.report?(failure)
            }
        }
    }

    /// Asks again for a list that has grown old, while the app is in front. It does nothing before the first
    /// list has arrived, or while one is loading.
    func checkAge() {
        guard isAppInFront(), !isLoading, let loadedAt,
              now().timeIntervalSince(loadedAt) >= FreshLinks.staleAfter
        else { return }
        startQuiet()
    }

    /// The list, asked from the server now: one call for all who want it, and a load that is already running
    /// counts. Nil when it could not be had. A failure changes nothing here and tells nobody.
    func freshStories() async -> [Story]? {
        if isLoading, let task {
            let mine = generation
            await task.value
            return mine == generation && error == nil ? stories : nil
        }
        return await startQuiet()?.value
    }

    /// The picture of a circle did not load. If the list has no other address for it by now, it is asked for
    /// again: one call for the whole row, and none for any of its pictures within `staleAfter`.
    func pictureFailed(_ url: URL) {
        let file = FreshLinks.file(url)
        let listed = stories.lazy.compactMap(FreshLinks.ringURL).first { FreshLinks.file($0) == file }
        // Gone, or listed with a new link: the row draws that one.
        guard listed == url else { return }
        if let before = pictureAsks[file], now().timeIntervalSince(before) < FreshLinks.staleAfter { return }
        // One answer brings new links for all of them.
        for shown in stories.compactMap(FreshLinks.ringURL) { pictureAsks[FreshLinks.file(shown)] = now() }
        if !isLoading { startQuiet() }
    }

    /// Loads the list without a loading sign, an error or `onError`: on failure the list stays as it is.
    @discardableResult
    private func startQuiet() -> Task<[Story]?, Never>? {
        if let quietCall { return quietCall }
        guard let configuration, !configuration.apiKey.isEmpty else { return nil }
        let mine = generation
        let transport = self.transport
        let call = Task { [weak self] () -> [Story]? in
            let list = try? await transport.fetchStories(configuration, fresh: true)
            guard let self, mine == self.generation, !Task.isCancelled else { return nil }
            self.quietCall = nil
            guard let list else { return nil }
            self.stayed = false
            self.loadedAt = self.now()
            if list != self.stories {
                self.isQuiet = true
                self.stories = list
                self.isQuiet = false
            }
            return list
        }
        quietCall = call
        return call
    }

    var hasQuietCall: Bool { quietCall != nil }

    private func cancelQuiet() {
        quietCall?.cancel()
        quietCall = nil
    }

    /// True when the server said so, or the story was opened or marked as viewed since then.
    public func isSeen(_ story: Story) -> Bool {
        seenIDs.contains(story.id) || trayIDs.contains(story.id) || (!stayed && story.seen == true)
    }

    /// Shows the story as seen here. It sends nothing: use `StoryTray.markViewed` to count it.
    public func markSeen(_ id: String) {
        if !seenIDs.contains(id) { seenIDs.insert(id) }
    }

    private func owner(_ c: StoryConfiguration?) -> [String] {
        c.map { [$0.apiKey, $0.cleanViewerId, $0.base, String($0.epoch)] } ?? []
    }
}
