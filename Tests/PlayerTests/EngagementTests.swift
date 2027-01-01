import UIKit
import XCTest
@testable import StoryTray

/// Engagement numbers, against a fake server on this machine. All data is invented.
@MainActor
final class EngagementTests: XCTestCase {
    private var server: FakeServer!
    private var ledger = EngagementLedger()
    private let transport = Transport(session: Transport.makeSession(), timeout: 2)
    private var sends: [Task<Void, Never>] = []

    override func setUp() async throws {
        server = try FakeServer { _ in .init(body: #"{"ok":true}"#) }
        ledger = EngagementLedger()
        sends = []
    }

    override func tearDown() async throws { server.stop() }

    private func configuration(on: Bool = true, viewer: String? = "u_1") -> StoryConfiguration {
        StoryConfiguration(apiKey: "test-key", viewerId: viewer, label: "Guest 12", apiBase: server.base, engagement: on)
    }

    private func count(_ configuration: StoryConfiguration, _ id: String, _ event: EngagementEvent, _ quarter: Int?) {
        if let task = ledger.recordOnce(configuration, storyID: id, event: event, quarter: quarter, transport: transport) {
            sends.append(task)
        }
    }

    private func engine(_ stories: [Story], _ configuration: StoryConfiguration? = nil) -> PlayerEngine {
        let engine = PlayerEngine(stories: stories, initialIndex: 0, configuration: configuration ?? self.configuration(),
                                  record: { _, _ in },
                                  count: { [unowned self] in self.count($0, $1, $2, $3) })!
        engine.start()
        return engine
    }

    /// What the server got, after every send has finished, as "story event quarter".
    private func received() async -> [String] {
        for task in sends { await task.value }
        return server.requests.filter { $0.path == "/api/v1/engagement" }.map { request in
            let quarter = (request.body["quarter"] as? NSNumber).map { " \($0.intValue)" } ?? ""
            return "\(request.body["storyId"] ?? "?") \(request.body["event"] ?? "?")\(quarter)"
        }.sorted()
    }

    private func three() -> [Story] { [story("a"), story("b"), story("c")] }

    func testOffByDefaultAndWithoutViewerNothingIsSent() async {
        XCTAssertFalse(StoryConfiguration(apiKey: "k", viewerId: "u").engagement)
        for configuration in [configuration(on: false), configuration(viewer: nil), configuration(viewer: "  ")] {
            let e = engine(three(), configuration)
            e.mediaLoaded(e.generation)
            e.tick(5)
            e.tapped()
            e.close()
        }
        XCTAssertTrue(sends.isEmpty)
        let got = await received()
        XCTAssertEqual(got, [])
    }

    func testTheMessageHoldsOnlyStoryEventAndQuarter() async {
        let e = engine([story("a", link: "https://example.com/x"), story("b")])
        e.tapped()
        e.close()
        _ = await received()
        let requests = server.requests
        XCTAssertEqual(requests.count, 2)
        for request in requests {
            XCTAssertEqual(request.method, "POST")
            XCTAssertEqual(request.path, "/api/v1/engagement")
            XCTAssertEqual(request.headers["x-api-key"], "test-key")
            XCTAssertEqual(request.headers["content-type"], "application/json")
            XCTAssertNil(request.headers["cookie"])
            XCTAssertEqual(request.body["storyId"] as? String, "a")
            let closed = request.body["event"] as? String == "closed"
            XCTAssertEqual(Set(request.body.keys), closed ? ["storyId", "event", "quarter"] : ["storyId", "event"])
        }
    }

    func testFinishedByTimerAndByVideoEnd() async {
        let e = engine([story("a"), story("v", kind: .video), story("c")])
        e.mediaLoaded(e.generation)
        e.tick(5)
        e.mediaLoaded(e.generation, videoSeconds: 8)
        e.videoProgress(e.generation, seconds: 7.9)
        e.videoEnded(e.generation)
        e.mediaLoaded(e.generation)
        e.tick(5)
        XCTAssertTrue(e.isClosed)
        let got = await received()
        XCTAssertEqual(got, ["a finished", "c finished", "v finished"])
    }

    func testLeftEarlyHasTheQuarterReached() async {
        for (id, seconds, quarter) in [("q1", 0.0, 1), ("q2", 1.25, 2), ("q3", 3.0, 3), ("q4", 4.9, 4)] {
            let e = engine([story(id)])
            e.mediaLoaded(e.generation)
            e.tick(seconds)
            e.close()
            let got = await received()
            XCTAssertTrue(got.contains("\(id) closed \(quarter)"), "\(got)")
        }
        // A video, and a story that is still loading.
        let video = engine([story("v", kind: .video)])
        video.mediaLoaded(video.generation, videoSeconds: 10)
        video.videoProgress(video.generation, seconds: 6)
        video.close()
        engine([story("loading")]).close()
        let got = await received()
        XCTAssertTrue(got.contains("v closed 3"), "\(got)")
        XCTAssertTrue(got.contains("loading closed 1"), "\(got)")
    }

    func testAnotherStoryIsLeftEarlyToo() async {
        let e = engine(three())
        e.go(-1) // back on the first story does nothing
        e.go(1) // a
        e.go(-1) // b
        e.setStories([story("z")]) // a is gone from the list
        let got = await received()
        XCTAssertEqual(got, ["a closed 1", "b closed 1"])
    }

    func testTheSameStoryInANewListIsNotLeft() async {
        let e = engine(three())
        e.setStories([story("z"), story("a")])
        XCTAssertTrue(sends.isEmpty)
    }

    func testOneEndingAndOneTapForEachStory() async {
        for _ in 0..<2 {
            let e = engine([story("a")])
            e.tapped()
            e.tapped()
            e.mediaLoaded(e.generation)
            e.tick(5)
        }
        engine([story("a")]).close()
        let got = await received()
        XCTAssertEqual(got, ["a finished", "a tapped"])
    }

    func testAStoryThatCannotLoadCountsNothing() async {
        let e = engine(three())
        e.mediaFailed(e.generation)
        e.tick(3) // moves on
        e.mediaFailed(e.generation)
        e.close()
        XCTAssertTrue(sends.isEmpty)
    }

    func testSwitchedOnAndOffWhileOpen() async {
        let e = engine(three(), configuration(on: false))
        e.mediaLoaded(e.generation)
        e.tick(2)
        e.configuration = configuration(on: true)
        e.tick(3)
        e.configuration = configuration(on: false)
        e.tapped()
        e.close()
        let got = await received()
        XCTAssertEqual(got, ["a finished"])
    }

    func testSwitchingItDoesNotLoadTheListAgain() async {
        server.set { _ in .init(body: storiesJSON(["a"])) }
        let feed = StoryFeed(configuration: configuration(on: false), transport: transport)
        await feed.task?.value
        feed.update(configuration(on: true))
        feed.update(configuration(on: false))
        await feed.task?.value
        XCTAssertEqual(server.requests.count, 1)
        XCTAssertFalse(feed.configuration?.engagement == true)
    }

    func testAFailedSendIsNotRepeated() async {
        server.set { _ in .init(status: 500) }
        for _ in 0..<3 { engine([story("a")]).close() }
        let got = await received()
        XCTAssertEqual(got, ["a closed 1"])
    }

    func testAnOldServerAndASilentOneDoNotStopThePlayer() async {
        server.set { request in request.body["storyId"] as? String == "a" ? .init(status: 404, body: "Not found") : nil }
        let e = engine(three())
        e.mediaLoaded(e.generation)
        e.tick(5)
        e.mediaLoaded(e.generation)
        e.tick(5) // the answer for b never comes
        XCTAssertEqual(e.index, 2)
        e.close()
        XCTAssertTrue(e.isClosed)
        let got = await received()
        XCTAssertEqual(got, ["a finished", "b finished", "c closed 1"])
    }

    // MARK: - In the player screen

    /// The picture's address is a fake server that never answers, so the test says when it has loaded.
    private func screen(_ configuration: StoryConfiguration) throws -> (StoryPlayerViewController, FakeServer) {
        let media = try FakeServer { _ in nil }
        let story = Story(id: "a", title: "A", kind: .image, mediaURL: URL(string: "\(media.base)/a.png")!,
                          deepLink: "https://example.com/x")
        let player = StoryPlayerViewController(stories: [story], configuration: configuration)
        player.record = { _, _ in }
        player.count = { [unowned self] in self.count($0, $1, $2, $3) }
        player.openURL = { _ in }
        player.loadViewIfNeeded()
        return (player, media)
    }

    func testBackgroundReturnFinishIsOneFinishedAndNoClosed() async throws {
        let (player, media) = try screen(configuration())
        defer { media.stop() }
        let engine = try XCTUnwrap(player.engine)
        engine.mediaLoaded(engine.generation)
        engine.tick(2)
        NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)
        await waitUntil("the player pauses") { !engine.isActive }
        engine.tick(60)
        XCTAssertTrue(sends.isEmpty, "going to the background sends nothing")
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        await waitUntil("the player goes on") { engine.isActive }
        engine.tick(3)
        XCTAssertTrue(engine.isClosed)
        let got = await received()
        XCTAssertEqual(got, ["a finished"])
    }

    /// The notification the system sends, and the app state that goes with it (a test cannot change the real one).
    private func toBackground(_ player: StoryPlayerViewController, inFront: Bool = false) async throws {
        let engine = try XCTUnwrap(player.engine)
        player.isAppInFront = { inFront }
        NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)
        await waitUntil("the player pauses") { !engine.isActive }
    }

    func testClosedByTheAppInTheBackgroundSendsNothing() async throws {
        let (player, media) = try screen(configuration())
        defer { media.stop() }
        try await toBackground(player)
        player.close()
        let got = await received()
        XCTAssertEqual(got, [])
    }

    func testAListChangeInTheBackgroundSendsNothing() async throws {
        let (player, media) = try screen(configuration())
        defer { media.stop() }
        try await toBackground(player)
        player.update(stories: [])
        let got = await received()
        XCTAssertEqual(got, [])
    }

    func testTakenOffTheScreenInTheBackgroundSendsNothing() async throws {
        let (player, media) = try screen(configuration())
        defer { media.stop() }
        try await toBackground(player)
        player.beginAppearanceTransition(false, animated: false)
        player.endAppearanceTransition()
        let got = await received()
        XCTAssertEqual(got, [])
    }

    func testClosedUnderAnotherScreenOfTheAppIsOneClosed() async throws {
        let (player, media) = try screen(configuration())
        defer { media.stop() }
        try await toBackground(player, inFront: true) // the player is paused, the app is still in front
        player.close()
        let got = await received()
        XCTAssertEqual(got, ["a closed 1"])
    }

    func testClosedInFrontAndThenBackgroundIsOneClosed() async throws {
        let (player, media) = try screen(configuration())
        defer { media.stop() }
        player.close()
        NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)
        let got = await received()
        XCTAssertEqual(got, ["a closed 1"])
    }

    func testTheLinkButtonCountsATap() async throws {
        let (player, media) = try screen(configuration())
        defer { media.stop() }
        player.openLink()
        player.openLink()
        let got = await received()
        XCTAssertEqual(got, ["a tapped"])
    }

    func testTakenOffTheScreenWithoutCloseIsLeftEarly() async throws {
        let (player, media) = try screen(configuration())
        defer { media.stop() }
        player.beginAppearanceTransition(false, animated: false)
        player.endAppearanceTransition()
        let got = await received()
        XCTAssertEqual(got, ["a closed 1"])
    }

    func testCoveredByAnotherScreenIsNotLeft() async throws {
        let (player, media) = try screen(configuration())
        defer { media.stop() }
        let container = UIViewController()
        container.addChild(player)
        player.didMove(toParent: container)
        player.beginAppearanceTransition(false, animated: false)
        player.endAppearanceTransition()
        XCTAssertTrue(sends.isEmpty)
    }
}
