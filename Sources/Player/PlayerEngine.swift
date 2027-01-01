import Foundation

/// What the player does, without any views: which story and which part of it is on screen, the timer, the
/// turn from story to story, pausing and closing.
@MainActor
final class PlayerEngine {
    static let imageSeconds: TimeInterval = 5
    /// No picture stays longer than this, whatever the list says.
    static let maxSeconds: TimeInterval = 600
    /// A story that cannot load moves on after this long.
    static let failedSeconds: TimeInterval = 2.5
    /// A video that should play and stands still this long shows the loading sign.
    static let stallSpinSeconds: TimeInterval = 1
    /// One that stands still this long without new data has failed.
    static let stallSeconds: TimeInterval = 8
    /// How long the part before stays on screen while the next one of the story loads.
    static let coverSeconds: TimeInterval = 0.25
    /// A video that has loaded but not said it has a frame is uncovered after this long.
    static let drawnSeconds: TimeInterval = 0.5
    /// A second tap on the link button within this time does nothing.
    static let linkGapSeconds: TimeInterval = 1
    private static let firstStepSeconds: TimeInterval = 1.0 / 60

    private(set) var stories: [Story]
    private(set) var index: Int
    var configuration: StoryConfiguration

    private(set) var isPaused = false
    private(set) var isHeld = false
    private(set) var isActive = true
    /// Whether the app is in front although the player is not, for example under another screen of the app.
    var appInFront: () -> Bool = { false }
    private(set) var isMuted = true
    private(set) var isLoaded = false
    /// This part has a picture on screen, for a video its first frame.
    private(set) var isDrawn = false
    private(set) var isFailed = false
    /// The part did not load and the list is being asked for a new link: it still looks like loading.
    private(set) var isAsking = false
    /// Where a video that failed on the way goes on with its new link.
    private(set) var resumeSeconds: Double = 0
    private(set) var isClosed = false
    private(set) var progress: Double = 0
    /// Goes up each time a picture or video is shown, so a late answer for an earlier one is ignored.
    private(set) var generation = 0

    /// The pictures and videos of the story on screen, and which of them shows.
    private(set) var parts: [StoryPart]
    private(set) var partIndex = 0
    /// Goes up each time a story is opened.
    private(set) var opening = 0
    /// 0, or the direction of the turn that is running: 1 to the story after, -1 to the one before.
    private(set) var turn = 0
    private(set) var turnLength: TimeInterval = 0
    private var turnElapsed: TimeInterval = 0
    private var hasTurnStepped = false

    /// How long a turn to another story takes on this screen. 0: it is there at once.
    var turnSeconds: () -> TimeInterval = { 0 }
    /// A picture or video starts to show.
    var onShow: (() -> Void)?
    /// A story has arrived on screen, after the turn if there was one.
    var onArrive: (() -> Void)?
    var onChange: (() -> Void)?
    var onClose: (() -> Void)?
    /// Asks for the list anew, for a part that did not load. The answer is nil when there is none. Without
    /// this such a part gets no second try.
    var ask: ((@escaping ([Story]?) -> Void) -> Void)?

    /// The list last given from outside. The same one again is no news: it must not undo newer links.
    private var given: [Story]
    /// The parts that have had their second try.
    private var tried: Set<[String]> = []

    private let record: (StoryConfiguration, String) -> Void
    private let count: (StoryConfiguration, String, EngagementEvent, Int?) -> Void
    /// The story on screen has had its ending: watched to the end, or left early.
    private var isEnded = false
    private var duration = PlayerEngine.imageSeconds
    private var elapsed: TimeInterval = 0
    private var failedFor: TimeInterval = 0
    /// How long the video on screen has stood still although it should play, and how long without new data.
    private var stillFor: TimeInterval = 0
    private var dryFor: TimeInterval = 0
    /// Where the video last said it is.
    private var position: Double = 0
    private var isNextPart = false
    private var waited: TimeInterval = 0
    private var loadedFor: TimeInterval = 0
    /// The video on screen has said how long it is, or the list has.
    private var hasLength = false
    /// Time on screen since the link button was last used.
    private var sinceLink = PlayerEngine.linkGapSeconds
    /// The addresses already given out to load ahead, in this opening of a story.
    private var asked: Set<URL> = []
    /// The part each story was left at, for going back to it.
    private var leftAt: [String: (id: String, index: Int)] = [:]

    init?(stories: [Story], initialIndex: Int, configuration: StoryConfiguration,
          record: @escaping (StoryConfiguration, String) -> Void = { ViewLedger.shared.recordOnce($0, storyID: $1) },
          count: @escaping (StoryConfiguration, String, EngagementEvent, Int?) -> Void = {
              EngagementLedger.shared.recordOnce($0, storyID: $1, event: $2, quarter: $3)
          }) {
        guard !stories.isEmpty else { return nil }
        self.stories = stories
        self.given = stories
        let index = Self.resolveIndex(stories, id: nil, index: initialIndex)
        self.index = index
        self.parts = stories[index].shownParts
        self.configuration = configuration
        self.record = record
        self.count = count
    }

    var story: Story { stories[index] }
    var part: StoryPart { parts[partIndex] }
    var isTurning: Bool { turn != 0 }
    /// How far the turn has got, 0 to 1, before its curve.
    var turnFraction: Double { turnLength > 0 ? min(1, max(0, turnElapsed / turnLength)) : 1 }
    /// The part before stays on screen until this one has a picture, so that no dark frame shows between two
    /// parts. Not for long: a slow one gets the dark screen and the spinner.
    var coversPrevious: Bool {
        isNextPart && !isDrawn && !isFailed
            && (isLoaded ? loadedFor < Self.drawnSeconds : waited < Self.coverSeconds)
    }
    /// The picture timer does not run.
    var isStopped: Bool { isPaused || isHeld || !isActive || !isLoaded || isTurning }
    /// A video should be playing (it may still be loading).
    var wantsPlayback: Bool { !(isPaused || isHeld || !isActive || isFailed || isClosed || isTurning) }
    /// A video that should be playing stands still: it is loading.
    var isStalled: Bool { part.kind == .video && wantsPlayback && stillFor >= Self.stallSpinSeconds - 0.000_001 }

    /// The same story (by id) if it is still there, otherwise the nearest valid position to where it was.
    static func resolveIndex(_ stories: [Story], id: String?, index: Int) -> Int {
        if let id {
            if stories.indices.contains(index), stories[index].id == id { return index }
            if let found = stories.firstIndex(where: { $0.id == id }) { return found }
        }
        return min(max(0, index), max(0, stories.count - 1))
    }

    func start() { open(0, direction: 0) }

    /// Another story is on screen. With a direction it comes with a turn.
    private func open(_ at: Int, direction: Int) {
        opening += 1
        let mine = opening
        isEnded = false
        turnLength = direction == 0 ? 0 : turnSeconds()
        turn = turnLength > 0 ? direction : 0
        turnElapsed = 0
        hasTurnStepped = false
        asked = []
        parts = story.shownParts
        show(at, nextPart: false)
        if mine == opening && !isTurning && !isClosed { arrive() }
    }

    private func show(_ at: Int, nextPart: Bool) {
        generation += 1
        // The part left behind may still have held an older link.
        parts = story.shownParts
        partIndex = at
        isAsking = false
        resumeSeconds = 0
        isNextPart = nextPart
        progress = 0
        elapsed = 0
        failedFor = 0
        waited = 0
        loadedFor = 0
        restartStallClock()
        isLoaded = false
        isDrawn = false
        isFailed = false
        isPaused = false
        sinceLink = Self.linkGapSeconds // another link button: usable at once
        let seconds = part.durationSeconds ?? 0
        hasLength = seconds > 0 && seconds.isFinite
        duration = hasLength ? min(seconds, Self.maxSeconds) : Self.imageSeconds
        leftAt[story.id] = (part.id, partIndex)
        onShow?()
    }

    private func arrive() {
        record(configuration, story.id)
        onArrive?()
    }

    func endTurn() {
        guard isTurning, !isClosed else { return }
        turn = 0
        arrive()
        onChange?()
    }

    /// The part a story opens at: going back the one where it was left, otherwise the first.
    private func openingPart(_ story: Story, _ delta: Int) -> Int {
        guard delta < 0, let left = leftAt[story.id] else { return 0 }
        let list = story.shownParts
        return list.firstIndex { $0.id == left.id } ?? min(left.index, list.count - 1)
    }

    /// The pictures to load ahead now: of the next part, and of the part the story before and the one after
    /// would open at. A video gives its poster: videos are never loaded ahead. Each is given once for a story
    /// that is opened, not again at every part.
    func ahead() -> [URL] {
        guard !isClosed else { return [] }
        var next: [StoryPart] = []
        if partIndex + 1 < parts.count { next.append(parts[partIndex + 1]) }
        for delta in [1, -1] where stories.indices.contains(index + delta) {
            let other = stories[index + delta]
            next.append(other.shownParts[openingPart(other, delta)])
        }
        return next.compactMap { part in
            guard let url = part.kind == .image ? part.mediaURL : part.posterURL, asked.insert(url).inserted
            else { return nil }
            return url
        }
    }

    /// One step forward or back: to the part next to this one, or to the story next to this one.
    func go(_ delta: Int) {
        guard !isClosed, !isTurning else { return } // ignored during the turn, not saved
        let inside = partIndex + delta
        if parts.indices.contains(inside) { return show(inside, nextPart: true) }
        let to = index + delta
        if to >= stories.count { return close() }
        guard to >= 0 else { return } // back on the very first part does nothing
        leave()
        index = to
        open(openingPart(story, delta), direction: delta)
    }

    func setStories(_ new: [Story]) {
        guard !isClosed else { return }
        if new.isEmpty { return close() }
        if new == given { return }
        given = new
        let kept = story.id
        let to = Self.resolveIndex(new, id: kept, index: index)
        if new[to].id != kept { leave() }
        let shown = part
        stories = new
        index = to
        // A removed story gives its place without a turn.
        if story.id != kept { return open(0, direction: 0) }
        let list = story.shownParts
        var at = list.firstIndex { $0.id == shown.id }
        // One part became several, or several one: the story itself has no part id, so there the same file counts.
        if at == nil, shown.id.isEmpty || list[0].id.isEmpty {
            at = list.firstIndex { FreshLinks.sameFile($0.mediaURL, shown.mediaURL) }
        }
        parts = list
        guard let at else { return show(min(partIndex, list.count - 1), nextPart: true) } // the one now in its place
        partIndex = at
        leftAt[story.id] = (part.id, partIndex)
        // A part that did not load takes a new link of its file at once.
        keep(shown, reloads: isFailed && part.mediaURL != shown.mediaURL)
        onChange?()
    }

    /// New links for the same stories, from a list asked for in the background: the set and the order of the
    /// stories and parts stay, so nothing moves under the viewer.
    func refreshLinks(_ fresh: [Story]) {
        guard !isClosed else { return }
        let merged = FreshLinks.merge(stories, with: fresh)
        guard merged != stories else { return }
        let shown = part
        stories = merged
        parts = story.shownParts
        keep(shown, reloads: false)
        onChange?()
    }

    /// The part on screen after its list changed. What is running keeps its address while the file is the
    /// same; another file has to load first.
    private func keep(_ shown: StoryPart, reloads: Bool) {
        if !reloads && FreshLinks.sameFile(part.mediaURL, shown.mediaURL) {
            parts[partIndex].mediaURL = shown.mediaURL
            if let new = part.posterURL, let old = shown.posterURL, FreshLinks.sameFile(new, old) {
                parts[partIndex].posterURL = old
            }
        } else {
            reload()
        }
    }

    /// The part on screen loads again.
    private func reload() {
        generation += 1
        restartStallClock()
        isAsking = false
        isLoaded = false
        isDrawn = false
        isFailed = false
    }

    /// One second try for a part that did not load: with the link a newer list here already has, or with one
    /// asked for now. After a connection that went silent the same link counts too. The time until it moves on
    /// runs from the failure either way.
    private func tryAgain(silent: Bool) {
        guard tried.insert([story.id, part.id]).inserted else { return }
        if let newer = FreshLinks.find(part, in: story), newer.mediaURL != part.mediaURL { return use(newer) }
        guard let ask else { return }
        isAsking = true
        let asked = generation
        ask { [weak self] list in self?.answered(list, to: asked, silent: silent) }
    }

    private func answered(_ list: [Story]?, to asked: Int, silent: Bool) {
        // The other parts take their new links, so that they do not fail first.
        if let list { refreshLinks(list) }
        guard asked == generation, !isClosed, isAsking else { return }
        isAsking = false
        if let other = list?.first(where: { $0.id == story.id }),
           let new = FreshLinks.find(part, in: other), silent || new.mediaURL != part.mediaURL {
            use(new)
        }
        onChange?()
    }

    private func use(_ new: StoryPart) {
        if part.kind == .video && progress > 0 { resumeSeconds = progress * duration }
        parts[partIndex] = new
        reload()
    }

    func mediaLoaded(_ generation: Int, videoSeconds: Double? = nil) {
        guard generation == self.generation, !isClosed else { return }
        if let videoSeconds, videoSeconds > 0, videoSeconds.isFinite {
            duration = videoSeconds
            hasLength = true
        }
        isLoaded = true
        if part.kind == .image { isDrawn = true }
        onChange?()
    }

    /// A video has its first frame on screen.
    func mediaDrawn(_ generation: Int) {
        guard generation == self.generation, !isClosed, !isDrawn else { return }
        isDrawn = true
        onChange?()
    }

    /// `silent`: nothing came from the server any more, so the link itself may well be good.
    func mediaFailed(_ generation: Int, silent: Bool = false) {
        guard generation == self.generation, !isClosed, !isFailed else { return }
        isFailed = true
        failedFor = 0
        tryAgain(silent: silent)
        onChange?()
    }

    func videoProgress(_ generation: Int, seconds: Double) {
        guard generation == self.generation, !isClosed, seconds.isFinite else { return }
        if abs(seconds - position) > 0.001 {
            position = seconds
            restartStallClock()
        }
        progress = min(1, max(0, seconds / duration))
        onChange?()
    }

    /// Bytes of the video arrived: a connection that is slow, not broken.
    func videoData(_ generation: Int) {
        guard generation == self.generation else { return }
        dryFor = 0
    }

    /// Standing still is counted anew: after the video moved, a pause, a hold or the background.
    private func restartStallClock() {
        stillFor = 0
        dryFor = 0
    }

    func videoEnded(_ generation: Int) {
        guard generation == self.generation else { return }
        finish()
    }

    /// Time passing on screen.
    func tick(_ delta: TimeInterval) {
        guard !isClosed else { return }
        sinceLink += delta
        let covered = coversPrevious
        if !isLoaded { waited += delta } else if !isDrawn { loadedFor += delta }
        if isTurning {
            // The first step after the turn began also holds the time it took to build the new side.
            turnElapsed += hasTurnStepped ? delta : min(delta, Self.firstStepSeconds)
            hasTurnStepped = true
            if turnElapsed >= turnLength - 0.000_001 { return endTurn() }
            onChange?()
            return
        }
        if covered && !coversPrevious { onChange?() }
        if isFailed {
            if isPaused || isHeld || !isActive {
                failedFor = 0
                return
            }
            failedFor += delta
            if failedFor >= Self.failedSeconds - 0.000_001 { go(1) }
            return
        }
        if part.kind == .video {
            // A video whose connection broke may say nothing at all, so it is watched here.
            guard wantsPlayback else { return }
            let wasStalled = isStalled
            stillFor += delta
            dryFor += delta
            if dryFor >= Self.stallSeconds - 0.000_001 { return mediaFailed(generation, silent: true) }
            if isStalled != wasStalled { onChange?() }
            return
        }
        guard !isStopped else { return }
        elapsed += delta
        progress = min(1, elapsed / duration)
        if elapsed >= duration - 0.000_001 { finish() } else { onChange?() }
    }

    func togglePause() { isPaused.toggle(); restartStallClock(); onChange?() }
    func pauseForLink() { isPaused = true; restartStallClock(); onChange?() }
    func setHeld(_ held: Bool) { guard held != isHeld else { return }; isHeld = held; restartStallClock(); onChange?() }
    func toggleMute() { isMuted.toggle(); onChange?() }

    func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        restartStallClock()
        if active { sinceLink = Self.linkGapSeconds } // back from the link
        // Gone to the background during a turn: it ends at the new story, which stays paused.
        if !active && isTurning && !isClosed {
            isPaused = true
            endTurn()
        }
        onChange?()
    }

    /// The part played to its end: on to the next one. After the last part the story is finished.
    private func finish() {
        guard !isClosed else { return }
        if partIndex == parts.count - 1 && !isEnded && !isFailed {
            isEnded = true
            count(configuration, story.id, .finished, nil)
        }
        onChange?() // the bar is full on the side that is left
        go(1)
    }

    /// The viewer is leaving the story on screen. Before its end that counts as left early, with the quarter
    /// reached, but only when the app is in front at that moment. Going to the background is not leaving: it
    /// only pauses, and whatever takes the player away there sends nothing. `inFront` is for a caller that
    /// looked earlier, when the leaving began.
    func leave(inFront: Bool? = nil) {
        // generation 0: no story was shown yet. A story still turning in was never there to be left.
        guard !isClosed, !isEnded, !isFailed, generation > 0, !isTurning, inFront ?? (isActive || appInFront())
        else { return }
        isEnded = true
        // A video that never said how long it is adds nothing of its own.
        let own = part.kind == .video && !hasLength ? 0 : progress
        let share = (Double(partIndex) + own) / Double(parts.count)
        guard share.isFinite else { return }
        count(configuration, story.id, .closed, max(1, min(4, Int(share * 4) + 1)))
    }

    func tapped() {
        guard !isClosed else { return }
        count(configuration, story.id, .tapped, nil)
    }

    /// The link button was used: counts it and pauses. False: do not open the link, because this is the second
    /// of two quick taps, or there is nothing to open it for.
    func useLink() -> Bool {
        guard !isClosed, !isTurning, sinceLink >= Self.linkGapSeconds else { return false }
        sinceLink = 0
        tapped()
        pauseForLink()
        return true
    }

    /// The player was taken away: no more stories and no more counting.
    func end() { isClosed = true }

    func close() {
        guard !isClosed else { return }
        leave()
        isClosed = true
        onClose?()
    }
}
