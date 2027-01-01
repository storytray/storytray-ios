import XCTest
@testable import StoryTray

/// Group tags and languages: what is sent, and that nothing loaded for other settings stays on screen.
@MainActor
final class FilterTests: XCTestCase {
    private var server: FakeServer!
    private let transport = Transport(session: Transport.makeSession(), timeout: 2)

    override func setUp() async throws {
        server = try FakeServer(Self.echo)
    }

    override func tearDown() async throws { server.stop() }

    /// The server names the one story after the settings it got, so a test can see which answer is on screen.
    private static func echo(_ request: FakeServer.Request) -> FakeServer.Reply? {
        .init(body: storiesJSON([named(request)]))
    }

    private static func named(_ request: FakeServer.Request) -> String {
        "\(request.headers["x-group-tags"] ?? "-") \(request.headers["x-language"] ?? "-")"
    }

    private func configuration(tags: [String] = [], language: String? = nil) -> StoryConfiguration {
        StoryConfiguration(apiKey: "test-key", viewerId: "u_1", apiBase: server.base, groupTags: tags, language: language)
    }

    private func loaded(tags: [String] = [], language: String? = nil) async -> StoryFeed {
        let feed = StoryFeed(configuration: configuration(tags: tags, language: language), transport: transport)
        await feed.task?.value
        return feed
    }

    private func extra(_ request: FakeServer.Request) -> [String] {
        ["x-group-tags", "x-language", "cache-control", "pragma"].filter { request.headers[$0] != nil }
    }

    func testWithoutSettingsTheRequestIsAsBefore() async throws {
        for configuration in [configuration(), configuration(tags: ["", "  "]), configuration(language: ""),
                              configuration(language: "  ")] {
            _ = try await transport.fetchStories(configuration)
        }
        XCTAssertFalse(server.requests.isEmpty)
        for request in server.requests {
            XCTAssertEqual(request.path, "/api/v1/stories?viewerId=u_1")
            XCTAssertEqual(extra(request), [])
        }
    }

    func testTagsAndLanguageGoInHeadersNeverInTheAddress() async throws {
        _ = try await transport.fetchStories(configuration(tags: [" pro", "beta", "pro", ""], language: " pt-BR "))
        let request = try XCTUnwrap(server.requests.first)
        XCTAssertEqual(request.path, "/api/v1/stories?viewerId=u_1")
        XCTAssertEqual(request.headers["x-group-tags"], "beta,pro")
        XCTAssertEqual(request.headers["x-language"], "pt-BR")
    }

    func testSomethingThatIsNotALanguageCodeCountsAsNone() async throws {
        for language in ["pt_BR", "english", "en-US-u-mu-celsius", "p", "pl\r\nx: y"] {
            _ = try await transport.fetchStories(configuration(language: language))
        }
        for request in server.requests { XCTAssertEqual(extra(request), []) }
    }

    func testViewAndEngagementCarryNeither() async {
        var configuration = configuration(tags: ["pro"], language: "pl")
        configuration.engagement = true
        _ = await transport.sendView(configuration, storyID: "a")
        await transport.sendEngagement(configuration, storyID: "a", event: .finished, quarter: nil)
        XCTAssertEqual(server.requests.map(\.method), ["POST", "POST"])
        for request in server.requests {
            XCTAssertNil(request.headers["x-group-tags"])
            XCTAssertNil(request.headers["x-language"])
        }
    }

    func testATagThatCannotTravelInAHeaderFailsLikeABadTag() async {
        for tag in ["a,b", "zoë", "a\nb"] {
            do {
                _ = try await transport.fetchStories(configuration(tags: [tag]))
                XCTFail("loaded")
            } catch {
                XCTAssertEqual(error as? StoriesError, StoriesError(message: "Stories request failed (400)", status: 400))
            }
        }
        XCTAssertTrue(server.requests.isEmpty)
    }

    func testWhichTitlesStartAtTheRight() {
        for title in ["جديد!", "חדש!", "50% הנחה", "«مرحبا»"] { XCTAssertTrue(startsRightToLeft(title), title) }
        for title in ["", "New!", "iPhone حالات", "Żółć", "新着", "50%"] { XCTAssertFalse(startsRightToLeft(title), title) }
    }

    func testPrintingTheConfigurationDoesNotShowTags() {
        let configuration = configuration(tags: ["secretgroup"], language: "pl")
        var dumped = ""
        dump(configuration, to: &dumped)
        for text in [String(describing: configuration), String(reflecting: configuration), dumped] {
            XCTAssertFalse(text.contains("secretgroup"), text)
        }
    }

    func testAnAnswerSavedByThePhoneIsNotUsedForTagsOrALanguage() async throws {
        // A server that lets the phone keep the list, and does not say that headers matter.
        server.set { .init(body: storiesJSON([Self.named($0)]), headers: ["cache-control": "private, max-age=60"]) }
        let plain = configuration()
        _ = try await transport.fetchStories(plain)
        _ = try await transport.fetchStories(plain)
        XCTAssertEqual(server.requests.count, 1, "without settings the phone's cache works as before")
        let tagged = try await transport.fetchStories(configuration(tags: ["pro"]))
        XCTAssertEqual(tagged.map(\.id), ["pro -"])
        let polish = try await transport.fetchStories(configuration(language: "pl"))
        XCTAssertEqual(polish.map(\.id), ["- pl"])
        XCTAssertEqual(server.requests.count, 3)
    }

    func testNewTagsRemoveTheStoriesAtOnce() async {
        let feed = await loaded(tags: ["pro"])
        XCTAssertEqual(feed.stories.map(\.id), ["pro -"])
        feed.update(configuration())
        XCTAssertTrue(feed.stories.isEmpty)
        XCTAssertTrue(feed.isLoading)
        await feed.task?.value
        XCTAssertEqual(feed.stories.map(\.id), ["- -"])
    }

    func testALateAnswerForOldSettingsDoesNotWin() async {
        server.set {
            .init(body: storiesJSON([Self.named($0)]), delay: $0.headers["x-language"] == "pl" ? 0.5 : 0)
        }
        let feed = StoryFeed(configuration: configuration(tags: ["pro"], language: "pl"), transport: transport)
        await waitUntil("the first request") { server.requests.count == 1 }
        let old = feed.task
        feed.update(configuration(language: "de"))
        await feed.task?.value
        await old?.value
        try? await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertEqual(feed.stories.map(\.id), ["- de"])
        XCTAssertNil(feed.error)
    }

    func testGoingBackToAnEarlierLanguageShowsNothingSaved() async {
        let feed = await loaded(language: "pl")
        feed.update(configuration(language: "de"))
        feed.update(configuration(language: "pl"))
        XCTAssertTrue(feed.stories.isEmpty)
        await feed.task?.value
        XCTAssertEqual(feed.stories.map(\.id), ["- pl"])
    }

    func testTheSameTagsInAnotherOrderDoNotLoadAgain() async {
        let feed = await loaded(tags: ["pro", "beta"])
        feed.update(configuration(tags: ["beta", "pro", "pro"]))
        await feed.task?.value
        XCTAssertEqual(server.requests.count, 1)
        XCTAssertEqual(feed.stories.map(\.id), ["beta,pro -"])
    }

    func testNoConnectionAfterAChangeShowsNothing() async {
        let feed = await loaded(tags: ["pro"])
        server.stop()
        feed.update(configuration())
        await feed.task?.value
        XCTAssertTrue(feed.stories.isEmpty)
        XCTAssertEqual((feed.error as? StoriesError)?.status, 0)
    }

    func testABadTagShowsNoStories() async {
        let feed = await loaded(tags: ["pro"])
        server.set { _ in .init(status: 400, body: #"{"error":"bad tag"}"#) }
        feed.reload()
        await feed.task?.value
        XCTAssertTrue(feed.stories.isEmpty)
        XCTAssertEqual((feed.error as? StoriesError)?.status, 400)
        XCTAssertFalse((feed.error as? StoriesError)?.message.contains("pro") ?? true)
    }
}
