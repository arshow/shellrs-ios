import Foundation
import Observation
import ShellRSCore

/// Which protocol's sockets the list shows.
enum ProtocolFilter: CaseIterable, Hashable {
    case all
    case tcp
    case udp

    func letsThrough(_ socket: HostSocket) -> Bool {
        switch self {
        case .all: true
        case .tcp: socket.protocol == .tcp
        case .udp: socket.protocol == .udp
        }
    }
}

/// Which states' sockets the list shows; `other` for those without a line
/// of their own.
enum StateFilter: CaseIterable, Hashable {
    case all
    case listen
    case established
    case timeWait
    case closeWait
    case other

    func letsThrough(_ socket: HostSocket) -> Bool {
        switch self {
        case .all: true
        case .listen: socket.state == .listen
        case .established: socket.state == .established
        case .timeWait: socket.state == .timeWait
        case .closeWait: socket.state == .closeWait
        case .other: ![.listen, .established, .timeWait, .closeWait].contains(socket.state)
        }
    }
}

/// 网络连接 beside a terminal: its host's TCP and UDP sockets with the
/// processes holding them, as the desktop's right sidebar has them, read on
/// a channel of the terminal's own connection when the tool shows and on
/// 刷新. As Android's `ConnectionsModel`.
@MainActor
@Observable
final class ConnectionsModel {
    struct Read: Equatable {
        let sockets: [HostSocket]
        let total: Int
        let listening: Int
        let connected: Int
        /// Whether the host had more than were listed.
        let truncated: Bool
        /// Whose processes the host told of.
        let owners: SocketOwners
    }

    /// The host's sockets as last read.
    private(set) var read: Read?
    /// Why the last reading gave none.
    private(set) var unread: ToolProblem?
    private(set) var reading = false
    var protocols = ProtocolFilter.all
    var states = StateFilter.all
    /// What the search box holds: in the addresses, the state, the
    /// processes, their PIDs and the owner, in any case.
    var query = ""

    @ObservationIgnored private let exec: HostExec
    @ObservationIgnored private var job: Task<Void, Never>?

    init(exec: @escaping HostExec) {
        self.exec = exec
    }

    func refresh() {
        job?.cancel()
        reading = true
        if unread == .notConnected {
            unread = nil
        }
        job = Task {
            let parsed: Result<ConnectionsReading, Error>
            do {
                let output = try await exec(connectionsCommand())
                parsed = .success(await Task.detached { parseConnections(output: output) }.value)
            } catch {
                parsed = .failure(error)
            }
            guard !Task.isCancelled else { return }
            reading = false
            switch parsed {
            case .success(.sockets(let sockets, let total, let listening, let connected, let truncated, let owners)):
                read = Read(
                    sockets: sockets, total: Int(total), listening: Int(listening),
                    connected: Int(connected), truncated: truncated, owners: owners)
                unread = nil
            case .success(.unsupported(let system)):
                unread = .unsupported(system)
            case .failure(let error):
                unread = ToolProblem(error)
            }
        }
    }

    /// 「共 96 条 · 15 个监听端口 · 21 条已连接」.
    var summary: String? {
        read.map {
            [
                String(localized: "共 \($0.total) 条"),
                String(localized: "\($0.listening) 个监听端口"),
                String(localized: "\($0.connected) 条已连接"),
            ].joined(separator: " · ")
        }
    }

    /// Whether the list is narrowed at all.
    var filtered: Bool {
        protocols != .all || states != .all || !query.allSatisfy(\.isWhitespace)
    }

    /// The sockets the filters and the search let through, in the host's
    /// order: what listens first.
    var shown: [HostSocket] {
        let query = query.trimmingCharacters(in: .whitespaces).lowercased()
        return (read?.sockets ?? []).filter {
            protocols.letsThrough($0) && states.letsThrough($0)
                && (query.isEmpty || $0.search.contains(query)
                    || Describe.socketState($0).lowercased().contains(query))
        }
    }
}
