import Combine
import UIKit

/// The work behind `StoryTray.showStory`. No reason holds a key, a user id or an address.
@MainActor
final class ShowStory {
    /// Replaced in tests.
    static var shared = ShowStory()

    typealias Waiter = CheckedContinuation<ShowStoryResult, Never>

    /// How long a call waits for `initialize` and a window.
    static let wait: TimeInterval = 15
    /// A player that is not on screen after this many ticks with the app in front is given up on: 5 seconds.
    private static let giveUpTicks = 20

    // Replaced in tests.
    var now: () -> Date = Date.init
    var tick: UInt64 = 250_000_000
    var presenter: () -> UIViewController? = { ShowStory.topViewController() }
    var hasWindow: () -> Bool = { UIApplication.shared.connectedScenes.contains { $0 is UIWindowScene } }
    var isAppInFront: () -> Bool = { UIApplication.shared.applicationState == .active }
    var isAppInBackground: () -> Bool = { UIApplication.shared.applicationState == .background }

    /// The one call kept while `initialize` or the window is missing.
    private final class Waiting {
        let id: String
        let epoch: Int
        let until: Date
        /// What is missing.
        var reason: ShowStoryReason
        var waiters: [Waiter]
        var clock: Task<Void, Never>?

        init(id: String, epoch: Int, until: Date, reason: ShowStoryReason, waiter: Waiter) {
            self.id = id
            self.epoch = epoch
            self.until = until
            self.reason = reason
            waiters = [waiter]
        }
    }

    /// One `showStory` call, from the request until its player closes.
    private final class Session {
        let id: String
        /// What the story is asked for. A first user replaces it.
        var configuration: StoryConfiguration
        let started: Date
        /// A story that loads in the background opens only if the app is back before this: 15 seconds from the call.
        let until: Date
        var waiters: [Waiter]
        /// Nil until the call is answered.
        var result: ShowStoryResult?
        var player: StoryPlayerViewController?
        /// An answer to an earlier request is dropped.
        var attempt = 0
        var deadline: Task<Void, Never>?
        var screen: Task<Void, Never>?

        init(id: String, configuration: StoryConfiguration, started: Date, until: Date, waiters: [Waiter]) {
            self.id = id
            self.configuration = configuration
            self.started = started
            self.until = until
            self.waiters = waiters
        }
    }

    private var waiting: Waiting?
    private var session: Session?
    private var heard: (store: TrayStore, subscription: AnyCancellable)?
    private var foreground: AnyCancellable?

    /// The view controller on top of the app's front window, or nil while there is none to present from.
    static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) else { return nil }
        let windows = scene.windows.filter { !$0.isHidden && $0.windowLevel == .normal }
        guard let window = windows.first(where: \.isKeyWindow) ?? windows.first else { return nil }
        var top = window.rootViewController
        while let above = top?.presentedViewController, !above.isBeingDismissed { top = above }
        // Not while a screen is on its way in or out: UIKit would refuse to present.
        guard let top, top.presentedViewController == nil, !top.isBeingPresented, !top.isBeingDismissed,
              top.viewIfLoaded?.window != nil
        else { return nil }
        return top
    }

    func show(_ storyID: String) async -> ShowStoryResult {
        let id = storyID.trimmingCharacters(in: .whitespacesAndNewlines)
        return await withCheckedContinuation { (waiter: Waiter) in
            listen()
            if isReady { return start(id, [waiter]) }
            dropLate()
            if let waiting, waiting.id == id { return waiting.waiters.append(waiter) }
            giveUp(.cancelled) // only the last call is kept
            keep(id, waiter)
        }
    }

    func close() {
        giveUp(.cancelled)
        if let session { end(session, .cancelled) }
    }

    /// A row or the app opens a player: a story that is not on its way to the screen yet gives way to it.
    func makeWay() {
        if let session, session.player == nil { end(session, .busy) }
    }

    private var isReady: Bool { TrayStore.shared.configuration != nil && presenter() != nil }
    private var missing: ShowStoryReason { TrayStore.shared.configuration == nil ? .notInitialized : .noWindow }

    /// The app is on its way back from the background. A story that is not on screen yet and whose time is over
    /// does not open any more.
    private func cameBack() {
        if let session, session.result == nil, now() >= session.until { end(session, .noWindow) }
    }

    private func listen() {
        if foreground == nil {
            foreground = NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)
                .sink { [weak self] _ in self?.cameBack() }
        }
        let store = TrayStore.shared
        if heard?.store === store { return }
        heard = (store, store.changes.sink { [weak self] in self?.storeChanged() })
    }

    private func storeChanged() {
        // signed out, or another user
        if let waiting, waiting.epoch != TrayStore.shared.epoch { giveUp(.cancelled) }
        checkSession()
        runWaiting()
    }

    private func keep(_ id: String, _ waiter: Waiter) {
        let call = Waiting(id: id, epoch: TrayStore.shared.epoch, until: now().addingTimeInterval(Self.wait),
                           reason: missing, waiter: waiter)
        waiting = call
        let tick = self.tick
        // No word arrives when a window is there, so it looks.
        call.clock = Task { [weak self, weak call] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: tick)
                guard let self, let call, self.waiting === call else { return }
                self.runWaiting()
            }
        }
    }

    private func giveUp(_ reason: ShowStoryReason) {
        guard let call = waiting else { return }
        waiting = nil
        call.clock?.cancel()
        call.waiters.forEach { $0.resume(returning: ShowStoryResult(reason: reason)) }
    }

    /// Its time can be over before its clock has noticed.
    private func dropLate() {
        if let waiting, now() >= waiting.until { giveUp(waiting.reason) }
    }

    /// The kept call runs once `initialize` and a window are both there.
    private func runWaiting() {
        dropLate()
        guard let call = waiting else { return }
        guard isReady else {
            call.reason = missing
            return
        }
        waiting = nil
        call.clock?.cancel()
        start(call.id, call.waiters, until: call.until)
    }

    /// `until` comes with a call that had to wait; any other call is made now.
    private func start(_ id: String, _ waiters: [Waiter], until: Date? = nil) {
        // A covered player the app has removed says nothing.
        if let session, let player = session.player, player.checkGone() { end(session, .cancelled) }
        func refuse(_ reason: ShowStoryReason) {
            waiters.forEach { $0.resume(returning: ShowStoryResult(reason: reason)) }
        }
        if let session {
            guard session.id == id else { return refuse(.busy) }
            if let result = session.result {
                waiters.forEach { $0.resume(returning: result) }
            } else {
                session.waiters += waiters
            }
            return
        }
        if StoryPlayerViewController.isShowing { return refuse(.busy) }
        guard let configuration = TrayStore.shared.configuration else { return refuse(.notInitialized) }
        let started = now()
        let session = Session(id: id, configuration: configuration, started: started,
                              until: until ?? started.addingTimeInterval(Self.wait), waiters: waiters)
        self.session = session
        load(session)
    }

    private func load(_ session: Session) {
        session.attempt += 1
        let attempt = session.attempt
        if session.id.isEmpty { return end(session, .notFound) }
        let configuration = session.configuration
        Task {
            let answer: Result<[Story], Error>
            do {
                // Asked fresh each time, so a story that has ended does not open.
                answer = .success(try await Transport.shared.fetchStories(configuration, fresh: true))
            } catch {
                answer = .failure(error)
            }
            guard self.session === session, session.attempt == attempt else { return }
            switch answer {
            case .failure(let error):
                end(session, .requestFailed)
                TrayStore.shared.options.onError?(error)
            case .success(let list):
                session.deadline?.cancel()
                guard stillFor(session) else { return end(session, .cancelled) }
                guard let story = list.first(where: { $0.id == session.id }) else { return end(session, .notFound) }
                // one was opened while this was loading
                if StoryPlayerViewController.isShowing { return end(session, .busy) }
                putOnScreen(session, story)
            }
        }
    }

    /// Presents the player as soon as there is something to present it from, and gives up on one that does not
    /// get on screen while the app is in front. In the background it waits no longer than 15 seconds from the call.
    private func putOnScreen(_ session: Session, _ story: Story) {
        session.screen = Task {
            var ticks = 0
            while self.session === session, session.result == nil, !Task.isCancelled {
                if now() >= session.until, isAppInBackground() { return end(session, .noWindow) }
                if session.player == nil {
                    if StoryPlayerViewController.isShowing { return end(session, .busy) }
                    if let top = presenter() {
                        present(story, for: session, on: top)
                    } else if !hasWindow() {
                        return end(session, .cancelled)
                    }
                }
                try? await Task.sleep(nanoseconds: tick)
                if Task.isCancelled { return }
                if isAppInFront() { ticks += 1 }
                if ticks >= Self.giveUpTicks, session.result == nil { return end(session, .notShown) }
            }
        }
    }

    private func present(_ story: Story, for session: Session, on top: UIViewController) {
        let player = StoryPlayerViewController(stories: [story])
        // shows as seen in the rows of this user
        player.onStoryShown = { story, _ in TrayStore.shared.markSeen(story.id) }
        player.onStarted = { [weak self, weak session] in
            if let self, let session { self.onScreen(session) }
        }
        let gone = { [weak self, weak session] in
            if let self, let session { self.end(session, .cancelled) }
        }
        player.onClose = gone
        player.onTakenAway = gone
        session.player = player
        top.present(player, animated: true)
    }

    private func onScreen(_ session: Session) {
        guard self.session === session, session.result == nil else { return }
        session.screen?.cancel()
        answer(session, ShowStoryResult(reason: nil))
    }

    /// Whether the story still belongs to the settings of now.
    private func stillFor(_ session: Session) -> Bool {
        TrayStore.shared.configuration.map { !$0.dropsStories(of: session.configuration) } ?? false
    }

    /// An open player looks after itself; a story still on its way is looked after here.
    private func checkSession() {
        guard let session, session.player == nil else { return }
        guard stillFor(session), let configuration = TrayStore.shared.configuration else {
            return end(session, .cancelled)
        }
        if session.configuration.cleanViewerId == configuration.cleanViewerId { return }
        // From no user to a first one: asked again as this user, within the time of the call.
        session.configuration = configuration
        session.screen?.cancel()
        session.deadline?.cancel()
        let left = max(0, session.started.addingTimeInterval(Self.wait).timeIntervalSince(now()))
        session.deadline = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(left * 1_000_000_000))
            if !Task.isCancelled { self?.end(session, .requestFailed) }
        }
        load(session)
    }

    private func answer(_ session: Session, _ result: ShowStoryResult) {
        guard session.result == nil else { return }
        session.result = result
        let waiters = session.waiters
        session.waiters = []
        waiters.forEach { $0.resume(returning: result) }
    }

    /// The end of a session, whatever it was doing. The reason reaches the app only if nothing was shown yet.
    private func end(_ session: Session, _ reason: ShowStoryReason) {
        guard self.session === session else { return }
        self.session = nil
        session.deadline?.cancel()
        session.screen?.cancel()
        answer(session, ShowStoryResult(reason: reason))
        let player = session.player
        session.player = nil
        player?.close()
    }
}
