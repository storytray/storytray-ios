import UIKit
import XCTest
@testable import StoryTray

/// The UIKit row draws its circles again each time it goes from empty to filled. These tests look at the cells
/// on screen, not only at the list.
@MainActor
final class RowRefillTests: XCTestCase {
    private var server: FakeServer!
    private var window: UIWindow!
    private let transport = Transport(session: Transport.makeSession(), timeout: 2)
    private let ids = ["a", "b", "c", "d", "e"]

    override func setUp() async throws {
        server = try FakeServer { [ids] _ in .init(body: storiesJSON(ids)) }
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = UIViewController()
        window.isHidden = false
    }

    override func tearDown() async throws {
        window.isHidden = true
        server.stop()
    }

    private func configuration(_ viewer: String? = "u_1", key: String = "k", groupTags: [String] = [],
                               language: String? = nil) -> StoryConfiguration {
        StoryConfiguration(apiKey: key, viewerId: viewer, apiBase: server.base, groupTags: groupTags, language: language)
    }

    private func makeRing() -> StoryRingView {
        StoryRingView(feed: StoryFeed(configuration: configuration(), transport: transport))
    }

    private var screen: UIView { window.rootViewController!.view }

    /// As an app with Auto Layout does: no height of its own, the row brings it.
    private func pin(_ view: UIView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        screen.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: screen.topAnchor, constant: 100),
            view.leadingAnchor.constraint(equalTo: screen.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: screen.trailingAnchor),
        ])
    }

    /// The circles on screen, after the layout an app would do by itself.
    private func circles(_ ring: StoryRingView) -> [UICollectionViewCell] {
        window.layoutIfNeeded()
        return ring.collection.visibleCells.filter { !$0.isHidden && $0.frame.height > 0 }
    }

    private func expectCircles(_ ring: StoryRingView, _ when: String, file: StaticString = #filePath,
                               line: UInt = #line) async {
        await waitUntil("the circles \(when)", timeout: 4, file: file, line: line) {
            !ring.feed.isLoading && self.circles(ring).count == 5
        }
    }

    private func expectEmpty(_ ring: StoryRingView, file: StaticString = #filePath, line: UInt = #line) async {
        await waitUntil("the row to empty", file: file, line: line) {
            self.window.layoutIfNeeded()
            return ring.isHidden && ring.collection.numberOfItems(inSection: 0) == 0
        }
    }

    /// The next answers come late enough that the row is laid out while it is empty.
    private func slow(_ delay: TimeInterval = 0.3) {
        server.set { [ids] _ in .init(body: storiesJSON(ids), delay: delay) }
    }

    func testCirclesShowAgainAfterAnAccountSwitch() async {
        let ring = makeRing()
        pin(ring)
        await expectCircles(ring, "at first")
        slow()
        for (name, new) in [("another viewer", configuration("u_2")), ("no viewer", configuration(nil)),
                            ("another key", configuration("u_3", key: "other"))] {
            ring.feed.update(new)
            await expectEmpty(ring)
            await expectCircles(ring, "after \(name)")
        }
    }

    func testCirclesShowAgainAfterAFastAnswer() async {
        let ring = makeRing()
        pin(ring)
        await expectCircles(ring, "at first")
        ring.feed.update(configuration("u_2"))
        await expectCircles(ring, "after another viewer")
    }

    func testCirclesShowAfterSeveralSwitchesInARow() async {
        let ring = makeRing()
        pin(ring)
        await expectCircles(ring, "at first")
        slow()
        ring.feed.update(configuration("u_2"))
        await expectEmpty(ring)
        ring.feed.update(configuration("u_3"))
        ring.feed.update(configuration("u_4"))
        await expectCircles(ring, "after three switches")
        // Again, with no layout in between.
        ring.feed.update(configuration("u_5"))
        ring.feed.update(configuration("u_6"))
        await expectCircles(ring, "after two more")
    }

    func testCirclesShowAfterAReloadOfAnEmptyList() async {
        let ring = makeRing()
        pin(ring)
        await expectCircles(ring, "at first")
        server.set { _ in .init(body: storiesJSON([])) }
        ring.reload()
        await expectEmpty(ring)
        slow()
        ring.reload()
        await expectCircles(ring, "after an empty list")
    }

    func testCirclesShowAfterOtherGroupTagsOrLanguage() async {
        let ring = makeRing()
        pin(ring)
        await expectCircles(ring, "at first")
        slow()
        ring.feed.update(configuration(groupTags: ["vip"]))
        await expectEmpty(ring)
        await expectCircles(ring, "after other group tags")
        ring.feed.update(configuration(groupTags: ["vip"], language: "de"))
        await expectEmpty(ring)
        await expectCircles(ring, "after another language")
    }

    /// Larger circles: fewer fit on screen, so look at how many are there and what they need in all.
    private func expectCircles(_ ring: StoryRingView, size: CGFloat, _ when: String, file: StaticString = #filePath,
                               line: UInt = #line) async {
        let onScreen = Int(ceil((390 - 8) / (size + 8 + 10)))
        await waitUntil("the circles \(when)", timeout: 4, file: file, line: line) {
            !ring.feed.isLoading && self.circles(ring).count == min(5, onScreen)
                && self.circles(ring).allSatisfy { $0.frame.width == size + 8 }
        }
        XCTAssertEqual(ring.collection.contentSize.width, 5 * (size + 8) + 4 * 10 + 16, file: file, line: line)
        XCTAssertEqual(ring.bounds.height, ring.style.rowHeight, file: file, line: line)
    }

    func testCirclesShowWithAChangedStyle() async {
        let ring = makeRing()
        pin(ring)
        await expectCircles(ring, "at first")
        for size in [120, 48, 96] as [CGFloat] {
            ring.style = StoryRingStyle(size: size)
            await expectCircles(ring, size: size, "at size \(size)")
        }
        // Changed while the row is empty.
        slow()
        ring.feed.update(configuration("u_2"))
        await expectEmpty(ring)
        ring.style = StoryRingStyle(size: 100)
        await expectCircles(ring, size: 100, "with the style set while empty")
    }

    func testCirclesShowAgainInAStackView() async {
        let ring = makeRing()
        let label = UILabel()
        label.text = "Below the row"
        pin(UIStackView(arrangedSubviews: [ring, label]))
        (ring.superview as? UIStackView)?.axis = .vertical
        await expectCircles(ring, "at first")
        slow()
        ring.feed.update(configuration("u_2"))
        await expectEmpty(ring)
        await expectCircles(ring, "after another viewer")
    }

    func testCirclesShowAgainInATableHeader() async {
        let ring = makeRing()
        let table = UITableView(frame: screen.bounds)
        screen.addSubview(table)
        ring.frame = CGRect(x: 0, y: 0, width: 390, height: ring.style.rowHeight)
        table.tableHeaderView = ring
        await expectCircles(ring, "at first")
        slow()
        ring.feed.update(configuration("u_2"))
        await expectEmpty(ring)
        await expectCircles(ring, "after another viewer")
    }

    func testCirclesShowAgainWithAHeightSetByTheApp() async {
        let ring = makeRing()
        pin(ring)
        ring.heightAnchor.constraint(equalToConstant: 120).isActive = true
        await expectCircles(ring, "at first")
        slow()
        ring.feed.update(configuration("u_2"))
        await expectEmpty(ring)
        await expectCircles(ring, "after another viewer")
    }

    func testAReloadKeepsTheScrollPlace() async {
        let ring = makeRing()
        pin(ring)
        await expectCircles(ring, "at first")
        ring.collection.contentOffset.x = 30
        server.set { _ in .init(body: storiesJSON(["e", "a", "b", "c", "d"])) }
        ring.reload()
        await waitUntil("the new order") {
            self.circles(ring).contains { $0.frame.minX == 8 && $0.accessibilityLabel == "Open story: Story e" }
        }
        XCTAssertEqual(ring.collection.contentOffset.x, 30)
    }
}
