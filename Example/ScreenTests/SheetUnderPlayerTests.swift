import StoryTray
import SwiftUI
import UIKit
import XCTest

/// Real screens in a running app. The screen under the player (B) is a sheet over the app's first
/// screen (A), like a checkout. Closing the player must never close B.
@MainActor
final class SheetUnderPlayerTests: XCTestCase {
    private var window: UIWindow!
    private var a: UIViewController!
    private var b: UIViewController!

    override func setUp() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        a = screen(.systemBackground)
        window.rootViewController = a
        window.makeKeyAndVisible()
    }

    override func tearDown() async throws {
        a.dismiss(animated: false)
        await pause(0.5)
        window.isHidden = true
        window = nil
    }

    // MARK: - Helpers

    private func screen(_ colour: UIColor) -> UIViewController {
        let screen = UIViewController()
        screen.view.backgroundColor = colour
        return screen
    }

    private func pause(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    private func openSheet() async {
        b = screen(.systemGray)
        b.modalPresentationStyle = .pageSheet
        a.present(b, animated: true)
        await pause(1)
    }

    /// A player that waits for its stories, so nothing is loaded or counted.
    private func waitingPlayer() -> StoryPlayerViewController {
        StoryPlayerViewController(stories: [])
    }

    /// The player is gone, the sheet is still there.
    private func assertOnlyThePlayerClosed(_ moment: String, file: StaticString = #filePath, line: UInt = #line) async {
        await pause(2)
        XCTAssertTrue(a.presentedViewController === b, "\(moment): the app's sheet was closed", file: file, line: line)
        XCTAssertNil(b.presentedViewController, "\(moment): the player is still there", file: file, line: line)
        a.dismiss(animated: false)
        await pause(0.5)
    }

    // MARK: - UIKit

    func testCloseUnderAnOpenPlayer() async {
        await openSheet()
        let player = waitingPlayer()
        b.present(player, animated: true)
        await pause(1)
        XCTAssertTrue(b.presentedViewController === player, "the player did not open")
        player.close()
        await assertOnlyThePlayerClosed("open player")
    }

    func testCloseWhileThePlayerIsOpening() async {
        for delay in [0, 0.05, 0.15, 0.3] {
            await openSheet()
            let player = waitingPlayer()
            b.present(player, animated: true)
            if delay > 0 { await pause(delay) }
            player.close()
            await assertOnlyThePlayerClosed("\(delay) s into opening")
        }
    }

    func testCloseAtOnceAfterOpeningWithoutAnimation() async {
        await openSheet()
        let player = waitingPlayer()
        b.present(player, animated: false)
        player.close()
        await assertOnlyThePlayerClosed("no animation")
    }

    /// Opening the player before the stories arrive, as in GUIDE.md, with a fast empty answer.
    func testEmptyAnswerAsInTheGuide() async {
        await openSheet()
        let player = waitingPlayer()
        b.present(player, animated: true)
        Task {
            await pause(0.12)
            player.close()
        }
        await assertOnlyThePlayerClosed("empty answer")
    }

    func testCloseWhileAnAppScreenOverThePlayerIsLeaving() async {
        for delay in [0, 0.1, 0.3] {
            await openSheet()
            let player = waitingPlayer()
            b.present(player, animated: true)
            await pause(1)
            let over = screen(.systemBlue)
            over.modalPresentationStyle = .fullScreen
            player.present(over, animated: true)
            await pause(1)
            over.dismiss(animated: true)
            if delay > 0 { await pause(delay) }
            player.close()
            await assertOnlyThePlayerClosed("app screen leaving for \(delay) s")
        }
    }

    func testCloseUnderAnAppScreenOverThePlayer() async {
        await openSheet()
        let player = waitingPlayer()
        b.present(player, animated: true)
        await pause(1)
        player.present(screen(.systemBlue), animated: true)
        await pause(1)
        player.close()
        await assertOnlyThePlayerClosed("under an app screen")
    }

    func testTheAppDismissesThePlayerAndThenCallsClose() async {
        for (animated, delay) in [(true, 0), (true, 0.1), (true, 0.3), (false, 0)] {
            await openSheet()
            let player = waitingPlayer()
            b.present(player, animated: true)
            await pause(1)
            player.dismiss(animated: animated)
            if delay > 0 { await pause(delay) }
            player.close()
            await assertOnlyThePlayerClosed("dismissed by the app, animated \(animated), \(delay) s")
        }
    }

    func testTheAppDismissesThePlayersNavigationAndThenCallsClose() async {
        for delay in [0, 0.2] {
            await openSheet()
            let player = waitingPlayer()
            let navigation = UINavigationController(rootViewController: player)
            navigation.modalPresentationStyle = .fullScreen
            b.present(navigation, animated: true)
            await pause(1)
            navigation.dismiss(animated: true)
            if delay > 0 { await pause(delay) }
            player.close()
            await assertOnlyThePlayerClosed("navigation dismissed by the app, \(delay) s")
        }
    }

    // MARK: - SwiftUI

    func testStoryPlayerInASheetSetBackToFalseWhileOpening() async throws {
        for delay in [0, 0.15] {
            let state = SheetState()
            let host = UIHostingController(rootView: FirstView(state: state))
            window.rootViewController = host
            state.showsSheet = true
            await pause(1)
            let sheet = try XCTUnwrap(host.presentedViewController, "the sheet did not open")
            state.showsStories = true
            let start = Date()
            while !(sheet.presentedViewController is StoryPlayerViewController), Date().timeIntervalSince(start) < 3 {
                await pause(0.01)
            }
            XCTAssertTrue(sheet.presentedViewController is StoryPlayerViewController, "the player did not open")
            if delay > 0 { await pause(delay) }
            state.showsStories = false
            await pause(2)
            XCTAssertTrue(host.presentedViewController === sheet, "\(delay) s: the app's sheet was closed")
            XCTAssertTrue(state.showsSheet, "\(delay) s: the app's sheet was closed")
            XCTAssertNil(sheet.presentedViewController, "\(delay) s: the player is still there")
            state.showsSheet = false
            await pause(1)
        }
    }
}

private final class SheetState: ObservableObject {
    @Published var showsSheet = false
    @Published var showsStories = false
}

private struct FirstView: View {
    @ObservedObject var state: SheetState

    var body: some View {
        Text("First screen")
            .sheet(isPresented: $state.showsSheet) { SheetView(state: state) }
    }
}

private struct SheetView: View {
    @ObservedObject var state: SheetState

    var body: some View {
        Text("Sheet")
            .storyPlayer(isPresented: $state.showsStories,
                         // Nothing listens on this port.
                         stories: [Story(id: "a", title: "A", mediaURL: URL(string: "http://127.0.0.1:9/a.png")!,
                                         durationSeconds: 60)])
    }
}
