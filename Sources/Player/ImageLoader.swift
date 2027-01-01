import ImageIO
import UIKit

/// Pictures, kept in memory only. Large ones are scaled down while decoding; animated GIFs keep moving in the player.
final class ImageLoader: @unchecked Sendable {
    static let shared = ImageLoader()
    private let cache = NSCache<NSString, UIImage>()
    private let session = Transport.makeSession()
    private let downloads = Downloads()
    /// Pictures are unpacked one at a time. A large one needs far more memory while it is unpacked than when
    /// it is shown, so several at once can make the phone end the app.
    let line: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        return queue
    }()
    /// Replaced in tests. `unwanted` turns true when the caller of this unpacking has left.
    var unpack: @Sendable (Data, _ still: Bool, _ unwanted: () -> Bool) -> UIImage? = {
        ImageLoader.decode($0, still: $1, unwanted: $2)
    }

    /// For the circles: the first frame of moving pictures, and their files, so the player downloads them once.
    private let stills = NSCache<NSString, UIImage>()
    private let files = NSCache<NSString, NSData>()

    init() {
        cache.totalCostLimit = 80_000_000
        stills.totalCostLimit = 20_000_000
        files.totalCostLimit = 24_000_000
    }

    /// Pictures are kept by their file, so that a new link to one that is here needs no download.
    private static func key(_ url: URL) -> NSString { FreshLinks.file(url) as NSString }

    func cached(_ url: URL) -> UIImage? { cache.object(forKey: Self.key(url)) }

    /// What a circle can show at once, without loading.
    func cachedStill(_ url: URL) -> UIImage? { cached(url) ?? stills.object(forKey: Self.key(url)) }

    /// With `still`, a moving picture is unpacked no further than its first frame. `priority` decides which
    /// of the pictures that wait is unpacked next.
    func load(_ url: URL, still: Bool = false,
              priority: Operation.QueuePriority = .normal) async throws -> UIImage {
        let key = Self.key(url)
        if let image = still ? cachedStill(url) : cached(url) { return image }
        let data: Data
        // Kept until the picture is unpacked and stored, so that a caller who comes meanwhile needs no new one.
        var download: Downloads.Download?
        defer { if let download { downloads.leave(url, download) } }
        if let kept = files.object(forKey: key) {
            data = kept as Data
        } else {
            let session = self.session
            let joined = downloads.join(url) { try await PictureFetch.data(from: url, session: session) }
            download = joined
            data = try await downloads.data(of: joined)
        }
        let unpacked = await inTurn(data, still: still, priority: priority)
        try Task.checkCancellation()
        guard let image = unpacked else { throw URLError(.cannotDecodeContentData) }
        let frames = image.images?.count ?? 1
        let cost = Int(image.size.width * image.size.height * image.scale * image.scale) * 4 * frames
        if still && Self.isAnimated(data) {
            stills.setObject(image, forKey: key, cost: cost)
            files.setObject(data as NSData, forKey: key, cost: data.count)
        } else {
            cache.setObject(image, forKey: key, cost: cost)
            files.removeObject(forKey: key)
        }
        return image
    }

    @discardableResult
    func prefetch(_ url: URL) -> Task<Void, Never> {
        Task { _ = try? await load(url, priority: .high) }
    }

    /// Unpacks when it is this picture's turn. Each caller has its own unpacking: if the caller leaves before
    /// that turn it is not started, and if they leave during a moving picture it ends after the current frame.
    private func inTurn(_ data: Data, still: Bool, priority: Operation.QueuePriority) async -> UIImage? {
        let dropped = Dropped()
        let unpack = self.unpack
        return await withTaskCancellationHandler {
            await withCheckedContinuation { waiting in
                let work = BlockOperation {
                    // The work memory of one picture is freed before the next one starts.
                    let image = autoreleasepool { dropped.isSet ? nil : unpack(data, still, { dropped.isSet }) }
                    waiting.resume(returning: image)
                }
                work.queuePriority = priority
                line.addOperation(work)
            }
        } onCancel: {
            dropped.set()
        }
    }

    /// A small file can unpack into a huge picture, so the size is read before anything is decoded.
    static let maxPixels = 50_000_000
    /// A moving picture unpacks frame after frame, so each of its frames may only be this large (2048 by 2048).
    static let maxMovingPixels = 4_194_304

    static func pixelCount(_ source: CGImageSource) -> Int? {
        let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        guard let width = info?[kCGImagePropertyPixelWidth] as? Int,
              let height = info?[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0
        else { return nil }
        let (pixels, overflow) = width.multipliedReportingOverflow(by: height)
        return overflow ? Int.max : pixels
    }

    /// Only GIFs are played.
    private static func isAnimated(_ source: CGImageSource) -> Bool {
        CGImageSourceGetCount(source) > 1 && CGImageSourceGetType(source) as String? == "com.compuserve.gif"
    }

    private static func isAnimated(_ data: Data) -> Bool {
        CGImageSourceCreateWithData(data as CFData, nil).map(isAnimated) ?? false
    }

    /// `unwanted` is asked before each frame of a moving picture. Once it says yes, nothing is returned.
    static func decode(_ data: Data, maxPixels: Int = maxPixels, still: Bool = false,
                       unwanted: () -> Bool = { false }) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let count = CGImageSourceGetCount(source)
        let type = CGImageSourceGetType(source) as String?
        let moving = count > 1 && (type == "com.compuserve.gif" || type == "org.webmproject.webp")
        guard count > 0, let pixels = pixelCount(source),
              pixels <= (moving ? min(maxPixels, maxMovingPixels) : maxPixels)
        else { return nil }
        // A moving WebP is shown as its first frame.
        let animated = isAnimated(source)
        // Frames are smaller for animations, so a long GIF cannot use up the memory.
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: animated ? 720 : 2048,
        ] as CFDictionary
        func frame(_ i: Int) -> UIImage? {
            CGImageSourceCreateThumbnailAtIndex(source, i, options).map { UIImage(cgImage: $0) }
        }
        guard animated, !still else { return frame(0) }
        var frames: [UIImage] = []
        var duration = 0.0
        for i in 0..<min(count, 150) {
            if unwanted() { return nil }
            guard let image = frame(i) else { continue }
            let info = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any]
            let gif = info?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            let delay = (gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double)
                ?? (gif?[kCGImagePropertyGIFDelayTime] as? Double) ?? 0.1
            duration += delay > 0.01 ? delay : 0.1
            frames.append(image)
        }
        return UIImage.animatedImage(with: frames, duration: duration)
    }
}

/// The picture downloads on their way, so that one address is asked for once however many want it.
private final class Downloads: @unchecked Sendable {
    /// One download and those who use it. All of it is used under `lock` only.
    final class Download: @unchecked Sendable {
        var users = 0
        var result: Result<Data, Error>?
        var waiting: [UUID: CheckedContinuation<Data, Error>] = [:]
        var task: Task<Void, Never>?
    }

    private let lock = NSLock()
    private var running: [URL: Download] = [:]

    /// The download of `url`: the one on its way, or a new one. Each call needs its `leave`.
    func join(_ url: URL, fetch: @escaping @Sendable () async throws -> Data) -> Download {
        lock.withLock {
            if let download = running[url] {
                download.users += 1
                return download
            }
            let download = Download()
            download.users = 1
            running[url] = download
            download.task = Task {
                let result: Result<Data, Error>
                do { result = .success(try await fetch()) } catch { result = .failure(error) }
                self.finish(url, download, result)
            }
            return download
        }
    }

    /// A caller who is cancelled stops waiting at once. The others go on waiting.
    func data(of download: Download) async throws -> Data {
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (caller: CheckedContinuation<Data, Error>) in
                lock.lock()
                defer { lock.unlock() }
                if Task.isCancelled { return caller.resume(throwing: CancellationError()) }
                if let result = download.result { return caller.resume(with: result) }
                download.waiting[id] = caller
            }
        } onCancel: {
            let caller = lock.withLock { download.waiting.removeValue(forKey: id) }
            caller?.resume(throwing: CancellationError())
        }
    }

    /// The last one to leave ends a download that is still running, a moment later: a circle that is drawn
    /// again leaves and asks again in one step, and that must not start the download over.
    func leave(_ url: URL, _ download: Download) {
        let idle = lock.withLock {
            download.users -= 1
            return download.users == 0
        }
        guard idle else { return }
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { self.drop(url, download) }
    }

    private func drop(_ url: URL, _ download: Download) {
        let unwanted: Task<Void, Never>? = lock.withLock {
            guard download.users == 0, running[url] === download else { return nil }
            running[url] = nil
            return download.result == nil ? download.task : nil
        }
        unwanted?.cancel()
    }

    private func finish(_ url: URL, _ download: Download, _ result: Result<Data, Error>) {
        let waiting = lock.withLock {
            download.result = result
            // A failed download is not handed to later callers: they try again.
            if case .failure = result, running[url] === download { running[url] = nil }
            defer { download.waiting = [:] }
            return Array(download.waiting.values)
        }
        waiting.forEach { $0.resume(with: result) }
    }
}

/// Set once, from any thread.
private final class Dropped: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

/// Downloads one picture: at most `maxBytes`, done within `timeout`, and redirected only to an address
/// the player would load anyway.
enum PictureFetch {
    static let maxBytes = 20_000_000
    static let timeout: TimeInterval = 30
    static let maxRedirects = 5

    static func data(from url: URL, session: URLSession, maxBytes: Int = maxBytes,
                     timeout: TimeInterval = timeout) async throws -> Data {
        try await withThrowingTaskGroup(of: Data.self) { group in
            group.addTask {
                let (bytes, response) = try await session.bytes(from: url, delegate: PictureRedirects())
                defer { bytes.task.cancel() }
                if let status = (response as? HTTPURLResponse)?.statusCode, !(200..<300).contains(status) {
                    throw URLError(.badServerResponse)
                }
                guard response.expectedContentLength <= Int64(maxBytes) else { throw URLError(.dataLengthExceedsMaximum) }
                var data: [UInt8] = []
                data.reserveCapacity(max(0, Int(response.expectedContentLength)))
                for try await byte in bytes {
                    data.append(byte)
                    if data.count > maxBytes { throw URLError(.dataLengthExceedsMaximum) }
                }
                return Data(data)
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                throw URLError(.timedOut)
            }
            defer { group.cancelAll() }
            guard let data = try await group.next() else { throw URLError(.unknown) }
            return data
        }
    }
}

private final class PictureRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    /// Only touched from the session's own queue, one redirect after another.
    private var count = 0

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        count += 1
        let allowed = count <= PictureFetch.maxRedirects && AddressRules.mediaURL(request.url?.absoluteString) != nil
        completionHandler(allowed ? request : nil)
    }
}
