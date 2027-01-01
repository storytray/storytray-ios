import UIKit
import XCTest
@testable import StoryTray

/// A closed player never starts again (rule 80), and the bars mirror in right-to-left (rule 81).
@MainActor
final class ClosedPlayerTests: XCTestCase {
    private var viewed: [String] = []
    private var shown: [String] = []
    private var counted: [String] = []
    private var closes = 0

    private func player(_ stories: [Story], load: Bool = true) -> StoryPlayerViewController {
        let player = StoryPlayerViewController(stories: stories, configuration: .init(apiKey: "k"))
        player.record = { [unowned self] _, id in viewed.append(id) }
        player.count = { [unowned self] _, id, event, _ in counted.append("\(id) \(event)") }
        player.onStoryShown = { [unowned self] story, _ in shown.append(story.id) }
        player.onClose = { [unowned self] in closes += 1 }
        if load { player.loadViewIfNeeded() }
        return player
    }

    private func appear(_ player: UIViewController) {
        player.beginAppearanceTransition(true, animated: false)
        player.endAppearanceTransition()
    }

    private func disappear(_ player: UIViewController) {
        player.beginAppearanceTransition(false, animated: false)
        player.endAppearanceTransition()
    }

    private func assertNothingStarted(_ player: StoryPlayerViewController, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNil(player.engine, file: file, line: line)
        XCTAssertEqual(viewed, [], "no view is sent", file: file, line: line)
        XCTAssertEqual(shown, [], "no story is shown", file: file, line: line)
        XCTAssertEqual(counted, [], "nothing is counted", file: file, line: line)
    }

    func testStoriesThatArriveAfterCloseStartNothing() {
        let p = player([])
        p.close()
        p.update(stories: [story("a")])
        p.update(stories: [story("b")])
        p.close()
        assertNothingStarted(p)
        XCTAssertEqual(closes, 1)
    }

    func testClosedBeforeTheViewWasLoadedNeverStarts() {
        let p = player([story("a")], load: false)
        p.close()
        p.loadViewIfNeeded()
        appear(p)
        assertNothingStarted(p)
        XCTAssertEqual(closes, 1)
    }

    func testTheAccessibilityEscapeAndTheCloseButtonCountAsClosing() {
        let ways: [(StoryPlayerViewController) -> Void] = [
            { _ = $0.accessibilityPerformEscape() }, { $0.closeButton.action?() },
        ]
        for close in ways {
            let p = player([])
            close(p)
            p.update(stories: [story("a")])
            assertNothingStarted(p)
        }
        XCTAssertEqual(closes, 2)
    }

    func testDismissedByTheAppBeforeStoriesArrivedStartsNothing() {
        let p = player([])
        appear(p)
        disappear(p)
        p.update(stories: [story("a")])
        assertNothingStarted(p)
        XCTAssertEqual(closes, 0, "onClose is for the viewer and close()")
    }

    func testDismissedByTheAppWithAStoryShownStartsNoOtherStory() {
        let p = player([story("a")])
        appear(p)
        disappear(p)
        p.update(stories: [story("b")])
        XCTAssertEqual(viewed, ["a"])
        XCTAssertEqual(shown, ["a"])
        XCTAssertEqual(counted, ["a closed"])
    }

    func testRemovedWithTheScreensUnderAnotherScreenStartsNothing() {
        let p = player([])
        let container = UIViewController()
        container.addChild(p)
        p.didMove(toParent: container)
        appear(p)
        disappear(p) // covered
        p.willMove(toParent: nil)
        p.removeFromParent()
        p.update(stories: [story("a")])
        assertNothingStarted(p)
    }

    func testCoveredByAnotherScreenStillTakesTheStories() {
        let p = player([])
        let container = UIViewController()
        container.addChild(p)
        p.didMove(toParent: container)
        appear(p)
        disappear(p)
        p.update(stories: [story("a")])
        XCTAssertEqual(p.engine?.story.id, "a")
        XCTAssertEqual(p.engine?.isClosed, false)
    }

    func testALateListFromTheFeedStartsNothing() async throws {
        let server = try FakeServer { _ in
            var reply = FakeServer.Reply(body: storiesJSON(["a"]))
            reply.delay = 0.3
            return reply
        }
        defer { server.stop() }
        for dismissed in [false, true] {
            let feed = StoryFeed(configuration: .init(apiKey: "k", apiBase: server.base),
                                 transport: Transport(session: Transport.makeSession(), timeout: 2))
            let p = player([])
            p.follow(feed)
            appear(p)
            if dismissed { disappear(p) } else { p.close() }
            await feed.task?.value
            XCTAssertEqual(feed.stories.map(\.id), ["a"])
            assertNothingStarted(p)
        }
        XCTAssertEqual(closes, 1)
    }

    func testPresentedAgainAfterClosingItGoesAtOnce() async {
        let p = player([])
        let below = Below()
        p.screenBelow = below
        p.close()
        XCTAssertEqual(below.dismissals, 1)
        appear(p)
        await waitUntil("the closed player to leave again") { below.dismissals == 2 }
        p.update(stories: [story("a")])
        assertNothingStarted(p)
        XCTAssertEqual(closes, 1)
    }

    func testASwipeAwayTakenBackStillClosesTheEndedPlayer() async {
        for takenBack in [true, false] {
            let p = player([story("a")])
            let below = Below()
            let swiped = SwipedScreen()
            swiped.addChild(p)
            p.didMove(toParent: swiped)
            p.screenBelow = below
            p.close()
            XCTAssertEqual(below.dismissals, 0, "the screen is on its way out: a second dismiss would take the one below")
            swiped.end(cancelled: takenBack)
            if takenBack {
                await waitUntil("the ended player to leave") { below.dismissals == 1 }
            } else {
                try? await Task.sleep(nanoseconds: 100_000_000)
                XCTAssertEqual(below.dismissals, 0, "the swipe already took the player away")
            }
        }
        XCTAssertEqual(closes, 2)
    }

    // MARK: - Right-to-left

    private func bars(_ direction: UISemanticContentAttribute) -> [(track: CGRect, fill: CGRect)] {
        let bars = ProgressBarsView(frame: CGRect(x: 0, y: 0, width: 308, height: 3))
        bars.semanticContentAttribute = direction
        bars.show(count: 3, index: 1, progress: 0.25)
        bars.layoutIfNeeded()
        return bars.subviews.map { ($0.frame, $0.subviews[0].frame) }
    }

    func testBarsFillFromTheLeft() {
        let got = bars(.forceLeftToRight)
        XCTAssertEqual(got.map(\.track.minX), [0, 104, 208])
        XCTAssertEqual(got.map(\.fill.minX), [0, 0, 0])
        XCTAssertEqual(got.map(\.fill.width), [100, 25, 0])
    }

    func testBarsMirrorInRightToLeft() {
        let got = bars(.forceRightToLeft)
        XCTAssertEqual(got.map(\.track.minX), [208, 104, 0], "the first story's bar is at the right")
        XCTAssertEqual(got.map(\.fill.maxX), [100, 100, 100], "each bar fills from its right end")
        XCTAssertEqual(got.map(\.fill.width), [100, 25, 0])
    }
}

private final class Below: UIViewController {
    var dismissals = 0
    override func dismiss(animated flag: Bool, completion: (() -> Void)? = nil) {
        dismissals += 1
        completion?()
    }
}

/// A screen that is being swiped away, until `end` says whether the user took the swipe back.
private final class SwipedScreen: UIViewController {
    private var swipe: Swipe? = Swipe()
    override var isBeingDismissed: Bool { swipe != nil }
    override var transitionCoordinator: UIViewControllerTransitionCoordinator? { swipe }

    func end(cancelled: Bool) {
        let ended = swipe
        swipe = nil
        ended?.isCancelled = cancelled
        ended?.completions.forEach { $0(ended!) }
    }
}

private final class Swipe: NSObject, UIViewControllerTransitionCoordinator {
    typealias Block = (UIViewControllerTransitionCoordinatorContext) -> Void
    var completions: [Block] = []
    var isCancelled = false
    let isAnimated = true
    let presentationStyle = UIModalPresentationStyle.fullScreen
    let initiallyInteractive = true
    let isInterruptible = false
    let isInteractive = true
    let transitionDuration: TimeInterval = 0.3
    let percentComplete: CGFloat = 0.3
    let completionVelocity: CGFloat = 1
    let completionCurve = UIView.AnimationCurve.linear
    let containerView = UIView()
    let targetTransform = CGAffineTransform.identity
    func viewController(forKey key: UITransitionContextViewControllerKey) -> UIViewController? { nil }
    func view(forKey key: UITransitionContextViewKey) -> UIView? { nil }

    func animate(alongsideTransition animation: Block?, completion: Block?) -> Bool {
        if let completion { completions.append(completion) }
        return true
    }

    func animateAlongsideTransition(in view: UIView?, animation: Block?, completion: Block?) -> Bool {
        animate(alongsideTransition: animation, completion: completion)
    }

    func notifyWhenInteractionEnds(_ handler: @escaping Block) {}
    func notifyWhenInteractionChanges(_ handler: @escaping Block) {}
}
