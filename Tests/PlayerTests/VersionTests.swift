import AVFoundation
import XCTest
@testable import StoryTray

private let stopped = StoriesError(
    message: "This version of StoryTray is no longer supported. Please update the package.", status: 426)

/// What the package says about itself, and what it does when the server has stopped its version.
@MainActor
final class VersionTests: TrayCase {
    private var transport = Transport(session: Transport.makeSession())

    private var configuration: StoryConfiguration {
        StoryConfiguration(apiKey: "test-key", viewerId: String(u1), apiBase: server.base, engagement: true)
    }

    func testTheVersionIsTheNewestChangelogEntry() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let changelog = try String(contentsOf: root.appendingPathComponent("CHANGELOG.md"), encoding: .utf8)
        // Changes that have no version number yet stand under "## Next version".
        let newest = try XCTUnwrap(changelog.components(separatedBy: "\n")
            .first { $0.hasPrefix("## ") && !$0.hasPrefix("## Next version") })
        XCTAssertEqual(newest.components(separatedBy: " ").dropFirst().first, packageVersion)
    }

    func testEveryAPICallNamesThePackageAndVersion() async throws {
        server.set { _ in .init(body: storiesJSON(["a"])) }
        _ = try await transport.fetchStories(configuration)
        _ = await transport.sendView(configuration, storyID: "a")
        await transport.sendEngagement(configuration, storyID: "a", event: .finished, quarter: nil)
        XCTAssertEqual(server.requests.map { $0.path.components(separatedBy: "?")[0] },
                       ["/api/v1/stories", "/api/v1/stories/a/view", "/api/v1/engagement"])
        for request in server.requests {
            XCTAssertEqual(request.headers["x-storytray-sdk"], "ios/0.1.1", request.path)
            XCTAssertEqual(request.headers.keys.filter { $0.hasPrefix("x-") }.sorted(),
                           ["x-api-key", "x-storytray-sdk"], request.path)
        }
    }

    func testPicturesAndVideosGetNoHeader() async {
        server.set { _ in .init(body: "not a picture or a video") }
        _ = try? await ImageLoader.shared.load(URL(string: "\(server.base)/\(u1).jpg")!)
        var failed = false
        let video = VideoPlayback(url: URL(string: "\(server.base)/\(u1).mp4")!, layer: AVPlayerLayer(), muted: true)
        video.onFail = { _ in failed = true }
        await waitUntil("the video's answer", timeout: 15) { failed }
        video.stop()
        XCTAssertEqual(Set(server.requests.map(\.path)), ["/\(u1).jpg", "/\(u1).mp4"])
        for request in server.requests {
            XCTAssertNil(request.headers["x-storytray-sdk"], request.path)
            XCTAssertNil(request.headers["x-api-key"], request.path)
        }
    }

    func testAStoppedVersionHasItsOwnError() async {
        boot()
        status = 426
        do {
            _ = try await StoryTray.getStories()
            XCTFail("426 should fail")
        } catch {
            XCTAssertEqual(error as? StoriesError, stopped)
        }
    }

    func testAStoppedVersionEmptiesTheRowAndIsNotAskedAgain() async {
        boot()
        let ring = await row()
        status = 426
        ring.feed.reload()
        await waitUntil("an empty row") { ring.feed.stories.isEmpty }
        XCTAssertEqual(ring.feed.error as? StoriesError, stopped)
        let asked = lists.count
        await turn(0.3)
        XCTAssertEqual(lists.count, asked, "no timer and no loop")
    }

    func testAStoppedVersionTellsOnError() async {
        status = 426
        boot()
        let ring = StoryRingView()
        await waitUntil("the error") { ring.feed.error != nil && !self.errors.isEmpty }
        XCTAssertEqual(errors.map { $0 as? StoriesError }, [stopped])
        XCTAssertTrue(ring.feed.stories.isEmpty)
    }

    func testShowStoryOfAStoppedVersionAnswersRequestFailed() async {
        boot()
        status = 426
        let result = await StoryTray.showStory("a")
        XCTAssertEqual(result.reason, .requestFailed)
        XCTAssertEqual(errors.map { $0 as? StoriesError }, [stopped])
        XCTAssertTrue(screen.players.isEmpty)
    }

    func testMarkViewedOfAStoppedVersionAnswersFalse() async {
        boot()
        viewStatus = 426
        let counted = await StoryTray.markViewed("a")
        XCTAssertFalse(counted)
        XCTAssertEqual(views.count, 1)
    }

    func testARefusedViewOrNumberIsNotSentAgainByItself() async {
        server.set { _ in .init(status: 426) }
        let views = ViewLedger(), numbers = EngagementLedger()
        await views.recordOnce(configuration, storyID: "a", transport: transport)?.value
        XCTAssertNil(views.recordOnce(configuration, storyID: "a", transport: transport))
        await numbers.recordOnce(configuration, storyID: "a", event: .finished, transport: transport)?.value
        XCTAssertNil(numbers.recordOnce(configuration, storyID: "a", event: .finished, transport: transport))
        await turn(0.3)
        XCTAssertEqual(server.requests.map(\.path), ["/api/v1/stories/a/view", "/api/v1/engagement"])
    }
}
