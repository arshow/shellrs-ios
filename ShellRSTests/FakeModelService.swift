import Darwin
import Foundation

/// A model service on this computer speaking OpenAI's Chat Completions,
/// answering each request with the next answer pushed, as the core's
/// scripted transport does: no test talks to a real one. It keeps the
/// requests, for the tests to read what was sent.
final class FakeModelService: @unchecked Sendable {
    struct Request {
        let method: String
        let path: String
        /// By lowercase name.
        let headers: [String: String]
        let body: String

        var json: [String: Any] {
            (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any] ?? [:]
        }

        /// Everything the conversation's messages say, as one text, for a
        /// test to look for what went.
        var sent: String {
            guard let messages = json["messages"],
                let data = try? JSONSerialization.data(withJSONObject: messages)
            else {
                return ""
            }
            return String(decoding: data, as: UTF8.self)
        }
    }

    /// Lets a held answer go on.
    final class Gate: @unchecked Sendable {
        private let semaphore = DispatchSemaphore(value: 0)

        func release() {
            semaphore.signal()
        }

        fileprivate func wait() {
            _ = semaphore.wait(timeout: .now() + 60)
        }
    }

    enum Answer {
        /// An event stream, its `data:` lines in order.
        case stream([String])
        case plain(status: Int, body: String)
        /// Holds the request until the gate is let go, as a slow model does.
        case hang(Gate)
        /// An event stream that stops after the first events until the gate
        /// is let go, then goes on with the rest.
        case paused([String], [String], Gate)
    }

    private let socket: Int32
    let port: UInt16
    private let condition = NSCondition()
    private var answers: [Answer] = []
    private var received: [Request] = []
    private var gates: [Gate] = []
    private var closed = false

    /// The address a model service record has: the protocol's path goes
    /// after its `/v1`.
    var baseUrl: String {
        "http://127.0.0.1:\(port)/v1"
    }

    var requests: [Request] {
        condition.withLock { received }
    }

    init() throws {
        let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard socket >= 0 else { throw POSIXError(.EMFILE) }
        self.socket = socket
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(socket, $0, length) == 0 && listen(socket, 16) == 0
                    && getsockname(socket, $0, &length) == 0
            }
        }
        guard bound else {
            close(socket)
            throw POSIXError(.EADDRINUSE)
        }
        port = UInt16(bigEndian: address.sin_port)
        // Waiting for a connection does not keep the service: released, it
        // stops.
        Thread { [weak self] in
            while true {
                let client = accept(socket, nil, nil)
                guard client >= 0 else { return }
                guard let self else {
                    close(client)
                    return
                }
                var on: Int32 = 1
                setsockopt(
                    client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                Thread { [self] in serve(client) }.start()
            }
        }.start()
    }

    deinit {
        stop()
    }

    func push(_ answer: Answer) {
        condition.withLock {
            answers.append(answer)
            condition.broadcast()
        }
    }

    /// The answer to a chat: `text` streamed in pieces, then its usage.
    func text(_ text: String, input: Int = 50, output: Int = 10) {
        push(.stream(Self.pieces(text) + [Self.chunk([:], finish: "stop"), Self.usage(input, output)]))
    }

    /// The answer to a chat streamed in two parts, the second once `gate`
    /// is let go.
    func textHeld(_ first: String, _ rest: String, until gate: Gate) {
        push(
            .paused(
                Self.pieces(first),
                Self.pieces(rest) + [Self.chunk([:], finish: "stop"), Self.usage(50, 10)], gate))
    }

    /// The answer that calls the tool `name` with `input`.
    func tool(_ id: String, _ name: String, _ input: [String: Any]) {
        let arguments = String(
            decoding: try! JSONSerialization.data(withJSONObject: input, options: [.sortedKeys]),
            as: UTF8.self)
        push(
            .stream([
                Self.chunk([
                    "tool_calls": [
                        [
                            "index": 0, "id": id, "type": "function",
                            "function": ["name": name, "arguments": ""],
                        ]
                    ]
                ]),
                Self.chunk(["tool_calls": [["index": 0, "function": ["arguments": arguments]]]]),
                Self.chunk([:], finish: "tool_calls"),
                Self.usage(40, 8),
            ]))
    }

    /// `GET /v1/models`, as the services list them.
    func models(_ ids: String...) {
        push(
            .plain(
                status: 200,
                body: Self.json(["object": "list", "data": ids.map { ["id": $0] }])))
    }

    /// A failure, as the services send them.
    func error(_ status: Int, type: String, message: String) {
        push(.plain(status: status, body: Self.json(["error": ["type": type, "message": message]])))
    }

    /// Lets every request held go, and takes no more.
    func stop() {
        let held: [Gate]? = condition.withLock {
            guard !closed else { return nil }
            let held = gates
            closed = true
            condition.broadcast()
            return held
        }
        guard let held else { return }
        held.forEach { $0.release() }
        shutdown(socket, SHUT_RDWR)
        close(socket)
    }

    // MARK: Serving

    private func serve(_ client: Int32) {
        defer { close(client) }
        guard let request = Self.read(client) else { return }
        let answer: Answer? = condition.withLock {
            received.append(request)
            let deadline = Date().addingTimeInterval(10)
            while answers.isEmpty, !closed, condition.wait(until: deadline) {}
            return answers.isEmpty ? nil : answers.removeFirst()
        }
        switch answer ?? .plain(status: 500, body: #"{"error":{"message":"nothing scripted"}}"#) {
        case .stream(let events):
            streamHead(client)
            events.forEach { event(client, $0) }
            event(client, "[DONE]")
        case .plain(let status, let body):
            let bytes = Data(body.utf8)
            write(
                client,
                "HTTP/1.1 \(status) \(Self.reason(status))\r\ncontent-type: application/json\r\n"
                    + "content-length: \(bytes.count)\r\nconnection: close\r\n\r\n")
            write(client, bytes)
        case .hang(let gate):
            hold(gate)
            streamHead(client)
            gate.wait()
        case .paused(let first, let rest, let gate):
            hold(gate)
            streamHead(client)
            first.forEach { event(client, $0) }
            gate.wait()
            rest.forEach { event(client, $0) }
            event(client, "[DONE]")
        }
    }

    private func hold(_ gate: Gate) {
        condition.withLock { gates.append(gate) }
    }

    private func streamHead(_ client: Int32) {
        write(client, "HTTP/1.1 200 OK\r\ncontent-type: text/event-stream\r\nconnection: close\r\n\r\n")
    }

    private func event(_ client: Int32, _ data: String) {
        write(client, "data: \(data)\n\n")
    }

    private func write(_ client: Int32, _ text: String) {
        write(client, Data(text.utf8))
    }

    private func write(_ client: Int32, _ data: Data) {
        data.withUnsafeBytes { buffer in
            var sent = 0
            while sent < buffer.count {
                let count = send(client, buffer.baseAddress! + sent, buffer.count - sent, 0)
                guard count > 0 else { return }
                sent += count
            }
        }
    }

    /// The request line, the headers and as much body as they say.
    private static func read(_ client: Int32) -> Request? {
        var bytes = Data()
        var buffer = [UInt8](repeating: 0, count: 16384)
        let separator = Data("\r\n\r\n".utf8)
        var head: Range<Data.Index>?
        while head == nil {
            let count = recv(client, &buffer, buffer.count, 0)
            guard count > 0 else { return nil }
            bytes.append(contentsOf: buffer[0..<count])
            head = bytes.range(of: separator)
        }
        let lines = String(decoding: bytes[..<head!.lowerBound], as: UTF8.self)
            .components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ")
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...]
                .trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "") ?? 0
        var body = Data(bytes[head!.upperBound...])
        while body.count < length {
            let count = recv(client, &buffer, buffer.count, 0)
            guard count > 0 else { break }
            body.append(contentsOf: buffer[0..<count])
        }
        return Request(
            method: first.first.map(String.init) ?? "",
            path: first.dropFirst().first.map(String.init) ?? "",
            headers: headers, body: String(decoding: body, as: UTF8.self))
    }

    private static func reason(_ status: Int) -> String {
        switch status {
        case 200: "OK"
        case 401: "Unauthorized"
        case 402: "Payment Required"
        case 404: "Not Found"
        case 429: "Too Many Requests"
        default: "Error"
        }
    }

    // MARK: What the service says

    private static func pieces(_ text: String) -> [String] {
        var chunks: [String] = []
        var rest = Substring(text)
        while !rest.isEmpty {
            chunks.append(chunk(["content": String(rest.prefix(4))]))
            rest = rest.dropFirst(4)
        }
        return chunks
    }

    private static func chunk(_ delta: [String: Any], finish: String? = nil) -> String {
        var choice: [String: Any] = ["index": 0, "delta": delta]
        if let finish {
            choice["finish_reason"] = finish
        }
        return json(["choices": [choice]])
    }

    private static func usage(_ input: Int, _ output: Int) -> String {
        json(["choices": [], "usage": ["prompt_tokens": input, "completion_tokens": output]])
    }

    private static func json(_ value: Any) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: value), as: UTF8.self)
    }
}
