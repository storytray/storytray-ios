import AVFoundation
import UIKit

/// The picture or video of one part.
@MainActor
final class StoryMediaView: UIView {
    let part: StoryPart
    /// The engine's number for this showing: answers for an earlier one are ignored there.
    let generation: Int
    let imageView = UIImageView()
    private let videoView = VideoLayerView()
    private let posterView = UIImageView()
    private(set) var playback: VideoPlayback?
    private var task: Task<Void, Never>?
    private var hasFrame = false
    /// Left behind: it stays as it looks, silent, and nothing more starts in it.
    private var isFrozen = false

    /// Something of this part can be seen.
    var hasPicture: Bool { imageView.image != nil || posterView.image != nil || hasFrame }

    init(part: StoryPart, title: String, generation: Int) {
        self.part = part
        self.generation = generation
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        for view in [posterView, videoView, imageView] as [UIView] {
            view.clipsToBounds = true
            view.contentMode = .scaleAspectFill
            view.frame = bounds
            view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(view)
        }
        imageView.isHidden = part.kind != .image
        videoView.isHidden = part.kind != .video
        posterView.isHidden = part.kind != .video
        imageView.isAccessibilityElement = part.kind == .image
        imageView.accessibilityTraits = .image
        name(title)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func name(_ title: String) { imageView.accessibilityLabel = title.isEmpty ? "Story image" : title }

    /// Loads the picture, or the poster of a video. The video itself is started by `startVideo`.
    func load(_ engine: PlayerEngine) {
        let generation = generation
        let url: URL
        switch part.kind {
        case .image: url = part.mediaURL
        case .video:
            guard let poster = part.posterURL else { return }
            url = poster
        }
        let isPicture = part.kind == .image
        let target = isPicture ? imageView : posterView
        if let image = ImageLoader.shared.cached(url) {
            target.image = image
            if isPicture { engine.mediaLoaded(generation) }
            return
        }
        task = Task { [weak self, weak engine] in
            do {
                let image = try await ImageLoader.shared.load(url, priority: .veryHigh)
                guard !Task.isCancelled else { return }
                (isPicture ? self?.imageView : self?.posterView)?.image = image
                if isPicture { engine?.mediaLoaded(generation) }
            } catch {
                guard !Task.isCancelled, isPicture else { return }
                engine?.mediaFailed(generation)
            }
        }
    }

    func startVideo(_ engine: PlayerEngine) {
        guard part.kind == .video, playback == nil, !isFrozen else { return }
        let generation = generation
        let playback = VideoPlayback(url: part.mediaURL, layer: videoView.playerLayer, muted: engine.isMuted)
        if engine.resumeSeconds > 0 { playback.seek(to: engine.resumeSeconds) }
        playback.onReady = { [weak engine] in engine?.mediaLoaded(generation, videoSeconds: $0) }
        playback.onFirstFrame = { [weak self, weak engine] in
            guard let self, !self.isFrozen else { return }
            self.hasFrame = true
            self.posterView.isHidden = true
            engine?.mediaDrawn(generation)
        }
        playback.onProgress = { [weak engine] in engine?.videoProgress(generation, seconds: $0) }
        playback.onEnd = { [weak engine] in engine?.videoEnded(generation) }
        playback.onFail = { [weak engine] in engine?.mediaFailed(generation, silent: $0) }
        playback.onData = { [weak engine] in engine?.videoData(generation) }
        self.playback = playback
    }

    func freeze() {
        isFrozen = true
        task?.cancel()
        playback?.player.pause()
        playback?.player.isMuted = true
        imageView.isAccessibilityElement = false
    }

    /// Ends the video and frees it.
    func stop() {
        freeze()
        playback?.stop()
        playback = nil
    }

    func discard() {
        stop()
        removeFromSuperview()
    }
}

/// One side of the turn: the media of a story with its own bars, title, buttons and link button.
@MainActor
final class StorySideView: UIView {
    let previousZone = TapZone(label: "Previous story")
    let nextZone = TapZone(label: "Next story")
    let bars = ProgressBarsView()
    let titleLabel = UILabel()
    let soundButton = StoryIconButton(symbol: "speaker.slash.fill", label: "Turn sound on")
    let pauseButton = StoryIconButton(symbol: "pause.fill", label: "Pause")
    let closeButton = StoryIconButton(symbol: "xmark", label: "Close stories")
    let linkButton = LinkButton()
    let spinner = UIActivityIndicatorView(style: .medium)
    let statusLabel = UILabel()
    /// The black behind `statusLabel`, no larger than its text needs: the picture under it may be white.
    let statusShade = UIView()
    /// Darkens the side while it turns.
    let shade = UIView()
    private let holder = UIView()
    private let topBar = UIView()
    /// The shades that keep the white title, signs and link button readable on a white picture.
    let topFade = ShadeFade(strengths: [0.6, 0.506, 0.3, 0.094, 0], upward: false)
    let bottomShade = UIView()
    let bottomFade = ShadeFade(strengths: [0.45, 0.38, 0.225, 0.07, 0], upward: true)
    private var fadeHeights: [NSLayoutConstraint] = []
    private let row: UIStackView
    private(set) var media: StoryMediaView?
    /// The part before, kept on top until the one now showing has a picture.
    private(set) var cover: StoryMediaView?
    /// The engine's number of the story this side shows. 0: none yet.
    var opening = 0

    init() {
        row = UIStackView(arrangedSubviews: [titleLabel, soundButton, pauseButton, closeButton])
        super.init(frame: .zero)
        backgroundColor = .black
        clipsToBounds = true
        spinner.color = .white
        statusLabel.textColor = .white
        statusLabel.font = storyFont(15, .regular)
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0
        statusShade.backgroundColor = UIColor(white: 0, alpha: 0.6)
        statusShade.layer.cornerRadius = 10
        statusShade.isUserInteractionEnabled = false
        statusShade.addSubview(statusLabel)
        showMessage(nil)
        topBar.backgroundColor = UIColor(white: 0, alpha: 0.6)
        bottomShade.backgroundColor = UIColor(white: 0, alpha: 0.45)
        bottomShade.isUserInteractionEnabled = false
        titleLabel.textColor = .white
        titleLabel.font = storyFont(15, .semibold)
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        row.alignment = .center
        row.spacing = 2
        shade.backgroundColor = .black
        shade.alpha = 0
        shade.isUserInteractionEnabled = false
        showLink(false)
        soundButton.isHidden = true

        for sub in [holder, spinner, statusShade, previousZone, nextZone,
                    bottomFade, bottomShade, topFade, topBar, linkButton, shade] as [UIView] {
            addSubview(sub)
        }
        topBar.addSubview(bars)
        topBar.addSubview(row)
        for item in [holder, spinner, statusShade, statusLabel, previousZone, nextZone,
                     bottomFade, bottomShade, topFade, topBar, linkButton, shade, bars, row] as [UIView] {
            item.translatesAutoresizingMaskIntoConstraints = false
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// A message in the middle of the side, or none.
    func showMessage(_ message: String?) {
        statusLabel.text = message
        statusLabel.isHidden = message == nil
        statusShade.isHidden = message == nil
    }

    /// Fills `host`, with the controls inside `safe`. The side has to be in the view tree already. The safe
    /// area of the screen is used, not the side's own, which would move while the side turns.
    func pin(to host: UIView, safe: UILayoutGuide) {
        translatesAutoresizingMaskIntoConstraints = false
        var constraints = [(self, host), (holder, self), (shade, self)].flatMap { item, outer -> [NSLayoutConstraint] in
            [
                item.leadingAnchor.constraint(equalTo: outer.leadingAnchor),
                item.trailingAnchor.constraint(equalTo: outer.trailingAnchor),
                item.topAnchor.constraint(equalTo: outer.topAnchor),
                item.bottomAnchor.constraint(equalTo: outer.bottomAnchor),
            ]
        }
        constraints += [
            spinner.centerXAnchor.constraint(equalTo: centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: centerYAnchor),
            NSLayoutConstraint(item: statusLabel, attribute: .top, relatedBy: .equal,
                               toItem: self, attribute: .bottom, multiplier: 0.48, constant: 0),
            statusLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            statusLabel.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 28),
            statusShade.leadingAnchor.constraint(equalTo: statusLabel.leadingAnchor, constant: -12),
            statusShade.trailingAnchor.constraint(equalTo: statusLabel.trailingAnchor, constant: 12),
            statusShade.topAnchor.constraint(equalTo: statusLabel.topAnchor, constant: -8),
            statusShade.bottomAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 8),

            previousZone.leadingAnchor.constraint(equalTo: leadingAnchor),
            previousZone.widthAnchor.constraint(equalTo: widthAnchor, multiplier: 1.0 / 3.0),
            nextZone.leadingAnchor.constraint(equalTo: previousZone.trailingAnchor),
            nextZone.trailingAnchor.constraint(equalTo: trailingAnchor),
            previousZone.topAnchor.constraint(equalTo: topAnchor),
            previousZone.bottomAnchor.constraint(equalTo: bottomAnchor),
            nextZone.topAnchor.constraint(equalTo: topAnchor),
            nextZone.bottomAnchor.constraint(equalTo: bottomAnchor),

            topBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            topBar.topAnchor.constraint(equalTo: topAnchor),
            bars.topAnchor.constraint(equalTo: safe.topAnchor, constant: 10),
            bars.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 10),
            bars.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -10),
            bars.heightAnchor.constraint(equalToConstant: 3),
            row.topAnchor.constraint(equalTo: bars.bottomAnchor, constant: 8),
            row.leadingAnchor.constraint(equalTo: bars.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: bars.trailingAnchor),
            row.bottomAnchor.constraint(equalTo: topBar.bottomAnchor, constant: -6),

            linkButton.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
            linkButton.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -24),
            linkButton.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.86),

            topFade.leadingAnchor.constraint(equalTo: leadingAnchor),
            topFade.trailingAnchor.constraint(equalTo: trailingAnchor),
            topFade.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            bottomShade.leadingAnchor.constraint(equalTo: leadingAnchor),
            bottomShade.trailingAnchor.constraint(equalTo: trailingAnchor),
            bottomShade.topAnchor.constraint(equalTo: linkButton.topAnchor),
            bottomShade.bottomAnchor.constraint(equalTo: bottomAnchor),
            bottomFade.leadingAnchor.constraint(equalTo: leadingAnchor),
            bottomFade.trailingAnchor.constraint(equalTo: trailingAnchor),
            bottomFade.bottomAnchor.constraint(equalTo: bottomShade.topAnchor),
        ]
        fadeHeights = [topFade, bottomFade].map { $0.heightAnchor.constraint(equalToConstant: 72) }
        NSLayoutConstraint.activate(constraints + fadeHeights)
    }

    /// The bottom shade is there only under a link button.
    func showLink(_ shows: Bool) {
        linkButton.isHidden = !shows
        bottomShade.isHidden = !shows
        bottomFade.isHidden = !shows
    }

    override func layoutSubviews() {
        // Half as high on a player that is wider than high, where there is little room.
        let height: CGFloat = bounds.width > bounds.height ? 36 : 72
        fadeHeights.forEach { if $0.constant != height { $0.constant = height } }
        super.layoutSubviews()
    }

    /// Puts another part on this side. With `keeping`, the picture now on screen stays on top of it.
    func show(_ next: StoryMediaView, keeping: Bool) {
        if let old = media {
            if keeping && old.hasPicture {
                cover?.discard()
                old.freeze()
                cover = old
            } else {
                old.discard()
            }
        }
        if !keeping { uncover() }
        media = next
        next.frame = holder.bounds
        next.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        holder.insertSubview(next, at: 0)
    }

    func uncover() {
        cover?.discard()
        cover = nil
    }

    func freeze() {
        media?.freeze()
        cover?.freeze()
    }

    func stop() {
        media?.stop()
        cover?.stop()
    }
}

/// The soft end of a shade: black from the strength of the plain part down to nothing. It takes no touch.
final class ShadeFade: UIView {
    override static var layerClass: AnyClass { CAGradientLayer.self }

    /// `strengths` go from the plain part outwards. `upward`: the plain part is below the fade.
    init(strengths: [CGFloat], upward: Bool) {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        guard let gradient = layer as? CAGradientLayer else { return }
        gradient.colors = strengths.map { UIColor(white: 0, alpha: $0).cgColor }
        gradient.startPoint = CGPoint(x: 0.5, y: upward ? 1 : 0)
        gradient.endPoint = CGPoint(x: 0.5, y: upward ? 0 : 1)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

/// Holds the sides. While a turn runs it takes every touch itself, except on the close button: that one works
/// at once, although the side it is drawn on is still on its way in.
final class StoryContentView: UIView {
    /// The close button, and where it will be, while a turn runs.
    var closeWhileTurning: (() -> (button: UIView, frame: CGRect)?)?

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let close = closeWhileTurning?() else { return super.hitTest(point, with: event) }
        guard self.point(inside: point, with: event) else { return nil }
        return close.frame.contains(point) ? close.button : self
    }
}
