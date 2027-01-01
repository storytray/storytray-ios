import XCTest
@testable import StoryTray

@MainActor
final class EngineTests: XCTestCase {
    private var recorded: [String] = []
    private var closes = 0

    private func engine(_ stories: [Story], at index: Int = 0) -> PlayerEngine {
        let engine = PlayerEngine(stories: stories, initialIndex: index, configuration: .init(apiKey: "k", viewerId: "u"),
                                  record: { [weak self] _, id in self?.recorded.append(id) })!
        engine.onClose = { [weak self] in self?.closes += 1 }
        engine.start()
        return engine
    }

    private func three() -> [Story] { [story("a"), story("b"), story("c")] }

    func testPictureShowsFiveSecondsAfterItLoads() {
        let e = engine(three())
        e.tick(10)
        XCTAssertEqual(e.index, 0, "the timer waits for the picture")
        e.mediaLoaded(e.generation)
        e.tick(4.9)
        XCTAssertEqual(e.index, 0)
        XCTAssertEqual(e.progress, 0.98, accuracy: 0.001)
        e.tick(0.1)
        XCTAssertEqual(e.index, 1)
        XCTAssertEqual(recorded, ["a", "b"])
    }

    func testOwnDuration() {
        let e = engine([story("a", seconds: 2), story("b")])
        e.mediaLoaded(e.generation)
        e.tick(2)
        XCTAssertEqual(e.index, 1)
    }

    func testPauseHoldAndBackgroundStopTheTimer() {
        let e = engine(three())
        e.mediaLoaded(e.generation)
        e.tick(2)
        e.togglePause(); e.tick(20); e.togglePause()
        e.setHeld(true); e.tick(20); e.setHeld(false)
        e.setActive(false); e.tick(20); e.setActive(true)
        XCTAssertEqual(e.index, 0)
        e.tick(2.9)
        XCTAssertEqual(e.index, 0, "it carries on from where it stopped")
        e.tick(0.1)
        XCTAssertEqual(e.index, 1)
    }

    func testBrokenMediaMovesOnAfterTwoAndAHalfSeconds() {
        let e = engine(three())
        e.mediaFailed(e.generation)
        e.tick(2.4)
        XCTAssertEqual(e.index, 0)
        e.togglePause(); e.tick(10); e.togglePause()
        e.tick(2.4)
        XCTAssertEqual(e.index, 0, "the countdown starts again after a pause")
        e.tick(0.1)
        XCTAssertEqual(e.index, 1)
        XCTAssertFalse(e.isFailed)
        XCTAssertEqual(recorded, ["a", "b"], "a view is sent even when the media fails")
    }

    func testBackAndForward() {
        let e = engine(three())
        e.go(-1)
        XCTAssertEqual(e.index, 0)
        XCTAssertEqual(recorded, ["a"])
        e.go(1); e.go(1); e.go(-1)
        XCTAssertEqual(e.story.id, "b")
        e.go(1); e.go(1)
        XCTAssertTrue(e.isClosed)
        XCTAssertEqual(closes, 1)
        e.go(1); e.close()
        XCTAssertEqual(closes, 1)
    }

    func testLateAnswerForAnEarlierStoryIsIgnored() {
        let e = engine(three())
        let first = e.generation
        e.go(1)
        e.mediaLoaded(first)
        e.mediaFailed(first)
        e.videoEnded(first)
        XCTAssertFalse(e.isLoaded)
        XCTAssertFalse(e.isFailed)
        XCTAssertEqual(e.index, 1)
    }

    func testVideoProgressAndEnd() {
        let e = engine([story("v", kind: .video), story("b")])
        e.mediaLoaded(e.generation, videoSeconds: 8)
        e.tick(100)
        XCTAssertEqual(e.index, 0, "a video has no picture timer")
        e.videoProgress(e.generation, seconds: 2)
        XCTAssertEqual(e.progress, 0.25, accuracy: 0.001)
        e.videoEnded(e.generation)
        XCTAssertEqual(e.index, 1)
    }

    func testSoundStartsOffAndStaysAsChosen() {
        let e = engine(three())
        XCTAssertTrue(e.isMuted)
        e.toggleMute(); e.go(1)
        XCTAssertFalse(e.isMuted)
    }

    func testListChangeKeepsTheSameStory() {
        let e = engine(three(), at: 1)
        e.mediaLoaded(e.generation)
        e.tick(2)
        e.setStories([story("new"), story("a"), story("b"), story("c")])
        XCTAssertEqual(e.story.id, "b")
        XCTAssertEqual(e.index, 2)
        XCTAssertEqual(e.progress, 0.4, accuracy: 0.001)
        XCTAssertEqual(recorded, ["b"])
    }

    func testRemovedStoryShowsTheNearestPosition() {
        let e = engine(three(), at: 2)
        e.setStories([story("a"), story("b")])
        XCTAssertEqual(e.story.id, "b")
        XCTAssertEqual(recorded, ["c", "b"])
        e.setStories([story("z")])
        XCTAssertEqual(e.story.id, "z")
    }

    func testEmptyListClosesOnce() {
        let e = engine(three())
        e.setStories([])
        e.setStories([])
        XCTAssertTrue(e.isClosed)
        XCTAssertEqual(closes, 1)
    }

    func testStartIndexIsKeptInRange() {
        XCTAssertEqual(engine(three(), at: 99).index, 2)
        XCTAssertEqual(engine(three(), at: -4).index, 0)
        XCTAssertNil(PlayerEngine(stories: [], initialIndex: 0, configuration: .init(apiKey: "k")))
    }
}
