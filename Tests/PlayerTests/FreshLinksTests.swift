import Foundation
import XCTest
@testable import StoryTray

/// The server's links run out: it answers 403 to a link signed before the last `expire()`. All data is invented.
private final class Signed: @unchecked Sendable {
    private let lock = NSLock()
    private var round = 1
    private var listStatus = 200
    private var listDelay: TimeInterval = 0
    private var ids = ["a", "b"]
    /// The list is signed, the pictures are refused all the same.
    private var isBroken = false

    func expire() { lock.withLock { round += 1 } }
    var status: Int { get { lock.withLock { listStatus } } set { lock.withLock { listStatus = newValue } } }
    var delay: TimeInterval { get { lock.withLock { listDelay } } set { lock.withLock { listDelay = newValue } } }
    var stories: [String] { get { lock.withLock { ids } } set { lock.withLock { ids = newValue } } }
    var broken: Bool { get { lock.withLock { isBroken } } set { lock.withLock { isBroken = newValue } } }

    func reply(to request: FakeServer.Request) -> FakeServer.Reply {
        lock.withLock {
            if request.path.hasPrefix("/media/") {
                return .init(status: !isBroken && request.path.hasSuffix("?e=\(round)&s=x") ? 200 : 403)
            }
            let base = "http://\(request.headers["host"] ?? "")/media"
            let list = ids.map { id in
                #"{"id":"\#(id)","title":"Story \#(id)","kind":"image","mediaUrl":"\#(base)/\#(id).jpg?e=\#(round)&s=x"}"#
            }
            return .init(status: listStatus, body: #"{"stories":[\#(list.joined(separator: ","))]}"#, delay: listDelay)
        }
    }
}

@MainActor
final class FreshLinksTests: XCTestCase {
    private var server: FakeServer!
    private var signed: Signed!
    private let session = Transport.makeSession()
    private var time = Date(timeIntervalSince1970: 1_000_000)
    private var isInFront = true
    private var reported = 0
    private var viewed: [String] = []
    private var counted = 0

    override func setUp() async throws {
        let signed = Signed()
        self.signed = signed
        server = try FakeServer { signed.reply(to: $0) }
    }

    override func tearDown() async throws { server.stop() }

    private var lists: Int { server.requests.filter { !$0.path.hasPrefix("/media/") }.count }

    private func configuration(viewer: String = "u_1", key: String = "test-key") -> StoryConfiguration {
        StoryConfiguration(apiKey: key, viewerId: viewer, apiBase: server.base)
    }

    private func feed() async -> StoryFeed {
        let feed = StoryFeed(configuration: configuration(), transport: Transport(session: session, timeout: 2))
        feed.now = { [unowned self] in time }
        feed.isAppInFront = { [unowned self] in isInFront }
        feed.report = { [unowned self] _ in reported += 1 }
        await feed.task?.value
        return feed
    }

    private func later(_ hours: Double) { time += hours * 3600 }

    /// The check that runs when the app comes back, and the call it starts.
    private func comeBack(_ feed: StoryFeed) async {
        feed.checkAge()
        _ = await (feed.hasQuietCall ? feed.freshStories() : nil)
    }

    private func engine(_ stories: [Story], _ feed: StoryFeed?) -> PlayerEngine {
        let engine = PlayerEngine(stories: stories, initialIndex: 0, configuration: configuration(),
                                  record: { [unowned self] _, id in viewed.append(id) },
                                  count: { [unowned self] _, _, _, _ in counted += 1 })!
        if let feed {
            engine.ask = { done in Task { @MainActor in done(await feed.freshStories()) } }
        }
        engine.start()
        return engine
    }

    /// Loads the picture on screen as the player does: it arrives, or it fails.
    private func load(_ engine: PlayerEngine) async throws {
        let generation = engine.generation
        let (_, response) = try await session.data(from: engine.part.mediaURL)
        if (response as? HTTPURLResponse)?.statusCode == 200 {
            engine.mediaLoaded(generation)
        } else {
            engine.mediaFailed(generation)
        }
    }

    private func pass(_ engine: PlayerEngine, _ seconds: TimeInterval) {
        for _ in 0..<Int((seconds * 10).rounded()) { engine.tick(0.1) }
    }

    private func url(_ text: String) -> URL { URL(string: text)! }

    private func made(_ id: String, _ link: String, parts: [String] = []) -> Story {
        Story(id: id, mediaURL: url("https://m.example.com/\(id).jpg?\(link)"), parts: parts.map {
            StoryPart(id: $0, mediaURL: url("https://m.example.com/\($0).jpg?\(link)"))
        })
    }

    // Files and lists

    func testAFileIsItsAddressWithoutTheSignature() {
        let file = url("https://m.example.com/a.jpg")
        XCTAssertTrue(FreshLinks.sameFile(url("https://m.example.com/a.jpg?e=1&s=x"), url("https://m.example.com/a.jpg?e=2&s=y")))
        XCTAssertTrue(FreshLinks.sameFile(url("https://m.example.com/a.jpg?e=1&s=x"), file))
        XCTAssertFalse(FreshLinks.sameFile(url("https://m.example.com/a.jpg?e=1&s=x"), url("https://m.example.com/b.jpg?e=1&s=x")))
        XCTAssertFalse(FreshLinks.sameFile(url("https://m.example.com/i?id=1"), url("https://m.example.com/i?id=2")))
    }

    func testOnlyLinksComeFromANewListTheSetAndOrderStay() {
        let shown = [made("s", "e=1&s=x", parts: ["p1", "p2"]), made("u", "e=1&s=x"), made("v", "e=1&s=x")]
        var fresh = [made("new", "e=2&s=y"), made("u", "e=2&s=y"), made("s", "e=2&s=y", parts: ["p2", "p0", "p1"])]
        fresh[2].title = "Another"
        let merged = FreshLinks.merge(shown, with: fresh)
        XCTAssertEqual(merged.map(\.id), ["s", "u", "v"])
        XCTAssertEqual(merged[0].parts.map(\.id), ["p1", "p2"])
        XCTAssertEqual(merged[0].title, "")
        XCTAssertEqual(merged[0].parts.map(\.mediaURL.query), ["e=2&s=y", "e=2&s=y"])
        XCTAssertEqual(merged[1].mediaURL.query, "e=2&s=y")
        XCTAssertEqual(merged[2], shown[2], "gone from the new list: it stays as it was")
    }

    // The age of a list

    func testAnOldListIsAskedAgainAndAYoungOneIsNot() async {
        let feed = await feed()
        later(5.9)
        await comeBack(feed)
        XCTAssertEqual(lists, 1)
        signed.expire()
        later(0.1)
        await comeBack(feed)
        XCTAssertEqual(lists, 2)
        XCTAssertEqual(feed.stories[0].mediaURL.query, "e=2&s=x")
        await comeBack(feed)
        XCTAssertEqual(lists, 2, "young again")
    }

    func testNothingIsAskedInTheBackgroundWithoutAListOrWhileLoading() async {
        signed.status = 500
        let empty = await feed()
        later(7)
        await comeBack(empty)
        XCTAssertEqual(lists, 1, "no list was ever loaded")

        signed.status = 200
        let feed = await feed()
        later(7)
        isInFront = false
        await comeBack(feed)
        XCTAssertEqual(lists, 2)
        isInFront = true
        feed.reload()
        feed.checkAge()
        XCTAssertFalse(feed.hasQuietCall)
        await feed.task?.value
        XCTAssertEqual(lists, 3)

        let keyless = StoryFeed(configuration: configuration(key: ""), transport: Transport(session: session))
        await keyless.task?.value
        later(7)
        let answer = await keyless.freshStories()
        XCTAssertNil(answer)
        XCTAssertEqual(lists, 3)
    }

    func testAQuietLoadThatFailsKeepsEverythingAndTellsNobody() async {
        let feed = await feed()
        let before = feed.stories
        later(6)
        for (round, status) in [500, 400, 426, 403].enumerated() {
            signed.status = status
            feed.checkAge()
            XCTAssertFalse(feed.isLoading)
            await comeBack(feed)
            XCTAssertEqual(feed.stories, before)
            XCTAssertNil(feed.error)
            XCTAssertEqual(reported, 0)
            XCTAssertEqual(lists, 2 + round, "one call, and the next one at the next chance")
        }
    }

    func testAnotherUserCancelsTheQuietLoad() async {
        let feed = await feed()
        later(6)
        signed.delay = 0.3
        feed.checkAge()
        let waiting = Task { await feed.freshStories() }
        await waitUntil("the quiet call") { lists == 2 }
        signed.delay = 0
        signed.stories = ["c"]
        feed.update(configuration(viewer: "u_2"))
        let answer = await waiting.value
        XCTAssertNil(answer)
        await feed.task?.value
        XCTAssertEqual(feed.stories.map(\.id), ["c"])
    }

    func testAllWhoWantTheListShareOneCall() async {
        let feed = await feed()
        signed.expire()
        async let one = feed.freshStories()
        async let two = feed.freshStories()
        let answers = await [one, two]
        XCTAssertEqual(answers.compactMap { $0 }.count, 2)
        XCTAssertEqual(lists, 2)
    }

    func testRingPicturesShareOneCallAndAFileAsksOnceInSixHours() async {
        let feed = await feed()
        let old = feed.stories.map(\.mediaURL)
        signed.expire()
        old.forEach(feed.pictureFailed)
        _ = await feed.freshStories()
        XCTAssertEqual(lists, 2)
        // The list has other links by now: the row draws those.
        old.forEach(feed.pictureFailed)
        XCTAssertFalse(feed.hasQuietCall)
        // They fail too: no second call for the same file.
        feed.stories.map(\.mediaURL).forEach(feed.pictureFailed)
        XCTAssertFalse(feed.hasQuietCall)
        later(6)
        feed.pictureFailed(feed.stories[0].mediaURL)
        _ = await feed.freshStories()
        XCTAssertEqual(lists, 3)
        XCTAssertEqual(reported, 0)
    }

    func testOneCallForTheRowAlsoWhenAnotherPictureFailsLater() async {
        let feed = await feed()
        signed.status = 503
        let shown = feed.stories.map(\.mediaURL)
        feed.pictureFailed(shown[0])
        _ = await feed.freshStories()
        XCTAssertEqual(lists, 2)
        XCTAssertEqual(feed.stories.map(\.mediaURL), shown)
        feed.pictureFailed(shown[1])
        XCTAssertFalse(feed.hasQuietCall)
        later(6)
        feed.pictureFailed(shown[1])
        _ = await feed.freshStories()
        XCTAssertEqual(lists, 3)
    }

    // A picture that does not load in the player

    func testAFailedPartGetsANewLinkAndPlays() async throws {
        let feed = await feed()
        signed.expire()
        signed.stories = ["new", "b", "a"]
        let player = engine(feed.stories, feed)
        try await load(player)
        XCTAssertTrue(player.isFailed)
        XCTAssertTrue(player.isAsking, "it still looks like loading")
        await waitUntil("the new link") { !player.isAsking }
        XCTAssertFalse(player.isFailed)
        XCTAssertEqual(player.part.mediaURL.query, "e=2&s=x")
        XCTAssertEqual(player.stories.map(\.id), ["a", "b"])
        try await load(player)
        XCTAssertTrue(player.isLoaded)
        pass(player, 5)
        XCTAssertEqual(player.story.id, "b")
        try await load(player)
        XCTAssertTrue(player.isLoaded, "the other story has its new link already")
        XCTAssertEqual(lists, 2)
        XCTAssertEqual(viewed, ["a", "b"])
        XCTAssertEqual(counted, 1, "watched to the end, once")
    }

    func testASecondFailureMovesOnWithoutAnotherCall() async throws {
        let feed = await feed()
        signed.expire()
        signed.broken = true
        let player = engine(feed.stories, feed)
        try await load(player)
        await waitUntil("the new link") { !player.isAsking }
        try await load(player)
        XCTAssertTrue(player.isFailed)
        XCTAssertFalse(player.isAsking)
        XCTAssertEqual(lists, 2)
        pass(player, 2.4)
        XCTAssertEqual(player.story.id, "a")
        pass(player, 0.1)
        XCTAssertEqual(player.story.id, "b")
    }

    func testTheSameAddressShowsTheFailureAtOnceAndKeepsTheDeadline() async throws {
        let feed = await feed()
        signed.broken = true
        let player = engine(feed.stories, feed)
        try await load(player)
        pass(player, 1)
        await waitUntil("the answer") { !player.isAsking }
        XCTAssertTrue(player.isFailed)
        pass(player, 1.5)
        XCTAssertEqual(player.story.id, "b")
    }

    func testAStoryThatIsGoneShowsTheFailure() async throws {
        let feed = await feed()
        signed.expire()
        signed.stories = ["b"]
        let player = engine(feed.stories, feed)
        try await load(player)
        await waitUntil("the answer") { !player.isAsking }
        XCTAssertTrue(player.isFailed)
        XCTAssertEqual(player.stories.map(\.id), ["a", "b"])
    }

    func testOfflineIsNotSlower() async throws {
        let feed = await feed()
        signed.status = 503
        signed.broken = true
        let player = engine(feed.stories, feed)
        try await load(player)
        await waitUntil("the failed call") { !player.isAsking }
        XCTAssertTrue(player.isFailed)
        pass(player, 2.5)
        XCTAssertEqual(player.story.id, "b")
        XCTAssertEqual(reported, 0)
    }

    func testASlowAnswerDoesNotHoldThePlayerAndChangesNothingOnScreen() async throws {
        let feed = await feed()
        signed.expire()
        signed.delay = 0.3
        let player = engine(feed.stories, feed)
        try await load(player)
        pass(player, 2.5)
        XCTAssertEqual(player.story.id, "b", "moved on at the time it would have")
        let generation = player.generation
        _ = await feed.freshStories()
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(player.story.id, "b")
        XCTAssertFalse(player.isAsking)
        XCTAssertEqual(player.generation, generation)
    }

    func testANewLinkOfTheSameFileDoesNotStartAgain() {
        let shown = [made("s", "e=1&s=x", parts: ["p1", "p2"])]
        let player = engine(shown, nil)
        player.mediaLoaded(player.generation)
        pass(player, 2)
        let generation = player.generation
        player.refreshLinks([made("s", "e=2&s=y", parts: ["p1", "p2"])])
        player.setStories([made("s", "e=3&s=z", parts: ["p1", "p2"])])
        XCTAssertEqual(player.generation, generation)
        XCTAssertTrue(player.isLoaded)
        XCTAssertEqual(player.progress, 0.4, accuracy: 0.01)
        XCTAssertEqual(player.part.mediaURL.query, "e=1&s=x", "what runs keeps its address")
        XCTAssertEqual(player.parts[1].mediaURL.query, "e=3&s=z")
        // The same old list once more, as SwiftUI passes it, undoes nothing.
        player.refreshLinks([made("s", "e=4&s=w", parts: ["p1", "p2"])])
        player.setStories([made("s", "e=3&s=z", parts: ["p1", "p2"])])
        XCTAssertEqual(player.parts[1].mediaURL.query, "e=4&s=w")
        XCTAssertEqual(viewed, ["s"])
    }

    func testANewerListAlreadyHereIsUsedWithoutACall() {
        var asked = 0
        let player = engine([made("s", "e=1&s=x")], nil)
        player.ask = { _ in asked += 1 }
        player.refreshLinks([made("s", "e=2&s=y")])
        player.mediaFailed(player.generation)
        XCTAssertFalse(player.isFailed)
        XCTAssertEqual(player.part.mediaURL.query, "e=2&s=y")
        XCTAssertEqual(asked, 0)
        player.mediaFailed(player.generation)
        XCTAssertTrue(player.isFailed)
        XCTAssertEqual(asked, 0, "one second try for a part")
    }

    func testAReallyNewFileLoads() {
        let player = engine([made("s", "e=1&s=x")], nil)
        player.mediaLoaded(player.generation)
        let generation = player.generation
        var other = made("s", "e=2&s=y")
        other.mediaURL = url("https://m.example.com/other.jpg?e=2&s=y")
        player.refreshLinks([other])
        XCTAssertGreaterThan(player.generation, generation)
        XCTAssertFalse(player.isLoaded)
        XCTAssertEqual(player.part.mediaURL, other.mediaURL)
    }

    func testAVideoThatFailsOnTheWayGoesOnWhereItWas() {
        var clip = made("s", "e=1&s=x")
        clip.kind = .video
        clip.durationSeconds = 10
        var fresh = made("s", "e=2&s=y")
        fresh.kind = .video
        fresh.durationSeconds = 10
        let player = engine([clip], nil)
        player.ask = { $0([fresh]) }
        player.mediaLoaded(player.generation)
        player.videoProgress(player.generation, seconds: 4)
        player.mediaFailed(player.generation)
        XCTAssertFalse(player.isFailed)
        XCTAssertEqual(player.resumeSeconds, 4, accuracy: 0.01)
        XCTAssertEqual(player.part.mediaURL.query, "e=2&s=y")
    }
}
