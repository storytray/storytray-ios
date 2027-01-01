import XCTest
@testable import StoryTray

private let refusal = StoriesError(
    message: "apiBase must start with https. http works only for localhost, 127.0.0.1 and 10.0.2.2.", status: 0)

private let allowed = [
    "https://api.example.com", "https://api.example.com/base/", "HTTPS://API.EXAMPLE.COM",
    "http://localhost", "http://localhost:3000", "HTTP://LocalHost:3000/", "http://127.0.0.1", "http://127.0.0.1:8080",
    "http://10.0.2.2", "http://10.0.2.2:65535",
]

private let refused = [
    "http://api.example.com", "http://192.168.1.20:3000", "http://[::1]:3000", "ftp://localhost",
    "localhost:3000", "//localhost", "https:/api.example.com", "https://", "not an address",
    "http://localhost.evil.com", "HTTP://LOCALHOST.EVIL.COM", "http://127.0.0.1.evil.com", "http://10.0.2.2.evil.com",
    "http://localhost.", "http://localhost@evil.com", "http://127.0.0.1@evil.com", "http://localhost:80@evil.com",
    "http://user@localhost", "http://evil.com/@localhost", "http://evil.com\\@localhost", "http://localhost\\@evil.com",
    "http://localhost%2eevil.com", "http://localhost:abc", " https://api.example.com", " http://localhost",
    "http://localhost ", "http://local host", "http://localhost :3000", "http://localhost\t", "http://localhost\n",
]

/// Keeps every request of its session and answers it itself, so nothing leaves the test.
private final class Recorder: URLProtocol {
    private static let lock = NSLock()
    private static var recorded: [URLRequest] = []

    static var requests: [URLRequest] { lock.withLock { recorded } }
    static func clear() { lock.withLock { recorded = [] } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        Self.lock.withLock { Self.recorded.append(request) }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"stories":[]}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// The app key leaves only over https, or to a local test server.
final class APIBaseTests: XCTestCase {
    private var transport: Transport {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Recorder.self]
        return Transport(session: URLSession(configuration: config), timeout: 5)
    }

    private func configuration(_ base: String) -> StoryConfiguration {
        StoryConfiguration(apiKey: "test-key", viewerId: "u_test", apiBase: base, engagement: true)
    }

    func testAllowedAddressesGetAllThreeCalls() async throws {
        let transport = self.transport
        for base in allowed {
            Recorder.clear()
            _ = try await transport.fetchStories(configuration(base))
            let view = await transport.sendView(configuration(base), storyID: "a")
            await transport.sendEngagement(configuration(base), storyID: "a", event: .finished, quarter: nil)
            XCTAssertTrue(view.sent, base)
            XCTAssertEqual(Recorder.requests.count, 3, base)
            XCTAssertEqual(Recorder.requests.map { $0.value(forHTTPHeaderField: "x-api-key") },
                           ["test-key", "test-key", "test-key"], base)
        }
    }

    func testTheDefaultAddressPassesTheRule() {
        XCTAssertNotNil(AddressRules.mediaURL(StoryConfiguration(apiKey: "test-key").base + "/api/v1/stories"))
    }

    func testRefusedAddressesGetNothing() async {
        let transport = self.transport
        Recorder.clear()
        for base in refused {
            do {
                _ = try await transport.fetchStories(configuration(base))
                XCTFail("\(base.debugDescription) should be refused")
            } catch {
                XCTAssertEqual(error as? StoriesError, refusal, base.debugDescription)
                XCTAssertFalse("\(error) \(error.localizedDescription)".contains("test-key"), base.debugDescription)
            }
            let view = await transport.sendView(configuration(base), storyID: "a")
            XCTAssertEqual(view, ViewResult(sent: false, retry: false, viewCount: nil), base.debugDescription)
            await transport.sendEngagement(configuration(base), storyID: "a", event: .finished, quarter: nil)
            XCTAssertTrue(Recorder.requests.isEmpty, base.debugDescription)
        }
    }
}

/// The same through the public calls.
@MainActor
final class APIBaseTrayTests: TrayCase {
    func testARefusedAddressIsReportedAndNothingIsSent() async {
        // It names the fake server, so a request that got through would be seen there.
        let base = server.base.replacingOccurrences(of: "http://", with: "http://localhost@")
        StoryTray.initialize(apiKey: "test-key", userId: String(u1), engagement: true, apiBase: base,
                             onError: { [weak self] in self?.errors.append($0) })
        let ring = StoryRingView()
        await waitUntil("the error") { ring.feed.error != nil && !self.errors.isEmpty }
        XCTAssertEqual(errors.map { $0 as? StoriesError }, [refusal])
        XCTAssertTrue(ring.feed.stories.isEmpty)
        do {
            _ = try await StoryTray.getStories()
            XCTFail("the address should be refused")
        } catch {
            XCTAssertEqual(error as? StoriesError, refusal)
        }
        let counted = await StoryTray.markViewed("a")
        XCTAssertFalse(counted)
        await turn(0.3)
        XCTAssertTrue(server.requests.isEmpty)
    }
}
