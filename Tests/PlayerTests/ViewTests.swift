import SwiftUI
import XCTest
@testable import StoryTray

@MainActor
final class ViewTests: XCTestCase {
    private func player(_ stories: [Story]) -> StoryPlayerViewController {
        // Pictures on this address never load, which is fine here: the controls are what is checked.
        let player = StoryPlayerViewController(stories: stories, configuration: .init(apiKey: "k"))
        player.record = { _, _ in }
        player.loadViewIfNeeded()
        return player
    }

    /// Two quick taps open a link once, so a test that uses it again leaves the app and returns first.
    private func comeBackFromTheLink(_ player: StoryPlayerViewController) {
        player.engine?.setActive(false)
        player.engine?.setActive(true)
    }

    func testControlLabels() {
        let p = player([story("a")])
        XCTAssertEqual(p.previousZone.accessibilityLabel, "Previous story")
        XCTAssertEqual(p.nextZone.accessibilityLabel, "Next story")
        XCTAssertEqual(p.pauseButton.accessibilityLabel, "Pause")
        XCTAssertEqual(p.closeButton.accessibilityLabel, "Close stories")
        XCTAssertTrue(p.soundButton.isHidden, "no sound button for a picture")
        p.pauseButton.action?()
        XCTAssertEqual(p.pauseButton.accessibilityLabel, "Play")
    }

    func testVideoStartsMutedWithASoundButton() {
        let p = player([story("v", kind: .video)])
        XCTAssertFalse(p.soundButton.isHidden)
        XCTAssertEqual(p.soundButton.accessibilityLabel, "Turn sound on")
        p.soundButton.action?()
        XCTAssertEqual(p.soundButton.accessibilityLabel, "Turn sound off")
    }

    func testButtonOnlyForWebLinks() {
        XCTAssertTrue(player([story("a")]).linkButton.isHidden)
        XCTAssertTrue(player([story("a", link: "myapp://x")]).linkButton.isHidden)
        let p = player([story("a", link: "https://example.com/x")])
        XCTAssertFalse(p.linkButton.isHidden)
        XCTAssertEqual(p.linkButton.title, "Open")
    }

    func testButtonPausesAndOpensTheLink() {
        let p = player([story("a", link: "https://example.com/x")])
        var opened: [URL] = []
        p.openURL = { opened.append($0) }
        p.openLink()
        XCTAssertEqual(opened.map(\.absoluteString), ["https://example.com/x"])
        XCTAssertEqual(p.engine?.isPaused, true)
        var handled: [String] = []
        p.onLink = { handled.append($0.id) }
        comeBackFromTheLink(p)
        p.openLink()
        XCTAssertEqual(handled, ["a"])
        XCTAssertEqual(opened.count, 1, "with onLink the system opens nothing")
    }

    func testListedLinkTypesGetAButton() {
        let p = player([story("a", link: "myapp://lamps")])
        XCTAssertTrue(p.linkButton.isHidden, "no button until the type is listed")
        var opened: [URL] = []
        p.openURL = { opened.append($0) }
        p.openLink()
        XCTAssertEqual(opened, [])
        p.configuration.linkSchemes = ["MyApp://"]
        XCTAssertFalse(p.linkButton.isHidden, "an open player follows the change")
        p.openLink()
        XCTAssertEqual(opened.map(\.absoluteString), ["myapp://lamps"])
        XCTAssertEqual(p.engine?.isPaused, true)
        var handled: [String] = []
        p.onLink = { handled.append($0.deepLink ?? "") }
        comeBackFromTheLink(p)
        p.openLink()
        XCTAssertEqual(handled, ["myapp://lamps"])
        p.configuration.linkSchemes = []
        XCTAssertTrue(p.linkButton.isHidden)
    }

    func testALinkNoAppCanOpenDoesNotCrash() async {
        // The real opener of the system, with a type nothing on the simulator handles.
        let player = player([story("a", link: "nobody-has-this-type://x")])
        player.configuration.linkSchemes = ["nobody-has-this-type"]
        player.openLink()
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(player.engine?.isPaused, true)
        XCTAssertEqual(player.engine?.isClosed, false)
    }

    func testCloseCallsOnCloseOnce() {
        let p = player([story("a")])
        var closes = 0
        p.onClose = { closes += 1 }
        _ = p.accessibilityPerformEscape()
        p.close()
        p.update(stories: [])
        XCTAssertEqual(closes, 1)
    }

    /// `dismiss` on a player with a screen of the app over it would remove only that screen. Package tests
    /// have no app to run a real transition in, so this checks which screen is asked to dismiss.
    func testCloseUnderAnotherScreenAsksTheScreenBelowThePlayer() {
        let p = player([story("a")])
        let below = Below()
        p.screenBelow = below
        var closes = 0
        p.onClose = { closes += 1 }
        p.close()
        XCTAssertEqual(below.dismissals, 1)
        XCTAssertEqual(closes, 1)
    }

    func testEmptyListClosesAnOpenPlayer() {
        let p = player([story("a")])
        var closes = 0
        p.onClose = { closes += 1 }
        p.update(stories: [])
        XCTAssertEqual(closes, 1)
    }

    func testOpenedEmptyWaitsForStories() {
        let p = player([])
        XCTAssertNil(p.engine)
        p.update(stories: [story("a")])
        XCTAssertEqual(p.engine?.story.id, "a")
    }

    func testAnnouncement() {
        XCTAssertEqual(StoryPlayerViewController.announcement(title: "Garden week", index: 1, count: 3), "Story 2 of 3: Garden week")
        XCTAssertEqual(StoryPlayerViewController.announcement(title: "", index: 0, count: 1), "Story 1 of 1")
    }

    func testRingLabelsSizesAndColours() {
        XCTAssertEqual(StoryRingView.label(for: story("a", title: "Sale"), position: 0, seen: false), "Open story: Sale")
        XCTAssertEqual(StoryRingView.label(for: story("a", title: ""), position: 2, seen: true), "Open story: Story 3 (seen)")
        XCTAssertEqual(StoryRingStyle().size, 68)
        XCTAssertEqual(StoryRingStyle(size: 10).circle, 48)
        XCTAssertEqual(StoryRingStyle(size: 500).circle, 120)
        XCTAssertEqual(StoryRingStyle().ringColor, UIColor(rgb: 0x6366F1))
        XCTAssertEqual(StoryRingStyle().seenColor, UIColor(rgb: 0xCBD5E1))
        XCTAssertEqual(StoryRingStyle().textColor, UIColor(rgb: 0x0F172A))
    }

    func testRingIsHiddenWithoutStoriesAndMarksSeen() async throws {
        let server = try FakeServer { _ in .init(status: 500) }
        defer { server.stop() }
        let transport = Transport(session: Transport.makeSession(), timeout: 2)
        let feed = StoryFeed(configuration: .init(apiKey: "k", apiBase: server.base), transport: transport)
        let ring = StoryRingView(feed: feed)
        var errors = 0
        ring.onError = { _ in errors += 1 }
        await feed.task?.value
        XCTAssertTrue(ring.isHidden)
        XCTAssertEqual(ring.intrinsicContentSize.height, 0)
        XCTAssertEqual(errors, 1)

        server.set { _ in .init(body: storiesJSON(["a", "b"])) }
        ring.reload()
        await feed.task?.value
        await waitUntil("the row to show") { !ring.isHidden }
        XCTAssertGreaterThan(ring.intrinsicContentSize.height, 68)

        let p = ring.makePlayer(at: 1)
        p.record = { _, _ in }
        p.loadViewIfNeeded()
        XCTAssertTrue(feed.isSeen(feed.stories[1]))
        XCTAssertFalse(feed.isSeen(feed.stories[0]))

        server.set { _ in .init(body: storiesJSON([])) }
        var closes = 0
        p.onClose = { closes += 1 }
        ring.reload()
        await waitUntil("the empty list to close the player") { closes == 1 }
    }

    /// An app can have its own story order: same stories, same updatedAt, another order.
    func testNewOrderWithSameUpdatedAtIsFollowed() async throws {
        let server = try FakeServer { _ in .init(body: storiesJSON(["a", "b", "c"])) }
        defer { server.stop() }
        let transport = Transport(session: Transport.makeSession(), timeout: 2)
        let feed = StoryFeed(configuration: .init(apiKey: "k", apiBase: server.base), transport: transport)
        await feed.task?.value
        let ring = StoryRingView(feed: feed)
        ring.frame = CGRect(x: 0, y: 0, width: 400, height: ring.style.rowHeight)
        func ringLabels() -> [String] {
            ring.layoutIfNeeded()
            ring.collection.layoutIfNeeded()
            return (0..<3).compactMap { ring.collection.cellForItem(at: IndexPath(item: $0, section: 0))?.accessibilityLabel }
        }
        XCTAssertEqual(ringLabels(), ["Open story: Story a", "Open story: Story b", "Open story: Story c"])

        let p = ring.makePlayer(at: 1)
        p.record = { _, _ in }
        p.loadViewIfNeeded()
        let stamps = feed.stories.map(\.updatedAt)

        server.set { _ in .init(body: storiesJSON(["c", "a", "b"])) }
        ring.reload()
        await feed.task?.value
        XCTAssertEqual(feed.stories.map(\.id), ["c", "a", "b"])
        XCTAssertEqual(feed.stories.map(\.updatedAt), stamps)
        await waitUntil("the row to take the new order") { ringLabels().first == "Open story: Story c" }
        XCTAssertEqual(ringLabels(), ["Open story: Story c", "Open story: Story a", "Open story: Story b (seen)"])
        XCTAssertEqual(p.engine?.stories.map(\.id), ["c", "a", "b"])
        XCTAssertEqual(p.engine?.story.id, "b", "the open story stays")
        XCTAssertEqual(p.engine?.index, 2)
        p.engine?.go(-1)
        XCTAssertEqual(p.engine?.story.id, "a", "back and forward follow the new order")
    }
}

/// Stands for the app's screen under the player.
private final class Below: UIViewController {
    var dismissals = 0
    override func dismiss(animated flag: Bool, completion: (() -> Void)? = nil) {
        dismissals += 1
        completion?()
    }
}
