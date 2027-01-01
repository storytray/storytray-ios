import StoryTray
import UIKit
import XCTest

/// In a right-to-left app the title belongs at the right end of its row, whatever its language.
///
/// The direction of an app is set when it starts, so this is skipped in a left-to-right run. To run it:
/// `xcrun simctl spawn <device> defaults write com.example.storiesexample AppleTextDirection -bool YES`
/// and the same for `NSForceRightToLeftWritingDirection`; `defaults delete` removes both afterwards.
@MainActor
final class TitleSideTests: XCTestCase {
    func testTheTitleIsAtTheRightEndInARightToLeftApp() async throws {
        try XCTSkipUnless(UIApplication.shared.userInterfaceLayoutDirection == .rightToLeft,
                          "Needs an app that runs right-to-left")
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let titles: [(String, String?)] = [("Summer", nil), ("Summer", "en"), ("\u{05E9}\u{05DC}\u{05D5}\u{05DD}", "he"),
                                           ("\u{05E9}\u{05DC}\u{05D5}\u{05DD}", nil)]
        for (title, language) in titles {
            // Nothing listens there: the title is drawn with or without a picture.
            StoryTray.initialize(apiKey: "k", userId: nil, language: language, apiBase: "http://127.0.0.1:9")
            let player = StoryPlayerViewController(
                stories: [Story(id: "t", title: title, mediaURL: URL(string: "http://127.0.0.1:9/t.png")!,
                                durationSeconds: 60)])
            window.rootViewController?.present(player, animated: false)
            try await Task.sleep(nanoseconds: 1_000_000_000)
            let label = try XCTUnwrap(first(in: player.view) { $0.text == title })
            let ink = try inkedColumns(of: label)
            let name = "\(title) \(language ?? "-")"
            XCTAssertGreaterThan(label.convert(label.bounds, to: player.view).midX, player.view.bounds.midX - 1, name)
            XCTAssertGreaterThan(ink.last, ink.width - 12, name)
            XCTAssertGreaterThan(ink.first, ink.width / 2, name)
            window.rootViewController?.dismiss(animated: false)
            try await Task.sleep(nanoseconds: 500_000_000)
        }
    }

    private func inkedColumns(of label: UILabel) throws -> (first: Int, last: Int, width: Int) {
        let image = UIGraphicsImageRenderer(bounds: label.bounds).image { label.layer.render(in: $0.cgContext) }
        let drawn = try XCTUnwrap(image.cgImage)
        let width = drawn.width, height = drawn.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let context = try XCTUnwrap(CGContext(
            data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(drawn, in: CGRect(x: 0, y: 0, width: width, height: height))
        let inked = (0..<width).filter { x in (0..<height).contains { bytes[($0 * width + x) * 4 + 3] > 100 } }
        return (try XCTUnwrap(inked.first), try XCTUnwrap(inked.last), width)
    }

    private func first(in view: UIView, where wanted: (UILabel) -> Bool) -> UILabel? {
        if let label = view as? UILabel, wanted(label) { return label }
        for child in view.subviews {
            if let found = first(in: child, where: wanted) { return found }
        }
        return nil
    }
}
