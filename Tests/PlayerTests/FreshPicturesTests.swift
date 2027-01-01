import UIKit
import XCTest
@testable import StoryTray

@MainActor
final class FreshPicturesTests: XCTestCase {
    func testAPictureThatIsHereNeedsNoDownloadForANewLink() async throws {
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).pngData { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        let server = try FakeServer { _ in .init(file: picture) }
        defer { server.stop() }
        let loader = ImageLoader()
        _ = try await loader.load(URL(string: "\(server.base)/a.png?e=1&s=x")!)
        let new = URL(string: "\(server.base)/a.png?e=2&s=y")!
        XCTAssertNotNil(loader.cached(new))
        _ = try await loader.load(new)
        XCTAssertEqual(server.requests.count, 1)
        XCTAssertNil(loader.cached(URL(string: "\(server.base)/a.png?id=2")!))
    }

    func testACircleTellsThatItsPictureDidNotLoad() async throws {
        let server = try FakeServer { _ in .init(status: 403) }
        defer { server.stop() }
        let address = URL(string: "\(server.base)/a.png?e=1&s=x")!
        var failed: [URL] = []
        let cell = StoryCell(frame: CGRect(x: 0, y: 0, width: 80, height: 100))
        cell.show(Story(id: "a", mediaURL: address), position: 0, seen: false, style: StoryRingStyle(),
                  failed: { failed.append($0) })
        await waitUntil("the failure") { !failed.isEmpty }
        XCTAssertEqual(failed, [address])
    }
}
