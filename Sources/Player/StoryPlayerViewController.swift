import AVFoundation
import Combine
import UIKit

/// The full-screen story player. `StoryRing` and `StoryRingView` open it for you; use it directly when you
/// build your own entry point. Present it with `present(_:animated:)`; it dismisses itself when it closes.
///
/// A player is used once. After it has closed, or your app has taken it off the screen, it never starts
/// again: stories that arrive later are ignored, and presenting the same one again removes it at once.
@MainActor
public final class StoryPlayerViewController: UIViewController, UIGestureRecognizerDelegate {
    /// Called when the viewer closes the player or the last story ends.
    public var onClose: (() -> Void)?
    /// Called once each time a story is opened, when it is on screen.
    public var onStoryShown: ((Story, Int) -> Void)?
    /// Open a story's link yourself (in-app navigation). Nil: the `onLink` of `StoryTray.initialize`, and
    /// without that one the system opens it. In a story with several parts, `deepLink` and `ctaText` of the
    /// story given here are those of the part on screen.
    public var onLink: ((Story) -> Void)?
    /// Button text when a story has a link but no text of its own. Nil: that of `StoryTray.initialize`.
    public var defaultCtaText: String? { didSet { if defaultCtaText != oldValue { render() } } }
    /// The engagement numbers for this player. Nil: as `StoryTray.initialize` says.
    public var engagement: Bool? { didSet { if engagement != oldValue { takeSettings() } } }
    /// The settings and the user of now. A sign-out (the user changed or removed, another app key or server),
    /// other group tags or another language close an open player, so that nothing of its stories is counted
    /// with the new settings. A first user keeps it open and counts the story on screen for them.
    var configuration: StoryConfiguration {
        didSet {
            // Before `initialize` there was nothing for the player to belong to.
            if !oldValue.apiKey.isEmpty, configuration.dropsStories(of: oldValue), engine != nil || isOpen {
                return closeWithOldSettings(engagement: configuration.engagement)
            }
            engine?.configuration = configuration // the engine keeps the old ones when the player closes
            if oldValue.cleanViewerId.isEmpty, !configuration.cleanViewerId.isEmpty,
               let engine, !engine.isClosed, !engine.isTurning { // a story still turning in counts when it arrives
                record(configuration, engine.story.id)
                // So that it shows as seen for this user. `onStoryShown` was called when the story arrived.
                store?.markSeen(engine.story.id)
            }
            if configuration.linkSchemes != oldValue.linkSchemes { render() }
        }
    }

    /// Where `StoryTray`'s settings come from. Nil for a player with fixed settings, in tests.
    private var store: TrayStore?

    /// The settings of `StoryTray` with what this player was given on top.
    private var wanted: StoryConfiguration? {
        guard let store else { return nil }
        var settings = store.configurationOrBlank
        if let engagement { settings.engagement = engagement }
        return settings
    }

    /// The first step of a change of `StoryTray`: a player that may not stay closes.
    func closeIfDropped() {
        guard !isClosed, let wanted, !configuration.apiKey.isEmpty, wanted.dropsStories(of: configuration),
              engine != nil || isOpen
        else { return }
        configuration = wanted
    }

    /// The second step, for a player that stays.
    func takeSettings() {
        guard !isClosed, let wanted else { return }
        if wanted != configuration { configuration = wanted }
        render()
    }

    /// The engine still has the settings the stories were shown with, so the number for the story that is left
    /// goes out with them. Engagement switched off in the new ones counts at once: then nothing is sent.
    private func closeWithOldSettings(engagement: Bool) {
        if !engagement { engine?.configuration.engagement = false }
        if wasRemovedWhileCovered { takeAway() }
        close()
    }

    static let closeDrag: CGFloat = 110

    private var initialStories: [Story]
    private let initialIndex: Int
    private(set) var engine: PlayerEngine?
    var openURL: (URL) -> Void = { UIApplication.shared.open($0) }
    var record: (StoryConfiguration, String) -> Void = { ViewLedger.shared.recordOnce($0, storyID: $1) }
    var count: (StoryConfiguration, String, EngagementEvent, Int?) -> Void = {
        EngagementLedger.shared.recordOnce($0, storyID: $1, event: $2, quarter: $3)
    }
    /// The stories asked for anew, for a picture or video that did not load. Nil: no second try.
    var fetchAgain: (() async -> [Story]?)?
    private var ownCall: Task<[Story]?, Never>?

    private let content = StoryContentView()
    /// The side of the story on screen, or of the one turning in.
    private var side = StorySideView()
    /// The side of the story turning out.
    private(set) var leavingSide: StorySideView?
    private var isFade = false
    /// Pictures that are being loaded ahead.
    private var loading: [Task<Void, Never>] = []
    var previousZone: TapZone { side.previousZone }
    var nextZone: TapZone { side.nextZone }
    var soundButton: StoryIconButton { side.soundButton }
    var pauseButton: StoryIconButton { side.pauseButton }
    var closeButton: StoryIconButton { side.closeButton }
    var linkButton: LinkButton { side.linkButton }
    var currentSide: StorySideView { side }
    var reducesMotion: () -> Bool = { UIAccessibility.isReduceMotionEnabled }

    private var displayLink: CADisplayLink?
    private var lastFrame: CFTimeInterval?
    private var tokens: [NSObjectProtocol] = []
    private var subscriptions: Set<AnyCancellable> = []
    private var announcesOnAppear = true
    /// Set for good once the player has closed or was taken off the screen.
    private var isClosed = false
    private var hasAppeared = false
    /// The app took the player away without `close()`, so there is no `onClose`.
    var onTakenAway: (() -> Void)?

    /// The players that are still in memory, so that `StoryPlayer.closeCurrent()` finds the open ones.
    private static let players = NSHashTable<StoryPlayerViewController>.weakObjects()
    /// `storyPlayer` made this player and is about to present it.
    var isOpening = false

    static func closeOpenPlayers() {
        players.allObjects.filter(\.isOpen).forEach { $0.close() }
    }

    /// The players that take their settings from `store`.
    static func following(_ store: TrayStore) -> [StoryPlayerViewController] {
        players.allObjects.filter { $0.store === store }
    }

    /// A player is open now.
    static var isShowing: Bool { players.allObjects.contains { !$0.isClosed && $0.isOpen } }

    /// True once the player has closed, or the app has removed it, also when it said nothing.
    func checkGone() -> Bool {
        if wasRemovedWhileCovered { takeAway() }
        return isClosed
    }

    /// The player is on screen, for `showStory`.
    var onStarted: (() -> Void)?

    /// On a screen of the app, or on its way there.
    private var isOpen: Bool {
        isOpening || presentingViewController != nil || parent != nil || viewIfLoaded?.window != nil
    }

    /// For stories your app holds. The key, the user and every setting come from `StoryTray`; before
    /// `initialize` it shows the stories and sends nothing.
    public convenience init(stories: [Story], initialIndex: Int = 0) {
        self.init(stories: stories, store: .shared, initialIndex: initialIndex)
    }

    convenience init(stories: [Story], store: TrayStore, initialIndex: Int) {
        self.init(stories: stories, configuration: store.configurationOrBlank, initialIndex: initialIndex)
        self.store = store
        fetchAgain = { [weak self] in await self?.askAgain() }
    }

    /// A list of this player's own, with its settings. One call at a time, shared by all who want it.
    private func askAgain() async -> [Story]? {
        if let ownCall { return await ownCall.value }
        let settings = configuration
        guard !settings.apiKey.isEmpty else { return nil }
        let call = Task { try? await Transport.shared.fetchStories(settings, fresh: true) }
        ownCall = call
        let list = await call.value
        ownCall = nil
        return list
    }

    /// With fixed settings, for tests.
    init(stories: [Story], configuration: StoryConfiguration, initialIndex: Int = 0) {
        self.initialStories = stories
        self.configuration = configuration
        self.initialIndex = initialIndex
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
        modalTransitionStyle = .crossDissolve
        Self.players.add(self)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError() }

    /// Replaced in tests.
    var isAppInFront: () -> Bool = { UIApplication.shared.applicationState == .active }
    private var frontWhenLeaving: Bool?

    deinit { tokens.forEach(NotificationCenter.default.removeObserver) }

    public override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    /// Portrait. An app that does not allow portrait at all keeps its own orientations instead of crashing.
    public override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        let app = UIApplication.shared.supportedInterfaceOrientations(for: view.window)
        return app.contains(.portrait) ? .portrait : app
    }

    /// Give the player a new list. It stays on the same story (by id), or shows the nearest one.
    /// An empty list closes it. A player that is closed or gone ignores the call.
    public func update(stories: [Story]) {
        if wasRemovedWhileCovered { takeAway() }
        guard !isClosed else { return }
        if let engine {
            engine.setStories(stories)
        } else {
            initialStories = stories
            if isViewLoaded { startIfPossible() }
        }
    }

    /// The row's list was asked for again in the background: only the links change here.
    private func refreshLinks(_ stories: [Story]) {
        if wasRemovedWhileCovered { takeAway() }
        guard !isClosed else { return }
        if let engine {
            engine.refreshLinks(stories)
        } else if initialStories.isEmpty {
            update(stories: stories)
        } else {
            initialStories = FreshLinks.merge(initialStories, with: stories)
        }
    }

    /// Tests stand in for the screen under the player, as they cannot run a real transition.
    var screenBelow: UIViewController?

    /// Close the player, as the close button does.
    public func close() {
        guard !isClosed else { return }
        if let engine { engine.close() } else { finishClose() }
    }

    /// The app removed the screens under a covered player. Such a player gets no word of it.
    private var wasRemovedWhileCovered: Bool {
        hasAppeared && presentingViewController == nil && parent == nil && presentedViewController == nil
            && viewIfLoaded?.window == nil
    }

    /// Whether this disappearance is the end, and not another screen covering the player.
    private var isLeavingForGood: Bool {
        var screen: UIViewController? = self
        while let current = screen {
            if current.isBeingDismissed || current.isMovingFromParent { return true }
            screen = current.parent
        }
        return presentingViewController == nil && parent == nil && presentedViewController == nil
    }

    /// The app took the player off the screen: nothing starts, loads or counts from now on.
    private func takeAway() {
        guard !isClosed else { return }
        isClosed = true
        engine?.end()
        stopFrames()
        stopLoading()
        stopMedia()
        subscriptions.removeAll()
        let gone = onTakenAway
        onTakenAway = nil
        gone?()
    }

    /// Keep the player in step with a feed, and tell the feed what was seen.
    func follow(_ feed: StoryFeed) {
        feed.$stories.dropFirst()
            .sink { [weak self, weak feed] new in
                if feed?.isQuiet == true { self?.refreshLinks(new) } else { self?.update(stories: new) }
            }
            .store(in: &subscriptions)
        // Asked through the row's list, so that the row has the new links too.
        fetchAgain = { [weak self, weak feed] in
            if let feed { return await feed.freshStories() }
            return await self?.askAgain()
        }
        // A feed with fixed settings, in tests: the player hears of new ones from it.
        if store == nil {
            feed.$configuration.dropFirst()
                .sink { [weak self] new in
                    guard let self, let new else { return }
                    // The row is about to remove its stories: the player goes first, with the old settings.
                    if new.dropsStories(of: self.configuration) {
                        self.closeWithOldSettings(engagement: new.engagement)
                    } else {
                        self.configuration = new
                    }
                }
                .store(in: &subscriptions)
        }
        let shown = onStoryShown
        onStoryShown = { story, index in
            feed.markSeen(story.id)
            shown?(story, index)
        }
    }

    // MARK: - Views

    public override func viewDidLoad() {
        super.viewDidLoad()
        ShowStory.shared.makeWay() // a story still on its way to the screen gives way
        view.backgroundColor = .black
        content.backgroundColor = .black
        content.accessibilityViewIsModal = true
        content.clipsToBounds = true

        content.closeWhileTurning = { [weak self] in
            guard let self, self.engine?.isTurning == true else { return nil }
            let button = self.side.closeButton
            return (button, button.convert(button.bounds, to: self.side))
        }

        let pan = UIPanGestureRecognizer(target: self, action: #selector(dragged))
        pan.delegate = self
        content.addGestureRecognizer(pan)

        view.addSubview(content)
        content.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            content.topAnchor.constraint(equalTo: view.topAnchor),
            content.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        add(side)

        let center = NotificationCenter.default
        tokens.append(center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.engine?.setActive(false) }
        })
        tokens.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.wasRemovedWhileCovered { self.takeAway() } else { self.engine?.setActive(true) }
            }
        })

        startIfPossible()
    }

    private func startIfPossible() {
        guard engine == nil, !isClosed else { return }
        guard let engine = PlayerEngine(stories: initialStories, initialIndex: initialIndex,
                                        configuration: configuration, record: record, count: count) else {
            // Opened before the stories arrived: wait for update(stories:), with a way out.
            side.spinner.startAnimating()
            side.bars.show(count: 0, index: 0, progress: 0)
            return
        }
        self.engine = engine
        engine.appInFront = { [weak self] in self?.isAppInFront() ?? false }
        engine.onShow = { [weak self] in self?.showPart() }
        engine.onArrive = { [weak self] in self?.arrived() }
        engine.turnSeconds = { [weak self] in self?.turnSeconds() ?? 0 }
        engine.onChange = { [weak self] in self?.render() }
        engine.onClose = { [weak self] in self?.finishClose() }
        engine.ask = { [weak self] done in
            guard let fetch = self?.fetchAgain else { return done(nil) }
            Task { @MainActor in done(await fetch()) }
        }
        engine.start()
    }

    public override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        hasAppeared = true
        if isClosed {
            // Presented again: go at once, after this presentation has ended.
            if parent == nil { DispatchQueue.main.async { self.leaveScreen() } }
            return
        }
        engine?.setActive(true)
        if engine != nil {
            let started = onStarted
            onStarted = nil
            started?()
        }
        if announcesOnAppear {
            announcesOnAppear = false
            announce()
        }
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: FrameTarget(self), selector: #selector(FrameTarget.frame))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    public override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        // The app may go to the background while the screen is still on its way out.
        frontWhenLeaving = engine.map { $0.isActive || isAppInFront() }
    }

    public override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        let inFront = frontWhenLeaving
        frontWhenLeaving = nil
        // Taken off the screen by the app, without `close()`: the story was left.
        let gone = isLeavingForGood
        if gone { engine?.leave(inFront: inFront) }
        // Covered by another screen, or gone: nothing moves on until it is visible again.
        engine?.setActive(false)
        stopFrames()
        if gone { takeAway() }
        if isClosed { stopMedia() }
    }

    fileprivate func frame(_ link: CADisplayLink) {
        defer { lastFrame = link.timestamp }
        guard let lastFrame else { return }
        engine?.tick(min(link.timestamp - lastFrame, 0.25))
    }

    private func stopFrames() {
        displayLink?.invalidate()
        displayLink = nil
        lastFrame = nil
    }

    // MARK: - Sides

    private func add(_ side: StorySideView) {
        side.previousZone.onTap = { [weak self] in self?.engine?.go(-1) }
        side.nextZone.onTap = { [weak self] in self?.engine?.go(1) }
        side.previousZone.onHold = { [weak self] in self?.engine?.setHeld($0) }
        side.nextZone.onHold = { [weak self] in self?.engine?.setHeld($0) }
        // Nothing but closing works while a turn runs.
        side.soundButton.action = { [weak self] in
            guard self?.engine?.isTurning == false else { return }
            self?.engine?.toggleMute()
        }
        side.pauseButton.action = { [weak self] in
            guard self?.engine?.isTurning == false else { return }
            self?.engine?.togglePause()
        }
        side.closeButton.action = { [weak self] in self?.close() }
        side.linkButton.action = { [weak self] in self?.openLink() }
        content.addSubview(side)
        side.pin(to: content, safe: view.safeAreaLayoutGuide)
    }

    /// How long the turn to another story takes now. Where no frames are drawn there is nothing to turn.
    private func turnSeconds() -> TimeInterval {
        guard displayLink != nil, presentedViewController == nil, engine?.isActive == true else { return 0 }
        isFade = reducesMotion()
        return isFade ? Turn.fadeSeconds : Turn.seconds
    }

    private func startTurn() {
        removeLeavingSide()
        side.freeze()
        side.isUserInteractionEnabled = false
        side.spinner.stopAnimating()
        side.showMessage(nil)
        leavingSide = side
        side = StorySideView()
        add(side) // on top of the one that leaves
        view.setNeedsLayout()
        view.layoutIfNeeded() // it is turned round its middle, so it needs its size now
    }

    private func removeLeavingSide() {
        leavingSide?.stop()
        leavingSide?.removeFromSuperview()
        leavingSide = nil
        side.layer.transform = CATransform3DIdentity
        side.shade.alpha = 0
        side.alpha = 1
        side.isHidden = false
    }

    /// Puts the two sides where the turn has got to.
    private func placeSides() {
        guard let engine, let leaving = leavingSide else { return }
        guard engine.isTurning else { return removeLeavingSide() }
        if isFade {
            side.alpha = engine.turnFraction
            return
        }
        let forward = engine.turn > 0
        let p = CGFloat(Turn.curve(engine.turnFraction))
        let rightToLeft = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
        for (view, later) in [(leaving, !forward), (side, forward)] {
            let place = Turn.side(forward ? p : 1 - p, later: later, rightToLeft: rightToLeft, width: content.bounds.width)
            view.layer.transform = place.transform
            view.shade.alpha = place.shade
            view.isHidden = !place.isVisible
        }
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        placeSides()
    }

    // MARK: - Showing a story

    static func announcement(title: String, index: Int, count: Int, part: Int = 0, parts: Int = 1) -> String {
        "Story \(index + 1) of \(count)" + (parts > 1 ? ", part \(part + 1) of \(parts)" : "")
            + (title.isEmpty ? "" : ": \(title)")
    }

    private func announce() {
        guard let engine else { return }
        say(Self.announcement(title: engine.story.title, index: engine.index, count: engine.stories.count,
                              part: engine.partIndex, parts: engine.parts.count))
    }

    /// Replaced in tests.
    var say: (String) -> Void = { UIAccessibility.post(notification: .announcement, argument: $0) }

    /// A part starts to show: the first of a story that is opened, or another one of the same story.
    private func showPart() {
        guard let engine else { return }
        let isSameStory = side.opening == engine.opening
        if !isSameStory {
            if engine.isTurning && side.opening != 0 { startTurn() } else { removeLeavingSide() }
            side.opening = engine.opening
        }
        loadMedia(keeping: isSameStory)
        render()
        guard isSameStory, !engine.isClosed, !engine.isTurning else { return }
        if !announcesOnAppear { say("Part \(engine.partIndex + 1) of \(engine.parts.count)") }
        loadAhead()
    }

    /// A story is on screen, after the turn if there was one.
    private func arrived() {
        guard let engine else { return }
        render() // starts the video
        onStoryShown?(engine.story, engine.index)
        guard !engine.isClosed, !isClosed else { return }
        if !announcesOnAppear { announce() }
        loadAhead()
    }

    private func loadAhead() {
        guard let engine, !isClosed else { return }
        loading += engine.ahead().map { ImageLoader.shared.prefetch($0) }
    }

    private func stopLoading() {
        loading.forEach { $0.cancel() }
        loading = []
    }

    private func stopMedia() {
        side.stop()
        leavingSide?.stop()
    }

    private func loadMedia(keeping: Bool) {
        guard let engine else { return }
        let media = StoryMediaView(part: engine.part, title: engine.story.title, generation: engine.generation)
        side.show(media, keeping: keeping)
        media.load(engine)
    }

    private func render() {
        guard let engine, !engine.isClosed else { return }
        let story = engine.story
        // The list changed under the same part: load the new file if its address changed.
        if side.opening == engine.opening, let media = side.media, media.generation != engine.generation {
            loadMedia(keeping: false)
        }
        if !engine.coversPrevious { side.uncover() }
        // A story that is still turning in shows its poster; the video starts when it has arrived.
        if !engine.isTurning { side.media?.startVideo(engine) }
        side.media?.name(story.title)

        side.bars.show(count: engine.parts.count, index: engine.partIndex, progress: engine.progress)
        side.titleLabel.text = story.title
        // With a language set, an Arabic or Hebrew title starts at the right, as on Android and the web.
        side.titleLabel.textAlignment = configuration.cleanLanguage != nil && startsRightToLeft(story.title) ? .right : .natural
        side.soundButton.isHidden = engine.part.kind != .video
        side.soundButton.show(symbol: engine.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                              label: engine.isMuted ? "Turn sound on" : "Turn sound off")
        side.pauseButton.show(symbol: engine.isPaused ? "play.fill" : "pause.fill", label: engine.isPaused ? "Play" : "Pause")
        side.previousZone.accessibilityLabel = engine.partIndex > 0 ? "Previous part" : "Previous story"
        side.nextZone.accessibilityLabel = engine.partIndex < engine.parts.count - 1 ? "Next part" : "Next story"

        let isQuiet = engine.isTurning || side.cover != nil
        // While a new link is asked for, a part that failed still looks like one that is loading.
        let hasFailed = engine.isFailed && !engine.isAsking
        let isDone = hasFailed || (engine.isLoaded && !engine.isFailed && !engine.isStalled)
        if isDone || isQuiet { side.spinner.stopAnimating() } else { side.spinner.startAnimating() }
        side.showMessage(hasFailed && !isQuiet ? "This story could not load." : nil)

        side.showLink(buttonURL(of: engine.part) != nil)
        let text = engine.part.ctaText ?? ""
        let fallback = defaultCtaText ?? store?.options.defaultCtaText ?? ""
        side.linkButton.title = !text.isEmpty ? text : fallback.isEmpty ? "Open" : fallback

        if let player = side.media?.playback?.player {
            player.isMuted = engine.isMuted
            if engine.wantsPlayback { player.play() } else { player.pause() }
        }
        view.accessibilityElements = ([side.titleLabel, side.soundButton, side.pauseButton, side.closeButton,
                                       side.media?.imageView, side.statusLabel, side.previousZone, side.nextZone,
                                       side.linkButton] as [UIView?])
            .compactMap { $0 }
            .filter { !$0.isHidden }
        placeSides()
    }

    // MARK: - Actions

    private func buttonURL(of part: StoryPart) -> URL? {
        AddressRules.buttonURL(part.deepLink, schemes: configuration.linkSchemes)
    }

    func openLink() {
        guard let engine, let url = buttonURL(of: engine.part) else { return }
        let story = engine.story.withLink(of: engine.part)
        guard engine.useLink() else { return }
        if let onLink = onLink ?? store?.options.onLink { onLink(story) } else { openURL(url) }
    }

    public override func accessibilityPerformEscape() -> Bool {
        close()
        return true
    }

    public func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard let pan = gesture as? UIPanGestureRecognizer else { return true }
        let v = pan.velocity(in: view)
        return v.y > 0 && v.y > abs(v.x) * 1.5
    }

    public func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        other is UILongPressGestureRecognizer
    }

    @objc private func dragged(_ pan: UIPanGestureRecognizer) {
        let dy = pan.translation(in: view).y
        switch pan.state {
        case .began, .changed:
            engine?.setHeld(true)
            content.transform = CGAffineTransform(translationX: 0, y: max(0, dy))
        case .ended:
            engine?.setHeld(false)
            if dy > Self.closeDrag { close() } else { springBack() }
        case .cancelled, .failed:
            engine?.setHeld(false)
            springBack()
        default: break
        }
    }

    private func springBack() {
        UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.8, initialSpringVelocity: 0,
                       options: .allowUserInteraction) { self.content.transform = .identity }
    }

    private func finishClose() {
        isClosed = true
        onTakenAway = nil
        onStarted = nil
        stopFrames()
        stopLoading()
        side.freeze()
        leavingSide?.freeze()
        subscriptions.removeAll()
        let done = onClose
        onClose = nil
        leaveScreen()
        done?()
    }

    /// Asks the screen under the player to dismiss, which also takes a screen of the app that lies over
    /// the player. `dismiss` on the player itself would remove only that upper screen.
    private func leaveScreen() {
        guard let below = screenBelow ?? presentingViewController else { return }
        // Already on its way out: a second dismiss would go to the screen below and take that one too.
        var screen: UIViewController? = self
        while let current = screen {
            if current.isBeingDismissed {
                // A swipe-away that is taken back leaves the player on the screen: ask again then.
                current.transitionCoordinator?.animate(alongsideTransition: nil) { context in
                    if context.isCancelled { DispatchQueue.main.async { self.leaveScreen() } }
                }
                return
            }
            screen = current.parent
        }
        // A screen still on its way in or out, the player or one over it: wait for it, then close.
        let above = presentedViewController
        let moving = isBeingPresented ? self : above.flatMap { $0.isBeingPresented || $0.isBeingDismissed ? $0 : nil }
        if let coordinator = moving?.transitionCoordinator {
            coordinator.animate(alongsideTransition: nil) { _ in DispatchQueue.main.async { self.leaveScreen() } }
        } else {
            below.dismiss(animated: true) {
                // A player that was covered gets no other word that it is gone.
                self.stopMedia()
            }
        }
    }
}

/// CADisplayLink keeps its target alive, so it gets this stand-in.
@MainActor
private final class FrameTarget: NSObject {
    weak var player: StoryPlayerViewController?
    init(_ player: StoryPlayerViewController) { self.player = player }
    @objc func frame(_ link: CADisplayLink) {
        if let player { player.frame(link) } else { link.invalidate() }
    }
}

/// True when the first letter is Hebrew, Arabic or another letter that is written from right to left.
func startsRightToLeft(_ text: String) -> Bool {
    guard let letter = text.unicodeScalars.first(where: { $0.properties.isAlphabetic })?.value else { return false }
    return (0x0590...0x08FF).contains(letter) || (0xFB1D...0xFDFF).contains(letter) || (0xFE70...0xFEFF).contains(letter)
}
