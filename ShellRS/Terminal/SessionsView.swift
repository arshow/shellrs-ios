import ShellRSCore
import SwiftUI

/// 终端, a narrow window's tab: the list in a stack of its own.
struct SessionsView: View {
    var body: some View {
        NavigationStack {
            SessionList()
        }
    }
}

/// The terminals open: tap one to show it, swipe or hold it to close it.
/// Its container gives it the navigation bar.
struct SessionList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List {
            ForEach(model.sessions) { session in
                Button {
                    model.show(session)
                } label: {
                    SessionRow(session: session)
                }
                .tint(.primary)
                .swipeActions {
                    Button(session.isClosed ? "关闭" : "断开连接", role: .destructive) {
                        model.close(session)
                    }
                }
                .contextMenu {
                    TerminalActions(session: session)
                }
            }
            if !model.sessions.isEmpty {
                AdSection(placement: .sessions)
            }
        }
        .overlay {
            if model.sessions.isEmpty {
                VStack(spacing: 0) {
                    ContentUnavailableView(
                        "没有打开的终端", systemImage: "terminal",
                        description: Text("在「主机」里点一台主机连接。"))
                    // Over the plain background of an empty list.
                    AdCard(placement: .sessions, fill: Color(.secondarySystemBackground))
                        .padding()
                }
            }
        }
        .loadsAd(.sessions)
        .navigationTitle("终端")
    }
}

/// A terminal in the list: its host's mark, colored while it is online and
/// gray otherwise, as the desktop's tabs show it, and a key while its login
/// waits for an answer.
private struct SessionRow: View {
    @Environment(AppModel.self) private var model
    let session: TerminalSession

    var body: some View {
        HStack(spacing: 12) {
            // The system is learned once connected, after the terminal took
            // its copy of the host.
            HostMark(
                host: session.host, os: model.hosts.host(session.host.id)?.os,
                dimmed: session.state != .connected)
            VStack(alignment: .leading, spacing: 2) {
                Text(session.host.title)
                    .lineLimit(1)
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if session.prompt != nil {
                Spacer(minLength: 8)
                Image(systemName: "key.fill")
                    .foregroundStyle(.orange)
                    .accessibilityLabel(Text("等待输入"))
            }
        }
        .padding(.vertical, 2)
    }

    private var status: String {
        switch session.state {
        case .connecting:
            String(localized: "正在连接…")
        case .connected:
            session.latency.map { String(localized: "已连接 · \(String($0)) ms") }
                ?? String(localized: "已连接")
        case .closed(let reason):
            reason ?? String(localized: "已断开连接")
        }
    }
}
