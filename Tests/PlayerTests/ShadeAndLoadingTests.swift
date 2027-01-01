import AVFoundation
import UIKit
import XCTest
@testable import StoryTray

/// The shades that keep the white controls readable on a white picture.
@MainActor
final class ShadeTests: XCTestCase {
    private func side(_ link: String?, width: CGFloat = 390, height: CGFloat = 844) -> (StorySideView, UIView) {
        let player = StoryPlayerViewController(stories: [story("a", link: link)], configuration: .init(apiKey: "k"))
        player.view.frame = CGRect(x: 0, y: 0, width: width, height: height)
        player.view.setNeedsLayout()
        player.view.layoutIfNeeded()
        player.view.layoutIfNeeded()
        return (player.currentSide, player.view)
    }

    private func alphas(_ fade: ShadeFade) -> [Int] {
        ((fade.layer as? CAGradientLayer)?.colors as? [CGColor] ?? []).map { Int(($0.alpha * 1000).rounded()) }
    }

    func testTheFailureMessageIsWhiteOnAShadeNoLargerThanItsText() throws {
        let (side, view) = side(nil)
        XCTAssertTrue(side.statusShade.isHidden, "no shade without a message")

        side.showMessage("This story could not load.")
        view.layoutIfNeeded()
        let label = side.statusLabel.convert(side.statusLabel.bounds, to: side)
        let shade = side.statusShade.frame
        XCTAssertFalse(side.statusShade.isHidden)
        XCTAssertEqual(side.statusLabel.textColor, .white)
        XCTAssertEqual(side.statusShade.backgroundColor, UIColor(white: 0, alpha: 0.6))
        XCTAssertEqual(side.statusShade.layer.cornerRadius, 10)
        let around = label.insetBy(dx: -12, dy: -8)
        for (got, wanted) in [(shade.minX, around.minX), (shade.minY, around.minY),
                              (shade.width, around.width), (shade.height, around.height)] {
            XCTAssertEqual(got, wanted, accuracy: 0.01)
        }
        XCTAssertEqual(label.minY, 0.48 * 844, accuracy: 0.5, "the text stands where it did")
        XCTAssertEqual(shade.midX, 195, accuracy: 0.5)
        XCTAssertLessThan(shade.width, 300, "not the whole width")
        let hit = side.hitTest(CGPoint(x: shade.midX, y: shade.midY), with: nil)
        XCTAssertTrue(hit === side.nextZone || hit === side.previousZone, "a tap goes through to the zones")

        side.showMessage(nil)
        XCTAssertTrue(side.statusShade.isHidden)
    }

    func testTheShadeGrowsWithLargeTextOverSeveralLines() {
        let (side, view) = side(nil, width: 320, height: 568)
        side.statusLabel.font = .systemFont(ofSize: 53)
        side.showMessage("This story could not load.")
        view.setNeedsLayout()
        view.layoutIfNeeded()
        let label = side.statusLabel
        XCTAssertGreaterThan(label.bounds.height, label.font.lineHeight * 1.5, "on more than one line")
        let needed = label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude))
        XCTAssertGreaterThanOrEqual(label.bounds.height, needed.height - 0.5, "no line is cut off")
        XCTAssertGreaterThanOrEqual(side.statusShade.frame.minX, 16)
        XCTAssertLessThanOrEqual(side.statusShade.frame.maxX, 304)
    }

    func testAStoryThatCannotLoadShowsTheShade() throws {
        let player = StoryPlayerViewController(stories: [story("a")], configuration: .init(apiKey: "k"))
        player.loadViewIfNeeded()
        let engine = try XCTUnwrap(player.engine)
        XCTAssertTrue(player.currentSide.statusShade.isHidden)
        engine.mediaFailed(engine.generation)
        XCTAssertFalse(player.currentSide.statusShade.isHidden)
        XCTAssertEqual(player.currentSide.statusLabel.text, "This story could not load.")
        XCTAssertEqual(player.view.accessibilityElements?.contains { $0 as? UILabel === player.currentSide.statusLabel }, true)
    }

    func testTheTopShadeCoversTheTopBlockAndFadesOut() throws {
        let (side, _) = side(nil)
        let bar = try XCTUnwrap(side.topFade.superview?.subviews.first { $0.subviews.contains(side.bars) })
        XCTAssertEqual(bar.frame.minY, 0)
        XCTAssertEqual(bar.backgroundColor?.cgColor.alpha ?? 0, 0.6, accuracy: 0.001)
        XCTAssertEqual(side.topFade.frame, CGRect(x: 0, y: bar.frame.maxY, width: 390, height: 72))
        XCTAssertEqual(alphas(side.topFade), [600, 506, 300, 94, 0])
        XCTAssertNil(side.titleLabel.shadowColor)
        XCTAssertFalse(side.topFade.isUserInteractionEnabled)
    }

    func testTheBottomShadeIsThereOnlyUnderALinkButton() {
        let (without, _) = side(nil)
        XCTAssertTrue(without.bottomShade.isHidden)
        XCTAssertTrue(without.bottomFade.isHidden)

        let (with, _) = side("https://example.com")
        XCTAssertFalse(with.bottomShade.isHidden)
        XCTAssertFalse(with.bottomFade.isHidden)
        let button = with.linkButton.frame
        XCTAssertEqual(with.bottomShade.frame.minY, button.minY, accuracy: 0.001)
        XCTAssertEqual(with.bottomShade.frame.maxY, 844, accuracy: 0.001)
        XCTAssertEqual(with.bottomShade.frame.width, 390)
        XCTAssertEqual(with.bottomFade.frame, CGRect(x: 0, y: button.minY - 72, width: 390, height: 72))
        XCTAssertEqual(with.bottomShade.backgroundColor?.cgColor.alpha ?? 0, 0.45, accuracy: 0.001)
        XCTAssertEqual(alphas(with.bottomFade), [450, 380, 225, 70, 0])
    }

    func testTheFadesAreHalfAsHighOnAWidePlayer() {
        let (side, _) = side("https://example.com", width: 844, height: 390)
        XCTAssertEqual(side.topFade.frame.height, 36)
        XCTAssertEqual(side.bottomFade.frame.height, 36)
    }

    func testATapInAShadeStillMovesOn() {
        let (side, _) = side("https://example.com")
        for y in [side.topFade.frame.midY, side.bottomFade.frame.midY, side.bottomShade.frame.maxY - 2] {
            XCTAssertTrue(side.hitTest(CGPoint(x: 360, y: y), with: nil) === side.nextZone, "at \(y)")
        }
    }
}

/// A video that never answers is given up on, like a broken one.
@MainActor
final class SilentVideoTests: XCTestCase {
    /// Also checks that the failure says it was the silence.
    private func failure(of server: FakeServer, silence: TimeInterval) async -> Bool {
        let layer = AVPlayerLayer()
        let playback = VideoPlayback(url: URL(string: server.base + "/a.mp4")!, layer: layer, muted: true,
                                     silence: silence)
        var failed = false
        playback.onFail = {
            XCTAssertTrue($0, "given up for the silence")
            failed = true
        }
        await waitUntil("the video to be given up", timeout: silence + 8) { failed }
        playback.stop()
        return failed
    }

    func testTheLimitIsThirtySeconds() {
        XCTAssertEqual(VideoSource.silence, 30)
    }

    func testAServerThatNeverAnswers() async throws {
        let server = try FakeServer { _ in nil }
        defer { server.stop() }
        let started = Date()
        let failed = await failure(of: server, silence: 2)
        XCTAssertTrue(failed)
        XCTAssertGreaterThan(Date().timeIntervalSince(started), 1.5)
    }

    func testAServerThatStopsInTheMiddle() async throws {
        // A real video: AVPlayer refuses made up bytes at once, and that is not silence.
        let video = try await StallTests.noise(seconds: 4)
        let server = try FakeServer { _ in
            .init(file: video, stall: true, cut: video.count / 2, headers: ["content-type": "video/mp4"])
        }
        defer { server.stop() }
        let failed = await failure(of: server, silence: 2)
        XCTAssertTrue(failed)
    }
}

/// Requests for the same picture at the same time are one download.
final class JoinedDownloadTests: XCTestCase {
    private var server: FakeServer!
    private let loader = ImageLoader()
    private var address: URL { URL(string: server.base + "/picture")! }

    override func setUpWithError() throws {
        server = try FakeServer { _ in .init(file: Data(count: 100), headers: ["content-type": "image/png"], delay: 0.4) }
        loader.unpack = { _, _, _ in UIImage() }
    }

    override func tearDown() { server.stop() }

    private func load(still: Bool = false) -> Task<UIImage, Error> {
        Task { try await self.loader.load(self.address, still: still) }
    }

    func testSeveralCallersMakeOneRequest() async throws {
        let tasks = [load(), load(still: true), load()]
        for task in tasks { _ = try await task.value }
        XCTAssertEqual(server.requests.count, 1)
    }

    func testACallerWhoLeavesDoesNotStopTheOthers() async throws {
        let leaves = load()
        await waitUntil("the request") { self.server.requests.count == 1 }
        let stays = load()
        try await Task.sleep(nanoseconds: 50_000_000)
        leaves.cancel()
        let result = await leaves.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError) }
        _ = try await stays.value
        XCTAssertEqual(server.requests.count, 1)
    }

    func testWhenAllLeaveTheNextOneAsksAgain() async throws {
        let first = load()
        await waitUntil("the request") { self.server.requests.count == 1 }
        first.cancel()
        _ = await first.result
        try await Task.sleep(nanoseconds: 600_000_000) // past the moment a download is kept for
        _ = try await load().value
        XCTAssertEqual(server.requests.count, 2)
    }

    /// As when the row is drawn again: the circle leaves and asks for the same picture at once.
    func testLeavingAndAskingAgainAtOnceKeepsTheDownload() async throws {
        let first = load(still: true)
        await waitUntil("the request") { self.server.requests.count == 1 }
        first.cancel()
        _ = await first.result
        _ = try await load(still: true).value
        XCTAssertEqual(server.requests.count, 1)
    }

    func testAFailedDownloadIsTriedAgain() async throws {
        server.set { _ in .init(status: 500) }
        let failed = [load(), load()]
        for task in failed {
            let result = await task.result
            XCTAssertThrowsError(try result.get())
        }
        XCTAssertEqual(server.requests.count, 1)
        server.set { _ in .init(file: Data(count: 100), headers: ["content-type": "image/png"]) }
        _ = try await load().value
        XCTAssertEqual(server.requests.count, 2)
    }
}
