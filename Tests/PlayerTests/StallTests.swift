import AVFoundation
import UIKit
import XCTest
@testable import StoryTray

/// The server gives the first half of a video and no more. All data is invented.
private final class Halfway: @unchecked Sendable {
    enum Later { case whole, silent, refused }
    enum Again { case whole, silent }
    private let lock = NSLock()
    private let file: Data
    /// From then on the old link is refused.
    private var brokenFrom: Date?
    private var later = Later.whole
    private var pace: Int?
    /// What a second try of the old link gets, once a list with that same link has been asked for.
    private var again: Again?

    init(_ file: Data) { self.file = file }

    /// What the new link gives.
    func newLink(_ later: Later) { lock.withLock { self.later = later } }
    /// From now on the old link gives this. Not before: the player's own requests for it end as they did.
    func sameLink(_ again: Again) { lock.withLock { self.again = again } }
    /// No cut: the whole file, this many bytes each tenth of a second.
    func slow(_ bytes: Int) { lock.withLock { pace = bytes } }

    func reply(to request: FakeServer.Request) -> FakeServer.Reply {
        lock.withLock {
            var reply = FakeServer.Reply(file: file, headers: ["content-type": "video/mp4"])
            if let pace {
                reply.pace = pace
            } else if request.path.hasSuffix("?e=1&s=x"), let again {
                if again == .silent {
                    reply.cut = 0
                    reply.stall = true
                }
            } else if request.path.hasSuffix("?e=1&s=x") {
                if let brokenFrom, Date() > brokenFrom { return .init(status: 403) }
                let wanted = request.headers["range"]?.dropFirst("bytes=".count).split(separator: "-").compactMap { Int($0) } ?? []
                let first = wanted.first ?? 0
                let last = wanted.count > 1 ? wanted[1] : file.count - 1
                if last >= file.count / 2 {
                    reply.pace = file.count / 50 // half the file takes 2.5 seconds
                    reply.cut = max(0, file.count / 2 - first)
                    brokenFrom = brokenFrom ?? Date().addingTimeInterval(2.5)
                }
            } else if later == .silent {
                reply.cut = 0
                reply.stall = true
            } else if later == .refused {
                return .init(status: 403)
            }
            return reply
        }
    }
}

/// A video that stands still: the loading sign, a new link, the next story.
@MainActor
final class StallTests: XCTestCase {
    private static var clip: Data?
    private var server: FakeServer!
    private var halfway: Halfway!
    private var lists = 0
    private var viewed: [String] = []
    /// What the next call for the list answers.
    private var answer: [Story]?
    private var movedAt = Date()
    /// Set: the list keeps the old link, and this is what the link gives after the list was asked for.
    private var again: Halfway.Again?
    private var shown = 0.0

    override func setUp() async throws {
        movedAt = Date() // made long before the test runs
        if Self.clip == nil { Self.clip = try await Self.noise(seconds: 10) }
        let halfway = Halfway(Self.clip!)
        self.halfway = halfway
        server = try FakeServer { halfway.reply(to: $0) }
        answer = stories(link: 2)
    }

    override func tearDown() async throws { server.stop() }

    private func stories(link: Int) -> [Story] {
        [Story(id: "a", title: "Story a", kind: .video, mediaURL: URL(string: "\(server.base)/a.mp4?e=\(link)&s=x")!),
         story("b")]
    }

    private func player() -> StoryPlayerViewController {
        let player = StoryPlayerViewController(stories: stories(link: 1), configuration: .init(apiKey: "k", apiBase: server.base))
        player.record = { [unowned self] _, id in viewed.append(id) }
        player.count = { _, _, _, _ in }
        player.fetchAgain = { [unowned self] in
            lists += 1
            if let again { halfway.sameLink(again) }
            return answer
        }
        player.loadViewIfNeeded()
        return player
    }

    /// Time passes as on screen, until `done` or for `timeout`.
    private func run(_ player: StoryPlayerViewController, _ what: String = "", timeout: TimeInterval,
                     playWhatArrived: Bool = false,
                     file: StaticString = #filePath, line: UInt = #line, until done: () -> Bool = { false }) async {
        var last = Date()
        let end = last.addingTimeInterval(timeout)
        while !done() {
            if Date() > end {
                if !what.isEmpty { XCTFail("timed out waiting for \(what)", file: file, line: line) }
                return
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
            if playWhatArrived { play(player) }
            let now = Date()
            player.engine?.tick(min(now.timeIntervalSince(last), 0.25))
            last = now
            if let progress = player.engine?.progress, abs(progress - shown) > 0.001 {
                shown = progress
                movedAt = Date()
            }
        }
    }

    /// A phone may keep video it has received and wait for more before it starts or goes on. These tests need
    /// all of it shown, so that the picture stands still only where the data ends.
    private func play(_ player: StoryPlayerViewController) {
        guard let video = player.currentSide.media?.playback?.player, player.engine!.wantsPlayback,
              video.timeControlStatus == .waitingToPlayAtSpecifiedRate, let item = video.currentItem
        else { return }
        let now = item.currentTime()
        let waiting = item.loadedTimeRanges.map(\.timeRangeValue)
            .contains { $0.containsTime(now) && (CMTimeRangeGetEnd($0) - now).seconds > 0.5 }
        if waiting { video.playImmediately(atRate: 1) }
    }

    private var still: TimeInterval { Date().timeIntervalSince(movedAt) }

    private func runToTheCut(_ player: StoryPlayerViewController) async {
        await run(player, "the video to play", timeout: 20, playWhatArrived: true) { player.engine!.progress > 0.05 }
        await run(player, "the video to stand still", timeout: 20, playWhatArrived: true) { player.engine!.isStalled }
    }

    private func spins(_ player: StoryPlayerViewController) -> Bool { player.currentSide.spinner.isAnimating }

    func testACutVideoShowsTheLoadingSignAndGoesOnWithANewLinkAtTheSamePlace() async throws {
        let player = player()
        await runToTheCut(player)
        let engine = player.engine!
        let stopped = engine.progress
        XCTAssertGreaterThan(stopped, 0.2)
        XCTAssertLessThan(stopped, 0.7)
        XCTAssertGreaterThan(still, 0.8)
        XCTAssertLessThan(still, 2)
        XCTAssertTrue(spins(player))
        XCTAssertEqual(lists, 0)

        await run(player, "the call for the list", timeout: 12) { lists == 1 }
        XCTAssertGreaterThan(still, 7.5)
        XCTAssertLessThan(still, 9.5)
        XCTAssertEqual(engine.progress, stopped, accuracy: 0.001, "the bar waits")

        var lowest = stopped
        await run(player, "the video to go on", timeout: 15) {
            lowest = min(lowest, engine.progress)
            return engine.progress > stopped + 0.1
        }
        XCTAssertGreaterThan(lowest, stopped - 0.05, "from the same place, not from the start")
        XCTAssertEqual(engine.story.id, "a")
        XCTAssertFalse(engine.isStalled)
        XCTAssertFalse(spins(player))
        XCTAssertEqual(lists, 1)
        XCTAssertEqual(viewed, ["a"], "counted once")
        player.close()
    }

    func testWithTheServerGoneTheFailureShowsAndThePlayerMovesOn() async throws {
        answer = nil
        let player = player()
        await runToTheCut(player)
        server.stop()
        let engine = player.engine!
        await run(player, "the failure", timeout: 12) { engine.isFailed && !engine.isAsking }
        XCTAssertGreaterThan(still, 7.5)
        XCTAssertLessThan(still, 9.5)
        XCTAssertFalse(player.currentSide.statusLabel.isHidden)
        XCTAssertFalse(spins(player))
        let failed = Date()
        await run(player, "the next story", timeout: 5) { engine.story.id == "b" }
        XCTAssertEqual(Date().timeIntervalSince(failed), PlayerEngine.failedSeconds, accuracy: 0.8)
        XCTAssertEqual(lists, 1)
        player.close()
    }

    func testANewLinkThatBringsNothingFailsAfterAsLongAgain() async throws {
        halfway.newLink(.silent)
        let player = player()
        await runToTheCut(player)
        let engine = player.engine!
        await run(player, "the call for the list", timeout: 12) { lists == 1 }
        let asked = Date()
        await run(player, "the failure", timeout: 12) { engine.isFailed }
        XCTAssertEqual(Date().timeIntervalSince(asked), PlayerEngine.stallSeconds, accuracy: 1)
        XCTAssertFalse(player.currentSide.statusLabel.isHidden)
        await run(player, "the next story", timeout: 5) { engine.story.id == "b" }
        XCTAssertEqual(lists, 1, "one second try for a part")
        XCTAssertEqual(viewed.filter { $0 == "a" }.count, 1)
        player.close()
    }

    func testTheSameLinkAskedOnceMoreGoesOnAtTheSamePlace() async throws {
        answer = stories(link: 1)
        again = .whole
        let player = player()
        await runToTheCut(player)
        let engine = player.engine!
        let stopped = engine.progress
        await run(player, "the call for the list", timeout: 12) { lists == 1 }
        XCTAssertGreaterThan(still, 7.5)
        var lowest = stopped
        await run(player, "the video to go on", timeout: 15) {
            lowest = min(lowest, engine.progress)
            return engine.progress > stopped + 0.1
        }
        XCTAssertGreaterThan(lowest, stopped - 0.05, "from the same place, not from the start")
        XCTAssertEqual(engine.story.id, "a")
        XCTAssertEqual(engine.part.mediaURL.query, "e=1&s=x")
        XCTAssertFalse(engine.isFailed)
        XCTAssertTrue(player.currentSide.statusLabel.isHidden)
        XCTAssertEqual(lists, 1)
        XCTAssertEqual(viewed, ["a"], "counted once")
        player.close()
    }

    func testTheSameLinkSilentAgainShowsTheFailureAndMovesOn() async throws {
        answer = stories(link: 1)
        again = .silent
        let player = player()
        await runToTheCut(player)
        let engine = player.engine!
        await run(player, "the call for the list", timeout: 12) { lists == 1 }
        let asked = Date()
        await run(player, "the failure", timeout: 12) { engine.isFailed && !engine.isAsking }
        XCTAssertEqual(Date().timeIntervalSince(asked), PlayerEngine.stallSeconds, accuracy: 1)
        XCTAssertFalse(player.currentSide.statusLabel.isHidden)
        await run(player, "the next story", timeout: 5) { engine.story.id == "b" }
        XCTAssertEqual(lists, 1, "one call for the list")
        XCTAssertEqual(viewed.filter { $0 == "a" }.count, 1)
        player.close()
    }

    /// The second try itself, without a video.
    func testTheSameLinkIsAskedOnceMoreOnlyAfterSilence() {
        let list = [story("a", kind: .video), story("b")]
        func engine(_ answer: [Story]?) -> PlayerEngine {
            let engine = PlayerEngine(stories: list, initialIndex: 0, configuration: .init(apiKey: "k"),
                                      record: { _, _ in }, count: { _, _, _, _ in })!
            engine.ask = { [unowned self] done in
                lists += 1
                done(answer)
            }
            engine.start()
            engine.mediaLoaded(engine.generation, videoSeconds: 30)
            engine.videoProgress(engine.generation, seconds: 3)
            return engine
        }

        let silent = engine(list)
        let first = silent.generation
        for _ in 0..<80 { silent.tick(0.1) }
        XCTAssertFalse(silent.isFailed)
        XCTAssertNotEqual(silent.generation, first, "the video is made again")
        XCTAssertEqual(silent.resumeSeconds, 3, accuracy: 0.01)
        XCTAssertEqual(silent.part.mediaURL, list[0].mediaURL)
        for _ in 0..<80 { silent.tick(0.1) }
        XCTAssertTrue(silent.isFailed)
        XCTAssertEqual(lists, 1)

        // The video player itself gave up for the silence.
        let givenUp = engine(list)
        givenUp.mediaFailed(givenUp.generation, silent: true)
        XCTAssertFalse(givenUp.isFailed)

        // A refused or broken file does not get better by asking for it again.
        let broken = engine(list)
        broken.mediaFailed(broken.generation)
        XCTAssertTrue(broken.isFailed)

        // No list, or one without the story: as before.
        for answer in [nil, [story("b")]] {
            let without = engine(answer)
            for _ in 0..<80 { without.tick(0.1) }
            XCTAssertTrue(without.isFailed)
        }
        XCTAssertEqual(lists, 5)
    }

    func testASlowVideoIsNeverSkipped() async throws {
        halfway.slow(Self.clip!.count / 250) // the whole file takes 25 seconds, the video is 10 long
        let player = player()
        let engine = player.engine!
        var stood = 0.0
        var since = Date()
        var signs = false
        await run(player, "the video to get on", timeout: 40) {
            if !engine.isStalled { since = Date() } else if spins(player) { signs = true }
            stood = max(stood, Date().timeIntervalSince(since))
            return engine.progress > 0.7
        }
        XCTAssertTrue(signs, "the loading sign while it stood")
        XCTAssertGreaterThan(stood + PlayerEngine.stallSpinSeconds, 1.5)
        XCTAssertEqual(engine.story.id, "a")
        XCTAssertFalse(engine.isFailed)
        XCTAssertEqual(lists, 0)
        XCTAssertEqual(viewed, ["a"])
        player.close()
    }

    func testPauseHoldAndTheBackgroundDoNotCountAndTheTimeStartsAnew() async throws {
        let player = player()
        await runToTheCut(player)
        let engine = player.engine!
        await run(player, timeout: 4)
        let pauses: [(stop: () -> Void, start: () -> Void)] = [
            ({ engine.togglePause() }, { engine.togglePause() }),
            ({ engine.setHeld(true) }, { engine.setHeld(false) }),
            ({ engine.setActive(false) }, { engine.setActive(true) }),
        ]
        for pause in pauses {
            pause.stop()
            XCTAssertFalse(engine.isStalled)
            for _ in 0..<240 { engine.tick(0.25) }
            XCTAssertFalse(spins(player))
            XCTAssertFalse(engine.isFailed)
            pause.start()
            XCTAssertFalse(engine.isStalled, "the time starts anew")
        }
        XCTAssertEqual(lists, 0)
        let back = Date()
        var since: TimeInterval { Date().timeIntervalSince(max(back, movedAt)) }
        await run(player, "the loading sign", timeout: 10) { spins(player) }
        XCTAssertEqual(since, PlayerEngine.stallSpinSeconds, accuracy: 0.5)
        await run(player, "the call for the list", timeout: 25) { lists == 1 }
        XCTAssertEqual(since, PlayerEngine.stallSeconds, accuracy: 0.8)
        XCTAssertEqual(viewed, ["a"])
        player.close()
    }

    func testAClosedPlayerAsksForNothing() async throws {
        let player = player()
        await runToTheCut(player)
        let engine = player.engine!
        player.close()
        for _ in 0..<240 { engine.tick(0.25) }
        await run(player, timeout: 9)
        XCTAssertEqual(lists, 0)
        XCTAssertFalse(engine.isFailed)
        XCTAssertEqual(engine.story.id, "a")
    }

    /// The times themselves, without a video.
    func testTheTimesOfAVideoThatStandsStill() {
        let engine = PlayerEngine(stories: [story("a", kind: .video), story("b")], initialIndex: 0,
                                  configuration: .init(apiKey: "k"), record: { _, _ in }, count: { _, _, _, _ in })!
        engine.start()
        engine.mediaLoaded(engine.generation, videoSeconds: 30)
        engine.videoProgress(engine.generation, seconds: 3)
        for _ in 0..<9 { engine.tick(0.1) }
        XCTAssertFalse(engine.isStalled)
        engine.tick(0.1)
        XCTAssertTrue(engine.isStalled)
        // Data keeps coming, however long: a slow connection.
        for _ in 0..<60 {
            for _ in 0..<50 { engine.tick(0.1) }
            engine.videoData(engine.generation)
        }
        XCTAssertFalse(engine.isFailed)
        for _ in 0..<79 { engine.tick(0.1) }
        XCTAssertFalse(engine.isFailed)
        engine.tick(0.1)
        XCTAssertTrue(engine.isFailed)
        XCTAssertEqual(engine.progress, 0.1, accuracy: 0.001)
    }

    /// Plain noise, so that the file is large enough to be cut in the middle. Its index is at the start.
    static func noise(seconds: Int) async throws -> Data {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 180, AVVideoHeightKey: 320,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 800_000, AVVideoMaxKeyFrameIntervalKey: 10],
        ])
        let pixels = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 180, kCVPixelBufferHeightKey as String: 320,
        ])
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<(seconds * 10) {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, try XCTUnwrap(pixels.pixelBufferPool), &buffer)
            let picture = try XCTUnwrap(buffer)
            CVPixelBufferLockBaseAddress(picture, [])
            arc4random_buf(CVPixelBufferGetBaseAddress(picture), CVPixelBufferGetDataSize(picture))
            CVPixelBufferUnlockBaseAddress(picture, [])
            XCTAssertTrue(pixels.append(picture, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        return try Data(contentsOf: url)
    }
}
