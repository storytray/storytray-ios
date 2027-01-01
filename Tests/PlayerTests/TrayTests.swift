import UIKit
import XCTest
@testable import StoryTray

@MainActor
final class TrayInitializeTests: TrayCase {
    func testARowBeforeInitializeShowsNothingAndAsksNothing() async {
        let ring = StoryRingView()
        await turn()
        XCTAssertTrue(ring.isHidden)
        XCTAssertEqual(ring.intrinsicContentSize.height, 0)
        XCTAssertFalse(ring.feed.isLoading)
        XCTAssertTrue(lists.isEmpty)
        boot()
        await waitUntil("the row") { !ring.isHidden && ring.feed.stories.count == 2 }
        XCTAssertEqual(lists.count, 1)
    }

    func testTheOwnPlayerBeforeInitializeShowsStoriesAndSendsNothing() async {
        let player = StoryPlayerViewController(stories: [story("a")])
        screen.present(player, animated: false)
        XCTAssertTrue(isOpen(player))
        XCTAssertEqual(player.engine?.story.id, "a")
        player.close()
        await turn()
        XCTAssertTrue(server.requests.isEmpty)
    }

    func testSetUserBeforeInitializeIsKept() async {
        StoryTray.setUser(String(u1), label: "tester")
        StoryTray.initialize(apiKey: "k", apiBase: server.base)
        _ = await row()
        XCTAssertEqual(lists.count, 1)
        XCTAssertTrue(lists[0].path.hasSuffix("viewerId=\(u1)"))
        XCTAssertEqual(TrayStore.shared.configuration?.label, "tester")
    }

    func testClearUserBeforeInitializeForgetsThatUser() async {
        StoryTray.setUser(String(u1))
        StoryTray.clearUser()
        StoryTray.initialize(apiKey: "k", apiBase: server.base)
        _ = await row()
        XCTAssertFalse(lists[0].path.contains("viewerId"))
    }

    /// `userId: account?.id` must reach the form that takes a user, also when it is nil.
    func testAUserIdThatMeansNobodySignsOut() async {
        for nobody in [String?.none, "", "   "] {
            boot(user: "u-" + UUID().uuidString) // a number is sent once per user and story
            let sent = numbers.count
            let ring = await row()
            let player = open(ring)
            await waitUntil("the view") { !self.views.isEmpty }
            let before = lists.count
            StoryTray.initialize(apiKey: "k", userId: nobody, engagement: true, apiBase: server.base)
            XCTAssertFalse(isOpen(player), "\(nobody.debugDescription)")
            await waitUntil("a list for nobody") { self.lists.count > before }
            XCTAssertFalse(lists.last!.path.contains("viewerId"))
            await waitUntil("the number") { self.numbers.count == sent + 1 }
            XCTAssertEqual(numbers.last, "k a closed")
        }
    }

    func testInitializeWithoutAUserIdKeepsTheUser() async {
        StoryTray.setUser(String(u1))
        StoryTray.initialize(apiKey: "k", apiBase: server.base)
        let ring = await row()
        _ = open(ring)
        await waitUntil("the view") { self.views == ["k \(self.u1) a"] }
    }

    func testTheSameValuesAgainChangeNothing() async {
        boot()
        let ring = await row()
        let player = open(ring)
        boot()
        StoryTray.setUser(String(u1))
        await turn()
        XCTAssertTrue(isOpen(player))
        XCTAssertEqual(lists.count, 1)
        XCTAssertEqual(views.count, 1)
    }

    func testNewFunctionsAreUsedWithoutAReload() async {
        var told: [String] = []
        boot(onLink: { _ in told.append("old") })
        let ring = await row()
        boot(onLink: { _ in told.append("new") })
        let player = open(ring)
        XCTAssertEqual(player.linkButton.title, "Go")
        player.openLink()
        XCTAssertEqual(told, ["new"])
        XCTAssertEqual(lists.count, 1)
    }

    func testWhatTheRowIsGivenWins() async {
        status = 500
        boot()
        let ring = StoryRingView()
        var row = 0
        ring.onError = { _ in row += 1 }
        await waitUntil("the failure") { row == 1 }
        await turn()
        XCTAssertTrue(errors.isEmpty)

        status = 200
        boot()
        ring.reload()
        await waitUntil("the row") { ring.feed.stories.count == 2 }
        var told: [String] = []
        ring.onLink = { told.append($0.id) }
        ring.defaultCtaText = "More"
        ring.engagement = false
        let player = open(ring)
        player.openLink()
        XCTAssertEqual(told, ["a"])
        XCTAssertFalse(player.configuration.engagement)
        XCTAssertEqual(player.defaultCtaText, "More")
    }

    func testDefaultCtaTextOfInitialize() async {
        StoryTray.initialize(apiKey: "k", apiBase: server.base, defaultCtaText: "Zobacz")
        let player = StoryPlayerViewController(stories: [story("x", link: "https://example.com")])
        screen.present(player, animated: false)
        XCTAssertEqual(player.linkButton.title, "Zobacz")
        StoryTray.initialize(apiKey: "k", apiBase: server.base, defaultCtaText: "See")
        XCTAssertEqual(player.linkButton.title, "See")
    }

    func testAFailedLoadIsToldToOnErrorOnce() async {
        status = 500
        boot()
        let ring = StoryRingView()
        await waitUntil("the failure") { !self.errors.isEmpty }
        await turn()
        XCTAssertEqual(errors.count, 1)
        XCTAssertTrue(ring.isHidden)
    }

    func testNoApiKeyIsSaidOnceAndNothingElseHappens() async {
        var told: [String] = []
        for key in [" ", ""] {
            StoryTray.initialize(apiKey: key, userId: String(u1), onError: { told.append($0.localizedDescription) })
        }
        StoryTray.setUser(String(u2))
        StoryTray.clearUser()
        StoryTray.closeStory()
        let ring = StoryRingView()
        await turn()
        XCTAssertEqual(told, ["apiKey is missing"])
        XCTAssertTrue(ring.isHidden)
        XCTAssertTrue(server.requests.isEmpty)
    }

    func testLabelAndGroupsBelongToTheUser() async throws {
        func asked() async throws -> String {
            _ = try await StoryTray.getStories()
            let label = TrayStore.shared.configuration?.label ?? "-"
            return "\(label) \(lists.last?.headers["x-group-tags"] ?? "-")"
        }
        boot(label: "start", groupTags: ["all"])
        StoryTray.setUser(String(u1), label: "mine", groupTags: ["pro"])
        var now = try await asked()
        XCTAssertEqual(now, "mine pro")
        boot(label: "start", groupTags: ["all"])
        now = try await asked()
        XCTAssertEqual(now, "mine pro", "the same user keeps them")
        boot(user: String(u2), label: "start", groupTags: ["all"])
        now = try await asked()
        XCTAssertEqual(now, "start all", "another user")
        StoryTray.setUser(String(u2), label: "mine", groupTags: ["pro"])
        StoryTray.setUser(String(u2))
        now = try await asked()
        XCTAssertEqual(now, "start all", "without them those of initialize apply")
    }

    func testOtherGroupsLoadAgainALabelAloneDoesNot() async {
        boot()
        let ring = await row()
        defer { withExtendedLifetime(ring) {} } // a row that is gone loads nothing
        StoryTray.setUser(String(u1), label: "new")
        await turn()
        XCTAssertEqual(lists.count, 1)
        StoryTray.setUser(String(u1), groupTags: ["pro"])
        await waitUntil("the new list") { self.lists.count == 2 }
        XCTAssertEqual(lists.last?.headers["x-group-tags"], "pro")
    }
}

@MainActor
final class TrayUserTests: TrayCase {
    func testTheFirstUserKeepsTheRowAndTheOpenStoryCountedOnce() async {
        boot(user: String?.none)
        let ring = await row()
        let player = open(ring)
        await turn()
        XCTAssertTrue(views.isEmpty)

        StoryTray.setUser(String(u1))
        XCTAssertEqual(ring.feed.stories.count, 2, "the circles stay")
        XCTAssertTrue(isOpen(player))
        await waitUntil("the view") { self.views == ["k \(self.u1) a"] }
        player.close()
        await turn(0.3)
        XCTAssertTrue(ring.feed.isSeen(ring.feed.stories[0]))
        XCTAssertFalse(ring.feed.isSeen(ring.feed.stories[1]))
        XCTAssertEqual(views.count, 1)

        let next = open(ring, 1)
        StoryTray.setUser(String(u2))
        XCTAssertFalse(isOpen(next))
    }

    func testAFirstUserWhileItIsOpenDoesNotTellTheShownStoryTwice() async {
        boot(user: String?.none)
        let ring = await row()
        var shown: [String] = []
        ring.onStoryShown = { story, _ in shown.append(story.id) }
        let player = open(ring)
        await waitUntil("the story") { shown == ["a"] }

        StoryTray.setUser(String(u1))
        await waitUntil("the view") { self.views == ["k \(self.u1) a"] }
        await turn(0.3)
        XCTAssertEqual(shown, ["a"])
        XCTAssertTrue(isOpen(player))
        XCTAssertTrue(ring.feed.isSeen(ring.feed.stories[0]), "seen for the new user")
    }

    func testAFirstUserWithMoreGroupsKeepsTheStoryOneWithFewerDoesNot() async {
        for (tags, stays) in [(["all", "pro"], true), (["pro"], false)] {
            TrayStore.shared = TrayStore()
            boot(user: String?.none, groupTags: ["all"])
            let player = open(await row())
            StoryTray.setUser(String(u1), groupTags: tags)
            XCTAssertEqual(isOpen(player), stays, "\(tags)")
            player.close()
        }
    }

    func testABlankUserIdIsNoUser() async {
        boot(user: String?.none)
        let player = open(await row())
        StoryTray.setUser("  ")
        await turn()
        XCTAssertTrue(isOpen(player))
        XCTAssertTrue(views.isEmpty)
    }

    func testAChangeClosesTheOpenStoryAndRemovesTheCirclesAtOnce() async {
        let changes: [(String, () -> Void)] = [
            ("another user", { StoryTray.setUser(String(self.u2)) }),
            ("clearUser", { StoryTray.clearUser() }),
            ("a nil user", { StoryTray.setUser(nil) }),
            ("another key", { self.boot(key: "other") }),
            ("another server", { self.boot(path: "/other") }),
            ("other group tags", { self.boot(groupTags: ["pro"]) }),
            ("another language", { self.boot(language: "pl") }),
        ]
        for (name, change) in changes {
            TrayStore.shared = TrayStore()
            delay = 0
            boot(user: "u-" + UUID().uuidString) // a number is sent once per user and story
            let ring = await row()
            let player = open(ring)
            let before = numbers.count
            delay = 0.3
            change()
            XCTAssertFalse(isOpen(player), name)
            XCTAssertEqual(ring.feed.stories, [], name)
            await waitUntil("the number after \(name)") { self.numbers.count > before }
            XCTAssertEqual(numbers.last, "k a closed", "with the key of the story, after \(name)")
            await waitUntil("the list after \(name)") { !ring.feed.isLoading }
        }
    }

    func testSignOutThenAnotherUserWhileAListLoads() async {
        delay = 0.4
        boot()
        let ring = StoryRingView()
        await waitUntil("the first request") { self.lists.count == 1 }
        StoryTray.clearUser()
        delay = 0
        StoryTray.setUser(String(u2))
        await waitUntil("the list") { ring.feed.stories.count == 2 && !ring.feed.isLoading }
        await turn(0.5)
        XCTAssertTrue(lists.last!.path.hasSuffix(String(u2)))
        _ = open(ring, 1)
        await waitUntil("the view") { self.views == ["k \(self.u2) b"] }
    }

    func testASignOutAfterWhichTheListFailsLeavesTheRowEmpty() async {
        boot()
        let ring = await row()
        status = 500
        StoryTray.clearUser()
        await waitUntil("the failure") { ring.feed.error != nil }
        XCTAssertTrue(ring.isHidden || ring.feed.stories.isEmpty)
        XCTAssertEqual(ring.intrinsicContentSize.height, 0)
    }

    func testTheOwnPlayerCountsForAFirstUserNotAfter() async {
        boot(user: String?.none)
        let player = StoryPlayerViewController(stories: [story("a"), story("b")])
        screen.present(player, animated: false)
        StoryTray.setUser(String(u1))
        XCTAssertTrue(isOpen(player))
        await waitUntil("the view") { self.views == ["k \(self.u1) a"] }
        StoryTray.clearUser()
        XCTAssertFalse(isOpen(player))
        await turn()
        XCTAssertEqual(views.count, 1)
    }

    func testAChangeOfKeyAndUserNeverCountsOnTheNewKey() async {
        boot()
        let player = StoryPlayerViewController(stories: [held("a")])
        screen.present(player, animated: false)
        await waitUntil("the view") { self.views.count == 1 }
        boot(key: "other", user: String(u2))
        XCTAssertFalse(isOpen(player))
        await waitUntil("the number") { !self.numbers.isEmpty }
        await turn()
        XCTAssertEqual(views, ["k \(u1) a"])
        XCTAssertEqual(numbers, ["k a closed"])
    }
}

@MainActor
final class GetStoriesTests: TrayCase {
    private func failure(_ call: Task<[Story], Error>) async -> StoriesError? {
        switch await call.result {
        case .success:
            XCTFail("it did not fail")
            return nil
        case .failure(let error):
            return error as? StoriesError
        }
    }

    func testFailsBeforeInitialize() async {
        let error = await failure(Task { try await StoryTray.getStories() })
        XCTAssertEqual(error?.status, 0)
        XCTAssertTrue(server.requests.isEmpty)
    }

    func testAsksForTheUserGroupsAndLanguageOfNow() async throws {
        boot(groupTags: ["pro"], language: "pl")
        let list = try await StoryTray.getStories()
        XCTAssertEqual(list.map(\.id), ["a", "b"])
        XCTAssertEqual(lists.count, 1)
        XCTAssertTrue(lists[0].path.hasSuffix("viewerId=\(u1)"))
        XCTAssertEqual(lists[0].headers["x-api-key"], "k")
        XCTAssertEqual(lists[0].headers["x-group-tags"], "pro")
        XCTAssertEqual(lists[0].headers["x-language"], "pl")
        XCTAssertTrue(views.isEmpty)
    }

    func testFailsWhenTheRequestFailsAndTellsNobodyElse() async {
        boot()
        status = 500
        let error = await failure(Task { try await StoryTray.getStories() })
        XCTAssertEqual(error?.status, 500)
        XCTAssertTrue(errors.isEmpty)
    }

    func testFailsAfterAChangeOnTheWay() async {
        let changes: [(String, () -> Void)] = [
            ("another user", { StoryTray.setUser(String(self.u2)) }),
            ("a sign-out", { StoryTray.clearUser() }),
            ("a sign-out and back in", {
                StoryTray.clearUser()
                StoryTray.setUser(String(self.u1))
            }),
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
            let call = Task { try await StoryTray.getStories() }
            await waitUntil("the request") { self.lists.count > before }
            change()
            let error = await failure(call)
            XCTAssertTrue(error?.message.contains("changed") == true, name)
        }
    }

    func testKeepsTheListAtAFirstUserOrTheSameSettings() async throws {
        boot(user: String?.none)
        delay = 0.2
        let call = Task { try await StoryTray.getStories() }
        await waitUntil("the request") { self.lists.count == 1 }
        boot(user: String?.none)
        StoryTray.setUser(String(u1))
        let list = try await call.value
        XCTAssertEqual(list.count, 2)
    }
}

@MainActor
final class MarkViewedTests: TrayCase {
    func testFalseWithoutInitializeAUserOrAUsableId() async {
        var counted = await StoryTray.markViewed("a")
        XCTAssertFalse(counted)
        boot(user: String?.none)
        counted = await StoryTray.markViewed("a")
        XCTAssertFalse(counted)
        boot()
        for id in ["", "  ", ".", "..", String(repeating: "x", count: 129)] {
            counted = await StoryTray.markViewed(id)
            XCTAssertFalse(counted, id)
        }
        XCTAssertTrue(views.isEmpty)
    }

    func testCountsOnceForEachStoryAndUser() async {
        boot()
        async let first = StoryTray.markViewed(" a ")
        async let second = StoryTray.markViewed("a")
        let both = await [first, second]
        XCTAssertEqual(both, [true, true])
        var again = await StoryTray.markViewed("a")
        XCTAssertTrue(again)
        XCTAssertEqual(views, ["k \(u1) a"])
        StoryTray.setUser(String(u2))
        again = await StoryTray.markViewed("a")
        XCTAssertTrue(again)
        XCTAssertEqual(views, ["k \(u1) a", "k \(u2) a"])
    }

    func testAFailedOneCanBeAskedAgain() async {
        boot()
        for status in [500, 400] { // a passing reason, then a refusal
            viewStatus = status
            let counted = await StoryTray.markViewed("a")
            XCTAssertFalse(counted, "\(status)")
        }
        viewStatus = 200
        for _ in 0..<2 {
            let counted = await StoryTray.markViewed("a")
            XCTAssertTrue(counted)
        }
        XCTAssertEqual(views.count, 3)
    }

    func testCountsForTheUserOfTheMomentOfTheCall() async {
        boot()
        let call = Task { await StoryTray.markViewed("a") }
        await waitUntil("the request") { !self.views.isEmpty }
        StoryTray.setUser(String(u2))
        let counted = await call.value
        XCTAssertTrue(counted)
        XCTAssertEqual(views, ["k \(u1) a"])
    }

    func testMarkViewedAndThePlayerNeverCountAStoryTwice() async {
        boot()
        let ring = await row()
        XCTAssertFalse(ring.feed.isSeen(ring.feed.stories[0]))
        var counted = await StoryTray.markViewed("a")
        XCTAssertTrue(counted)
        XCTAssertTrue(ring.feed.isSeen(ring.feed.stories[0]))
        open(ring, 0).close()
        open(ring, 1).close()
        counted = await StoryTray.markViewed("b")
        XCTAssertTrue(counted)
        await turn()
        XCTAssertEqual(views, ["k \(u1) a", "k \(u1) b"])
    }
}

@MainActor
final class RingLookTests: TrayCase {
    /// The first circle of a row drawn in this style.
    private func drawn(_ style: StoryRingStyle) async -> (ring: StoryRingView, cell: StoryCell) {
        let ring = await row()
        ring.style = style
        ring.frame = CGRect(x: 0, y: 0, width: 400, height: style.rowHeight)
        ring.layoutIfNeeded()
        ring.collection.layoutIfNeeded()
        let cell = ring.collection.cellForItem(at: IndexPath(item: 0, section: 0)) as! StoryCell
        cell.layoutIfNeeded()
        return (ring, cell)
    }

    private func titleHeight(_ size: CGFloat) -> CGFloat { ceil(storyFont(size, .regular).lineHeight) }

    /// The space the person sees between two circles.
    private func between(_ ring: StoryRingView) -> CGFloat {
        let layout = ring.collection.collectionViewLayout as! UICollectionViewFlowLayout
        return layout.minimumLineSpacing + layout.itemSize.width - ring.style.circle
    }

    func testWithoutAnythingSetItLooksAsBefore() async {
        boot()
        let (ring, cell) = await drawn(StoryRingStyle())
        let halo = cell.contentView.subviews[0]
        XCTAssertEqual(halo.layer.borderWidth, 3)
        XCTAssertEqual(halo.layer.cornerRadius, 34)
        XCTAssertEqual(cell.thumb.frame, CGRect(x: 5, y: 5, width: 58, height: 58))
        XCTAssertEqual(cell.thumb.layer.cornerRadius, 29)
        XCTAssertEqual(between(ring), 18)
        XCTAssertEqual(ring.intrinsicContentSize.height, 6 + 68 + 6 + titleHeight(12) + 6)
    }

    func testTakesARingCornersAGapAndATitleFont() async {
        boot()
        let font = UIFont.boldSystemFont(ofSize: 20)
        let (ring, cell) = await drawn(StoryRingStyle(textColor: .red, ringWidth: 5, cornerRadius: 12,
                                                      gap: 24, titleFont: font))
        let halo = cell.contentView.subviews[0]
        XCTAssertEqual(halo.layer.borderWidth, 5)
        XCTAssertEqual(halo.layer.cornerRadius, 12)
        XCTAssertEqual(cell.thumb.layer.cornerRadius, 5)
        XCTAssertEqual(between(ring), 24)
        let title = cell.contentView.subviews[1] as! UILabel
        XCTAssertEqual(title.font, font)
        XCTAssertEqual(title.textColor, .red)
        XCTAssertEqual(ring.intrinsicContentSize.height, 6 + 68 + 6 + ceil(font.lineHeight) + 6)
    }

    func testKeepsTheNumbersInsideTheirLimits() async {
        boot()
        let (ring, cell) = await drawn(StoryRingStyle(ringWidth: 40, cornerRadius: 900, gap: -4))
        XCTAssertEqual(cell.contentView.subviews[0].layer.borderWidth, 8)
        XCTAssertEqual(cell.contentView.subviews[0].layer.cornerRadius, 34)
        XCTAssertEqual(between(ring), 0)
        XCTAssertEqual(StoryRingStyle(gap: 900).spacing, 48)
    }

    func testTakesTheUsualOnesForWhatIsNotANumber() {
        let style = StoryRingStyle(size: .nan, ringWidth: .nan, cornerRadius: .nan, gap: .nan)
        XCTAssertEqual([style.circle, style.ring, style.radius, style.spacing], [68, 3, 34, 18])
    }

    func testTheGapIsTheSpaceBetweenTwoCircles() async {
        boot()
        let ring = await row()
        ring.frame = CGRect(x: 0, y: 0, width: 400, height: StoryRingStyle().rowHeight)
        // gap: what a tile is wide, the space between tiles, the space between two titles
        let cases: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [(0, 68, 0, 4), (4, 72, 0, 4), (10, 76, 2, 4), (18, 76, 10, 10)]
        for (gap, width, spacing, titles) in cases {
            ring.style = StoryRingStyle(gap: gap)
            ring.layoutIfNeeded()
            ring.collection.layoutIfNeeded()
            let cells = (0 ..< 2).map { ring.collection.cellForItem(at: IndexPath(item: $0, section: 0)) as! StoryCell }
            cells.forEach { $0.layoutIfNeeded() }
            let circles = cells.map { $0.contentView.subviews[0].convert($0.contentView.subviews[0].bounds, to: ring) }
            let labels = cells.map { $0.contentView.subviews[1].convert($0.contentView.subviews[1].bounds, to: ring) }
            XCTAssertEqual(cells[0].bounds.width, width, accuracy: 0.01, "gap \(gap)")
            XCTAssertEqual(cells[1].frame.minX - cells[0].frame.maxX, spacing, accuracy: 0.01, "gap \(gap)")
            XCTAssertEqual(circles[1].minX - circles[0].maxX, gap, accuracy: 0.01, "gap \(gap)")
            XCTAssertEqual(labels[1].minX - labels[0].maxX, titles, accuracy: 0.01, "gap \(gap)")
        }
    }

    func testCanDrawNoRingAndNoTitles() async {
        boot()
        let (ring, cell) = await drawn(StoryRingStyle(ringWidth: 0, showTitles: false))
        XCTAssertEqual(cell.contentView.subviews[0].layer.borderWidth, 0)
        XCTAssertTrue((cell.contentView.subviews[1] as! UILabel).isHidden)
        XCTAssertEqual(cell.accessibilityLabel, "Open story: Story a")
        XCTAssertEqual(ring.intrinsicContentSize.height, 6 + 68 + 6)
    }
}
