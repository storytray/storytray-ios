import AVFoundation

/// One video, from start to teardown.
@MainActor
final class VideoPlayback {
    let player: AVPlayer
    var onReady: ((_ seconds: Double) -> Void)?
    var onFirstFrame: (() -> Void)?
    var onProgress: ((_ seconds: Double) -> Void)?
    var onEnd: (() -> Void)?
    /// `silent`: the server said nothing for too long.
    var onFail: ((_ silent: Bool) -> Void)?
    var onData: (() -> Void)?

    private let source: VideoSource
    private var observations: [NSKeyValueObservation] = []
    private var tokens: [NSObjectProtocol] = []
    private var timeObserver: Any?
    private var isSeeking = false

    init(url: URL, layer: AVPlayerLayer, muted: Bool, silence: TimeInterval = VideoSource.silence) {
        // The video is read through `VideoSource`, which lets through a plain video file and nothing else.
        source = VideoSource(url: url, silence: silence)
        let asset = AVURLAsset(url: VideoSource.placeholder, options: [
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
        ])
        asset.resourceLoader.setDelegate(source, queue: VideoSource.queue)
        let item = AVPlayerItem(asset: asset)
        player = AVPlayer(playerItem: item)
        player.isMuted = muted
        player.allowsExternalPlayback = false // a TV cannot load the placeholder address
        layer.videoGravity = .resizeAspectFill
        layer.player = player
        source.onSilence = { [weak self] in
            Task { @MainActor in self?.onFail?(true) }
        }
        source.onData = { [weak self] in
            Task { @MainActor in self?.onData?() }
        }

        observations.append(item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            let status = item.status
            let seconds = item.duration.seconds
            Task { @MainActor in
                if status == .readyToPlay { self?.onReady?(seconds) }
                if status == .failed { self?.failed() }
            }
        })
        observations.append(layer.observe(\.isReadyForDisplay, options: [.new]) { [weak self] layer, _ in
            guard layer.isReadyForDisplay else { return }
            Task { @MainActor in self?.onFirstFrame?() }
        })
        let center = NotificationCenter.default
        tokens.append(center.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.onEnd?() }
        })
        tokens.append(center.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.failed() }
        })
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20), queue: .main) { [weak self] time in
            let seconds = time.seconds
            Task { @MainActor in
                guard let self, !self.isSeeking else { return }
                self.onProgress?(seconds)
            }
        }
    }

    /// AVPlayer gave up. That can be heard before `onSilence`, when the silence was the reason.
    private func failed() {
        onFail?(source.wentSilent)
    }

    /// Goes on at `seconds`. Until it is there, nothing is said of where the video is, so the bar waits.
    func seek(to seconds: Double) {
        isSeeking = true
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600)) { [weak self] _ in
            Task { @MainActor in self?.isSeeking = false }
        }
    }

    func stop() {
        player.pause()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        tokens.forEach(NotificationCenter.default.removeObserver)
        tokens = []
        observations.forEach { $0.invalidate() }
        observations = []
        player.replaceCurrentItem(with: nil)
        source.cancel()
    }
}
