import ImageIO
import UIKit
import XCTest
@testable import StoryTray

/// Limits that keep a wrong or hostile reply from doing harm. All data here is invented.
final class SafetyTests: XCTestCase {
    private var server: FakeServer!
    private var other: FakeServer!
    private let session = Transport.makeSession()
    private var transport: Transport { Transport(session: session) }

    override func setUpWithError() throws {
        server = try FakeServer()
        other = try FakeServer()
    }

    override func tearDown() {
        server.stop()
        other.stop()
    }

    private func configuration(base: String? = nil) -> StoryConfiguration {
        StoryConfiguration(apiKey: "test-key", viewerId: "u_secret7", label: "Guest 12", apiBase: base ?? server.base)
    }

    private func redirect(to address: String) -> FakeServer.Reply {
        .init(status: 302, headers: ["Location": address])
    }

    private func picture(_ path: String = "/a.jpg", maxBytes: Int = PictureFetch.maxBytes,
                         timeout: TimeInterval = 5) async throws -> Data {
        try await PictureFetch.data(from: URL(string: server.base + path)!, session: session,
                                    maxBytes: maxBytes, timeout: timeout)
    }

    private func assertFails(_ work: () async throws -> Data, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await work()
            XCTFail("should fail", file: file, line: line)
        } catch {}
    }

    // Redirects

    func testApiCallsFollowNoRedirect() async {
        let target = other.base
        other.set { _ in .init(body: storiesJSON(["a"])) }
        server.set { _ in self.redirect(to: target + "/elsewhere") }
        do {
            _ = try await transport.fetchStories(configuration())
            XCTFail("a redirect should fail")
        } catch {
            XCTAssertEqual((error as? StoriesError)?.status, 302)
        }
        let view = await transport.sendView(configuration(), storyID: "a")
        XCTAssertEqual(view, ViewResult(sent: false, retry: false, viewCount: nil))
        XCTAssertEqual(server.requests.count, 2)
        XCTAssertEqual(other.requests.count, 0)
    }

    func testPictureFollowsARedirectToAnAllowedAddress() async throws {
        let target = other.base
        other.set { _ in .init(body: "picture") }
        server.set { _ in self.redirect(to: target + "/b.jpg") }
        let data = try await picture()
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "picture")
        XCTAssertEqual(other.requests.map(\.path), ["/b.jpg"])
    }

    func testPictureRefusesARedirectToAnAddressThePlayerWouldNotLoad() async {
        // 0.0.0.0 reaches the second server too, so only the player's own rule can stop this.
        let target = other.base.replacingOccurrences(of: "127.0.0.1", with: "0.0.0.0")
        other.set { _ in .init(body: "picture") }
        server.set { _ in self.redirect(to: target + "/b.jpg") }
        await assertFails { try await self.picture() }
        XCTAssertEqual(other.requests.count, 0)
    }

    func testPictureStopsAfterFiveRedirects() async {
        let again = server.base + "/again"
        server.set { _ in self.redirect(to: again) }
        await assertFails { try await self.picture() }
        XCTAssertEqual(server.requests.count, 6)
    }

    // Errors

    func testErrorsNeverHoldTheViewerKeyOrAddress() async {
        let closed = other.base
        other.stop()
        try? await Task.sleep(nanoseconds: 200_000_000)
        for base in [closed, "nothing://example.invalid"] {
            do {
                _ = try await transport.fetchStories(configuration(base: base))
                XCTFail("\(base) should fail")
            } catch {
                XCTAssertEqual((error as? StoriesError)?.status, 0)
                let text = "\(error) \(String(reflecting: error)) \(error.localizedDescription) \((error as NSError).userInfo)"
                for secret in ["u_secret7", "test-key", "/api/", "viewerId"] {
                    XCTAssertFalse(text.contains(secret), text)
                }
            }
        }
    }

    func testAStoppedRequestIsACancellation() async {
        server.set { _ in nil }
        let transport = self.transport
        let configuration = configuration()
        let task = Task { try await transport.fetchStories(configuration) }
        try? await Task.sleep(nanoseconds: 200_000_000)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("should be cancelled")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(type(of: error))")
        }
    }

    // Pictures

    func testPictureLimits() {
        XCTAssertEqual(PictureFetch.maxBytes, 20_000_000)
        XCTAssertEqual(PictureFetch.timeout, 30)
        XCTAssertEqual(ImageLoader.maxPixels, 50_000_000)
    }

    func testPictureStopsAboveTheSizeLimit() async {
        let body = String(repeating: "x", count: 5_000)
        // Once with the size announced, once without, so it is also counted while arriving.
        for announced in [true, false] {
            server.set { _ in .init(body: body, announceLength: announced) }
            await assertFails { try await self.picture(maxBytes: 4_000) }
        }
    }

    func testPictureStopsWhenTimeIsUp() async {
        server.set { _ in .init(body: "half", stall: true) }
        let start = Date()
        await assertFails { try await self.picture(timeout: 0.5) }
        XCTAssertLessThan(Date().timeIntervalSince(start), 4)
    }

    func testAPictureWithTooManyPixelsIsNotDecoded() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let small = UIGraphicsImageRenderer(size: CGSize(width: 100, height: 100), format: format).pngData { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        }
        XCTAssertNotNil(ImageLoader.decode(small))
        XCTAssertNil(ImageLoader.decode(small, maxPixels: 9_999))

        // A real 8,000 by 8,000 picture: tiny as a file, 64 million pixels once unpacked.
        let gray = try XCTUnwrap(CGContext(data: nil, width: 8_000, height: 8_000, bitsPerComponent: 8,
                                           bytesPerRow: 8_000, space: CGColorSpaceCreateDeviceGray(),
                                           bitmapInfo: CGImageAlphaInfo.none.rawValue))
        let huge = try XCTUnwrap(UIImage(cgImage: XCTUnwrap(gray.makeImage())).pngData())
        XCTAssertLessThan(huge.count, PictureFetch.maxBytes)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(huge as CFData, nil))
        XCTAssertEqual(ImageLoader.pixelCount(source), 64_000_000)
        XCTAssertNil(ImageLoader.decode(huge))
    }

    /// A GIF with `frames` plain frames, made here so no file has to be shipped.
    private func gif(width: Int, height: Int, frames: Int) throws -> Data {
        let data = NSMutableData()
        let target = try XCTUnwrap(CGImageDestinationCreateWithData(data, "com.compuserve.gif" as CFString, frames, nil))
        for i in 0..<frames {
            let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.setFillColor(CGColor(red: i % 2 == 0 ? 1 : 0, green: 0, blue: i % 2 == 0 ? 0 : 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            let frame = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]] as CFDictionary
            CGImageDestinationAddImage(target, try XCTUnwrap(context.makeImage()), frame)
        }
        XCTAssertTrue(CGImageDestinationFinalize(target))
        return data as Data
    }

    /// Two frames of one colour each, 2048 x 2048 and 2049 x 2048. Made with img2webp.
    private let webpAtTheLimit = """
        UklGRvABAABXRUJQVlA4WAoAAAACAAAA/wcA/wcAQU5JTQYAAAD/////AABBTk1G3gAAAAAAAAAAAP8HAP8HAGQAAAJWUDhMxgAA
        AC//x/8BBxD1j/4HhASJ/7+bieh/xn/+85///Oc///nPf/7zn//85z//+c9//vOf//znP//5z3/+85///Oc///nPf/7zn//85z//
        +c9//vOf//znP//5z3/+85///Oc///nPf/7zn//85z//+c9//vOf//znP//5z3/+85///Oc///nPf/7zn//85z//+c9//vOf//zn
        P//5z3/+85///Oc///nPf/7zn//85z//+c9//vOf//znP//5z3/+85///Oc///m/B0FOTUbeAAAAAAAAAAAA/wcA/wcAZAAAAFZQ
        OEzGAAAAL//H/wEHENH//geEBIn/v5uJ6H/Gf/7zn//85z//+c9//vOf//znP//5z3/+85///Oc///nPf/7zn//85z//+c9//vOf
        //znP//5z3/+85///Oc///nPf/7zn//85z//+c9//vOf//znP//5z3/+85///Oc///nPf/7zn//85z//+c9//vOf//znP//5z3/+
        85///Oc///nPf/7zn//85z//+c9//vOf//znP//5z3/+85///Oc///nPf/7zn//85z//+b8H
        """
    private let webpOverTheLimit = """
        UklGRggCAABXRUJQVlA4WAoAAAACAAAAAAgA/wcAQU5JTQYAAAD/////AABBTk1G9gAAAAAAAAAAAAAIAP8HAGQAAAJWUDhM3QAA
        AC8AyP8BDxDDH/MfBjJpm/k3PQm7RiL6PwGdP/zHf/zHf/zHf/zHf/zHf/zHf/zHf/zHf/zHf/zHf/zHf/zHf/zHf/zHf/zHf/zH
        f/zHf/zHf/zHf/zHf/zHf/zHf/zHf/zHf/zHf/zHf/zHf/zHf/zHf/zHf/zHf/zHf/zHf/zHf/zHf/zHf/zHf/zHf/zHf/zHf/zH
        f/zHf/zHf/zHf/zHf/zHf/zHf/zHf/zHf/zHf/zHf/zHf/zHf/zHf/zHf/zHf/zHf/zHf/zHf/zHf/zHf/zHf/zHf/zHf/cLAEFO
        TUbeAAAAAAAAAAAA/wcA/wcAZAAAAFZQOEzGAAAAL//H/wEHENH+/geEBIn/v5uJ6H/Gf/7zn//85z//+c9//vOf//znP//5z3/+
        85///Oc///nPf/7zn//85z//+c9//vOf//znP//5z3/+85///Oc///nPf/7zn//85z//+c9//vOf//znP//5z3/+85///Oc///nP
        f/7zn//85z//+c9//vOf//znP//5z3/+85///Oc///nPf/7zn//85z//+c9//vOf//znP//5z3/+85///Oc///nPf/7zn//85z//
        +b8H
        """

    func testAMovingPictureIsLimitedPerFrame() throws {
        XCTAssertEqual(ImageLoader.maxMovingPixels, 2048 * 2048)
        let allowed = try XCTUnwrap(ImageLoader.decode(try gif(width: 2048, height: 2048, frames: 2)))
        XCTAssertEqual(allowed.images?.count, 2)
        XCTAssertNil(ImageLoader.decode(try gif(width: 2049, height: 2048, frames: 2)))
        // One frame only is a still picture, with the usual limit.
        XCTAssertNotNil(ImageLoader.decode(try gif(width: 2049, height: 2048, frames: 1)))
    }

    func testAMovingWebPIsLimitedPerFrame() throws {
        let allowed = try XCTUnwrap(Data(base64Encoded: webpAtTheLimit, options: .ignoreUnknownCharacters))
        let tooLarge = try XCTUnwrap(Data(base64Encoded: webpOverTheLimit, options: .ignoreUnknownCharacters))
        for data in [allowed, tooLarge] {
            let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
            XCTAssertEqual(CGImageSourceGetCount(source), 2)
        }
        XCTAssertNotNil(ImageLoader.decode(allowed))
        XCTAssertNil(ImageLoader.decode(tooLarge))
    }

    @MainActor
    func testTheRingShowsAMovingPictureStandingStill() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).gif")
        try gif(width: 40, height: 40, frames: 3).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let cell = StoryCell(frame: CGRect(x: 0, y: 0, width: 80, height: 100))
        let story = Story(id: "moving", mediaURL: file)

        // The first time the picture is loaded, the second time it comes from memory.
        for _ in 0..<2 {
            cell.thumb.image = nil
            cell.show(story, position: 0, seen: false, style: StoryRingStyle())
            for _ in 0..<100 where cell.thumb.image == nil { try await Task.sleep(nanoseconds: 20_000_000) }
            let shown = try XCTUnwrap(cell.thumb.image)
            XCTAssertNil(shown.images)
        }
        XCTAssertNil(ImageLoader.shared.cached(file), "the circle unpacked the first frame only")
        try FileManager.default.removeItem(at: file)
        let full = try await ImageLoader.shared.load(file)
        XCTAssertEqual(full.images?.count, 3, "the player still gets every frame, without a second download")
    }

    func testALongTitleAndButtonTextAreCut() async throws {
        let title = String(repeating: "t", count: 199) + "😀" + "tail"
        let button = String(repeating: "b", count: 100)
        let body = #"{"stories":[{"id":"a","kind":"image","mediaUrl":"https://example.com/a.png","title":"\#(title)","ctaText":"\#(button)"}]}"#
        server.set { _ in .init(body: body) }
        let list = try await transport.fetchStories(configuration())
        XCTAssertEqual(list.first?.title, String(repeating: "t", count: 199), "an emoji is not cut in half")
        XCTAssertEqual(list.first?.ctaText, String(repeating: "b", count: 80))
        XCTAssertEqual(Story.cut("short", to: 80), "short")
    }

    // The story list

    func testOnlyTheFirst100StoriesAreKept() async throws {
        server.set { _ in .init(body: storiesJSON((1...150).map(String.init))) }
        let list = try await transport.fetchStories(configuration())
        XCTAssertEqual(list.map(\.id), (1...100).map(String.init))
    }

    func testEmptyAndOverlongIdsAreLeftOut() async throws {
        let longest = String(repeating: "i", count: 128)
        server.set { _ in .init(body: storiesJSON(["", longest + "i", longest, "ok"])) }
        let list = try await transport.fetchStories(configuration())
        XCTAssertEqual(list.map(\.id), [longest, "ok"])
    }

    func testALinkNeedsAWebsiteAndNoUserName() {
        for link in ["https://example.com", "https://example.com:8080/a@b?c#d", "http://[::1]/a", "HTTPS://example.com/x"] {
            XCTAssertNotNil(AddressRules.linkURL(link), link)
        }
        for link in ["https://", "https:///a", "https://:80", "https://?q=1", "https://a.com@b.com",
                     "https://user:pw@b.com/", "https:example.com"] {
            XCTAssertNil(AddressRules.linkURL(link), link)
        }
    }

    func testPrintingTheConfigurationHidesTheKeyViewerAndLabel() {
        let configuration = configuration()
        var dumped = ""
        dump(configuration, to: &dumped)
        var nested = ""
        dump([configuration], to: &nested)
        for text in ["\(configuration)", String(describing: configuration), String(reflecting: configuration),
                     "\([configuration])", dumped, nested] {
            XCTAssertFalse(text.contains("test-key"), text)
            XCTAssertFalse(text.contains("u_secret7"), text)
            XCTAssertFalse(text.contains("Guest 12"), text)
            XCTAssertTrue(text.contains("label"), text)
        }
    }
}
