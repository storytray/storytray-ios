import UIKit
import XCTest
@testable import StoryTray

/// The answer of one call, once it is there.
@MainActor
private final class Answer {
    var result: ShowStoryResult?
}

@MainActor
class ShowStoryCase: TrayCase {
    fileprivate func ask(_ id: String) -> Answer {
        let answer = Answer()
        Task { answer.result = await StoryTray.showStory(id) }
        return answer
    }

    fileprivate func expect(_ answer: Answer, _ reason: ShowStoryReason?, _ when: String = "",
                            file: StaticString = #filePath, line: UInt = #line) async {
        await waitUntil("the answer \(when)", file: file, line: line) { answer.result != nil }
        XCTAssertEqual(answer.result?.reason, reason, when, file: file, line: line)
        XCTAssertEqual(answer.result?.shown, reason == nil, when, file: file, line: line)
    }

    var isShowing: Bool { StoryPlayerViewController.isShowing }
}

@MainActor
final class ShowStoryTests: ShowStoryCase {
    func testOpensOneStoryByItsIdCountedOnce() async {
        boot()
        let ring = await row()
        let result = await StoryTray.showStory("  b ")
        XCTAssertTrue(result.shown)
        XCTAssertNil(result.reason)
        XCTAssertEqual(result.description, "ShowStoryResult(shown)")
        XCTAssertTrue(isShowing)
        XCTAssertEqual(screen.players.first?.engine?.stories.map(\.id), ["b"])
        XCTAssertEqual(lists.count, 2, "asked again for the call")
        await waitUntil("the view") { self.views == ["k \(self.u1) b"] }
        screen.players[0].close()
        XCTAssertTrue(ring.feed.isSeen(ring.feed.stories[1]))
        XCTAssertFalse(ring.feed.isSeen(ring.feed.stories[0]))
        let counted = await StoryTray.markViewed("b")
        XCTAssertTrue(counted)
        XCTAssertEqual(views.count, 1)
    }

    func testOneStoryAtATime() async {
        boot()
        async let first = StoryTray.showStory("a")
        async let same = StoryTray.showStory("a")
        let both = await [first, same]
        XCTAssertEqual(both.map(\.shown), [true, true])
        await expect(ask("b"), .busy)
        await expect(ask("a"), nil, "for the story that is open")
        XCTAssertEqual(lists.count, 1)
        XCTAssertEqual(screen.players.count, 1)
    }

    func testAStoryOfARowOrOfTheAppCountsAsOpen() async {
        boot()
        let player = open(await row())
        await expect(ask("b"), .busy)
        player.close()
        let own = StoryPlayerViewController(stories: [story("x")])
        screen.present(own, animated: false)
        await expect(ask("b"), .busy)
    }

    func testARowOpenedWhileTheStoryLoadsGoesFirst() async {
        boot()
        let ring = await row()
        delay = 0.3
        let answer = ask("b")
        await waitUntil("the request") { self.lists.count == 2 }
        let player = open(ring)
        await expect(answer, .busy)
        XCTAssertTrue(isOpen(player))
        await turn(0.4)
        XCTAssertEqual(screen.players.count, 1)
    }

    func testCloseStoryClosesItAndAnotherOpens() async {
        boot()
        await expect(ask("a"), nil)
        StoryTray.closeStory()
        XCTAssertFalse(isShowing)
        await expect(ask("b"), nil)
        XCTAssertEqual(screen.players.count, 2)
    }

    func testCloseStoryGivesUpOneThatIsLoading() async {
        boot()
        delay = 0.2
        let answer = ask("a")
        await waitUntil("the request") { self.lists.count == 1 }
        StoryTray.closeStory()
        await expect(answer, .cancelled)
        await turn(0.3)
        XCTAssertFalse(isShowing)
    }

    func testAPlayerTheViewerClosedLeavesRoomForTheNext() async {
        boot()
        await expect(ask("a"), nil)
        screen.players[0].close()
        await expect(ask("a"), nil)
        XCTAssertEqual(screen.players.count, 2)
    }

    func testNotFound() async {
        boot()
        for id in ["gone", "", "   "] {
            await expect(ask(id), .notFound, "for '\(id)'")
        }
        XCTAssertEqual(lists.count, 1, "an empty id asks nothing")
        XCTAssertTrue(errors.isEmpty)
    }

    func testRequestFailedIsToldToOnErrorOnceWithoutSecrets() async {
        boot()
        status = 500
        let result = await StoryTray.showStory("a")
        XCTAssertEqual(result.reason, .requestFailed)
        XCTAssertEqual(result.description, "ShowStoryResult(not shown: requestFailed)")
        await turn()
        XCTAssertEqual(errors.count, 1)
        XCTAssertFalse(errors[0].localizedDescription.contains(u1))
    }

    func testAnotherUserClosesTheOpenStory() async {
        boot()
        await expect(ask("a"), nil)
        await waitUntil("the view") { self.views.count == 1 }
        StoryTray.setUser(String(u2))
        XCTAssertFalse(isShowing)
        await turn()
        XCTAssertEqual(views, ["k \(u1) a"])
    }

    func testNotShownAfterFiveSecondsInFrontWithoutAScreen() async {
        boot()
        screen.isDead = true
        isAppInFront = false
        let answer = ask("a")
        await turn(0.5)
        XCTAssertNil(answer.result, "the time in the background is not counted")
        isAppInFront = true
        await expect(answer, .notShown)
        XCTAssertFalse(isShowing)
        screen.isDead = false
        await expect(ask("a"), nil, "after one that was not shown")
    }

    func testItWaitsForTheScreenToBeReadyToPresent() async {
        boot()
        let answer = ask("a")
        delay = 0.2
        await waitUntil("the request") { self.lists.count == 1 }
        hasScreen = false
        await turn(0.3)
        hasScreen = true
        await expect(answer, nil)
    }
}

/// A story that loads while the app is in the background.
@MainActor
final class ShowStoryBackgroundTests: ShowStoryCase {
    private func leave() {
        isAppInFront = false
        isAppInBackground = true
        hasScreen = false
    }

    private func comeBack() {
        NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        isAppInFront = true
        isAppInBackground = false
        hasScreen = true
    }

    private func pass(_ seconds: TimeInterval) { time = time?.addingTimeInterval(seconds) }

    /// A call whose story is being asked for when the app is left.
    private func askAndLeave(delay seconds: TimeInterval = 0.1) async -> Answer {
        time = Date()
        boot()
        delay = seconds
        let answer = ask("a")
        await waitUntil("the request") { self.lists.count == 1 }
        leave()
        return answer
    }

    func testLoadedInTheBackgroundItOpensWhenTheAppIsBackInTime() async {
        let answer = await askAndLeave()
        await turn(0.4)
        XCTAssertNil(answer.result)
        XCTAssertFalse(isShowing)
        pass(14)
        await turn()
        comeBack()
        await expect(answer, nil)
        XCTAssertTrue(isShowing)
    }

    func testLoadedInTheBackgroundItIsDroppedAfter15Seconds() async {
        let answer = await askAndLeave()
        await turn(0.4)
        pass(15)
        await expect(answer, .noWindow)
        comeBack()
        await turn()
        XCTAssertFalse(isShowing)
        XCTAssertTrue(views.isEmpty)
    }

    func testBackTooLateItDoesNotOpenAlsoWhenNoTimerHasRung() async {
        ShowStory.shared.tick = 60_000_000_000
        let answer = await askAndLeave()
        await turn(0.4)
        pass(20) // the phone slept
        comeBack()
        await expect(answer, .noWindow)
        XCTAssertFalse(isShowing)
    }

    func testBackTooLateWhileItStillLoadsItDoesNotOpen() async {
        let answer = await askAndLeave(delay: 0.4)
        pass(16)
        comeBack()
        await expect(answer, .noWindow)
        await turn(0.5)
        XCTAssertFalse(isShowing)
    }

    func testTheAnswerThatArrivesInTheBackgroundAfter15SecondsOpensNothing() async {
        let answer = await askAndLeave(delay: 0.3)
        pass(16)
        await expect(answer, .noWindow)
        XCTAssertFalse(isShowing)
    }

    func testASlowAnswerInFrontStillOpens() async {
        time = Date()
        boot()
        delay = 0.3
        let answer = ask("a")
        await waitUntil("the request") { self.lists.count == 1 }
        pass(20)
        await expect(answer, nil)
    }

    func testTheTimeOfAKeptCallCountsFromTheCall() async {
        time = Date()
        hasScreen = false
        boot()
        delay = 0.2
        let answer = ask("a")
        await turn()
        pass(10)
        hasScreen = true
        await waitUntil("the request") { self.lists.count == 1 }
        leave()
        await turn(0.4)
        XCTAssertNil(answer.result)
        pass(5)
        await expect(answer, .noWindow)
    }
}

/// Calls made before `initialize` or before the app has a window.
@MainActor
final class ShowStoryWaitingTests: ShowStoryCase {
    func testACallWaitsForInitialize() async {
        let answer = ask("a")
        await turn()
        XCTAssertNil(answer.result)
        boot()
        await expect(answer, nil)
    }

    func testACallWaitsForTheWindow() async {
        hasScreen = false
        boot()
        let answer = ask("a")
        await turn()
        XCTAssertNil(answer.result)
        hasScreen = true
        await expect(answer, nil)
    }

    func testACallWaitsForBothInEitherOrder() async {
        hasScreen = false
        let answer = ask("a")
        await turn()
        hasScreen = true
        await turn()
        XCTAssertNil(answer.result)
        boot()
        await expect(answer, nil)
    }

    func testOnlyTheLastCallIsKept() async {
        let first = ask("a")
        await turn()
        let second = ask("b")
        let third = ask("b")
        await expect(first, .cancelled)
        XCTAssertNil(second.result)
        boot()
        await expect(second, nil)
        await expect(third, nil)
        await waitUntil("the view") { self.views == ["k \(self.u1) b"] }
    }

    func testNotInitializedAfter15Seconds() async {
        time = Date()
        let answer = ask("a")
        await turn()
        time = time?.addingTimeInterval(14)
        await turn()
        XCTAssertNil(answer.result)
        time = time?.addingTimeInterval(1)
        await expect(answer, .notInitialized)
    }

    func testNoWindowAfter15Seconds() async {
        time = Date()
        hasScreen = false
        boot()
        let answer = ask("a")
        await turn()
        time = time?.addingTimeInterval(15)
        await expect(answer, .noWindow)
    }

    func testTheReasonNamesWhatIsStillMissing() async {
        time = Date()
        hasScreen = false
        let answer = ask("a")
        await turn()
        boot()
        await turn()
        time = time?.addingTimeInterval(15)
        await expect(answer, .noWindow)
    }

    func testACallOlderThan15SecondsDoesNotOpenAlsoWhenTheTimerIsLate() async {
        ShowStory.shared.tick = 60_000_000_000
        time = Date()
        let answer = ask("a")
        await turn()
        time = time?.addingTimeInterval(16) // the phone slept
        boot()
        await expect(answer, .notInitialized)
        XCTAssertFalse(isShowing)
    }

    func testAFirstUserMeanwhileIsNotAChange() async {
        hasScreen = false
        boot(user: String?.none)
        let answer = ask("a")
        await turn()
        StoryTray.setUser(String(u1))
        await turn()
        XCTAssertNil(answer.result)
        hasScreen = true
        await expect(answer, nil)
        await waitUntil("the view") { self.views == ["k \(self.u1) a"] }
    }

    func testASignOutAnotherUserOrCloseStoryCancelTheWaitingCall() async {
        let changes: [(String, () -> Void)] = [
            ("clearUser", { StoryTray.clearUser() }),
            ("another user", { StoryTray.setUser(String(self.u2)) }),
            ("closeStory", { StoryTray.closeStory() }),
        ]
        for (name, change) in changes {
            TrayStore.shared = TrayStore()
            StoryTray.setUser(String(u1))
            let answer = ask("a")
            await turn()
            change()
            await expect(answer, .cancelled, "after \(name)")
        }
    }

    func testClearUserWithNobodySignedInDoesNothing() async {
        let answer = ask("a")
        await turn()
        StoryTray.clearUser()
        await turn()
        XCTAssertNil(answer.result)
        StoryTray.closeStory()
        await expect(answer, .cancelled)
    }
}

/// What happens while the story is asked for.
@MainActor
final class ShowStoryLoadingTests: ShowStoryCase {
    func testAChangeCancelsIt() async {
        let changes: [(String, () -> Void)] = [
            ("another user", { StoryTray.setUser(String(self.u2)) }),
            ("clearUser", { StoryTray.clearUser() }),
            ("another key", { self.boot(key: "other") }),
            ("another server", { self.boot(path: "/other") }),
            ("other group tags", { self.boot(groupTags: ["pro"]) }),
            ("another language", { self.boot(language: "pl") }),
        ]
        for (name, change) in changes {
            TrayStore.shared = TrayStore()
            boot()
            delay = 0.2
            let before = lists.count
            let answer = ask("a")
            await waitUntil("the request") { self.lists.count > before }
            change()
            await expect(answer, .cancelled, "after \(name)")
            await turn(0.3)
            XCTAssertFalse(isShowing, name)
        }
        XCTAssertTrue(views.isEmpty)
        XCTAssertTrue(errors.isEmpty)
    }

    func testSignOutAndAnotherUserNothingOfTheFirstOpens() async {
        boot()
        delay = 0.3
        let first = ask("a")
        await waitUntil("the request") { self.lists.count == 1 }
        delay = 0
        StoryTray.clearUser()
        StoryTray.setUser(String(u2))
        let second = ask("b")
        await expect(first, .cancelled)
        await expect(second, nil)
        await turn(0.4)
        XCTAssertEqual(screen.players.count, 1)
        XCTAssertEqual(views, ["k \(u2) b"])
    }

    func testAFirstUserHasItAskedAgainForThem() async {
        boot(user: String?.none)
        delay = 0.3
        let answer = ask("a")
        await waitUntil("the request") { self.lists.count == 1 }
        delay = 0
        StoryTray.setUser(String(u1))
        await expect(answer, nil)
        XCTAssertEqual(lists.count, 2)
        XCTAssertTrue(lists[1].path.hasSuffix(String(u1)))
        await turn(0.4)
        XCTAssertEqual(screen.players.count, 1)
        XCTAssertEqual(views, ["k \(u1) a"])
    }

    func testAndItStillEndsWithin15SecondsOfTheCall() async {
        time = Date()
        boot(user: String?.none)
        delay = 1
        let answer = ask("a")
        await waitUntil("the request") { self.lists.count == 1 }
        time = time?.addingTimeInterval(14.9)
        StoryTray.setUser(String(u1))
        await expect(answer, .requestFailed)
        await turn(1.2)
        XCTAssertFalse(isShowing)
    }

    func testTheWindowGoingAwayCancelsIt() async {
        boot()
        delay = 0.2
        let answer = ask("a")
        await waitUntil("the request") { self.lists.count == 1 }
        hasScreen = false
        hasWindow = false
        await expect(answer, .cancelled)
        XCTAssertFalse(isShowing)
    }
}
