import ShellRSCore
import SwiftUI
import UIKit

/// 进程管理 beside a terminal or over it, as the desktop's right sidebar has
/// it: the host's processes by memory or CPU; a tap opens one's details, to
/// end it from.
struct ProcessesPane: View {
    @Bindable var processes: ProcessesModel
    let session: TerminalSession
    let close: () -> Void
    @State private var searching = false
    @State private var opened: Opened?

    private struct Opened: Identifiable {
        let details: ProcessDetails
        var id: UInt32 { details.process.pid }
    }

    var body: some View {
        ToolPage(
            title: SideTool.processes.title, subtitle: summary,
            notice: opened == nil ? $processes.notice : .constant(nil), close: close
        ) {
            if processes.read != nil {
                SearchButton(searching: $searching, query: $processes.query)
            }
            RefreshButton(reading: processes.reading, action: processes.refresh)
        } content: {
            ToolContent(
                read: processes.read, unread: processes.unread, icon: SideTool.processes.icon, words: Self.words
            ) { read in
                if searching {
                    ToolSearchField(prompt: String(localized: "搜索进程名称、PID 或用户"), query: $processes.query)
                }
                if read.truncated {
                    ToolRemark(
                        text: String(localized: "进程太多，只列出了前 \(Int(statusProcessLimit())) 个。"), color: .orange)
                }
                list
            }
        }
        .whileConnected(session, away: processes.notConnected, watch: processes.watch)
        .sheet(item: $opened) { ProcessDetailsView(processes: processes, first: $0.details) }
        .problemAlert(opened == nil ? $processes.problem : .constant(nil))
    }

    private var summary: String? {
        processes.read.map {
            String(localized: "共 \($0.processes.count) 个进程 · 每 \(Int(ProcessesModel.interval.components.seconds)) 秒刷新")
        }
    }

    private var list: some View {
        let shown = processes.shown
        return List {
            Section {
                if shown.isEmpty {
                    ToolNote(
                        text: processes.query.isEmpty
                            ? String(localized: "没有进程") : String(localized: "没有符合条件的进程"))
                }
                ForEach(shown, id: \.pid) { process in
                    Button {
                        opened = processes.details(process.pid).map(Opened.init)
                    } label: {
                        ProcessRow(
                            name: process.name,
                            details: ["PID \(process.pid)", process.user ?? "—", Describe.processState(process.state)]
                                .joined(separator: " · "),
                            cpu: process.cpu, memory: process.memory, order: processes.order
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                }
            } header: {
                ProcessHeadings(order: $processes.order)
            }
        }
        .listStyle(.plain)
        .id(processes.order)
    }

    static func words(_ problem: ToolProblem) -> String {
        switch problem {
        case .notConnected: String(localized: "终端没有连接。连接后这里显示主机的进程。")
        case .unsupported(let system?): String(localized: "暂不支持管理 \(system) 的进程，目前只支持 Linux 主机。")
        case .missing, .unsupported(nil): String(localized: "暂不支持管理这台主机的进程，目前只支持 Linux 主机。")
        case .failed(let why): why
        }
    }
}

/// A process in full, its command line, and ending it.
private struct ProcessDetailsView: View {
    @Bindable var processes: ProcessesModel
    /// As it was when opened.
    let first: ProcessDetails
    @Environment(\.dismiss) private var dismiss
    @State private var latest: ProcessDetails?
    @State private var command: Result<String, Unread>?
    @State private var asked: Asked?

    var body: some View {
        let details = latest ?? first
        let process = details.process
        DetailsSheet(
            title: process.name, subtitle: "PID \(process.pid) · \(process.user ?? "—")",
            notice: $processes.notice, problem: $processes.problem
        ) {
        } commands: {
            EndProcessButtons(pid: process.pid, name: process.name, user: process.user, asked: $asked) { force in
                processes.end(process, force: force) { dismiss() }
            }
        } content: {
            List {
                Section {
                    CommandLine(command: command, notice: $processes.notice)
                } header: {
                    Text("完整命令")
                }
                Section {
                    fields(details)
                } header: {
                    Text("进程信息")
                }
            }
        }
        .task { command = await processes.commandLine(process.pid) }
        // As each reading has it, and as it last was once it is gone.
        .onChange(of: processes.read) {
            if let now = processes.details(process.pid), now.started == first.started {
                latest = now
            }
        }
        .asks($asked)
    }

    @ViewBuilder
    private func fields(_ details: ProcessDetails) -> some View {
        let process = details.process
        let none = String(localized: "无")
        DetailField(
            String(localized: "父进程"),
            details.parent.map { parent in
                details.parentName.map { "\($0) (\(parent))" } ?? "PID \(parent)"
            } ?? none)
        DetailField(
            String(localized: "process.field.state", defaultValue: "状态"),
            "\(Describe.processState(process.state)) (\(details.letters))")
        DetailField(
            String(localized: "启动时间"),
            Date(timeIntervalSince1970: TimeInterval(details.started)).formatted(date: .abbreviated, time: .standard))
        DetailField(String(localized: "process.field.running", defaultValue: "运行时长"), StatusFormat.span(details.runningSeconds))
        DetailField(String(localized: "CPU 使用率"), process.cpu.map(StatusFormat.percent) ?? "—")
        DetailField(String(localized: "累计 CPU 时间"), StatusFormat.span(details.cpuSeconds))
        DetailField(
            String(localized: "常驻内存"),
            "\(StatusFormat.bytes(process.memory)) (\(StatusFormat.percent(process.memoryPercent)))")
        DetailField(String(localized: "虚拟内存"), StatusFormat.bytes(details.virtualMemory))
        DetailField(String(localized: "线程"), String(details.threads))
        DetailField(String(localized: "process.field.terminal", defaultValue: "终端"), details.terminal ?? none)
        DetailField(String(localized: "优先级"), String(details.priority))
        DetailField("Nice", String(details.nice))
        DetailField(String(localized: "直接子进程"), String(details.children))
        DetailField(String(localized: "全部后代进程"), String(details.descendants))
    }
}

/// A process's whole command line, with a button to copy it; or why there
/// is none.
private struct CommandLine: View {
    let command: Result<String, Unread>?
    @Binding var notice: String?

    var body: some View {
        switch command {
        case nil:
            ProgressView()
        case .success(let line):
            Printed(text: line)
            Button("复制命令", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = line
                notice = String(localized: "已复制")
            }
        case .failure(let why):
            Text(verbatim: why.words)
                .foregroundStyle(.secondary)
        }
    }
}
