import AVFoundation

/// Hands AVPlayer the bytes of one video, so that only a plain video file is ever played.
///
/// Left to itself, AVPlayer reads a stream list wherever a server says there is one, whatever the address ends
/// with, and then loads the addresses inside it without the player's address rules. So it gets a placeholder
/// address instead of the real one and is told the file is MP4 or MOV. An answer that calls itself a stream,
/// or starts like a stream list, is refused. Redirects follow the same rule as pictures.
/// AVPlayer cannot send a placeholder address on to a TV, so `VideoPlayback` keeps the video on the phone.
///
/// All state is used on `queue` only.
final class VideoSource: NSObject, AVAssetResourceLoaderDelegate, URLSessionDataDelegate, @unchecked Sendable {
    /// What AVPlayer is given. Nothing is ever loaded from it.
    static let placeholder = URL(string: "stories-video://media/video")!
    static let queue = DispatchQueue(label: "stories.video")
    /// Enough of the start of a file to tell what it is.
    private static let headLength = 16
    /// When AVPlayer asks for the whole file, the start is collected for a moment and handed over in one piece.
    /// AVPlayer drops that request early in a file with its index at the end, and keeps only what it already
    /// got: with too little, the first picture needs one more trip to the server.
    private static let startLength = 128 * 1024
    private static let startWait = DispatchTimeInterval.milliseconds(20)
    /// A video request with no new bytes for this long is given up on. The same limit as in the Flutter player.
    static let silence: TimeInterval = 30

    /// One for all videos, so that a connection is used again for the next part and the next story.
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        let operations = OperationQueue()
        operations.maxConcurrentOperationCount = 1
        operations.underlyingQueue = queue
        return URLSession(configuration: config, delegate: nil, delegateQueue: operations)
    }()

    private struct Part {
        let request: AVAssetResourceLoadingRequest
        /// Bytes of the answer that come before the ones asked for.
        var skip: Int64 = 0
        /// Bytes still wanted; nil for everything up to the end.
        var left: Int64?
        /// The start of the file, held back until it has been checked.
        var head: Data?
        var redirects = 0
    }

    private let url: URL
    private let silence: TimeInterval
    private var parts: [URLSessionDataTask: Part] = [:]
    /// The server said nothing for too long. Called on `queue`.
    var onSilence: (() -> Void)?
    /// Bytes of the video arrived. Called on `queue`.
    var onData: (() -> Void)?
    private let lock = NSLock()
    private var isSilent = false
    /// A request was given up because the server said nothing. It is set before AVPlayer hears of it, so that
    /// whichever report of the failure comes first can tell. Read from any thread.
    var wentSilent: Bool { lock.withLock { isSilent } }

    init(url: URL, silence: TimeInterval = VideoSource.silence) {
        self.url = url
        self.silence = silence
    }

    func cancel() {
        Self.queue.async { [self] in
            parts.keys.forEach { $0.cancel() }
            parts = [:]
        }
    }

    // MARK: - What AVPlayer asks for

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource loading: AVAssetResourceLoadingRequest) -> Bool {
        var part = Part(request: loading)
        var offset: Int64 = 0
        var length = Int64(Self.headLength)
        var toEnd = false
        if let wanted = loading.dataRequest {
            offset = wanted.requestedOffset
            length = Int64(wanted.requestedLength)
            toEnd = wanted.requestsAllDataToEndOfResource
        }
        part.left = toEnd ? nil : length
        var request = URLRequest(url: url)
        request.timeoutInterval = silence // counted from the last bytes that arrived
        // At the start of the file, ask for enough to check it even when AVPlayer wants less.
        let last = offset + max(length, offset == 0 ? Int64(Self.headLength) : 1) - 1
        request.setValue(toEnd ? "bytes=\(offset)-" : "bytes=\(offset)-\(last)", forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let task = Self.session.dataTask(with: request)
        task.delegate = self
        part.skip = offset
        parts[task] = part
        task.resume()
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loading: AVAssetResourceLoadingRequest) {
        for (task, part) in parts where part.request === loading {
            parts[task] = nil
            task.cancel()
        }
    }

    // MARK: - What the server answers

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let task = task as? URLSessionDataTask, parts[task] != nil else { return completionHandler(nil) }
        parts[task]?.redirects += 1
        let allowed = (parts[task]?.redirects ?? 0) <= PictureFetch.maxRedirects
            && AddressRules.mediaURL(request.url?.absoluteString) != nil
        completionHandler(allowed ? request : nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard var part = parts[dataTask], let http = response as? HTTPURLResponse else { return completionHandler(.cancel) }
        let range = Self.contentRange(http.value(forHTTPHeaderField: "Content-Range"))
        // 206 is the part asked for; 200 is the whole file, from a server without parts.
        let start: Int64? = http.statusCode == 206 ? range?.start : http.statusCode == 200 ? 0 : nil
        let total = http.statusCode == 206 ? range?.total : http.expectedContentLength
        let info = part.request.contentInformationRequest
        guard let start, start <= part.skip, !Self.isStreamType(http.mimeType),
              info == nil || (total ?? 0) > 0
        else {
            fail(dataTask)
            return completionHandler(.cancel)
        }
        part.skip -= start
        part.head = start == 0 ? Data() : nil
        if let info, let total {
            info.contentLength = total
            info.isByteRangeAccessSupported = true
            info.contentType = AVFileType.mp4.rawValue
        }
        parts[dataTask] = part
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard var part = parts[dataTask] else { return }
        onData?()
        if var head = part.head {
            head.append(data)
            part.head = head
            parts[dataTask] = part
            let wanted = part.left == nil ? Self.startLength : Self.headLength
            if head.count >= wanted {
                checkHead(dataTask)
            } else if part.left == nil, head.count == data.count { // the first piece: do not wait for more too long
                Self.queue.asyncAfter(deadline: .now() + Self.startWait) { [weak self, weak dataTask] in
                    guard let self, let dataTask, (self.parts[dataTask]?.head?.count ?? 0) >= Self.headLength else { return }
                    self.checkHead(dataTask)
                }
            }
        } else {
            pass(data, to: dataTask)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let task = task as? URLSessionDataTask, parts[task] != nil else { return }
        if let error {
            let silent = (error as? URLError)?.code == .timedOut
            if silent { lock.withLock { isSilent = true } }
            parts.removeValue(forKey: task)?.request.finishLoading(with: error)
            if silent { onSilence?() }
            return
        }
        if parts[task]?.head != nil { checkHead(task) } // a file shorter than the check needs
        parts.removeValue(forKey: task)?.request.finishLoading()
    }

    /// The start of the file has arrived: refuse a stream list, name the file type, then let the bytes through.
    private func checkHead(_ task: URLSessionDataTask) {
        guard var part = parts[task], let head = part.head else { return }
        guard !Self.isStreamList(head) else { return fail(task) }
        part.request.contentInformationRequest?.contentType = Self.fileType(head).rawValue
        part.head = nil
        parts[task] = part
        pass(head, to: task)
    }

    private func pass(_ data: Data, to task: URLSessionDataTask) {
        guard var part = parts[task] else { return }
        var bytes = data[...]
        let skipped = min(part.skip, Int64(bytes.count))
        part.skip -= skipped
        bytes = bytes.dropFirst(Int(skipped))
        if let left = part.left {
            bytes = bytes.prefix(Int(left))
            part.left = left - Int64(bytes.count)
        }
        if !bytes.isEmpty { part.request.dataRequest?.respond(with: Data(bytes)) }
        if part.left == 0 {
            parts[task] = nil
            part.request.finishLoading()
            // Nothing more is wanted. Only a server that ignores the range has more to send.
            if task.countOfBytesExpectedToReceive > task.countOfBytesReceived { task.cancel() }
        } else {
            parts[task] = part
        }
    }

    private func fail(_ task: URLSessionDataTask) {
        parts.removeValue(forKey: task)?.request.finishLoading(with: URLError(.cannotDecodeContentData))
        task.cancel()
    }

    // MARK: - Checks

    /// HLS, DASH and Smooth Streaming all name their lists with one of these.
    static func isStreamType(_ type: String?) -> Bool {
        let type = type?.lowercased() ?? ""
        return ["mpegurl", "dash+xml", "vnd.ms-sstr"].contains { type.contains($0) }
    }

    /// An HLS list starts with "#EXTM3U"; DASH and Smooth Streaming lists are XML. A video file is neither.
    static func isStreamList(_ head: Data) -> Bool {
        var bytes = head[...]
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes = bytes.dropFirst(3) }
        bytes = bytes.drop { $0 == 0x20 || $0 == 0x09 || $0 == 0x0D || $0 == 0x0A }
        return bytes.starts(with: Array("#EXTM3U".utf8)) || bytes.first == UInt8(ascii: "<")
    }

    /// MOV for a QuickTime file, else MP4.
    static func fileType(_ head: Data) -> AVFileType {
        guard head.count >= 12 else { return .mp4 }
        let bytes = [UInt8](head.prefix(12))
        let box = String(decoding: bytes[4..<8], as: UTF8.self)
        if box == "ftyp" { return bytes[8] == UInt8(ascii: "q") && bytes[9] == UInt8(ascii: "t") ? .mov : .mp4 }
        return ["moov", "mdat", "wide", "free", "skip", "pnot"].contains(box) ? .mov : .mp4
    }

    /// "bytes 0-99/1234"
    static func contentRange(_ value: String?) -> (start: Int64, total: Int64?)? {
        guard let value, value.hasPrefix("bytes ") else { return nil }
        let halves = value.dropFirst(6).split(separator: "/")
        guard halves.count == 2, let first = halves[0].split(separator: "-").first, let start = Int64(first)
        else { return nil }
        return (start, Int64(halves[1]))
    }
}
