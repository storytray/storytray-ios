import Combine
import UIKit

/// Whether the app is in front, and the moments at which a list looks at its age.
@MainActor
enum AppFront {
    static var isInFront: Bool { UIApplication.shared.applicationState == .active }

    /// Calls `check` when the app comes back to the front, and every `seconds` while it runs.
    static func watch(every seconds: TimeInterval, _ check: @escaping @MainActor () -> Void) -> AnyCancellable {
        let back = NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification).map { _ in () }
        let clock = Timer.publish(every: seconds, tolerance: seconds / 10, on: .main, in: .common)
            .autoconnect()
            .map { _ in () }
        return back.merge(with: clock).sink { Task { @MainActor in check() } }
    }
}
