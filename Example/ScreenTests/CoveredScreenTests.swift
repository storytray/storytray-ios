import Combine
import StoryTray
import SwiftUI
import UIKit
import XCTest

/// `storyPlayer` while its own player covers the screen that asked for it: a change of user, key, server,
/// `isPresented` or `engagement` made then must reach the player at once.
@MainActor
final class CoveredScreenTests: XCTestCase {
    private var window: UIWindow!
    private var server: FakeServer!

    override func setUp() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.makeKeyAndVisible()
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).pngData {
            UIColor.gray.setFill()
            $0.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        StoryTray.clearUser()
        server = try FakeServer { _ in nil }
        let base = server.base
        server.set { request in
            if request.method != "GET" { return FakeServer.Reply(body: #"{"ok":true,"viewCount":1}"#) }
            guard request.path.hasPrefix("/api/v1/stories") else {
                return FakeServer.Reply(file: picture, headers: ["content-type": "image/png"])
            }
            let list = ["one", "two"].map {
                ["id": $0, "title": $0, "kind": "image", "mediaUrl": "\(base)/\($0).png", "updatedAt": ""]
            }
            let body = try! JSONSerialization.data(withJSONObject: ["stories": list])
            return FakeServer.Reply(body: String(decoding: body, as: UTF8.self))
        }
    }

    override func tearDown() async throws {
        window.rootViewController?.dismiss(animated: false)
        await pause(0.5)
        window.isHidden = true
        window = nil
        server.stop()
    }

    // MARK: - The app

    /// Everything the app can change while the player is open.
    private struct Settings: Equatable {
        var presented = false
        var viewer: String?
        var key = "test_key_one"
        var server: String
        var engagement = true
    }

    private final class Model: ObservableObject {
        @Published var settings: Settings
        /// Stands in for whatever tells a screen with `@State` that the user changed.
        let changes = PassthroughSubject<(inout Settings) -> Void, Never>()
        /// The last value of `isPresented` the screen held.
        var presented = false
        /// The stories the player has put on screen.
        var seen: [String] = []
        init(_ settings: Settings) { self.settings = settings }
    }

    private static func stories(_ server: String) -> [Story] {
        ["one", "two"].map {
            Story(id: $0, title: $0, mediaURL: URL(string: "\(server)/\($0).png")!, durationSeconds: 60)
        }
    }

    private struct ObservedScreen: View {
        @ObservedObject var model: Model
        let stories: [Story]

        var body: some View {
            Text("Screen")
                .storyPlayer(isPresented: $model.settings.presented, stories: stories,
                             engagement: model.settings.engagement)
                .onReceive(model.changes) {
                    $0(&model.settings)
                    CoveredScreenTests.apply(model.settings)
                }
                .onReceive(model.$settings) { model.presented = $0.presented }
        }
    }

    private struct StateScreen: View {
        let model: Model
        let stories: [Story]
        @State private var settings: Settings

        init(model: Model, stories: [Story]) {
            self.model = model
            self.stories = stories
            _settings = State(initialValue: model.settings)
        }

        var body: some View {
            Text("Screen")
                .storyPlayer(isPresented: Binding(get: { settings.presented },
                                                  set: { settings.presented = $0; model.presented = $0 }),
                             stories: stories, engagement: settings.engagement)
                .onReceive(model.changes) {
                    $0(&settings)
                    CoveredScreenTests.apply(settings)
                    model.presented = settings.presented
                }
        }
    }

    /// The usual short form: the screen passes `$show` on and reads it nowhere else.
    private struct FlagScreen: View {
        let model: Model
        let stories: [Story]
        @State private var show = false

        var body: some View {
            Text("Screen")
                .storyPlayer(isPresented: $show, stories: stories)
                .onReceive(model.changes) {
                    var settings = model.settings
                    settings.presented = show
                    $0(&settings)
                    CoveredScreenTests.apply(settings)
                    show = settings.presented
                    model.presented = show
                }
        }
    }

    /// A screen whose own list of stories is replaced: here `viewer` only picks the list.
    private struct ListScreen: View {
        let model: Model
        let server: String
        @State private var settings: Settings

        init(model: Model, server: String) {
            self.model = model
            self.server = server
            _settings = State(initialValue: model.settings)
        }

        var body: some View {
            let all = CoveredScreenTests.stories(server)
            let other = [Story(id: "three", title: "three", mediaURL: URL(string: "\(server)/three.png")!,
                               durationSeconds: 60)]
            return Text("Screen")
                .storyPlayer(isPresented: $settings.presented,
                             stories: settings.viewer == "new list" ? other : all,
                             onStoryShown: { [mark = settings.viewer == "new list" ? "new " : ""] story, _ in
                                 model.seen.append(mark + story.id)
                             })
                // Nobody is signed in here: `viewer` only picks the list.
                .onReceive(model.changes) { $0(&settings) }
        }
    }

    /// The modifier sits on a view inside the screen, which gets the settings handed down.
    private struct Part: View {
        @Binding var presented: Bool
        let stories: [Story]
        let engagement: Bool

        var body: some View {
            Text("Part").storyPlayer(isPresented: $presented, stories: stories, engagement: engagement)
        }
    }

    private struct ScreenWithAPart: View {
        let model: Model
        let stories: [Story]
        @State private var settings: Settings

        init(model: Model, stories: [Story]) {
            self.model = model
            self.stories = stories
            _settings = State(initialValue: model.settings)
        }

        var body: some View {
            VStack {
                Part(presented: $settings.presented, stories: stories, engagement: settings.engagement)
            }
            .onReceive(model.changes) {
                $0(&settings)
                CoveredScreenTests.apply(settings)
                model.presented = settings.presented
            }
            .onChange(of: settings.presented) { model.presented = $0 }
        }
    }

    /// The row, on the screen itself or on a view inside it.
    private struct RingPart: View {
        let engagement: Bool

        var body: some View { StoryRing(engagement: engagement) }
    }

    private struct RingScreen: View {
        let model: Model
        let inAPart: Bool
        @State private var settings: Settings

        init(model: Model, inAPart: Bool) {
            self.model = model
            self.inAPart = inAPart
            _settings = State(initialValue: model.settings)
        }

        var body: some View {
            VStack {
                if inAPart {
                    RingPart(engagement: settings.engagement)
                } else {
                    StoryRing(engagement: settings.engagement)
                }
                Spacer()
            }
            .onReceive(model.changes) {
                $0(&settings)
                CoveredScreenTests.apply(settings)
            }
        }
    }

    /// What an app does when its user, key or server changes.
    private static func apply(_ s: Settings) {
        StoryTray.initialize(apiKey: s.key, userId: s.viewer, engagement: true, apiBase: s.server)
    }

    // MARK: - Helpers

    private func pause(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    private var shown: StoryPlayerViewController? {
        window.rootViewController?.presentedViewController as? StoryPlayerViewController
    }

    /// The screen with its player open and the first story on screen.
    private func open(state: Bool, viewer: String?) async -> Model {
        let model = Model(Settings(viewer: viewer, server: server.base))
        let stories = Self.stories(server.base)
        Self.apply(model.settings)
        window.rootViewController = state
            ? UIHostingController(rootView: StateScreen(model: model, stories: stories))
            : UIHostingController(rootView: ObservedScreen(model: model, stories: stories))
        await pause(0.3)
        model.changes.send { $0.presented = true }
        await pause(1.5)
        XCTAssertNotNil(shown, "the player did not open")
        return model
    }

    private struct Sent: Equatable, CustomStringConvertible {
        var what: String
        var viewer: String
        var key: String
        var description: String { "\(what) \(viewer) \(key)" }
    }

    /// Views and numbers the server got, in order. A number names no viewer: only the key and server it went with.
    private var sent: [Sent] {
        server.requests.filter { $0.method == "POST" }.map { request in
            let body = request.body
            let what = body["event"] as? String ?? "view"
            let story = body["storyId"] as? String ?? request.path.split(separator: "/").dropLast().last.map(String.init) ?? ""
            return Sent(what: "\(story) \(what)", viewer: body["viewerId"] as? String ?? "",
                        key: request.headers["x-api-key"] ?? "")
        }
    }

    private func assertClosed(_ model: Model, _ moment: String, file: StaticString = #filePath, line: UInt = #line) async {
        await pause(1.5)
        XCTAssertNil(window.rootViewController?.presentedViewController, "\(moment): the player is still open",
                     file: file, line: line)
        XCTAssertFalse(model.presented, "\(moment): isPresented is still true", file: file, line: line)
    }

    /// A viewer id that no other test has used: views and numbers go out once per viewer and story.
    private func someone() -> String { "viewer-\(UUID().uuidString)" }

    // MARK: - Tests

    private func signOut(_ name: String, state: Bool, _ change: @escaping (inout Settings) -> Void) async {
        let viewer = someone()
        let model = await open(state: state, viewer: viewer)
        let before = sent
        XCTAssertEqual(before, [Sent(what: "one view", viewer: viewer, key: "test_key_one")], name)
        model.changes.send(change)
        await assertClosed(model, name)
        XCTAssertEqual(Array(sent.dropFirst(before.count)),
                       [Sent(what: "one closed", viewer: "", key: "test_key_one")],
                       "\(name): only the last number goes, with the old settings")
    }

    func testAnotherViewerWithState() async { await signOut("viewer", state: true) { $0.viewer = "another" } }
    func testAnotherViewerWithAnObservedObject() async { await signOut("viewer", state: false) { $0.viewer = "another" } }
    func testNoViewerAnyMoreWithState() async { await signOut("removed", state: true) { $0.viewer = nil } }
    func testAnotherKeyWithAnObservedObject() async { await signOut("key", state: false) { $0.key = "test_key_two" } }
    func testAnotherServerWithState() async { await signOut("server", state: true) { $0.server = "http://127.0.0.1:9" } }

    func testSetBackToFalse() async {
        for state in [true, false] {
            let start = sent.count
            let model = await open(state: state, viewer: someone())
            model.changes.send { $0.presented = false }
            await assertClosed(model, "false, state \(state)")
            XCTAssertEqual(sent.dropFirst(start).map(\.what), ["one view", "one closed"])
        }
    }

    func testSetBackToFalseWhenTheScreenOnlyPassesItOn() async {
        let start = sent.count
        let model = Model(Settings(viewer: someone(), server: server.base))
        Self.apply(model.settings)
        window.rootViewController = UIHostingController(rootView: FlagScreen(model: model,
                                                                             stories: Self.stories(server.base)))
        await pause(0.3)
        model.changes.send { $0.presented = true }
        await pause(1.5)
        XCTAssertNotNil(shown, "the player did not open")
        model.changes.send { $0.presented = false }
        await assertClosed(model, "a flag of the screen")
        XCTAssertEqual(sent.dropFirst(start).map(\.what), ["one view", "one closed"])
    }

    /// The list the app loaded, and its `onStoryShown`, change while the player is open.
    func testNewStoriesReachTheOpenPlayer() async {
        let model = Model(Settings(viewer: someone(), server: server.base))
        var settings = model.settings
        settings.viewer = nil
        Self.apply(settings)
        window.rootViewController = UIHostingController(rootView: ListScreen(model: model, server: server.base))
        await pause(0.3)
        model.changes.send { $0.presented = true }
        await pause(1.5)
        let player = shown
        XCTAssertNotNil(player, "the player did not open")
        model.changes.send { $0.viewer = "new list" }
        await pause(1.5)
        XCTAssertTrue(shown === player, "it stays open")
        XCTAssertEqual(model.seen, ["one", "new three"])
    }

    func testAnotherViewerWhenTheModifierIsOnAPartOfTheScreen() async {
        let viewer = someone()
        let model = Model(Settings(viewer: viewer, server: server.base))
        Self.apply(model.settings)
        window.rootViewController = UIHostingController(rootView: ScreenWithAPart(model: model,
                                                                                  stories: Self.stories(server.base)))
        await pause(0.3)
        model.changes.send { $0.presented = true }
        await pause(1.5)
        XCTAssertNotNil(shown, "the player did not open")
        let before = sent.count
        model.changes.send { $0.viewer = "another" }
        await assertClosed(model, "a part of the screen")
        XCTAssertEqual(Array(sent.dropFirst(before)), [Sent(what: "one closed", viewer: "", key: "test_key_one")])
    }

    private func first<T: UIView>(_ type: T.Type, in view: UIView) -> T? {
        if let view = view as? T { return view }
        for child in view.subviews {
            if let found = first(type, in: child) { return found }
        }
        return nil
    }

    private func signOutOfARing(inAPart: Bool) async throws {
        let viewer = someone()
        let model = Model(Settings(viewer: viewer, server: server.base))
        Self.apply(model.settings)
        let host = UIHostingController(rootView: RingScreen(model: model, inAPart: inAPart))
        window.rootViewController = host
        await pause(1.5)
        let row = try XCTUnwrap(first(UICollectionView.self, in: host.view), "no row")
        row.delegate?.collectionView?(row, didSelectItemAt: IndexPath(item: 0, section: 0))
        await pause(1.5)
        XCTAssertNotNil(shown, "the player did not open")
        let before = sent.count
        model.changes.send { $0.viewer = "another" }
        await pause(1.5)
        XCTAssertNil(host.presentedViewController, "the player is still open")
        XCTAssertEqual(Array(sent.dropFirst(before)), [Sent(what: "one closed", viewer: "", key: "test_key_one")])
    }

    func testAnotherViewerWithARing() async throws { try await signOutOfARing(inAPart: false) }
    func testAnotherViewerWithARingOnAPartOfTheScreen() async throws { try await signOutOfARing(inAPart: true) }

    /// The modifier holds what the app passes, closures too: none of it may stay once the screen is gone.
    func testNothingOfTheScreenIsKeptOnceItIsGone() async {
        weak var kept: Model?
        weak var player: StoryPlayerViewController?
        var model: Model? = Model(Settings(viewer: someone(), server: server.base))
        kept = model
        StoryTray.initialize(apiKey: "test_key_one", userId: nil, apiBase: server.base)
        window.rootViewController = UIHostingController(rootView: ListScreen(model: model!, server: server.base))
        await pause(0.3)
        model!.changes.send { $0.presented = true }
        await pause(1.5)
        player = shown
        XCTAssertNotNil(player, "the player did not open")
        model!.changes.send { $0.viewer = "new list" }
        await pause(1)
        model!.changes.send { $0.presented = false }
        await pause(1.5)
        model = nil
        window.rootViewController = UIViewController()
        await pause(1.5)
        XCTAssertNil(kept, "the screen's model")
        XCTAssertNil(player, "the player")
    }

    func testEngagementSwitchedOff() async {
        for state in [true, false] {
            let start = sent.count
            let model = await open(state: state, viewer: someone())
            model.changes.send { $0.engagement = false }
            await pause(0.5)
            XCTAssertNotNil(shown, "it stays open")
            shown?.close()
            await assertClosed(model, "engagement off, state \(state)")
            XCTAssertEqual(sent.dropFirst(start).map(\.what), ["one view"], "no number")
        }
    }

    func testAFirstViewerCountsTheStoryOnScreen() async {
        for state in [true, false] {
            let viewer = someone()
            let model = await open(state: state, viewer: nil)
            model.changes.send { $0.viewer = viewer }
            await pause(1)
            XCTAssertNotNil(shown, "state \(state): it stays open")
            XCTAssertEqual(sent.filter { $0.viewer == viewer }.map(\.what), ["one view"], "state \(state)")
            model.changes.send { $0.presented = false }
            await assertClosed(model, "after the sign-in, state \(state)")
        }
    }

    /// The app's own sheet and the share sheet lie over the player.
    func testSignOutUnderASheetOfTheApp() async {
        for (state, share) in [(true, true), (false, false)] {
            let start = sent.count
            let model = await open(state: state, viewer: someone())
            let over = share ? UIActivityViewController(activityItems: ["text"], applicationActivities: nil) : UIViewController()
            shown?.present(over, animated: true)
            await pause(2)
            XCTAssertNotNil(shown?.presentedViewController, "the sheet did not open")
            model.changes.send { $0.viewer = "another" }
            await assertClosed(model, "under a \(share ? "share sheet" : "sheet")")
            XCTAssertEqual(sent.dropFirst(start).map(\.what), ["one view", "one closed"])
            await pause(1)
            XCTAssertNil(window.rootViewController?.presentedViewController, "nothing opens again by itself")
        }
    }
}
