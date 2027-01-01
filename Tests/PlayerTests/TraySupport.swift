import UIKit
import XCTest
@testable import StoryTray

/// A screen that takes a player as a presentation would, without a window. A dead one takes nothing.
final class Screen: UIViewController {
    private(set) var players: [StoryPlayerViewController] = []
    var isDead = false

    override func present(_ viewControllerToPresent: UIViewController, animated flag: Bool,
                          completion: (() -> Void)? = nil) {
        guard !isDead, let player = viewControllerToPresent as? StoryPlayerViewController else { return }
        player.isAppInFront = { true }
        players.append(player)
        addChild(player)
        player.didMove(toParent: self)
        player.beginAppearanceTransition(true, animated: false)
        player.endAppearanceTransition()
        completion?()
    }
}

/// What the fake server says. It reads these on its own queue, so tests change them only between requests.
private final class Replies: @unchecked Sendable {
    var delay: TimeInterval = 0
    var status = 200
    var viewStatus = 200

    func reply(to request: FakeServer.Request) -> FakeServer.Reply {
        // Pictures stay loading: a story whose picture failed sends no closing number.
        if request.path.hasPrefix("/media/") { return .init(stall: true) }
        if request.path.hasSuffix("/view") { return .init(status: viewStatus) }
        if request.method == "POST" { return .init() }
        let media = "http://\(request.headers["host"] ?? "")/media"
        let list = #"{"stories":[{"id":"a","title":"Story a","kind":"image","mediaUrl":"\#(media)/a.jpg","deepLink":"https://example.com/a","ctaText":"Go"},{"id":"b","title":"Story b","kind":"image","mediaUrl":"\#(media)/b.jpg"}]}"#
        return .init(status: status, body: list, delay: delay)
    }
}

/// Every test starts an app of its own: a new `StoryTray`, a fake server and new user ids.
@MainActor
class TrayCase: XCTestCase {
    var server: FakeServer!
    var screen: Screen!
    /// Told to the `onError` of `initialize`.
    var errors: [Error] = []
    /// What `showStory` finds.
    var hasScreen = true
    var hasWindow = true
    var isAppInFront = true
    var isAppInBackground = false
    var time: Date?
    /// New each time: a view is counted once per user while the test run lasts.
    let u1 = "u1-" + UUID().uuidString.prefix(8)
    let u2 = "u2-" + UUID().uuidString.prefix(8)
    /// How late the list answers, and with which status.
    var delay: TimeInterval { get { replies.delay } set { replies.delay = newValue } }
    var status: Int { get { replies.status } set { replies.status = newValue } }
    var viewStatus: Int { get { replies.viewStatus } set { replies.viewStatus = newValue } }
    private var replies = Replies()

    override func setUp() async throws {
        replies = Replies()
        server = try FakeServer { [replies] in replies.reply(to: $0) }
        TrayStore.shared = TrayStore()
        ShowStory.shared = ShowStory()
        screen = Screen()
        ShowStory.shared.presenter = { [weak self] in self?.hasScreen == true ? self?.screen : nil }
        ShowStory.shared.hasWindow = { [weak self] in self?.hasWindow == true }
        ShowStory.shared.isAppInFront = { [weak self] in self?.isAppInFront == true }
        ShowStory.shared.isAppInBackground = { [weak self] in self?.isAppInBackground == true }
        ShowStory.shared.now = { [weak self] in self?.time ?? Date() }
        ShowStory.shared.tick = 10_000_000
    }

    override func tearDown() async throws {
        ShowStory.shared.close()
        StoryPlayer.closeCurrent()
        ShowStory.shared = ShowStory()
        TrayStore.shared = TrayStore()
        server.stop()
    }

    /// `initialize` with the fake server, a user and the engagement numbers on.
    func boot(key: String = "k", user: String?? = .none, label: String? = nil, groupTags: [String] = [],
              language: String? = nil, path: String = "", onLink: ((Story) -> Void)? = nil) {
        StoryTray.initialize(apiKey: key, userId: user ?? String(u1), label: label, groupTags: groupTags,
                             language: language, engagement: true, apiBase: server.base + path,
                             onLink: onLink, onError: { [weak self] in self?.errors.append($0) })
    }

    var lists: [FakeServer.Request] {
        server.requests.filter { $0.method == "GET" && !$0.path.hasPrefix("/media/") }
    }

    /// A story of the app whose picture stays loading.
    func held(_ id: String) -> Story {
        var made = story(id)
        made.mediaURL = URL(string: "\(server.base)/media/\(id).jpg")!
        return made
    }

    /// `key user story`.
    var views: [String] {
        server.requests.filter { $0.path.hasSuffix("/view") }.map {
            let story = $0.path.components(separatedBy: "/").dropLast().last ?? ""
            return "\($0.headers["x-api-key"] ?? "-") \($0.body["viewerId"] ?? "-") \(story)"
        }
    }

    /// `key story event`.
    var numbers: [String] {
        server.requests.filter { $0.path.hasSuffix("/engagement") }.map {
            "\($0.headers["x-api-key"] ?? "-") \($0.body["storyId"] ?? "-") \($0.body["event"] ?? "-")"
        }
    }

    func turn(_ seconds: TimeInterval = 0.1) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    /// A row of the app, once it has its stories.
    func row() async -> StoryRingView {
        let ring = StoryRingView()
        await waitUntil("the row's stories") { ring.feed.stories.count == 2 }
        return ring
    }

    /// As a tap on the circle does.
    func open(_ ring: StoryRingView, _ index: Int = 0) -> StoryPlayerViewController {
        let player = ring.makePlayer(at: index)
        screen.present(player, animated: false)
        return player
    }

    func isOpen(_ player: StoryPlayerViewController) -> Bool { !player.checkGone() }
}
