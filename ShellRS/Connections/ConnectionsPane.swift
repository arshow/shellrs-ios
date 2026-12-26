import ShellRSCore
import SwiftUI

/// 网络连接 beside a terminal or over it, as the desktop's right sidebar has
/// it: the host's TCP and UDP sockets, what listens first, by protocol,
/// state and search.
struct ConnectionsPane: View {
    @Bindable var connections: ConnectionsModel
    let session: TerminalSession
    let close: () -> Void
    @State private var searching = false

    var body: some View {
        ToolPage(
            title: SideTool.connections.title, subtitle: connections.summary, notice: .constant(nil), close: close
        ) {
            if connections.read != nil {
                SearchButton(searching: $searching, query: $connections.query)
            }
            RefreshButton(reading: connections.reading, action: connections.refresh)
        } content: {
            ToolContent(
                read: connections.read, unread: connections.unread, icon: SideTool.connections.icon,
                words: Self.words
            ) { read in
                if searching {
                    ToolSearchField(prompt: String(localized: "搜索地址、端口、状态、PID 或进程"), query: $connections.query)
                }
                if read.truncated {
                    ToolRemark(
                        text: String(localized: "连接太多，只列出了前 \(Int(connectionsLimit())) 条。"), color: .orange)
                }
                switch read.owners {
                case .all: EmptyView()
                case .own: ToolRemark(text: String(localized: "当前用户不是 root，只能看到自己的进程。"))
                case .none: ToolRemark(text: String(localized: "这台主机没有 ss 命令，看不到占用连接的进程。"))
                }
                let shown = connections.shown
                filters(shown.count)
                list(shown)
            }
        }
        .task(id: session.state == .connected) { connections.refresh() }
    }

    /// The protocol and the state to list, and how many are left once
    /// narrowed.
    private func filters(_ shown: Int) -> some View {
        HStack(spacing: 8) {
            FilterMenu(all: ProtocolFilter.allCases, chosen: $connections.protocols, none: .all) {
                switch $0 {
                case .all: String(localized: "全部协议")
                case .tcp: "TCP"
                case .udp: "UDP"
                }
            }
            FilterMenu(all: StateFilter.allCases, chosen: $connections.states, none: .all) {
                switch $0 {
                case .all: String(localized: "全部状态")
                case .listen: String(localized: "监听")
                case .established: String(localized: "socket.established", defaultValue: "已连接")
                case .timeWait: "TIME_WAIT"
                case .closeWait: "CLOSE_WAIT"
                case .other: String(localized: "其他状态")
                }
            }
            if connections.filtered {
                Text("筛选出 \(shown) 条")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal)
        .padding(.vertical, 6)
    }

    private func list(_ shown: [HostSocket]) -> some View {
        List {
            if shown.isEmpty {
                ToolNote(
                    text: connections.filtered ? String(localized: "没有符合条件的连接") : String(localized: "没有网络连接"))
            }
            // The core lists a socket of one protocol, state and pair of
            // addresses once.
            ForEach(shown, id: \.id) { SocketRow(socket: $0) }
        }
        .listStyle(.plain)
        .id([AnyHashable(connections.protocols), AnyHashable(connections.states)])
    }

    static func words(_ problem: ToolProblem) -> String {
        switch problem {
        case .notConnected: String(localized: "终端没有连接。连接后这里显示主机的网络连接。")
        case .unsupported(let system?): String(localized: "暂不支持查看 \(system) 的网络连接，目前只支持 Linux 主机。")
        case .missing, .unsupported(nil): String(localized: "暂不支持查看这台主机的网络连接，目前只支持 Linux 主机。")
        case .failed(let why): why
        }
    }
}

extension HostSocket {
    fileprivate var id: String { "\(`protocol`) \(state) \(local) \(peer)" }
}

/// One of `all` from a menu, on a chip that stands out while it narrows the
/// list.
private struct FilterMenu<Filter: Hashable>: View {
    let all: [Filter]
    @Binding var chosen: Filter
    let none: Filter
    let label: (Filter) -> String

    var body: some View {
        let narrows = chosen != none
        Menu {
            Picker(String(), selection: $chosen) {
                ForEach(all, id: \.self) { Text(verbatim: label($0)).tag($0) }
            }
        } label: {
            HStack(spacing: 4) {
                Text(verbatim: label(chosen))
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
            }
            .font(.subheadline)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .foregroundStyle(narrows ? Color.white : Color.primary)
            .background(narrows ? Color.accentColor : Color.secondary.opacity(0.14), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// A socket in full: its protocol and state, its addresses, and what holds
/// it, to select from.
private struct SocketRow: View {
    let socket: HostSocket

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                StateTag(socket.protocol == .tcp ? "TCP" : "UDP", .secondary)
                StateTag(Describe.socketState(socket), color)
                Spacer(minLength: 0)
                Text(verbatim: Describe.socketRole(socket.role))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 3) {
                field(String(localized: "本地"), socket.local, address: true)
                // What listens has no peer to speak of.
                if socket.role != .listening {
                    field(String(localized: "远端"), socket.peer, address: true)
                }
                field(
                    String(localized: "进程"),
                    [Describe.socketProcesses(socket) ?? "—", socket.user].compactMap(\.self)
                        .joined(separator: " · "),
                    address: false)
            }
        }
        .padding(.vertical, 2)
    }

    private func field(_ label: String, _ value: String, address: Bool) -> some View {
        GridRow {
            Text(verbatim: label)
                .foregroundStyle(.secondary)
            Text(verbatim: value)
                .font(address ? .system(.footnote, design: .monospaced) : .footnote)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.footnote)
    }

    private var color: Color {
        switch socket.state {
        case .listen: .green
        case .established: .accentColor
        case .closeWait: .orange
        default: .secondary
        }
    }
}
