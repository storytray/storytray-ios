import XCTest
@testable import StoryTray

@MainActor
final class FeedTests: XCTestCase {
    private var server: FakeServer!
    private let transport = Transport(session: Transport.makeSession(), timeout: 2)

    override func setUp() async throws {
        server = try FakeServer { _ in .init(body: storiesJSON(["a", "b"])) }
    }

    override func tearDown() async throws { server.stop() }

    private func configuration(key: String = "test-key", viewer: String? = "u_1", label: String? = nil) -> StoryConfiguration {
        StoryConfiguration(apiKey: key, viewerId: viewer, label: label, apiBase: server.base)
    }

    private func loadedFeed() async -> StoryFeed {
        let feed = StoryFeed(configuration: configuration(), transport: transport)
        await feed.task?.value
        return feed
    }

    func testLoads() async {
        let feed = await loadedFeed()
        XCTAssertEqual(feed.stories.map(\.id), ["a", "b"])
        XCTAssertNil(feed.error)
        XCTAssertFalse(feed.isLoading)
    }

    func testFailureIsReportedOnce() async {
        server.set { _ in .init(status: 401) }
        var errors: [Error] = []
        let feed = StoryFeed(configuration: configuration(), transport: transport)
        feed.report = { errors.append($0) }
        await feed.task?.value
        XCTAssertTrue(feed.stories.isEmpty)
        XCTAssertEqual(errors.count, 1)
        XCTAssertEqual((feed.error as? StoriesError)?.status, 401)
    }

    func testMissingKeyFailsWithoutARequest() async {
        var errors = 0
        let feed = StoryFeed(configuration: configuration(key: ""), transport: transport)
        feed.report = { _ in errors += 1 }
        await feed.task?.value
        XCTAssertEqual((feed.error as? StoriesError)?.message, "apiKey is missing")
        XCTAssertEqual(errors, 1)
        XCTAssertTrue(server.requests.isEmpty)
    }

    func testFailedReloadKeepsTheList() async {
        let feed = await loadedFeed()
        server.set { _ in .init(status: 500) }
        feed.reload()
        await feed.task?.value
        XCTAssertEqual(feed.stories.count, 2)
        XCTAssertNotNil(feed.error)
    }

    func testSeenStaysInMemoryAndResetsForAnotherViewerKeyOrServer() async {
        for change in [
            configuration(viewer: "u_2"),
            configuration(key: "other-key"),
            StoryConfiguration(apiKey: "test-key", viewerId: "u_1", apiBase: server.base + "/other"),
        ] {
            server.set { _ in .init(body: storiesJSON(["a", "b"])) }
            let feed = await loadedFeed()
            feed.markSeen("a")
            XCTAssertTrue(feed.isSeen(feed.stories[0]))
            feed.update(change)
            await feed.task?.value
            XCTAssertFalse(feed.isSeen(feed.stories[0]))
        }
    }

    func testAnotherLabelKeepsSeenAndDoesNotReload() async {
        let feed = await loadedFeed()
        feed.markSeen("a")
        feed.update(configuration(label: "Guest 12"))
        await feed.task?.value
        XCTAssertTrue(feed.isSeen(feed.stories[0]))
        XCTAssertEqual(server.requests.count, 1)
    }

    private func signOuts() -> [StoryConfiguration] {
        [
            configuration(viewer: "u_2"),
            configuration(viewer: nil),
            configuration(key: "other-key"),
            StoryConfiguration(apiKey: "test-key", viewerId: "u_1", apiBase: server.base + "/other"),
        ]
    }

    func testOldCirclesAreGoneAtOnceAtASignOut() async {
        server.set { _ in .init(body: storiesJSON(["a"], seen: true)) }
        for change in signOuts() {
            server.set { _ in .init(body: storiesJSON(["a"], seen: true)) }
            let feed = await loadedFeed()
            server.set { _ in nil }
            feed.update(change)
            XCTAssertEqual(feed.stories, [])
            XCTAssertTrue(feed.isLoading)
        }
    }

    func testAFailedLoadAfterASignOutLeavesTheRowEmptyAndIsReported() async {
        for change in signOuts() {
            server.set { _ in .init(body: storiesJSON(["a", "b"])) }
            let feed = await loadedFeed()
            var errors = 0
            feed.report = { _ in errors += 1 }
            server.set { _ in .init(status: 500) }
            feed.update(change)
            await feed.task?.value
            XCTAssertEqual(feed.stories, [])
            XCTAssertEqual((feed.error as? StoriesError)?.status, 500)
            XCTAssertEqual(errors, 1)
        }
    }

    func testAFirstViewerIdKeepsTheList() async {
        let feed = StoryFeed(configuration: configuration(viewer: nil), transport: transport)
        await feed.task?.value
        server.set { _ in nil }
        feed.update(configuration(viewer: "u_1"))
        XCTAssertEqual(feed.stories.map(\.id), ["a", "b"], "the list stays until the new one arrives")
    }

    func testTheSameServerWrittenWithASlashIsNotASignOut() async {
        let feed = await loadedFeed()
        server.set { _ in nil }
        feed.update(StoryConfiguration(apiKey: "test-key", viewerId: "u_1", apiBase: server.base + "/"))
        XCTAssertEqual(feed.stories.map(\.id), ["a", "b"])
    }

    func testOnlyTheNewestAnswerCounts() async {
        server.set { request in
            request.path.hasSuffix("u_1") ? nil : .init(body: storiesJSON(["new"]))
        }
        let feed = StoryFeed(configuration: configuration(), transport: transport)
        feed.update(configuration(viewer: "u_2"))
        await feed.task?.value
        XCTAssertEqual(feed.stories.map(\.id), ["new"])
        XCTAssertNil(feed.error)
    }
}
