import Combine
import UIKit

/// How the row of circles looks.
public struct StoryRingStyle: Equatable {
    /// Circle size in points, limited to 48...120.
    public var size: CGFloat
    /// The ring of a story that was not seen.
    public var ringColor: UIColor
    /// The ring of a story that was seen.
    public var seenColor: UIColor
    /// Title text.
    public var textColor: UIColor
    /// Ring thickness, limited to 0...8. 0 draws no ring.
    public var ringWidth: CGFloat
    /// Corner radius of a tile, limited to half the size. Nil: a circle.
    public var cornerRadius: CGFloat?
    /// Space between two circles, limited to 0...48. 0: they touch.
    public var gap: CGFloat
    /// The titles under the circles. VoiceOver says them either way.
    public var showTitles: Bool
    /// Title font. Nil: the system font in 12 points, which follows the text size of the phone. A font of your
    /// own follows it when you scale it with `UIFontMetrics`.
    public var titleFont: UIFont?

    public init(size: CGFloat = 68,
                ringColor: UIColor = UIColor(rgb: 0x6366F1),
                seenColor: UIColor = UIColor(rgb: 0xCBD5E1),
                textColor: UIColor = UIColor(rgb: 0x0F172A),
                ringWidth: CGFloat = 3,
                cornerRadius: CGFloat? = nil,
                gap: CGFloat = 18,
                showTitles: Bool = true,
                titleFont: UIFont? = nil) {
        self.size = size
        self.ringColor = ringColor
        self.seenColor = seenColor
        self.textColor = textColor
        self.ringWidth = ringWidth
        self.cornerRadius = cornerRadius
        self.gap = gap
        self.showTitles = showTitles
        self.titleFont = titleFont
    }

    var circle: CGFloat { Self.within(size, 48, 120, else: 68) }
    var ring: CGFloat { Self.within(ringWidth, 0, 8, else: 3) }
    var radius: CGFloat { cornerRadius.map { Self.within($0, 0, circle / 2, else: circle / 2) } ?? circle / 2 }
    var spacing: CGFloat { Self.within(gap, 0, 48, else: 18) }
    /// What a tile is wider than its circle, so that a title has a little more room. Never more than the gap.
    var overhang: CGFloat { min(spacing, 8) }
    /// Room on each side of a title, so that neighbouring titles stay 4 points apart.
    var titleInset: CGFloat { max(0, 4 - (spacing - overhang)) / 2 }
    /// From the edge of the tile to the picture: the ring and 2 points.
    var pictureInset: CGFloat { ring + 2 }
    /// The picture's corners follow the ring's, inside the space between them.
    var pictureRadius: CGFloat {
        radius >= circle / 2 ? max(0, circle / 2 - pictureInset) : max(0, radius - pictureInset)
    }
    var font: UIFont { titleFont ?? storyFont(12, .regular) }
    var labelHeight: CGFloat { ceil(font.lineHeight) }
    var titleRoom: CGFloat { showTitles ? 6 + labelHeight : 0 }
    var rowHeight: CGFloat { 6 + circle + titleRoom + 6 }

    private static func within(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat, else fallback: CGFloat) -> CGFloat {
        value.isNaN ? fallback : min(high, max(low, value))
    }
}

extension UIColor {
    @usableFromInline convenience init(rgb: UInt32) {
        self.init(red: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255,
                  blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }
}

/// A horizontal row of story circles for UIKit apps. A tap opens the full-screen player.
/// It is hidden, and takes no height, while no story is live.
@MainActor
public final class StoryRingView: UIView, UICollectionViewDataSource, UICollectionViewDelegate {
    public let feed: StoryFeed
    public var style: StoryRingStyle { didSet { refresh() } }
    /// Called when the list cannot be loaded (bad key, offline). The row then shows nothing. Nil: the
    /// `onError` of `StoryTray.initialize`.
    public var onError: ((Error) -> Void)?
    /// Open a story's link yourself (in-app navigation). Nil: the `onLink` of `StoryTray.initialize`, and
    /// without that one the system opens it.
    public var onLink: ((Story) -> Void)?
    public var onStoryShown: ((Story, Int) -> Void)?
    /// The link button's text for a story without its own. Nil: that of `StoryTray.initialize`.
    public var defaultCtaText: String?
    /// The engagement numbers for stories opened from this row. Nil: as `StoryTray.initialize` says.
    public var engagement: Bool?

    private(set) weak var player: StoryPlayerViewController?
    private let layout = RowLayout()
    private(set) lazy var collection = UICollectionView(frame: .zero, collectionViewLayout: layout)
    private var subscription: AnyCancellable?

    /// Without a `feed` the row loads its own.
    public convenience init(feed: StoryFeed? = nil, style: StoryRingStyle = StoryRingStyle()) {
        self.init(shown: feed ?? StoryFeed(), style: style)
        self.feed.report = { [weak self] error in
            (self?.onError ?? self?.feed.store?.options.onError)?(error)
        }
    }

    /// Leaves alone who is told of a failed load: for `StoryRing`, which does that itself.
    init(shown feed: StoryFeed, style: StoryRingStyle) {
        self.feed = feed
        self.style = style
        super.init(frame: .zero)
        layout.scrollDirection = .horizontal
        layout.sectionInset = UIEdgeInsets(top: 6, left: 8, bottom: 6, right: 8)
        collection.backgroundColor = .clear
        collection.showsHorizontalScrollIndicator = false
        collection.dataSource = self
        collection.delegate = self
        collection.register(StoryCell.self, forCellWithReuseIdentifier: "story")
        collection.translatesAutoresizingMaskIntoConstraints = false
        addSubview(collection)
        NSLayoutConstraint.activate([
            collection.leadingAnchor.constraint(equalTo: leadingAnchor),
            collection.trailingAnchor.constraint(equalTo: trailingAnchor),
            collection.topAnchor.constraint(equalTo: topAnchor),
            collection.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        // The feed publishes before it changes, so look at it one turn later.
        subscription = feed.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.refresh() }
        refresh()
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError() }

    /// Fetch the list again, for example on pull to refresh.
    public func reload() { feed.reload() }

    public override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: feed.stories.isEmpty ? 0 : style.rowHeight)
    }

    func refresh() {
        isHidden = feed.stories.isEmpty
        layout.minimumLineSpacing = style.spacing - style.overhang
        if !feed.stories.isEmpty {
            layout.itemSize = CGSize(width: style.circle + style.overhang, height: style.circle + style.titleRoom)
        }
        collection.reloadData()
        invalidateIntrinsicContentSize()
    }

    public func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        feed.stories.count
    }

    public func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "story", for: indexPath)
        if let cell = cell as? StoryCell, feed.stories.indices.contains(indexPath.item) {
            let story = feed.stories[indexPath.item]
            cell.show(story, position: indexPath.item, seen: feed.isSeen(story), style: style,
                      failed: { [weak feed] in feed?.pictureFailed($0) })
        }
        return cell
    }

    public func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        openPlayer(at: indexPath.item)
    }

    static func label(for story: Story, position: Int, seen: Bool) -> String {
        "Open story: \(story.title.isEmpty ? "Story \(position + 1)" : story.title)\(seen ? " (seen)" : "")"
    }

    func makePlayer(at index: Int) -> StoryPlayerViewController {
        let player: StoryPlayerViewController
        if let store = feed.store {
            player = StoryPlayerViewController(stories: feed.stories, store: store, initialIndex: index)
        } else {
            player = StoryPlayerViewController(stories: feed.stories,
                                               configuration: feed.configuration ?? StoryConfiguration(apiKey: ""),
                                               initialIndex: index)
        }
        player.defaultCtaText = defaultCtaText
        player.engagement = engagement
        player.onLink = onLink
        player.onStoryShown = onStoryShown
        player.follow(feed)
        return player
    }

    func openPlayer(at index: Int) {
        guard !StoryPlayerViewController.isShowing, feed.stories.indices.contains(index),
              let host = hostController(), host.presentedViewController == nil
        else { return }
        let player = makePlayer(at: index)
        self.player = player
        host.present(player, animated: true)
    }

    /// The screen this row is on, or whatever that screen has put on top of it.
    private func hostController() -> UIViewController? {
        var responder: UIResponder? = self
        while let next = responder?.next, !(next is UIViewController) { responder = next }
        var host = responder?.next as? UIViewController ?? window?.rootViewController
        while let above = host?.presentedViewController, !above.isBeingDismissed { host = above }
        return host
    }
}

/// New circles can arrive while the row still has no height, or less than a larger style needs: the flow layout
/// then places none. When the height changes it keeps what it measured, so it has to measure again.
private final class RowLayout: UICollectionViewFlowLayout {
    override func invalidationContext(forBoundsChange newBounds: CGRect) -> UICollectionViewLayoutInvalidationContext {
        let context = super.invalidationContext(forBoundsChange: newBounds)
        (context as? UICollectionViewFlowLayoutInvalidationContext)?.invalidateFlowLayoutDelegateMetrics = true
        return context
    }
}

final class StoryCell: UICollectionViewCell {
    private let halo = UIView()
    let thumb = UIImageView()
    private let label = UILabel()
    private var task: Task<Void, Never>?
    private var style = StoryRingStyle()

    override init(frame: CGRect) {
        super.init(frame: frame)
        thumb.contentMode = .scaleAspectFill
        thumb.clipsToBounds = true
        thumb.backgroundColor = UIColor(rgb: 0xE2E8F0)
        label.textAlignment = .center
        halo.addSubview(thumb)
        contentView.addSubview(halo)
        contentView.addSubview(label)
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(_ story: Story, position: Int, seen: Bool, style: StoryRingStyle,
              failed: ((URL) -> Void)? = nil) {
        self.style = style
        halo.layer.borderWidth = style.ring
        halo.layer.borderColor = (seen ? style.seenColor : style.ringColor).cgColor
        halo.layer.cornerRadius = style.radius
        label.text = story.title
        label.isHidden = !style.showTitles
        label.font = style.font
        label.textColor = style.textColor
        label.alpha = seen ? 0.6 : 1
        accessibilityLabel = StoryRingView.label(for: story, position: position, seen: seen)
        setNeedsLayout()

        task?.cancel()
        let url = FreshLinks.ringURL(story)
        thumb.image = StoryCell.still(url.flatMap(ImageLoader.shared.cachedStill))
        if let url, thumb.image == nil {
            task = Task { @MainActor [weak self] in
                let image = try? await ImageLoader.shared.load(url, still: true)
                guard !Task.isCancelled else { return }
                self?.thumb.image = StoryCell.still(image)
                if image == nil { failed?(url) }
            }
        }
    }

    /// The circles never move: a moving picture shows its first frame.
    private static func still(_ image: UIImage?) -> UIImage? { image?.images?.first ?? image }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = style.circle
        halo.frame = CGRect(x: (contentView.bounds.width - size) / 2, y: 0, width: size, height: size)
        thumb.frame = halo.bounds.insetBy(dx: style.pictureInset, dy: style.pictureInset)
        thumb.layer.cornerRadius = style.pictureRadius
        label.frame = CGRect(x: style.titleInset, y: size + 6,
                             width: max(0, contentView.bounds.width - 2 * style.titleInset),
                             height: max(0, contentView.bounds.height - size - 6))
    }

    override var isHighlighted: Bool {
        didSet { contentView.alpha = isHighlighted ? 0.75 : 1 }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        task?.cancel()
        thumb.image = nil
    }
}
