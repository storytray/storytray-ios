import Foundation

/// What a request needs: the settings of `StoryTray.initialize` together with the user of now.
struct StoryConfiguration: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible,
                                  CustomReflectable {
    static let defaultAPIBase = "https://api.storytray.com"

    /// The app's key from the stories dashboard.
    var apiKey: String
    /// A random id, or your own user id if that is random too. No counting numbers, emails, phone numbers or names.
    /// Optional: without it, nothing is counted.
    var viewerId: String?
    /// Optional short label shown next to the viewer in the dashboard, for example "Guest 12".
    /// No emails, phone numbers or full names.
    var label: String?
    /// Only for a local or preview server. It must be https; http works only for localhost, 127.0.0.1 and 10.0.2.2.
    /// With any other address nothing is sent.
    var apiBase: String?
    /// Engagement numbers: watched to the end, button tapped, left early. Off unless you switch it on,
    /// and it needs a `viewerId`. It can be changed while the app runs.
    var engagement: Bool
    /// Link types of your own that get the story button, for example `["myapp"]`. Empty unless you set it:
    /// then only `http` and `https` links get a button. `javascript`, `data`, `file`, `blob`, `about`,
    /// `content` and `intent` are refused even when listed.
    var linkSchemes: [String]
    /// Groups the person belongs to, for example `["pro", "beta"]`: stories meant for those groups are shown too.
    /// For groups only. Never health, religion, politics, sexual life, origin or children, and never one person.
    var groupTags: [String]
    /// The language of the story texts, for example "pt-BR". The package never reads the phone's language itself.
    var language: String?
    /// Goes up at each sign-out and each change from one user to another, so that signing out and in again as
    /// the same user is still a change.
    var epoch = 0

    init(apiKey: String, viewerId: String? = nil, label: String? = nil, apiBase: String? = nil,
                engagement: Bool = false, linkSchemes: [String] = [], groupTags: [String] = [], language: String? = nil,
                epoch: Int = 0) {
        self.apiKey = apiKey
        self.viewerId = viewerId
        self.label = label
        self.apiBase = apiBase
        self.engagement = engagement
        self.linkSchemes = linkSchemes
        self.groupTags = groupTags
        self.language = language
        self.epoch = epoch
    }

    /// The key, viewer id, label and group tags are left out, so printing or logging this is safe.
    var description: String {
        "StoryConfiguration(apiKey: hidden, viewerId: \(viewerId == nil ? "nil" : "hidden"), "
            + "label: \(label == nil ? "nil" : "hidden"), apiBase: \(apiBase ?? "nil"), engagement: \(engagement), "
            + "linkSchemes: \(linkSchemes), groupTags: \(groupTags.isEmpty ? "none" : "hidden"), "
            + "language: \(language ?? "nil"))"
    }

    var debugDescription: String { description }

    /// `dump` and debuggers read the fields through this, not through `description`.
    var customMirror: Mirror {
        Mirror(self, children: [
            "apiKey": "hidden",
            "viewerId": viewerId == nil ? "nil" : "hidden",
            "label": label == nil ? "nil" : "hidden",
            "apiBase": apiBase ?? "nil",
            "engagement": String(engagement),
            "linkSchemes": linkSchemes.joined(separator: ", "),
            "groupTags": groupTags.isEmpty ? "none" : "hidden",
            "language": language ?? "nil",
        ], displayStyle: .struct)
    }

    var cleanViewerId: String { Self.clean(viewerId, limit: 128) }
    var cleanLabel: String { Self.clean(label, limit: 100) }

    /// The group tags as they are sent: trimmed, without empty ones or doubles, and in one order.
    var cleanGroupTags: [String] {
        Set(groupTags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }).filter { !$0.isEmpty }.sorted()
    }

    /// The language as it is sent, or nil: anything that is not a language code counts as none.
    var cleanLanguage: String? {
        let code = (language ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let pattern = "^[A-Za-z]{2,3}(-[A-Za-z0-9]{2,4}){0,2}$"
        return code.range(of: pattern, options: .regularExpression) == nil ? nil : code
    }

    var base: String {
        var text = apiBase ?? ""
        if text.isEmpty { text = Self.defaultAPIBase }
        while text.hasSuffix("/") { text.removeLast() }
        return text
    }

    /// True when nothing made for `old` may stay on screen: another viewer or none any more, another app key
    /// or another server, or a sign-out in between. A first viewer id is not a sign-out.
    func signsOut(from old: StoryConfiguration) -> Bool {
        apiKey != old.apiKey || base != old.base || epoch != old.epoch
            || (!old.cleanViewerId.isEmpty && cleanViewerId != old.cleanViewerId)
    }

    /// True when rows remove their stories before they load the new list, and an open player closes: a
    /// sign-out, or other group tags or another language. A first user who only adds groups keeps them.
    func dropsStories(of old: StoryConfiguration) -> Bool {
        if signsOut(from: old) || cleanLanguage != old.cleanLanguage { return true }
        if cleanGroupTags == old.cleanGroupTags { return false }
        let firstUser = old.cleanViewerId.isEmpty && !cleanViewerId.isEmpty
        return !(firstUser && Set(cleanGroupTags).isSuperset(of: old.cleanGroupTags))
    }

    /// Trimmed and cut to the server's limit, which counts UTF-16 units. A character is never cut in half.
    private static func clean(_ value: String?, limit: Int) -> String {
        Story.cut((value ?? "").trimmingCharacters(in: .whitespacesAndNewlines), to: limit)
    }
}

/// A failed request. `status` is the HTTP status, or 0 when there was no HTTP answer.
/// The message never holds the key, the viewer id or the full address, so it is safe to log.
public struct StoriesError: Error, Equatable, LocalizedError, Sendable {
    public let message: String
    public let status: Int
    public var errorDescription: String? { message }

    static let timedOut = StoriesError(message: "Stories request timed out", status: 0)
}

struct ViewResult: Equatable, Sendable {
    /// The server accepted the view.
    var sent: Bool
    /// It was not accepted for a passing reason, so it may be sent again.
    var retry: Bool
    var viewCount: Int?
}

/// What can be counted about a story.
enum EngagementEvent: String, Sendable {
    case finished, tapped, closed
}

struct Transport: Sendable {
    var session: URLSession
    /// A request with no complete answer after this long is given up on.
    var timeout: TimeInterval = 15

    static let shared = Transport(session: makeSession())

    static let maxStories = 100

    /// Keeps cookies and cached replies in memory only, and follows no redirect.
    static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }

    /// The same characters JavaScript's encodeURIComponent leaves alone.
    static func encode(_ text: String) -> String {
        var allowed = CharacterSet(charactersIn: "-_.!~*'()")
        allowed.insert(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }

    /// With `fresh`, never answered from something the phone saved earlier.
    func fetchStories(_ configuration: StoryConfiguration, fresh: Bool = false) async throws -> [Story] {
        let viewer = configuration.cleanViewerId
        let query = viewer.isEmpty ? "" : "?viewerId=\(Self.encode(viewer))"
        guard var request = request(configuration, path: "/api/v1/stories\(query)") else {
            throw StoriesError(message: "apiBase must start with https. http works only for localhost, 127.0.0.1 and 10.0.2.2.", status: 0)
        }
        try Self.filter(&request, configuration)
        if fresh { request.cachePolicy = .reloadIgnoringLocalCacheData }
        let (data, status) = try await answer(to: request)
        guard (200..<300).contains(status) else {
            let message = status == 401 ? "Invalid or missing API key"
                : status == 429 ? "Too many requests"
                : status == 426 ? "This version of StoryTray is no longer supported. Please update the package."
                : "Stories request failed (\(status))"
            throw StoriesError(message: message, status: status)
        }
        guard let body = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) else {
            throw StoriesError(message: "Stories reply could not be read", status: status)
        }
        let list = (body as? [String: Any])?["stories"] as? [Any] ?? []
        let schemes = configuration.linkSchemes
        return Array(list.lazy.compactMap { Story(json: $0, linkSchemes: schemes) }.prefix(Self.maxStories))
    }

    /// Records that the viewer opened a story, and says what happened. Never throws.
    func sendView(_ configuration: StoryConfiguration, storyID: String) async -> ViewResult {
        let viewer = configuration.cleanViewerId
        // "." and ".." would change the address path, so they are never sent.
        var body = ["viewerId": viewer]
        if !configuration.cleanLabel.isEmpty { body["label"] = configuration.cleanLabel }
        guard !viewer.isEmpty, storyID != ".", storyID != "..",
              let request = request(configuration, path: "/api/v1/stories/\(Self.encode(storyID))/view", post: body)
        else { return ViewResult(sent: false, retry: false, viewCount: nil) }
        do {
            let (data, status) = try await answer(to: request, bodyOptional: true)
            guard (200..<300).contains(status) else {
                return ViewResult(sent: false, retry: status == 429 || status >= 500, viewCount: nil)
            }
            let reply = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            return ViewResult(sent: true, retry: false, viewCount: (reply?["viewCount"] as? NSNumber)?.intValue)
        } catch {
            // no network, or no answer in time
            return ViewResult(sent: false, retry: true, viewCount: nil)
        }
    }

    /// One engagement number. The body holds only the story, the event and, for `closed`, the quarter:
    /// no viewer id, label or link. Whatever happens, the answer is ignored and nothing is sent again.
    func sendEngagement(_ configuration: StoryConfiguration, storyID: String, event: EngagementEvent, quarter: Int?) async {
        var body: [String: Any] = ["storyId": storyID, "event": event.rawValue]
        if event == .closed, let quarter { body["quarter"] = quarter }
        guard let request = request(configuration, path: "/api/v1/engagement", post: body) else { return }
        _ = try? await answer(to: request, bodyOptional: true)
    }

    /// The group tags and the language, only on the list call: headers, never the address, and only when set.
    private static func filter(_ request: inout URLRequest, _ configuration: StoryConfiguration) throws {
        let tags = configuration.cleanGroupTags
        // A comma would split one tag into two, and other characters than these cannot travel in a header.
        // The answer is the server's for a bad tag. The tag is not named, so it cannot end up in a log.
        if tags.contains(where: { $0.unicodeScalars.contains { $0 == "," || $0.value < 0x20 || $0.value > 0x7E } }) {
            throw StoriesError(message: "Stories request failed (400)", status: 400)
        }
        let language = configuration.cleanLanguage
        if !tags.isEmpty { request.setValue(tags.joined(separator: ","), forHTTPHeaderField: "x-group-tags") }
        if let language { request.setValue(language, forHTTPHeaderField: "x-language") }
        // Such a list is never answered from something the phone saved earlier.
        if !tags.isEmpty || language != nil { request.cachePolicy = .reloadIgnoringLocalCacheData }
    }

    /// Every request is built here, so a header or a call is added in one place.
    private func request(_ configuration: StoryConfiguration, path: String, post body: [String: Any]? = nil) -> URLRequest? {
        // The same rule as for pictures: the app key leaves only over https, or to a local test server.
        guard let url = AddressRules.mediaURL(configuration.base + path) else { return nil }
        var request = URLRequest(url: url)
        request.setValue(configuration.apiKey, forHTTPHeaderField: "x-api-key")
        // Which package and version this is, and nothing else, so a broken version can be found and stopped.
        // API calls only: pictures and videos are loaded elsewhere.
        request.setValue("ios/\(packageVersion)", forHTTPHeaderField: "x-storytray-sdk")
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "content-type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        return request
    }

    /// Status and body, within the time limit. With `bodyOptional`, a status that arrived counts even if
    /// the rest of the reply is late or broken: the server has already done its part.
    private func answer(to request: URLRequest, bodyOptional: Bool = false) async throws -> (Data, Int) {
        let session = self.session
        let seen = StatusBox()
        do {
            return try await withThrowingTaskGroup(of: (Data, Int)?.self) { group in
                group.addTask {
                    let (bytes, response) = try await session.bytes(for: request)
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    seen.status = status
                    var data = Data()
                    for try await byte in bytes {
                        data.append(byte)
                        if data.count > 2_000_000 { throw StoriesError(message: "Stories reply is too large", status: status) }
                    }
                    return (data, status)
                }
                group.addTask { [timeout] in
                    try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                    return nil
                }
                defer { group.cancelAll() }
                guard let first = try await group.next(), let result = first else { throw StoriesError.timedOut }
                return result
            }
        } catch {
            if bodyOptional, let status = seen.status, !Task.isCancelled { return (Data(), status) }
            // The system's own errors hold the full address, viewer id included, so they are not passed on.
            if Task.isCancelled { throw CancellationError() }
            if error is StoriesError { throw error }
            throw StoriesError(message: error.localizedDescription, status: 0)
        }
    }
}

/// A redirect would hand the key, viewer id and label to another address, so API calls follow none.
private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private final class StatusBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int?
    var status: Int? {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

/// Views counted while the app runs (memory only, never stored), shared by the player and
/// `StoryTray.markViewed`, so a story is counted once for each user however often and however it is shown.
/// A view that failed for a passing reason is forgotten, so it is sent the next time that story is shown: no
/// timer, no loop. If only the server's reply was lost, that view is counted twice.
final class ViewLedger: @unchecked Sendable {
    static let shared = ViewLedger()
    private let lock = NSLock()
    private var views: [String: View] = [:]

    private struct View {
        /// True when the view is counted.
        let counted: Task<Bool, Never>
        /// The server refused it for good.
        var refused = false
    }

    /// True when the view is counted, now or before. False without a viewer id or a key, or when the request
    /// failed. A view the server refused for good is asked for again only with `again`.
    func count(_ configuration: StoryConfiguration, storyID: String, again: Bool = false,
               transport: Transport = .shared) async -> Bool {
        await ask(configuration, storyID: storyID, again: again, transport: transport)?.task.value ?? false
    }

    /// The same for the player, which does not wait for the answer. Nil when nothing is sent.
    @discardableResult
    func recordOnce(_ configuration: StoryConfiguration, storyID: String, transport: Transport = .shared) -> Task<Void, Never>? {
        guard let view = ask(configuration, storyID: storyID, again: false, transport: transport), view.isNew
        else { return nil }
        return Task { _ = await view.task.value }
    }

    private func ask(_ configuration: StoryConfiguration, storyID: String, again: Bool,
                     transport: Transport) -> (task: Task<Bool, Never>, isNew: Bool)? {
        let viewer = configuration.cleanViewerId
        guard !viewer.isEmpty, !configuration.apiKey.isEmpty else { return nil }
        let key = "\(configuration.base)\n\(viewer)\n\(storyID)"
        return lock.withLock {
            if let before = views[key], !(again && before.refused) { return (before.counted, false) }
            // The task takes the lock again only after its request, so the entry is there by then.
            let task = Task { () -> Bool in
                let result = await transport.sendView(configuration, storyID: storyID)
                lock.withLock {
                    if result.retry { views[key] = nil } else { views[key]?.refused = !result.sent }
                }
                return result.sent
            }
            views[key] = View(counted: task)
            return (task, true)
        }
    }
}

/// Engagement numbers already sent while the app runs (memory only, never stored): for each story one
/// ending (`finished` or `closed`) and one `tapped`. A failed one is not sent again.
final class EngagementLedger: @unchecked Sendable {
    static let shared = EngagementLedger()
    private let lock = NSLock()
    private var sent = Set<String>()

    /// Does nothing when engagement is off or there is no viewer id.
    @discardableResult
    func recordOnce(_ configuration: StoryConfiguration, storyID: String, event: EngagementEvent, quarter: Int? = nil,
                    transport: Transport = .shared) -> Task<Void, Never>? {
        let viewer = configuration.cleanViewerId
        guard configuration.engagement, !viewer.isEmpty else { return nil }
        let key = "\(configuration.base)\n\(viewer)\n\(storyID)\n\(event == .tapped ? "tap" : "end")"
        let isNew = lock.withLock { sent.insert(key).inserted }
        guard isNew else { return nil }
        return Task { await transport.sendEngagement(configuration, storyID: storyID, event: event, quarter: quarter) }
    }
}
