import UIKit
import XCTest
@testable import StoryTray

/// `StoryPlayer.closeCurrent()` closes the open player for an app that does not hold it. These tests have no
/// window, so a container stands in for the screen the player is on.
@MainActor
final class CloseCurrentTests: XCTestCase {
    private var viewed: [String] = []
    private var counted: [String] = []
    private var closes = 0

    private func player(_ stories: [Story], viewerId: String? = nil) -> StoryPlayerViewController {
        let player = StoryPlayerViewController(stories: stories,
                                               configuration: .init(apiKey: "k", viewerId: viewerId))
        player.isAppInFront = { true }
        player.record = { [unowned self] _, id in viewed.append(id) }
        player.count = { [unowned self] configuration, id, event, _ in
            counted.append("\(id) \(event) \(configuration.viewerId ?? "-")")
        }
        player.onClose = { [unowned self] in closes += 1 }
        return player
    }

    private func onScreen(_ player: StoryPlayerViewController) -> UIViewController {
        let container = UIViewController()
        container.addChild(player)
        player.didMove(toParent: container)
        player.beginAppearanceTransition(true, animated: false)
        player.endAppearanceTransition()
        return container
    }

    func testAPlayerFromARowThatWasRemoved() async throws {
        let server = try FakeServer { _ in FakeServer.Reply(body: storiesJSON(["a", "b"])) }
        defer { server.stop() }
        func views() -> Int { server.requests.filter { $0.method == "POST" }.count }
        // A viewer of its own: a view is sent once per viewer and story, also over several test runs.
        var ring: StoryRingView? = StoryRingView(feed: StoryFeed(configuration: .init(apiKey: "k", viewerId: UUID().uuidString, apiBase: server.base)))
        await waitUntil("the list") { ring!.feed.stories.count == 2 }
        let p = ring!.makePlayer(at: 0) // as a tap on the row does
        p.isAppInFront = { true }
        p.onClose = { [unowned self] in closes += 1 }
        let container = onScreen(p)
        await waitUntil("the view") { views() == 1 }
        ring = nil

        StoryPlayer.closeCurrent()
        StoryPlayer.closeCurrent()
        XCTAssertEqual(closes, 1)
        XCTAssertEqual(p.engine?.isClosed, true)
        p.engine?.tick(60)
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(views(), 1, "no view after closing")
        XCTAssertEqual(closes, 1)
        XCTAssertNotNil(container)
    }

    func testWithoutAnOpenPlayerNothingHappens() {
        StoryPlayer.closeCurrent()
        // Made and even loaded, but not on the screen: the app may still open it.
        let kept = player([story("a")])
        kept.loadViewIfNeeded()
        StoryPlayer.closeCurrent()
        XCTAssertEqual(closes, 0)
        XCTAssertEqual(counted, [])
        XCTAssertEqual(kept.engine?.isClosed, false)
    }

    func testAPlayerUnderAnotherScreenIsClosedOnceWithItsOwnSettings() {
        let p = player([story("a"), story("b")], viewerId: "old-viewer")
        let container = onScreen(p)
        p.beginAppearanceTransition(false, animated: false) // another screen covers it
        p.endAppearanceTransition()

        StoryPlayer.closeCurrent()
        StoryPlayer.closeCurrent()
        XCTAssertEqual(closes, 1)
        XCTAssertEqual(counted, ["a closed old-viewer"])
        p.engine?.tick(60)
        p.update(stories: [story("b")])
        XCTAssertEqual(viewed, ["a"])
        XCTAssertNotNil(container)
    }

    func testAPlayerThatStillWaitsForItsStories() {
        let p = player([])
        let container = onScreen(p)
        StoryPlayer.closeCurrent()
        XCTAssertEqual(closes, 1)
        p.update(stories: [story("a")])
        XCTAssertNil(p.engine)
        XCTAssertEqual(viewed, [])
        XCTAssertEqual(counted, [])
        XCTAssertNotNil(container)
    }

    /// `storyPlayer` marks its player until it has presented it, one turn after making it.
    func testAPlayerThatIsStillOpening() {
        let p = player([story("a")])
        p.isOpening = true
        StoryPlayer.closeCurrent()
        XCTAssertEqual(closes, 1)
        XCTAssertNil(p.engine)
        XCTAssertEqual(viewed, [])
    }
}
