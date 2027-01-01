import AVFoundation
import UIKit

/// Text that follows the reader's text size setting.
func storyFont(_ size: CGFloat, _ weight: UIFont.Weight) -> UIFont {
    UIFontMetrics.default.scaledFont(for: .systemFont(ofSize: size, weight: weight))
}

final class ProgressBarsView: UIView {
    private var fills: [(track: UIView, fill: UIView)] = []
    private var index = 0
    private var progress: CGFloat = 0

    func show(count: Int, index: Int, progress: Double) {
        if count != fills.count {
            fills.forEach { $0.track.removeFromSuperview() }
            fills = (0..<count).map { _ in
                let track = UIView()
                track.backgroundColor = UIColor(white: 1, alpha: 0.3)
                track.layer.cornerRadius = 1.5
                track.clipsToBounds = true
                let fill = UIView()
                fill.backgroundColor = .white
                track.addSubview(fill)
                addSubview(track)
                return (track, fill)
            }
        }
        self.index = index
        self.progress = CGFloat(progress)
        setNeedsLayout()
    }

    override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: 3) }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard !fills.isEmpty else { return }
        // With many bars the gaps shrink before a bar gets narrower than 4.
        let count = CGFloat(fills.count)
        let gap = count > 1 ? max(0, min(4, (bounds.width - 4 * count) / (count - 1))) : 0
        let width = max(0, (bounds.width - gap * (count - 1)) / count)
        // In right-to-left the first bar is at the right and each bar fills from the right.
        let mirrored = effectiveUserInterfaceLayoutDirection == .rightToLeft
        for (i, bar) in fills.enumerated() {
            let x = CGFloat(i) * (width + gap)
            bar.track.frame = CGRect(x: mirrored ? bounds.width - x - width : x, y: 0, width: width, height: bounds.height)
            let part: CGFloat = i < index ? 1 : i == index ? progress : 0
            bar.fill.frame = CGRect(x: mirrored ? width - width * part : 0, y: 0, width: width * part, height: bounds.height)
        }
    }
}

final class StoryIconButton: UIButton {
    var action: (() -> Void)?

    init(symbol: String, label: String) {
        super.init(frame: .zero)
        tintColor = .white
        layer.cornerRadius = 22
        show(symbol: symbol, label: label)
        addTarget(self, action: #selector(tapped), for: .touchUpInside)
        widthAnchor.constraint(equalToConstant: 44).isActive = true
        heightAnchor.constraint(equalToConstant: 44).isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(symbol: String, label: String) {
        let config = UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold)
        setImage(UIImage(systemName: symbol, withConfiguration: config), for: .normal)
        accessibilityLabel = label
    }

    override var isHighlighted: Bool {
        didSet { backgroundColor = isHighlighted ? UIColor(white: 1, alpha: 0.15) : .clear }
    }

    @objc private func tapped() { action?() }
}

/// An invisible area: tap to move, hold to pause.
final class TapZone: UIView {
    var onTap: (() -> Void)?
    var onHold: ((Bool) -> Void)?

    init(label: String) {
        super.init(frame: .zero)
        isAccessibilityElement = true
        accessibilityLabel = label
        accessibilityTraits = .button
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(held))
        hold.minimumPressDuration = 0.22
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        tap.require(toFail: hold) // a hold that ends never changes the story
        addGestureRecognizer(hold)
        addGestureRecognizer(tap)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func accessibilityActivate() -> Bool {
        onTap?()
        return true
    }

    @objc private func tapped() { onTap?() }

    @objc private func held(_ gesture: UILongPressGestureRecognizer) {
        switch gesture.state {
        case .began: onHold?(true)
        case .ended, .cancelled, .failed: onHold?(false)
        default: break
        }
    }
}

/// The white link button at the bottom.
final class LinkButton: UIControl {
    let label = UILabel()
    var action: (() -> Void)?

    init() {
        super.init(frame: .zero)
        backgroundColor = .white
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.3
        layer.shadowRadius = 10
        layer.shadowOffset = CGSize(width: 0, height: 4)
        label.font = storyFont(16, .semibold)
        label.textColor = UIColor(red: 0x0B / 255, green: 0x12 / 255, blue: 0x20 / 255, alpha: 1)
        label.textAlignment = .center
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 13),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -13),
        ])
        isAccessibilityElement = true
        accessibilityTraits = .link
        addTarget(self, action: #selector(tapped), for: .touchUpInside)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    var title: String {
        get { label.text ?? "" }
        set { label.text = newValue; accessibilityLabel = newValue }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
    }

    override var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? 0.8 : 1 }
    }

    override func accessibilityActivate() -> Bool {
        action?()
        return true
    }

    @objc private func tapped() { action?() }
}

final class VideoLayerView: UIView {
    override static var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}
