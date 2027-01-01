import Foundation
import Network
import XCTest
@testable import StoryTray

/// A tiny server on this machine, so no test ever talks to a real one. All data here is invented.
final class FakeServer: @unchecked Sendable {
    struct Request {
        var method: String
        var path: String
        var headers: [String: String]
        var body: [String: Any]
    }

    struct Reply {
        var status = 200
        var body = "{}"
        /// A file to send in place of `body`, in parts when the request asks for one.
        var file: Data?
        /// Off, the whole file is sent whatever the request asks for.
        var ranges = true
        /// Send the status and headers, then never finish the body.
        var stall = false
        /// Send only this many bytes of the body, then end the connection, or keep it open with `stall`.
        var cut: Int?
        /// Send the body this many bytes at a time, a piece every tenth of a second.
        var pace: Int?
        var headers: [String: String] = [:]
        /// Without it the reply ends when the connection closes.
        var announceLength = true
        /// Answer this much later.
        var delay: TimeInterval = 0
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "fake-server")
    private let lock = NSLock()
    private var recorded: [Request] = []
    private var connections: [NWConnection] = []
    private var answer: (Request) -> Reply?

    var requests: [Request] { lock.withLock { recorded } }
    var base: String { "http://127.0.0.1:\(listener.port!.rawValue)" }

    /// Return nil from `answer` to stay silent.
    init(_ answer: @escaping (Request) -> Reply? = { _ in Reply() }) throws {
        self.answer = answer
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.signal() }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            self.lock.withLock { self.connections.append(connection) }
            connection.start(queue: self.queue)
            self.read(connection, Data())
        }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 5)
    }

    func set(_ answer: @escaping (Request) -> Reply?) { lock.withLock { self.answer = answer } }

    func stop() {
        listener.cancel()
        lock.withLock { connections.forEach { $0.cancel() } }
    }

    private func read(_ connection: NWConnection, _ soFar: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
            guard let self else { return }
            let all = soFar + (data ?? Data())
            if let request = Self.parse(all) {
                let reply = self.lock.withLock { () -> Reply? in
                    self.recorded.append(request)
                    return self.answer(request)
                }
                if let reply { self.send(reply, to: request, on: connection) }
            } else if !done, error == nil {
                self.read(connection, all)
            }
        }
    }

    private func send(_ reply: Reply, to request: Request, on connection: NWConnection) {
        var status = reply.status
        var headers = reply.headers
        var body = reply.file ?? Data(reply.body.utf8)
        let wanted = request.headers["range"]?.dropFirst("bytes=".count).split(separator: "-").compactMap { Int($0) }
        if reply.file != nil, reply.ranges, status == 200, let wanted, let first = wanted.first, first < body.count {
            let last = min(wanted.count > 1 ? wanted[1] : body.count - 1, body.count - 1)
            status = 206
            headers["content-range"] = "bytes \(first)-\(last)/\(body.count)"
            body = body.subdata(in: first..<(last + 1))
        }
        let length = reply.stall ? body.count + 100 : body.count
        var head = "HTTP/1.1 \(status) X\r\nconnection: close\r\n"
        if headers["content-type"] == nil { head += "content-type: application/json\r\n" }
        if reply.announceLength { head += "content-length: \(length)\r\n" }
        for (name, value) in headers { head += "\(name): \(value)\r\n" }
        var out = Data((head + "\r\n").utf8)
        if let cut = reply.cut { body = body.prefix(cut) }
        if reply.pace == nil { out.append(body) }
        queue.asyncAfter(deadline: .now() + reply.delay) {
            connection.send(content: out, completion: .contentProcessed { [weak self] _ in
                if let pace = reply.pace { return self?.send(body, pace, stall: reply.stall, on: connection) ?? () }
                if !reply.stall { connection.cancel() }
            })
        }
    }

    private func send(_ body: Data, _ pace: Int, stall: Bool, on connection: NWConnection) {
        guard !body.isEmpty else { return stall ? () : connection.cancel() }
        queue.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            connection.send(content: body.prefix(pace), completion: .contentProcessed { error in
                if error == nil { self?.send(body.dropFirst(pace), pace, stall: stall, on: connection) }
            })
        }
    }

    private static func parse(_ data: Data) -> Request? {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        var lines = String(decoding: data[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let first = lines.removeFirst().components(separatedBy: " ")
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let body = data[end.upperBound...]
        guard body.count >= Int(headers["content-length"] ?? "0") ?? 0 else { return nil }
        let json = (try? JSONSerialization.jsonObject(with: Data(body))) as? [String: Any] ?? [:]
        return Request(method: first[0], path: first[1], headers: headers, body: json)
    }
}

func story(_ id: String, title: String? = nil, kind: Story.Kind = .image, seconds: Double? = nil,
           link: String? = nil, seen: Bool? = nil) -> Story {
    Story(id: id, title: title ?? "Story \(id)", kind: kind,
          mediaURL: URL(string: "https://media.example.com/\(id).\(kind == .image ? "jpg" : "mp4")")!,
          durationSeconds: seconds, deepLink: link, seen: seen)
}

func storiesJSON(_ ids: [String], seen: Bool? = nil) -> String {
    let list: [[String: Any]] = ids.map { id in
        var item: [String: Any] = ["id": id, "title": "Story \(id)", "kind": "image",
                                   "mediaUrl": "https://media.example.com/\(id).jpg",
                                   "updatedAt": "2026-01-01T00:00:00.000Z"]
        item["seen"] = seen
        return item
    }
    return String(decoding: try! JSONSerialization.data(withJSONObject: ["stories": list]), as: UTF8.self)
}

@MainActor
func waitUntil(_ what: String, timeout: TimeInterval = 5, file: StaticString = #filePath, line: UInt = #line,
               _ done: () -> Bool) async {
    let end = Date().addingTimeInterval(timeout)
    while !done() {
        if Date() > end { return XCTFail("timed out waiting for \(what)", file: file, line: line) }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
}
