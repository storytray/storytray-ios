import AVFoundation
import XCTest
@testable import StoryTray

/// Videos: a plain file plays, a stream list is refused. The video is drawn by the test itself.
@MainActor
final class VideoTests: XCTestCase {
    private var server: FakeServer!

    override func setUp() async throws { server = try FakeServer() }
    override func tearDown() async throws { server.stop() }

    private enum Outcome { case plays, fails }

    /// Open `path` on the fake server as a story video and wait for AVPlayer to make up its mind.
    private func open(_ path: String) async -> Outcome? {
        var outcome: Outcome?
        let video = VideoPlayback(url: URL(string: server.base + path)!, layer: AVPlayerLayer(), muted: true)
        video.onReady = { _ in outcome = .plays }
        video.onFail = { _ in outcome = .fails }
        await waitUntil("an answer for \(path)", timeout: 15) { outcome != nil }
        video.stop()
        return outcome
    }

    private func reply(_ file: Data, _ type: String, ranges: Bool = true) -> FakeServer.Reply {
        FakeServer.Reply(file: file, ranges: ranges, headers: ["content-type": type])
    }

    func testMP4AndMOVFilesPlay() async throws {
        let mp4 = try await clip(.mp4)
        let mov = try await clip(.mov)
        server.set { request in
            request.path == "/a.mp4" ? self.reply(mp4, "video/mp4") : self.reply(mov, "video/quicktime")
        }
        let first = await open("/a.mp4")
        let second = await open("/b.mov")
        XCTAssertEqual(first, .plays)
        XCTAssertEqual(second, .plays)
        XCTAssertNotNil(server.requests.first?.headers["range"])
    }

    func testAFileFromAServerWithoutPartsPlays() async throws {
        let mp4 = try await clip(.mp4)
        server.set { _ in self.reply(mp4, "video/mp4", ranges: false) }
        let outcome = await open("/a.mp4")
        XCTAssertEqual(outcome, .plays)
    }

    func testStreamListsAreRefusedAndNothingInThemIsLoaded() async throws {
        let mp4 = try await clip(.mp4)
        let list = "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:2\n#EXTINF:2,\n\(server.base)/inside.ts\n#EXT-X-ENDLIST\n"
        let cases: [(name: String, file: Data, type: String)] = [
            ("list called video", Data(list.utf8), "video/mp4"),
            ("list with a byte mark and blank lines", Data([0xEF, 0xBB, 0xBF]) + Data("\r\n \(list)".utf8), "video/mp4"),
            ("list behind many blanks", Data((String(repeating: " ", count: 200_000) + list).utf8), "video/mp4"),
            ("XML list", Data("<?xml version=\"1.0\"?><MPD></MPD>".utf8), "video/mp4"),
            ("video called a list", mp4, "application/vnd.apple.mpegurl"),
            ("video called an old list type", mp4, "audio/x-mpegurl"),
            ("video called a DASH list", mp4, "application/dash+xml"),
        ]
        for item in cases {
            server.set { _ in self.reply(item.file, item.type) }
            let outcome = await open("/clip.mp4")
            XCTAssertEqual(outcome, .fails, item.name)
        }
        XCTAssertEqual(Set(server.requests.map(\.path)), ["/clip.mp4"])
    }

    func testVideoRedirectsFollowTheAddressRule() async throws {
        let mp4 = try await clip(.mp4)
        // 0.0.0.0 reaches this same server but is not an allowed address, so a followed redirect would show.
        let refused = server.base.replacingOccurrences(of: "127.0.0.1", with: "0.0.0.0") + "/refused.mp4"
        server.set { request in
            switch request.path {
            case "/good.mp4": return FakeServer.Reply(status: 302, headers: ["location": "/a.mp4"])
            case "/bad.mp4": return FakeServer.Reply(status: 302, headers: ["location": refused])
            default: return self.reply(mp4, "video/mp4")
            }
        }
        let good = await open("/good.mp4")
        let bad = await open("/bad.mp4")
        XCTAssertEqual(good, .plays)
        XCTAssertEqual(bad, .fails)
        XCTAssertFalse(server.requests.contains { $0.path == "/refused.mp4" })
    }

    /// One second of plain grey video.
    private func clip(_ type: AVFileType) async throws -> Data {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).video")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try AVAssetWriter(outputURL: url, fileType: type)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 180, AVVideoHeightKey: 320,
        ])
        let pixels = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 180, kCVPixelBufferHeightKey as String: 320,
        ])
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<10 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, try XCTUnwrap(pixels.pixelBufferPool), &buffer)
            let picture = try XCTUnwrap(buffer)
            CVPixelBufferLockBaseAddress(picture, [])
            memset(CVPixelBufferGetBaseAddress(picture), 128, CVPixelBufferGetDataSize(picture))
            CVPixelBufferUnlockBaseAddress(picture, [])
            XCTAssertTrue(pixels.append(picture, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        return try Data(contentsOf: url)
    }
}
