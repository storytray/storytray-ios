import XCTest
@testable import StoryTray

final class APITests: XCTestCase {
    private var server: FakeServer!
    private var transport = Transport(session: Transport.makeSession())

    override func setUpWithError() throws { server = try FakeServer() }
    override func tearDown() { server.stop() }

    private func configuration(viewer: String? = "u_test", label: String? = nil, base: String? = nil) -> StoryConfiguration {
        StoryConfiguration(apiKey: "test-key", viewerId: viewer, label: label, apiBase: base ?? server.base)
    }

    func testFeedRequest() async throws {
        server.set { _ in .init(body: storiesJSON(["a", "b"])) }
        let list = try await transport.fetchStories(configuration(viewer: "  u 1&x=2  ", base: server.base + "///"))
        XCTAssertEqual(list.map(\.id), ["a", "b"])
        let request = try XCTUnwrap(server.requests.first)
        XCTAssertEqual(request.method, "GET")
        XCTAssertEqual(request.path, "/api/v1/stories?viewerId=u%201%26x%3D2")
        XCTAssertEqual(request.headers["x-api-key"], "test-key")
    }

    func testWithoutApiBaseTheAddressIsApiStoryTrayCom() {
        XCTAssertEqual(StoryConfiguration(apiKey: "test-key").base, "https://api.storytray.com")
    }

    func testNoViewerNoQuery() async throws {
        server.set { _ in .init(body: storiesJSON(["a"])) }
        _ = try await transport.fetchStories(configuration(viewer: "   "))
        XCTAssertEqual(server.requests.first?.path, "/api/v1/stories")
    }

    func testViewerIdIsCutTo128() async throws {
        server.set { _ in .init(body: storiesJSON([])) }
        _ = try await transport.fetchStories(configuration(viewer: String(repeating: "v", count: 300)))
        XCTAssertEqual(server.requests.first?.path, "/api/v1/stories?viewerId=" + String(repeating: "v", count: 128))
    }

    func testUnusableEntriesAreSkippedAndLinksCleaned() async throws {
        server.set { _ in .init(body: """
        {"stories":[
          {"id":"ok","kind":"image","mediaUrl":"https://media.example.com/a.jpg","deepLink":"myapp://x","posterUrl":"http://other.com/p.jpg"},
          {"id":"plain","kind":"image","mediaUrl":"http://media.example.com/a.jpg"},
          {"kind":"image","mediaUrl":"https://media.example.com/a.jpg"},
          {"id":"nokind","mediaUrl":"https://media.example.com/a.jpg"},
          {"id":"other","kind":"audio","mediaUrl":"https://media.example.com/a.jpg"},
          null, 7, "x",
          {"id":"web","kind":"video","mediaUrl":"https://media.example.com/a.mp4","deepLink":"https://example.com/"}
        ]}
        """) }
        let list = try await transport.fetchStories(configuration())
        XCTAssertEqual(list.map(\.id), ["ok", "web"])
        XCTAssertNil(list[0].deepLink)
        XCTAssertNil(list[0].posterURL)
        XCTAssertEqual(list[1].kind, .video)
        XCTAssertEqual(list[1].deepLink, "https://example.com/")
    }

    func testListedLinkTypesAreKept() async throws {
        server.set { _ in .init(body: """
        {"stories":[
          {"id":"app","kind":"image","mediaUrl":"https://media.example.com/a.jpg","deepLink":"myapp://lamps"},
          {"id":"other","kind":"image","mediaUrl":"https://media.example.com/a.jpg","deepLink":"other://x"},
          {"id":"bad","kind":"image","mediaUrl":"https://media.example.com/a.jpg","deepLink":"javascript:alert(1)"}
        ]}
        """) }
        var listed = configuration()
        listed.linkSchemes = ["myapp", "javascript"]
        let list = try await transport.fetchStories(listed)
        XCTAssertEqual(list.map(\.deepLink), ["myapp://lamps", nil, nil])
        XCTAssertNil(list[0].linkURL, "linkURL stays web only")
        let plain = try await transport.fetchStories(configuration())
        XCTAssertEqual(plain.map(\.deepLink), [nil, nil, nil])
    }

    func testErrorMessages() async {
        for (status, message) in [(401, "Invalid or missing API key"), (429, "Too many requests"), (500, "Stories request failed (500)")] {
            server.set { _ in .init(status: status) }
            do {
                _ = try await transport.fetchStories(configuration())
                XCTFail("\(status) should fail")
            } catch {
                XCTAssertEqual(error as? StoriesError, StoriesError(message: message, status: status))
            }
        }
        server.set { _ in .init(body: "<html>") }
        do {
            _ = try await transport.fetchStories(configuration())
            XCTFail("unreadable reply should fail")
        } catch {
            XCTAssertEqual((error as? StoriesError)?.message, "Stories reply could not be read")
        }
    }

    func testDefaultTimeoutIs15Seconds() {
        XCTAssertEqual(Transport.shared.timeout, 15)
    }

    func testSilentServerTimesOut() async {
        server.set { _ in nil }
        transport.timeout = 0.3
        let start = Date()
        do {
            _ = try await transport.fetchStories(configuration())
            XCTFail("should time out")
        } catch {
            XCTAssertEqual(error as? StoriesError, .timedOut)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
    }

    func testReplyThatStopsHalfWayTimesOut() async {
        server.set { _ in .init(body: "{\"stories\":[", stall: true) }
        transport.timeout = 0.3
        do {
            _ = try await transport.fetchStories(configuration())
            XCTFail("should time out")
        } catch {
            XCTAssertEqual(error as? StoriesError, .timedOut)
        }
    }

    func testViewRequest() async throws {
        server.set { _ in .init(body: "{\"viewCount\":3}") }
        let result = await transport.sendView(configuration(viewer: " u_1 ", label: "  " + String(repeating: "L", count: 150)), storyID: "a b/c")
        XCTAssertEqual(result, ViewResult(sent: true, retry: false, viewCount: 3))
        let request = try XCTUnwrap(server.requests.first)
        XCTAssertEqual(request.method, "POST")
        XCTAssertEqual(request.path, "/api/v1/stories/a%20b%2Fc/view")
        XCTAssertEqual(request.headers["x-api-key"], "test-key")
        XCTAssertEqual(request.headers["content-type"], "application/json")
        XCTAssertEqual(request.body["viewerId"] as? String, "u_1")
        XCTAssertEqual(request.body["label"] as? String, String(repeating: "L", count: 100))
        XCTAssertEqual(request.body.count, 2)
    }

    func testEmptyLabelIsLeftOut() async {
        _ = await transport.sendView(configuration(label: "   "), storyID: "a")
        XCTAssertEqual(server.requests.first.map { Array($0.body.keys) }, ["viewerId"])
    }

    func testNothingSentWithoutViewerOrForDotIds() async {
        _ = await transport.sendView(configuration(viewer: nil), storyID: "a")
        _ = await transport.sendView(configuration(viewer: "  "), storyID: "a")
        _ = await transport.sendView(configuration(), storyID: ".")
        _ = await transport.sendView(configuration(), storyID: "..")
        XCTAssertTrue(server.requests.isEmpty)
    }

    func testWhichFailuresAreRetried() async {
        for (status, retry) in [(429, true), (500, true), (503, true), (400, false), (401, false), (404, false)] {
            server.set { _ in .init(status: status) }
            let result = await transport.sendView(configuration(), storyID: "a")
            XCTAssertEqual(result, ViewResult(sent: false, retry: retry, viewCount: nil), "\(status)")
        }
        let offline = await transport.sendView(configuration(base: "http://127.0.0.1:1"), storyID: "a")
        XCTAssertTrue(offline.retry)
        server.set { _ in nil }
        transport.timeout = 0.3
        let silent = await transport.sendView(configuration(), storyID: "a")
        XCTAssertTrue(silent.retry)
    }

    func testAcceptedViewWithLateBodyCounts() async {
        server.set { _ in .init(body: "{", stall: true) }
        transport.timeout = 1
        let result = await transport.sendView(configuration(), storyID: "a")
        XCTAssertEqual(result, ViewResult(sent: true, retry: false, viewCount: nil))
    }

    // MARK: - One view per story, viewer, server and app run

    func testViewSentOnce() async {
        let ledger = ViewLedger()
        await ledger.recordOnce(configuration(), storyID: "a", transport: transport)?.value
        XCTAssertNil(ledger.recordOnce(configuration(), storyID: "a", transport: transport))
        XCTAssertEqual(server.requests.count, 1)
        await ledger.recordOnce(configuration(), storyID: "b", transport: transport)?.value
        await ledger.recordOnce(configuration(viewer: "u_other"), storyID: "a", transport: transport)?.value
        XCTAssertEqual(server.requests.count, 3)
        XCTAssertNil(ledger.recordOnce(configuration(viewer: nil), storyID: "c", transport: transport))
    }

    func testFailedViewIsSentAtTheNextShowing() async {
        let ledger = ViewLedger()
        server.set { _ in .init(status: 503) }
        await ledger.recordOnce(configuration(), storyID: "a", transport: transport)?.value
        XCTAssertEqual(server.requests.count, 1, "no retry loop")
        server.set { _ in .init() }
        await ledger.recordOnce(configuration(), storyID: "a", transport: transport)?.value
        XCTAssertEqual(server.requests.count, 2)
        XCTAssertNil(ledger.recordOnce(configuration(), storyID: "a", transport: transport))
    }

    func testRefusedViewIsNotSentAgain() async {
        let ledger = ViewLedger()
        server.set { _ in .init(status: 400) }
        await ledger.recordOnce(configuration(), storyID: "a", transport: transport)?.value
        XCTAssertNil(ledger.recordOnce(configuration(), storyID: "a", transport: transport))
    }
}
