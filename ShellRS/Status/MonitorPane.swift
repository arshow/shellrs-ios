import SwiftUI

/// 系统监控 beside a terminal or over it, as the desktop's right sidebar has
/// it: the sections of 状态's detail page, read on the terminal's own
/// connection.
struct MonitorPane: View {
    let monitor: TerminalMonitor
    let session: TerminalSession
    let close: () -> Void

    var body: some View {
        ToolPage(
            title: SideTool.monitor.title, subtitle: monitor.system?.os, notice: .constant(nil), close: close
        ) {
        } content: {
            ToolContent(
                read: monitor.snapshot, unread: monitor.unread, icon: SideTool.monitor.icon, words: Self.words
            ) { snapshot in
                List {
                    HostStatusSections(monitor: monitor, snapshot: snapshot)
                }
            }
        }
        .whileConnected(session, away: monitor.notConnected, watch: monitor.watch)
    }

    static func words(_ problem: ToolProblem) -> String {
        switch problem {
        case .notConnected: String(localized: "终端没有连接。连接后这里显示主机的 CPU、内存、网络和磁盘。")
        case .missing: Describe.unsupportedSystem(nil)
        case .unsupported(let system): Describe.unsupportedSystem(system)
        case .failed(let why): why
        }
    }
}
