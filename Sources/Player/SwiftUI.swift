import SwiftUI
import UIKit

/// A horizontal row of story circles for SwiftUI apps. A tap opens the full-screen player.
/// It draws nothing while no story is live, or before `StoryTray.initialize`.
public struct StoryRing: View {
    private let feed: StoryFeed?
    private let settings: RingSettings

    /// Without a `feed` the row loads its own. What is left out comes from `StoryTray.initialize`.
    public init(feed: StoryFeed? = nil,
                style: StoryRingStyle = StoryRingStyle(),
                defaultCtaText: String? = nil,
                engagement: Bool? = nil,
                onError: ((Error) -> Void)? = nil,
                onLink: ((Story) -> Void)? = nil,
                onStoryShown: ((Story, Int) -> Void)? = nil) {
        self.feed = feed
        settings = RingSettings(style: style, defaultCtaText: defaultCtaText, engagement: engagement,
                                onError: onError, onLink: onLink, onStoryShown: onStoryShown)
    }

    public var body: some View {
        if let feed {
            RingContent(feed: feed, settings: settings).id(ObjectIdentifier(feed))
        } else {
            OwnedRing(settings: settings)
        }
    }
}

private struct RingSettings {
    let style: StoryRingStyle
    let defaultCtaText: String?
    let engagement: Bool?
    let onError: ((Error) -> Void)?
    let onLink: ((Story) -> Void)?
    let onStoryShown: ((Story, Int) -> Void)?
}

private struct OwnedRing: View {
    let settings: RingSettings
    @StateObject private var feed = StoryFeed()

    var body: some View { RingContent(feed: feed, settings: settings) }
}

private struct RingContent: View {
    @ObservedObject var feed: StoryFeed
    let settings: RingSettings

    var body: some View {
        let _ = prepare()
        if !feed.stories.isEmpty {
            RingRow(feed: feed, settings: settings)
                .frame(height: settings.style.rowHeight)
        }
    }

    private func prepare() {
        let onError = settings.onError
        let store = feed.store
        feed.report = { error in (onError ?? store?.options.onError)?(error) }
    }
}

private struct RingRow: UIViewRepresentable {
    let feed: StoryFeed
    let settings: RingSettings

    func makeUIView(context: Context) -> StoryRingView {
        let view = StoryRingView(shown: feed, style: settings.style)
        apply(to: view)
        return view
    }

    func updateUIView(_ view: StoryRingView, context: Context) {
        apply(to: view)
    }

    private func apply(to view: StoryRingView) {
        view.onLink = settings.onLink
        view.onStoryShown = settings.onStoryShown
        view.defaultCtaText = settings.defaultCtaText
        view.engagement = settings.engagement
        if view.style != settings.style { view.style = settings.style }
    }
}

extension View {
    /// The player on its own, for stories your app holds. It opens when `isPresented` is true and the list is
    /// not empty, and sets `isPresented` back to false when it closes. The key, the user and every setting come
    /// from `StoryTray`; `defaultCtaText` and `engagement` given here count for this player.
    public func storyPlayer(isPresented: Binding<Bool>, stories: [Story], initialIndex: Int = 0,
                            defaultCtaText: String? = nil, engagement: Bool? = nil,
                            onStoryShown: ((Story, Int) -> Void)? = nil,
                            onLink: ((Story) -> Void)? = nil) -> some View {
        modifier(PlayerModifier(settings: PlayerSettings(
            isPresented: isPresented, stories: stories, initialIndex: initialIndex, defaultCtaText: defaultCtaText,
            engagement: engagement, onStoryShown: onStoryShown, onLink: onLink)))
    }
}

/// What the app passes to `storyPlayer`.
private struct PlayerSettings {
    let isPresented: Binding<Bool>
    let stories: [Story]
    let initialIndex: Int
    let defaultCtaText: String?
    let engagement: Bool?
    let onStoryShown: ((Story, Int) -> Void)?
    let onLink: ((Story) -> Void)?
}

@MainActor
private final class PlayerCoordinator: ObservableObject {
    weak var player: StoryPlayerViewController?
    /// A player was presented and has not said it closed.
    var isOpen = false
    /// What the app passes now.
    var settings: PlayerSettings?
    /// Always true: see `PlayerModifier.body`.
    let isShown = true

    /// Gives the open player what the app passes now, or closes it. A sign-out and other changes of
    /// `StoryTray` reach the player without this.
    func updatePlayer() {
        guard let player, let settings else { return }
        // First, so that engagement switched off here counts for the story that is left.
        player.engagement = settings.engagement
        if !settings.isPresented.wrappedValue {
            self.player = nil
            isOpen = false
            player.onClose = nil
            player.close()
            return
        }
        player.onStoryShown = settings.onStoryShown
        player.onLink = settings.onLink
        player.defaultCtaText = settings.defaultCtaText
        player.update(stories: settings.stories)
    }
}

@MainActor
private struct PlayerModifier: ViewModifier {
    let settings: PlayerSettings
    @StateObject private var coordinator = PlayerCoordinator()

    // A full-screen player takes the app's screen out of the window. SwiftUI then no longer calls
    // `updateUIViewController`, so the open player gets each change from this body. SwiftUI puts off such a
    // body too, unless the number of views it gives could differ: that is what the `if` is for.
    func body(content: Content) -> some View {
        let _ = follow()
        if coordinator.isShown {
            content.background(PlayerPresenter(settings: settings, coordinator: coordinator)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true))
        }
    }

    private func follow() {
        coordinator.settings = settings
        // Read here, so that a change of `isPresented` alone runs this body too.
        _ = settings.isPresented.wrappedValue
        guard coordinator.player != nil else { return }
        // Not during the view update itself.
        DispatchQueue.main.async { [coordinator] in coordinator.updatePlayer() }
    }
}

private struct PlayerPresenter: UIViewControllerRepresentable {
    let settings: PlayerSettings
    let coordinator: PlayerCoordinator

    func makeCoordinator() -> PlayerCoordinator { coordinator }
    func makeUIViewController(context: Context) -> UIViewController { UIViewController() }

    func updateUIViewController(_ host: UIViewController, context: Context) {
        let coordinator = context.coordinator
        coordinator.settings = settings
        let isPresented = settings.isPresented
        if coordinator.player != nil { return coordinator.updatePlayer() }
        if coordinator.isOpen {
            // The player is gone without closing, so the app removed it: do not open another one.
            coordinator.isOpen = false
            if isPresented.wrappedValue {
                DispatchQueue.main.async { isPresented.wrappedValue = false }
                return
            }
        }
        guard isPresented.wrappedValue, !settings.stories.isEmpty else { return }
        let player = StoryPlayerViewController(stories: settings.stories, initialIndex: settings.initialIndex)
        player.defaultCtaText = settings.defaultCtaText
        player.engagement = settings.engagement
        player.onStoryShown = settings.onStoryShown
        player.onLink = settings.onLink
        player.onClose = { [weak coordinator] in
            coordinator?.player = nil
            coordinator?.isOpen = false
            isPresented.wrappedValue = false
        }
        player.onTakenAway = { [weak coordinator] in
            coordinator?.player = nil
            coordinator?.isOpen = false
            DispatchQueue.main.async { isPresented.wrappedValue = false }
        }
        coordinator.player = player
        player.isOpening = true
        DispatchQueue.main.async {
            defer { player.isOpening = false }
            // Closed in the meantime.
            guard coordinator.player === player else { return }
            var top = host.view.window?.rootViewController
            while let above = top?.presentedViewController, !above.isBeingDismissed { top = above }
            guard let top else {
                coordinator.player = nil
                return
            }
            coordinator.isOpen = true
            top.present(player, animated: true)
        }
    }
}
