import ImageIO
import UIKit
import XCTest
@testable import StoryTray

/// Stories with several pictures or videos, and the turn from one story to the next. All data here is invented.

private func media(_ name: String, _ ending: String = "jpg") -> URL {
    URL(string: "https://media.example.com/\(name).\(ending)")!
}

private func part(_ id: String, seconds: Double? = nil, link: String? = nil, button: String? = nil,
                  url: URL? = nil) -> StoryPart {
    StoryPart(id: id, mediaURL: url ?? media(id), durationSeconds: seconds, deepLink: link, ctaText: button)
}

private func clip(_ id: String) -> StoryPart {
    StoryPart(id: id, kind: .video, mediaURL: media(id, "mp4"), posterURL: media("\(id)-poster"))
}

private func story(_ id: String, parts: [StoryPart]) -> Story {
    let first = parts.first ?? part(id)
    return Story(id: id, title: "Title \(id)", kind: first.kind, mediaURL: first.mediaURL, posterURL: first.posterURL,
                 deepLink: first.deepLink, ctaText: first.ctaText, parts: parts)
}

private func numbered(_ id: String, _ count: Int) -> Story {
    story(id, parts: (1...count).map { part("\(id)\($0)") })
}

@MainActor
private extension PlayerEngine {
    /// The id of the part on screen, or of the story for a story without parts.
    var at: String { part.id.isEmpty ? story.id : part.id }

    func load(_ seconds: Double? = nil) { mediaLoaded(generation, videoSeconds: seconds) }

    func pass(_ seconds: Double) {
        var left = seconds
        while left > 0.0001 {
            let step = min(left, 1.0 / 60)
            tick(step)
            left -= step
        }
    }
}

// MARK: - The list

final class PartsListTests: XCTestCase {
    private func entry(_ id: String, _ more: [String: Any] = [:]) -> [String: Any] {
        ["id": id, "kind": "image", "mediaUrl": media(id).absoluteString].merging(more) { _, new in new }
    }

    func testWithoutPartsOrWithUnusableOnesItIsReadAsBefore() throws {
        let plain = try XCTUnwrap(Story(json: entry("s1")))
        XCTAssertEqual(plain.parts, [])
        for parts: Any in [[Any](), "no", 5, [NSNull()], [["id": "x"]]] {
            XCTAssertEqual(Story(json: entry("s1", ["parts": parts])), plain, "\(parts)")
        }
    }

    func testLeavesOutBadAndDoubledPartsCleansTheRestAndKeeps30() throws {
        let got = try XCTUnwrap(Story(json: entry("s1", ["parts": [
            entry("a", ["deepLink": "javascript:alert(1)", "posterUrl": "http://elsewhere.test/p.jpg",
                        "ctaText": String(repeating: "x", count: 200)]),
            NSNull(),
            entry("a", ["mediaUrl": media("doubled").absoluteString]),
            entry("b", ["mediaUrl": "http://elsewhere.test/b.jpg"]),
            entry("c", ["mediaUrl": "file:///etc/hosts"]),
            entry(String(repeating: "d", count: 129)),
            entry("x", ["id": 5]),
            entry("e", ["deepLink": "https://shop.test/e"]),
        ] as [Any]])))
        XCTAssertEqual(got.parts.map(\.id), ["a", "e"])
        XCTAssertNil(got.parts[0].deepLink)
        XCTAssertNil(got.parts[0].posterURL)
        XCTAssertEqual(got.parts[0].ctaText?.count, 80)
        XCTAssertEqual(got.parts[1].deepLink, "https://shop.test/e")
        let many = try XCTUnwrap(Story(json: entry("n", ["parts": (0..<31).map { entry("n\($0)") }])))
        XCTAssertEqual(many.parts.count, 30)
        // a story whose own picture is refused stays out, parts or not
        XCTAssertNil(Story(json: entry("gone", ["mediaUrl": "http://elsewhere.test/z.jpg", "parts": [entry("z")]])))
    }

    func testAListTheAppMadeIsCheckedToo() {
        let made = story("h", parts: [part("h1"), part("h1"), part(""), part("h3")])
        XCTAssertEqual(made.shownParts.map(\.id), ["h1", "h3"])
        XCTAssertEqual(numbered("n", 31).shownParts.count, 30)
        XCTAssertNotEqual(numbered("a", 2), numbered("a", 3))
    }
}

// MARK: - The engine

@MainActor
final class PartsEngineTests: XCTestCase {
    private var viewed: [String] = []
    private var events: [String] = []
    private var arrived: [String] = []
    private var closed = 0

    private func engine(_ stories: [Story], at index: Int = 0, turning: Double = 0) -> PlayerEngine {
        let engine = PlayerEngine(
            stories: stories, initialIndex: index, configuration: .init(apiKey: "k"),
            record: { [unowned self] _, id in viewed.append(id) },
            count: { [unowned self] _, id, event, quarter in
                events.append("\(id) \(event)" + (quarter.map { " \($0)" } ?? ""))
            })!
        engine.appInFront = { true }
        engine.onClose = { [unowned self] in closed += 1 }
        engine.onArrive = { [unowned self, unowned engine] in arrived.append(engine.story.id) }
        engine.turnSeconds = { turning }
        engine.start()
        return engine
    }

    func testForwardAndBackThroughOneTwoAndTenParts() {
        for count in [1, 2, 10] {
            let e = engine([story("first", parts: []), numbered("n", count), story("last", parts: [])], at: 1)
            for i in 1...count {
                XCTAssertEqual(e.at, "n\(i)")
                XCTAssertEqual(e.partIndex, i - 1)
                XCTAssertEqual(e.parts.count, count)
                e.go(1)
            }
            XCTAssertEqual(e.at, "last")
            e.go(-1) // back to the story, where it was left: its last part
            XCTAssertEqual(e.at, "n\(count)")
            for _ in 1..<max(count, 1) where count > 1 { e.go(-1) }
            XCTAssertEqual(e.at, "n1")
            e.go(-1)
            XCTAssertEqual(e.at, "first")
            e.go(-1) // nothing before the first part of the first story
            XCTAssertEqual(e.at, "first")
            XCTAssertEqual(closed, 0)
        }
    }

    func testTimeRunsThroughThePartsAndClosesWithoutATurn() {
        let e = engine([story("s", parts: [part("s1", seconds: 3), part("s2", seconds: 0)])], turning: Turn.seconds)
        e.load()
        e.pass(2.9)
        XCTAssertEqual(e.at, "s1")
        e.pass(0.1)
        XCTAssertEqual(e.at, "s2")
        e.load()
        e.pass(4.9)
        XCTAssertEqual(closed, 0)
        e.pass(0.1)
        XCTAssertEqual(closed, 1)
        XCTAssertFalse(e.isTurning)
        XCTAssertEqual(events, ["s finished"])
    }

    func testBackOpensAStoryWhereItWasLeftForwardAtItsFirst() {
        let e = engine([numbered("a", 3), story("b", parts: []), numbered("c", 2)])
        [1, 1, -1, 1, 1].forEach(e.go)
        XCTAssertEqual(e.at, "b")
        e.go(-1)
        XCTAssertEqual(e.at, "a3")
        [-1, -1, 1, 1, 1, 1, 1].forEach(e.go)
        XCTAssertEqual(e.at, "c2")
        e.go(-1)
        e.go(-1)
        XCTAssertEqual(e.at, "b")
        e.go(1)
        XCTAssertEqual(e.at, "c1")
    }

    func testAPartThatCannotLoadMovesOnAndToAnotherStoryWithATurn() {
        let e = engine([story("s", parts: [part("s1"), part("s2")]), story("u", parts: [])], turning: Turn.seconds)
        e.mediaFailed(e.generation)
        e.pass(2.4)
        XCTAssertEqual(e.at, "s1")
        e.pass(0.1)
        XCTAssertEqual(e.at, "s2")
        XCTAssertFalse(e.isTurning)
        e.mediaFailed(e.generation)
        e.pass(2.5)
        XCTAssertTrue(e.isTurning)
        XCTAssertEqual(e.at, "u")
    }

    func testANewPartStartsUnpausedAndKeepsTheSoundChoice() {
        let e = engine([numbered("p", 3)])
        e.togglePause()
        e.toggleMute()
        e.go(1)
        XCTAssertFalse(e.isPaused)
        XCTAssertFalse(e.isMuted)
    }

    func testALateAnswerFromThePartBeforeChangesNothing() {
        let e = engine([story("v", parts: [clip("v1"), clip("v2")])])
        let old = e.generation
        e.go(1)
        e.mediaLoaded(old, videoSeconds: 1)
        e.mediaDrawn(old)
        e.videoEnded(old)
        e.mediaFailed(old)
        XCTAssertEqual(e.at, "v2")
        XCTAssertFalse(e.isLoaded)
        XCTAssertFalse(e.isFailed)
    }

    // The list changes while the player is open

    private func changing(_ ids: [String]) -> [Story] {
        [story("s", parts: ids.map { part($0) }), story("u", parts: [])]
    }

    func testTheOpenPartStaysOpenARemovedOneGivesItsPlace() {
        let e = engine(changing(["a", "b", "c", "d"]))
        e.go(1)
        let shown = e.generation
        e.setStories(changing(["d", "c", "a", "b"]))
        XCTAssertEqual(e.at, "b")
        XCTAssertEqual(e.partIndex, 3)
        XCTAssertEqual(e.generation, shown)
        e.setStories(changing(["d", "c", "a"]))
        XCTAssertEqual(e.at, "a")
        e.go(-1) // c
        e.setStories(changing(["d", "a"]))
        XCTAssertEqual(e.at, "a")
        XCTAssertFalse(e.isTurning)
        XCTAssertEqual(viewed, ["s"])
        XCTAssertEqual(arrived, ["s"])
    }

    func testOnePartBecomesSeveralOrBackAndTheStoryStaysOpen() {
        let one = [Story(id: "s", mediaURL: media("a")), story("u", parts: [])]
        let many = [story("s", parts: [part("new"), part("a")]), story("u", parts: [])]
        let e = engine(one)
        e.load()
        e.pass(3)
        let shown = e.generation
        e.setStories(many)
        XCTAssertEqual(e.part.id, "a")
        XCTAssertEqual(e.generation, shown)
        e.setStories(one)
        XCTAssertEqual(e.part.mediaURL, media("a"))
        XCTAssertEqual(e.parts.count, 1)
        XCTAssertEqual(e.progress, 0.6, accuracy: 0.01)
        XCTAssertEqual(viewed, ["s"])
        XCTAssertEqual(events, [])
    }

    func testARemovedStoryGivesItsPlaceWithoutATurn() {
        let e = engine([numbered("a", 2), numbered("b", 2), story("c", parts: [])], turning: Turn.seconds)
        e.setStories([numbered("b", 2), story("c", parts: [])])
        XCTAssertEqual(e.at, "b1")
        XCTAssertFalse(e.isTurning)
        XCTAssertEqual(arrived, ["a", "b"])
    }

    // The turn

    func testTheNewStoryWaitsAndTapsDoNothing() {
        let e = engine([story("a", parts: []), numbered("b", 2)], turning: Turn.seconds)
        e.load()
        e.go(1)
        XCTAssertTrue(e.isTurning)
        XCTAssertFalse(e.wantsPlayback)
        e.load()
        e.go(1)
        e.go(-1)
        XCTAssertFalse(e.useLink())
        e.pass(0.3)
        XCTAssertEqual(e.at, "b1")
        XCTAssertEqual(viewed, ["a"])
        XCTAssertEqual(arrived, ["a"])
        XCTAssertEqual(e.progress, 0)
        e.pass(0.06)
        XCTAssertFalse(e.isTurning)
        XCTAssertEqual(e.at, "b1")
        XCTAssertEqual(viewed, ["a", "b"])
        XCTAssertEqual(arrived, ["a", "b"])
        e.pass(1)
        XCTAssertEqual(e.progress, 0.2, accuracy: 0.01)
    }

    func testTheFirstStepOfATurnDoesNotJump() {
        let e = engine([story("a", parts: []), story("b", parts: [])], turning: Turn.seconds)
        e.go(1)
        e.tick(0.25) // the new side took long to build
        XCTAssertEqual(e.turnFraction, 1.0 / 60 / Turn.seconds, accuracy: 0.0001)
    }

    func testClosingWorksAtOnceAndTheNewStoryIsNotCounted() {
        let e = engine([story("a", parts: []), story("b", parts: [])], turning: Turn.seconds)
        e.load()
        e.go(1)
        e.close()
        XCTAssertEqual(closed, 1)
        XCTAssertEqual(viewed, ["a"])
        XCTAssertEqual(events, ["a closed 1"])
    }

    func testGoingToTheBackgroundEndsItAtTheNewStoryPaused() {
        let e = engine([story("a", parts: []), story("b", parts: [])], turning: Turn.seconds)
        e.go(1)
        e.setActive(false)
        XCTAssertFalse(e.isTurning)
        XCTAssertEqual(e.at, "b")
        XCTAssertTrue(e.isPaused)
        e.setActive(true)
        XCTAssertTrue(e.isPaused)
        XCTAssertEqual(viewed, ["a", "b"])
    }

    // Between two parts

    func testThePartBeforeStaysUntilTheNextHasAPictureButNotLong() {
        let e = engine([numbered("p", 3), story("u", parts: [])])
        XCTAssertFalse(e.coversPrevious)
        e.load()
        e.go(1)
        XCTAssertTrue(e.coversPrevious)
        e.load()
        XCTAssertFalse(e.coversPrevious)
        e.go(1)
        e.pass(0.2)
        XCTAssertTrue(e.coversPrevious)
        e.pass(0.06)
        XCTAssertFalse(e.coversPrevious)
        e.load()
        e.go(1)
        XCTAssertFalse(e.coversPrevious, "never over another story")
    }

    func testAVideoIsCoveredUntilItsFirstFrameAndNotForEver() {
        let e = engine([story("s", parts: [part("p"), clip("v"), clip("w")])])
        e.load()
        e.go(1)
        e.load(5)
        XCTAssertTrue(e.coversPrevious)
        e.mediaDrawn(e.generation)
        XCTAssertFalse(e.coversPrevious)
        e.go(1)
        e.load(5)
        e.pass(0.45)
        XCTAssertTrue(e.coversPrevious)
        e.pass(0.06)
        XCTAssertFalse(e.coversPrevious)
    }

    func testLoadsAheadTheNextPartAndOneOfEachNeighbourOnce() {
        let e = engine([numbered("a", 3), story("b", parts: [part("b1"), clip("b2")]), numbered("c", 2),
                        story("d", parts: [])])
        XCTAssertEqual(e.ahead(), [media("a2"), media("b1")])
        e.go(1)
        XCTAssertEqual(e.ahead(), [media("a3")])
        e.go(1)
        XCTAssertEqual(e.ahead(), [])
        e.go(1) // b1 is opened: the story before would open where it was left
        XCTAssertEqual(e.ahead(), [media("b2-poster"), media("c1"), media("a3")])
        e.go(1) // b2, a video: nothing next in this story
        XCTAssertEqual(e.ahead(), [])
    }

    // Safe points

    func testAfterACloseDuringATurnNothingMoreHappens() {
        let e = engine([story("a", parts: []), numbered("b", 2), story("c", parts: [])], turning: Turn.seconds)
        var shows = 0
        e.onShow = { shows += 1 }
        e.load()
        e.go(1)
        e.close()
        func seen() -> [String] { [viewed.joined(), events.joined(), arrived.joined(), "\(shows)", "\(closed)"] }
        let before = seen()
        e.endTurn() // the screen goes away only now
        e.setActive(false)
        e.setActive(true)
        e.pass(10)
        e.load()
        e.go(1)
        XCTAssertFalse(e.useLink())
        e.setStories([story("z", parts: [])])
        e.close()
        XCTAssertEqual(seen(), before)
        XCTAssertEqual(e.ahead(), [])
        XCTAssertEqual(viewed, ["a"])
    }

    func testAPictureTimeIsLimited() {
        let cases: [(Double?, Double)] = [
            (nil, 5), (0, 5), (-3, 5), (.nan, 5), (.infinity, 5), (120, 120), (1e300, 600),
        ]
        for (given, used) in cases {
            let e = engine([story("s", parts: [part("p", seconds: given), part("q")])])
            e.load()
            e.pass(used - 0.2)
            XCTAssertEqual(e.at, "p", "\(String(describing: given))")
            e.pass(0.3)
            XCTAssertEqual(e.at, "q", "\(String(describing: given))")
        }
    }

    func testAVideoWithoutAValidTimeAddsNothingToTheQuarter() {
        for seconds: Double? in [nil, 0, .nan] {
            events = []
            let e = engine([story("s", parts: [part("p"), clip("v")])])
            e.go(1)
            e.load(seconds)
            e.videoProgress(e.generation, seconds: 4.9)
            e.close()
            XCTAssertEqual(events, ["s closed 3"], "\(String(describing: seconds))")
        }
    }

    func testTwoQuickTapsOnTheLinkOpenItOnce() {
        let e = engine([story("a", parts: [part("p", link: "https://shop.test/1")])])
        e.load()
        XCTAssertTrue(e.useLink())
        XCTAssertFalse(e.useLink())
        XCTAssertTrue(e.isPaused)
        e.pass(0.5)
        XCTAssertFalse(e.useLink())
        e.pass(0.6)
        XCTAssertTrue(e.useLink())
        e.setActive(false)
        e.setActive(true)
        XCTAssertTrue(e.useLink(), "back from the link")
    }

    func testTheLinkOfAnotherPartCanBeUsedAtOnce() {
        let e = engine([story("a", parts: [part("p"), part("q")])])
        e.load()
        XCTAssertTrue(e.useLink())
        e.go(1)
        XCTAssertTrue(e.useLink())
    }

    // Counting

    func testOneViewForEachTimeAStoryIsOpened() {
        let e = engine([numbered("a", 3), numbered("b", 2)])
        for _ in 0..<4 { e.go(1) }
        for _ in 0..<4 { e.go(-1) }
        XCTAssertEqual(arrived, ["a", "b", "a"])
        XCTAssertEqual(viewed, ["a", "b", "a"])
    }

    func testFinishedOnlyWhenTheLastPartRanOutOneEndingEach() {
        let e = engine([numbered("a", 2), numbered("b", 2), story("c", parts: [])])
        e.load()
        e.pass(5) // a2
        e.load()
        e.pass(5) // a ran out
        e.load()
        e.go(1)
        e.go(1) // b left by a tap on its last part
        e.go(-1) // b2 again, c left
        e.load()
        e.pass(5) // b runs out now
        XCTAssertEqual(e.story.id, "c")
        e.close()
        XCTAssertEqual(Array(events.prefix(3)), ["a finished", "b closed 3", "c closed 1"])
    }

    func testTheQuarterCountsThePartsBefore() {
        for (index, share, quarter) in [(0, 0.5, 1), (1, 0.0, 2), (1, 0.9, 2), (2, 0.5, 3), (3, 0.99, 4)] {
            events = []
            let e = engine([numbered("q", 4)])
            for _ in 0..<index { e.go(1) }
            e.load()
            e.pass(share * 5)
            e.close()
            XCTAssertEqual(events, ["q closed \(quarter)"], "part \(index) at \(share)")
        }
    }

    func testLeavingWhileTheOpenPartCannotLoadSendsNothing() {
        let e = engine([numbered("x", 2), story("y", parts: [])])
        e.go(1)
        e.mediaFailed(e.generation)
        e.close()
        XCTAssertEqual(events, [])
    }
}

// MARK: - The turn's shape

@MainActor
final class TurnTests: XCTestCase {
    private let width: CGFloat = 390
    private let height: CGFloat = 800

    private func side(_ p: CGFloat, later: Bool, rtl: Bool = false) -> Turn.Side {
        Turn.side(p, later: later, rightToLeft: rtl, width: width)
    }

    private func edge(_ s: Turn.Side, _ x: CGFloat) -> CGFloat { Turn.point(s.transform, x: x, y: 0).x }
    private func left(_ s: Turn.Side) -> CGFloat { edge(s, -width / 2) }
    private func right(_ s: Turn.Side) -> CGFloat { edge(s, width / 2) }
    /// How tall an edge is seen, 1 for the full height of the screen.
    private func tall(_ s: Turn.Side, _ x: CGFloat) -> CGFloat {
        Turn.point(s.transform, x: x, y: height / 2).y / (height / 2)
    }

    func testAFullHeightSharedEdgeAndOuterEdgesThatShrink() {
        for step in 0...20 {
            let p = CGFloat(step) / 20
            let earlier = side(p, later: false)
            let later = side(p, later: true)
            XCTAssertEqual(right(earlier), width / 2 - p * width, accuracy: 0.01)
            XCTAssertEqual(left(later), right(earlier), accuracy: 0.01)
            XCTAssertEqual(tall(earlier, width / 2), 1, accuracy: 0.0001)
            XCTAssertEqual(tall(later, -width / 2), 1, accuracy: 0.0001)
            XCTAssertLessThanOrEqual(tall(earlier, -width / 2), 1.0001)
            XCTAssertLessThanOrEqual(tall(later, width / 2), 1.0001)
        }
        let earlier = side(0.5, later: false)
        let later = side(0.5, later: true)
        XCTAssertEqual(tall(earlier, -width / 2), 0.78, accuracy: 0.01)
        XCTAssertEqual(tall(later, width / 2), 0.78, accuracy: 0.01)
        XCTAssertEqual(left(earlier) / width, -0.551, accuracy: 0.001)
        XCTAssertEqual(right(later) / width, 0.551, accuracy: 0.001)
        XCTAssertEqual(earlier.shade, 0.25, accuracy: 0.0001)
        XCTAssertEqual(side(1, later: false).shade, 0.5, accuracy: 0.0001)
        XCTAssertEqual(side(1, later: true).shade, 0, accuracy: 0.0001)
        XCTAssertFalse(side(0, later: true).isVisible)
        XCTAssertFalse(side(1, later: false).isVisible)
        XCTAssertTrue(side(0, later: false).isVisible)
        XCTAssertTrue(side(1, later: true).isVisible)
    }

    func testMirroredFromRightToLeft() {
        for step in 0...10 {
            for later in [false, true] {
                let ltr = side(CGFloat(step) / 10, later: later)
                let rtl = side(CGFloat(step) / 10, later: later, rtl: true)
                XCTAssertEqual(left(rtl), -right(ltr), accuracy: 0.01)
                XCTAssertEqual(right(rtl), -left(ltr), accuracy: 0.01)
                XCTAssertEqual(tall(rtl, -width / 2), tall(ltr, width / 2), accuracy: 0.0001)
                XCTAssertEqual(tall(rtl, width / 2), tall(ltr, -width / 2), accuracy: 0.0001)
                XCTAssertEqual(rtl.shade, ltr.shade, accuracy: 0.0001)
                XCTAssertEqual(rtl.isVisible, ltr.isVisible)
            }
        }
    }

    func testStartsAndEndsSlowly() {
        XCTAssertEqual(Turn.curve(0), 0)
        XCTAssertEqual(Turn.curve(1), 1)
        XCTAssertEqual(Turn.curve(0.5), 0.5, accuracy: 0.005)
        XCTAssertEqual(Turn.curve(0.25), 0.129, accuracy: 0.005)
    }
}

// MARK: - On screen

@MainActor
final class PartsViewTests: XCTestCase {
    private var viewed: [String] = []
    private var shown: [String] = []
    private var counted: [String] = []
    private var said: [String] = []
    private var closes = 0

    /// A player that has appeared, so that it draws frames and can turn. The tests move its time themselves.
    private func player(_ stories: [Story], lessMotion: Bool = false) -> StoryPlayerViewController {
        let player = StoryPlayerViewController(stories: stories, configuration: .init(apiKey: "k"))
        player.record = { [unowned self] _, id in viewed.append(id) }
        player.count = { [unowned self] _, id, event, _ in counted.append("\(id) \(event)") }
        player.onStoryShown = { [unowned self] story, _ in shown.append(story.id) }
        player.onClose = { [unowned self] in closes += 1 }
        player.say = { [unowned self] in said.append($0) }
        player.reducesMotion = { lessMotion }
        player.screenBelow = UIViewController()
        player.loadViewIfNeeded()
        player.view.frame = CGRect(x: 0, y: 0, width: 390, height: 800)
        player.view.layoutIfNeeded()
        player.beginAppearanceTransition(true, animated: false)
        player.endAppearanceTransition()
        return player
    }

    private func pass(_ player: StoryPlayerViewController, _ seconds: Double) {
        player.engine?.pass(seconds)
        player.view.layoutIfNeeded()
    }

    func testDuringATurnBothSidesShowThenTheNewOne() throws {
        let p = player([story("a", parts: []), numbered("b", 3)])
        let first = p.currentSide
        p.nextZone.onTap?()
        pass(p, 0.2)
        XCTAssertTrue(p.leavingSide === first)
        XCTAssertFalse(p.currentSide === first)
        XCTAssertEqual(first.titleLabel.text, "Title a")
        XCTAssertEqual(p.currentSide.titleLabel.text, "Title b")
        XCTAssertFalse(CATransform3DIsIdentity(first.layer.transform))
        XCTAssertFalse(CATransform3DIsIdentity(p.currentSide.layer.transform))
        XCTAssertGreaterThan(first.shade.alpha, 0)
        XCTAssertEqual(shown, ["a"])
        XCTAssertEqual(viewed, ["a"])
        pass(p, 0.3)
        XCTAssertNil(p.leavingSide)
        XCTAssertNil(first.superview)
        XCTAssertTrue(CATransform3DIsIdentity(p.currentSide.layer.transform))
        XCTAssertEqual(p.currentSide.shade.alpha, 0)
        XCTAssertFalse(p.currentSide.isHidden)
        XCTAssertEqual(shown, ["a", "b"])
        XCTAssertEqual(viewed, ["a", "b"])
    }

    func testOnlyClosingWorksDuringATurn() {
        let p = player([story("a", parts: []), story("b", parts: [])])
        let first = p.currentSide
        p.nextZone.onTap?()
        pass(p, 0.2)
        let close = p.closeButton
        let centre = close.convert(CGPoint(x: close.bounds.midX, y: close.bounds.midY), to: p.currentSide)
        XCTAssertTrue(p.view.hitTest(centre, with: nil) === close, "the close button works before its side is there")
        let content = p.view.subviews[0]
        XCTAssertTrue(p.view.hitTest(CGPoint(x: 300, y: 400), with: nil) === content, "nothing else takes a touch")
        first.pauseButton.action?()
        p.pauseButton.action?()
        XCTAssertEqual(p.engine?.isPaused, false)
        close.action?()
        XCTAssertEqual(closes, 1)
        XCTAssertEqual(shown, ["a"])
        XCTAssertEqual(viewed, ["a"])
        XCTAssertEqual(counted, ["a closed"])
        pass(p, 1)
        XCTAssertEqual(shown, ["a"])
    }

    func testAVideoTurningInStartsOnlyWhenItArrives() {
        let p = player([story("a", parts: []), story("v", parts: [clip("v1")])])
        p.nextZone.onTap?()
        pass(p, 0.2)
        XCTAssertNotNil(p.currentSide.media)
        XCTAssertNil(p.currentSide.media?.playback)
        pass(p, 0.3)
        XCTAssertNotNil(p.currentSide.media?.playback)
        p.close()
    }

    func testAVideoClosedWhileTurningInNeverStarts() {
        let p = player([story("a", parts: []), story("v", parts: [clip("v1")])])
        p.nextZone.onTap?()
        pass(p, 0.1)
        p.close()
        pass(p, 1)
        XCTAssertNil(p.currentSide.media?.playback)
    }

    func testTheSideThatLeavesKeepsItsVideoSilentAndStill() throws {
        let p = player([story("v", parts: [clip("v1")]), story("b", parts: [])])
        p.soundButton.action?()
        let video = try XCTUnwrap(p.currentSide.media?.playback?.player)
        XCTAssertFalse(video.isMuted)
        p.nextZone.onTap?()
        XCTAssertNotNil(p.leavingSide?.media?.playback)
        XCTAssertTrue(video.isMuted)
        XCTAssertEqual(video.rate, 0)
        pass(p, 0.5)
        XCTAssertNil(p.leavingSide)
        XCTAssertNil(video.currentItem, "freed with its side")
    }

    func testWithLessMotionTheStoriesFadeQuicker() {
        let p = player([story("a", parts: []), story("b", parts: [])], lessMotion: true)
        p.nextZone.onTap?()
        pass(p, 0.08)
        XCTAssertNotNil(p.leavingSide)
        XCTAssertTrue(CATransform3DIsIdentity(p.currentSide.layer.transform))
        XCTAssertTrue(CATransform3DIsIdentity(p.leavingSide!.layer.transform))
        XCTAssertGreaterThan(p.currentSide.alpha, 0)
        XCTAssertLessThan(p.currentSide.alpha, 1)
        pass(p, 0.1) // the cube would still be turning
        XCTAssertNil(p.leavingSide)
        XCTAssertEqual(p.currentSide.alpha, 1)
        XCTAssertEqual(shown, ["a", "b"])
    }

    func testSaysWhereTheViewerIsPartByPart() {
        let p = player([numbered("a", 2), story("b", parts: []), numbered("c", 2)])
        XCTAssertEqual(said, ["Story 1 of 3, part 1 of 2: Title a"])
        XCTAssertEqual(p.previousZone.accessibilityLabel, "Previous story")
        XCTAssertEqual(p.nextZone.accessibilityLabel, "Next part")
        p.nextZone.onTap?()
        XCTAssertEqual(said.last, "Part 2 of 2")
        XCTAssertEqual(p.previousZone.accessibilityLabel, "Previous part")
        XCTAssertEqual(p.nextZone.accessibilityLabel, "Next story")
        p.nextZone.onTap?()
        pass(p, 0.4)
        XCTAssertEqual(said.last, "Story 2 of 3: Title b")
        p.previousZone.onTap?()
        pass(p, 0.4)
        XCTAssertEqual(said.last, "Story 1 of 3, part 2 of 2: Title a")
        XCTAssertEqual(said.count, 4)
        XCTAssertEqual(shown, ["a", "b", "a"])
        p.close()
    }

    func testTheLinkButtonGivesTheLinkOfThePartOnce() {
        let p = player([story("a", parts: [
            part("p", link: "https://shop.test/1", button: "First"),
            part("q", link: "https://shop.test/2", button: "Second"),
            part("r"),
        ])])
        var linked: [String] = []
        p.onLink = { linked.append("\($0.id) \($0.deepLink ?? "") \($0.ctaText ?? "")") }
        XCTAssertEqual(p.linkButton.title, "First")
        p.nextZone.onTap?()
        XCTAssertEqual(p.linkButton.title, "Second")
        p.linkButton.action?()
        p.linkButton.action?()
        XCTAssertEqual(linked, ["a https://shop.test/2 Second"])
        p.nextZone.onTap?()
        XCTAssertTrue(p.linkButton.isHidden)
        XCTAssertEqual(shown, ["a"])
        p.close()
    }

    private func pictureServer() throws -> FakeServer {
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).pngData { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        return try FakeServer { request in
            var reply = FakeServer.Reply(file: picture, headers: ["content-type": "image/png"])
            if request.path.contains("slow") { reply.delay = 1 }
            return reply
        }
    }

    func testThePartBeforeStaysUntilTheNextHasItsPicture() async throws {
        let server = try pictureServer()
        defer { server.stop() }
        let p = player([story("s", parts: [
            part("one", url: URL(string: server.base + "/one.png")),
            part("two", url: URL(string: server.base + "/slow-two.png")),
        ])])
        await waitUntil("the first picture") { p.engine?.isLoaded == true }
        let first = p.currentSide.media
        p.nextZone.onTap?()
        XCTAssertTrue(p.currentSide.cover === first, "the old picture stays on top")
        XCTAssertFalse(p.currentSide.spinner.isAnimating)
        XCTAssertEqual(p.engine?.partIndex, 1, "the bars already show the second part")
        pass(p, 0.3)
        XCTAssertNil(p.currentSide.cover)
        XCTAssertNil(first?.superview)
        XCTAssertTrue(p.currentSide.spinner.isAnimating)
        await waitUntil("the second picture") { p.currentSide.media?.imageView.image != nil }
        XCTAssertFalse(p.currentSide.spinner.isAnimating)
        p.close()
    }

    func testAPictureWithoutATitleHasAName() {
        let p = player([Story(id: "s", mediaURL: media("s"))])
        XCTAssertEqual(p.currentSide.media?.imageView.accessibilityLabel, "Story image")
        p.close()
    }
}

// MARK: - One picture at a time

final class DecodeLineTests: XCTestCase {
    private final class Notes: @unchecked Sendable {
        private let lock = NSLock()
        private var running = 0
        private var most = 0
        private var sizes: [Int] = []
        var atOnce: Int { lock.withLock { most } }
        var unpacked: [Int] { lock.withLock { sizes } }
        func begin(_ size: Int) { lock.withLock { running += 1; most = max(most, running); sizes.append(size) } }
        func end() { lock.withLock { running -= 1 } }
    }

    private var server: FakeServer!

    /// The file at `/n` is n bytes long, which tells the pictures apart.
    override func setUpWithError() throws {
        server = try FakeServer { request in
            .init(file: Data(count: Int(request.path.dropFirst()) ?? 1), headers: ["content-type": "image/png"])
        }
    }

    override func tearDown() { server.stop() }

    private func address(_ n: Int) -> URL { URL(string: server.base + "/\(n)")! }

    func testPicturesAreUnpackedOneAtATime() async throws {
        let loader = ImageLoader()
        let notes = Notes()
        loader.unpack = { data, _, _ in
            notes.begin(data.count)
            Thread.sleep(forTimeInterval: 0.03)
            notes.end()
            return UIImage()
        }
        let tasks = (1...6).map { n in Task { try await loader.load(self.address(n), still: n % 2 == 0) } }
        for task in tasks { _ = try await task.value }
        XCTAssertEqual(notes.atOnce, 1)
        XCTAssertEqual(notes.unpacked.sorted(), [1, 2, 3, 4, 5, 6])
    }

    func testThePlayersPictureGoesFirstAndOneNobodyWaitsForIsSkipped() async throws {
        let loader = ImageLoader()
        let notes = Notes()
        let gate = DispatchSemaphore(value: 0)
        loader.unpack = { data, _, _ in
            notes.begin(data.count)
            if data.count == 1 { gate.wait() }
            notes.end()
            return UIImage()
        }
        let first = Task { try await loader.load(self.address(1)) }
        await waitUntil("the first to be unpacked") { notes.unpacked == [1] }
        let waiting = Task { try await loader.load(self.address(2), still: true) }
        await waitUntil("the second in the line") { loader.line.operationCount == 2 }
        let dropped = Task { try await loader.load(self.address(3), still: true) }
        await waitUntil("the third in the line") { loader.line.operationCount == 3 }
        let urgent = Task { try await loader.load(self.address(4), priority: .veryHigh) }
        await waitUntil("the fourth in the line") { loader.line.operationCount == 4 }
        dropped.cancel()
        gate.signal()
        _ = try await first.value
        _ = try await waiting.value
        _ = try await urgent.value
        let result = await dropped.result
        XCTAssertThrowsError(try result.get())
        XCTAssertEqual(notes.unpacked, [1, 4, 2])
    }
}

/// A moving picture that nobody waits for any more is given up between two of its frames.
final class UnwantedGIFTests: XCTestCase {
    /// Counts how often the unpacking asked "still wanted?", once before each frame. The first one waits at
    /// the third frame until the test lets it go on.
    private final class Frames: @unchecked Sendable {
        let gate = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var counts: [Int] = []
        /// Frames asked for, for each unpacking in the order they started.
        var asked: [Int] { lock.withLock { counts } }
        func start() -> Int { lock.withLock { counts.append(0); return counts.count - 1 } }
        func next(_ unpacking: Int) {
            let hold = lock.withLock { counts[unpacking] += 1; return unpacking == 0 && counts[0] == 3 }
            if hold { gate.wait() }
        }
    }

    private var server: FakeServer!
    private let frames = Frames()
    private let loader = ImageLoader()
    private var address: URL { URL(string: server.base + "/moving.gif")! }

    override func setUpWithError() throws {
        let data = NSMutableData()
        let target = try XCTUnwrap(CGImageDestinationCreateWithData(data, "com.compuserve.gif" as CFString, 30, nil))
        let space = CGColorSpaceCreateDeviceRGB()
        let context = try XCTUnwrap(CGContext(data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        for i in 0..<30 {
            context.setFillColor(red: CGFloat(i) / 30, green: 0.5, blue: 0.5, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
            let frame = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]] as CFDictionary
            CGImageDestinationAddImage(target, try XCTUnwrap(context.makeImage()), frame)
        }
        XCTAssertTrue(CGImageDestinationFinalize(target))
        let file = data as Data
        server = try FakeServer { _ in .init(file: file, headers: ["content-type": "image/gif"]) }
        let frames = self.frames
        loader.unpack = { data, still, unwanted in
            let unpacking = frames.start()
            return ImageLoader.decode(data, still: still) {
                frames.next(unpacking)
                return unwanted()
            }
        }
    }

    override func tearDown() { server.stop() }

    func testStoppedEarlyNothingIsKeptAndItLoadsWhenAskedAgain() async throws {
        let first = Task { try await self.loader.load(self.address) }
        await waitUntil("the third frame") { self.frames.asked == [3] }
        first.cancel()
        frames.gate.signal()
        let result = await first.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(frames.asked, [3], "no frame after the one it was at")
        XCTAssertNil(loader.cached(address))
        XCTAssertNil(loader.cachedStill(address))

        let again = try await loader.load(address)
        XCTAssertEqual(again.images?.count, 30)
        XCTAssertEqual(frames.asked, [3, 30])
        XCTAssertNotNil(loader.cached(address))
    }

    func testOfTwoCallersTheOneUnpackingLeavesAndTheOtherGetsThePicture() async throws {
        let leaves = Task { try await self.loader.load(self.address) }
        await waitUntil("the third frame") { self.frames.asked == [3] }
        let stays = Task { try await self.loader.load(self.address) }
        await waitUntil("the second in the line") { self.loader.line.operationCount == 2 }
        leaves.cancel()
        frames.gate.signal()
        let image = try await stays.value
        XCTAssertEqual(image.images?.count, 30)
        let result = await leaves.result
        XCTAssertThrowsError(try result.get())
        XCTAssertEqual(frames.asked, [3, 30])
        XCTAssertEqual(loader.cached(address)?.images?.count, 30)
    }

    func testOfTwoCallersTheOneWaitingLeavesAndTheUnpackingGoesOn() async throws {
        let stays = Task { try await self.loader.load(self.address) }
        await waitUntil("the third frame") { self.frames.asked == [3] }
        let leaves = Task { try await self.loader.load(self.address) }
        await waitUntil("the second in the line") { self.loader.line.operationCount == 2 }
        leaves.cancel()
        frames.gate.signal()
        let image = try await stays.value
        XCTAssertEqual(image.images?.count, 30)
        let result = await leaves.result
        XCTAssertThrowsError(try result.get())
        XCTAssertEqual(frames.asked, [30], "the one who left was never unpacked")
    }
}
