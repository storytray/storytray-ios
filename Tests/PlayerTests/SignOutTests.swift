import UIKit
import XCTest
@testable import StoryTray

/// A sign-out with the player open: a changed or removed viewer id, another app key or another server closes
/// it, and nothing of its stories is counted with the new settings. A first viewer id is not a sign-out.
@MainActor
final class SignOutPlayerTests: XCTestCase {
    private var viewed: [String] = []
    private var counted: [String] = []
    private var closes = 0

    private let old = StoryConfiguration(apiKey: "k", viewerId: "old")

    private func player(_ configuration: StoryConfiguration, _ stories: [Story]) -> StoryPlayerViewController {
        let player = StoryPlayerViewController(stories: stories, configuration: configuration)
        player.isAppInFront = { true }
        player.record = { [unowned self] c, id in viewed.append("\(id) \(c.apiKey) \(c.viewerId ?? "-")") }
        player.count = { [unowned self] c, id, event, _ in
            counted.append("\(id) \(event) \(c.apiKey) \(c.viewerId ?? "-")")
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

    private func assertSignOut(_ new: StoryConfiguration, file: StaticString = #filePath, line: UInt = #line) {
        viewed = []
        counted = []
        closes = 0
        let p = player(old, [story("a"), story("b")])
        let container = onScreen(p)
        p.configuration = new
        XCTAssertEqual(closes, 1, file: file, line: line)
        XCTAssertEqual(p.engine?.isClosed, true, file: file, line: line)
        // Nothing that comes later counts anything.
        p.update(stories: [story("c")])
        p.engine?.tick(60)
        p.engine?.go(1)
        XCTAssertEqual(viewed, ["a k old"], file: file, line: line)
        XCTAssertEqual(counted, ["a closed k old"], file: file, line: line)
        XCTAssertNotNil(container)
    }

    func testANewViewerIdClosesThePlayer() {
        assertSignOut(.init(apiKey: "k", viewerId: "new"))
    }

    func testARemovedViewerIdClosesThePlayer() {
        assertSignOut(.init(apiKey: "k"))
        assertSignOut(.init(apiKey: "k", viewerId: "  "))
    }

    func testAnotherKeyClosesThePlayer() {
        assertSignOut(.init(apiKey: "other", viewerId: "old"))
    }

    func testAnotherServerClosesThePlayer() {
        assertSignOut(.init(apiKey: "k", viewerId: "old", apiBase: "https://other.example.com"))
    }

    func testTheSameSettingsWrittenDifferentlyKeepItOpen() {
        let p = player(old, [story("a")])
        let container = onScreen(p)
        p.configuration = .init(apiKey: "k", viewerId: " old ", label: "Guest",
                                apiBase: StoryConfiguration.defaultAPIBase + "/")
        XCTAssertEqual(closes, 0)
        XCTAssertEqual(viewed, ["a k old"])
        XCTAssertNotNil(container)
    }

    func testAFirstViewerIdKeepsThePlayerAndCountsTheStoryOnce() {
        let p = player(.init(apiKey: "k"), [story("a"), story("b")])
        let container = onScreen(p)
        p.configuration = .init(apiKey: "k", viewerId: "new")
        p.configuration = .init(apiKey: "k", viewerId: "new", label: "Guest")
        XCTAssertEqual(closes, 0)
        XCTAssertEqual(p.engine?.isClosed, false)
        XCTAssertEqual(viewed, ["a k -", "a k new"])
        XCTAssertNotNil(container)
    }

    func testAFirstViewerIdDuringATurnCountsTheStoryThatArrives() {
        let p = player(.init(apiKey: "k"), [story("a"), story("b")])
        let container = onScreen(p)
        p.engine?.turnSeconds = { 0.35 }
        p.engine?.go(1)
        p.configuration = .init(apiKey: "k", viewerId: "new")
        XCTAssertEqual(viewed, ["a k -"])
        p.engine?.tick(1) // the first step of a turn counts for little
        p.engine?.tick(1)
        XCTAssertEqual(viewed, ["a k -", "b k new"])
        XCTAssertNotNil(container)
    }

    func testASignOutClosesAPlayerThatStillWaitsForItsStories() {
        let p = player(old, [])
        let container = onScreen(p)
        p.configuration = .init(apiKey: "k")
        XCTAssertEqual(closes, 1)
        p.update(stories: [story("a")])
        XCTAssertEqual(viewed, [])
        XCTAssertNotNil(container)
    }

    func testAPlayerThatIsNotOnTheScreenYetTakesTheNewSettings() {
        let p = player(old, [story("a")])
        p.configuration = .init(apiKey: "k", viewerId: "new")
        XCTAssertEqual(closes, 0)
        let container = onScreen(p)
        XCTAssertEqual(viewed, ["a k new"])
        XCTAssertNotNil(container)
    }

    private func engaged(_ key: String, _ viewer: String, _ engagement: Bool = true) -> StoryConfiguration {
        .init(apiKey: key, viewerId: viewer, engagement: engagement)
    }

    /// What is counted when an open player with `from` gets `to`.
    private func numbers(from: StoryConfiguration, to: StoryConfiguration, andCloses: Bool) -> [String] {
        counted = []
        let p = player(from, [story("a")])
        // As the ledger: nothing with engagement off.
        p.count = { [unowned self] c, id, event, _ in
            if c.engagement { counted.append("\(id) \(event) \(c.apiKey) \(c.viewerId ?? "-")") }
        }
        let container = onScreen(p)
        p.configuration = to
        if andCloses { p.close() }
        p.engine?.tick(60)
        XCTAssertNotNil(container)
        return counted
    }

    func testTheNumberOfTheStoryLeftGoesOutWithTheOldSettings() {
        for andCloses in [false, true] {
            for new in [engaged("k", "new"), engaged("other", "old"), engaged("other", "new")] {
                XCTAssertEqual(numbers(from: engaged("k", "old"), to: new, andCloses: andCloses), ["a closed k old"])
            }
            // Off before, or off now: nothing.
            XCTAssertEqual(numbers(from: engaged("k", "old", false), to: engaged("k", "new"), andCloses: andCloses), [])
            XCTAssertEqual(numbers(from: engaged("k", "old"), to: engaged("k", "new", false), andCloses: andCloses), [])
        }
    }

    /// The row, its player, the real ledger and a server: the old number, and later the new viewer's own.
    func testTheNewViewersOwnNumberIsStillSentLater() async throws {
        let server = try FakeServer { _ in FakeServer.Reply(body: storiesJSON(["a", "b"])) }
        defer { server.stop() }
        let first = UUID().uuidString, second = UUID().uuidString
        func settings(_ key: String, _ viewer: String) -> StoryConfiguration {
            .init(apiKey: key, viewerId: viewer, apiBase: server.base, engagement: true)
        }
        func sent() -> [String] {
            server.requests.filter { $0.path == "/api/v1/engagement" }
                .map { "\($0.headers["x-api-key"] ?? "-") \($0.body["storyId"] ?? "-") \($0.body["event"] ?? "-")" }
        }
        let ring = StoryRingView(feed: StoryFeed(configuration: settings("k", first)))
        await waitUntil("the list") { ring.feed.stories.count == 2 }
        let p = ring.makePlayer(at: 0)
        p.isAppInFront = { true }
        let container = onScreen(p)

        ring.feed.update(settings("k2", second))
        await waitUntil("the old number") { sent() == ["k a closed"] }
        await waitUntil("the new list") { ring.feed.stories.count == 2 }

        let next = ring.makePlayer(at: 0)
        next.isAppInFront = { true }
        let other = onScreen(next)
        next.close()
        await waitUntil("the new number") { sent() == ["k a closed", "k2 a closed"] }
        XCTAssertNotNil(container)
        XCTAssertNotNil(other)
    }

    /// The row and its player against a server: what really goes out.
    private func ring(viewerId: String?, _ server: FakeServer) async -> (StoryRingView, StoryPlayerViewController) {
        let ring = StoryRingView(feed: StoryFeed(configuration: .init(apiKey: "k", viewerId: viewerId, apiBase: server.base)))
        await waitUntil("the list") { ring.feed.stories.count == 2 }
        let p = ring.makePlayer(at: 0) // as a tap on the row does
        p.isAppInFront = { true }
        p.onClose = { [unowned self] in closes += 1 }
        return (ring, p)
    }

    private func views(_ server: FakeServer) -> [String] {
        server.requests.filter { $0.method == "POST" && $0.path.hasSuffix("/view") }
            .map { $0.body["viewerId"] as? String ?? "-" }
    }

    func testARowThatGetsANewViewerClosesItsPlayerAndSendsNothingForTheNewOne() async throws {
        let server = try FakeServer { _ in FakeServer.Reply(body: storiesJSON(["a", "b"])) }
        defer { server.stop() }
        // Viewers of their own: a view is sent once per viewer and story, also over several test runs.
        let first = UUID().uuidString, second = UUID().uuidString
        let (ring, p) = await ring(viewerId: first, server)
        let container = onScreen(p)
        await waitUntil("the view") { self.views(server) == [first] }

        ring.feed.update(.init(apiKey: "k", viewerId: second, apiBase: server.base))
        XCTAssertEqual(ring.feed.stories, [], "the old circles are gone at once")
        XCTAssertEqual(closes, 1)
        XCTAssertEqual(p.engine?.isClosed, true)
        p.engine?.tick(60)
        await waitUntil("the new list") { ring.feed.stories.count == 2 }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(views(server), [first])
        XCTAssertNotNil(container)
    }

    func testARowThatGetsItsFirstViewerKeepsThePlayerAndSendsOneView() async throws {
        let server = try FakeServer { _ in FakeServer.Reply(body: storiesJSON(["a", "b"])) }
        defer { server.stop() }
        let viewer = UUID().uuidString
        let (ring, p) = await ring(viewerId: nil, server)
        let container = onScreen(p)

        ring.feed.update(.init(apiKey: "k", viewerId: viewer, apiBase: server.base))
        XCTAssertEqual(ring.feed.stories.map(\.id), ["a", "b"], "the list stays")
        await waitUntil("the view") { self.views(server) == [viewer] }
        await waitUntil("the new list") { !ring.feed.isLoading }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(views(server), [viewer])
        XCTAssertEqual(closes, 0)
        XCTAssertEqual(p.engine?.isClosed, false)
        XCTAssertNotNil(container)
    }
}
