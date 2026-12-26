import ShellRSCore
import SwiftUI
import UIKit

/// 系统服务 beside a terminal or over it, as the desktop's right sidebar has
/// it: the host's systemd services, the administrator's own first; a tap
/// opens one's state, journal and commands.
struct ServicesPane: View {
    @Bindable var services: ServicesModel
    let session: TerminalSession
    let close: () -> Void
    @State private var searching = false
    @State private var opened: Opened?
    @State private var asked: Asked?

    private struct Opened: Identifiable {
        let service: HostService
        var id: String { service.name }
    }

    var body: some View {
        ToolPage(
            title: SideTool.services.title, subtitle: services.summary,
            subtitleColor: services.degraded ? .orange : .secondary,
            notice: opened == nil ? $services.notice : .constant(nil), close: close
        ) {
            if services.read != nil {
                SearchButton(searching: $searching, query: $services.query)
            }
            RefreshButton(reading: services.reading, action: services.refresh)
        } content: {
            ToolContent(
                read: services.read, unread: services.unread, icon: SideTool.services.icon, words: Self.words
            ) { _ in
                if searching {
                    ToolSearchField(prompt: String(localized: "搜索服务名称或描述"), query: $services.query)
                }
                ToolTabs(tabs: ServiceFilter.allCases, selection: $services.filter) {
                    "\(Self.label($0)) \(services.count($0))"
                }
                list
            }
        }
        .task(id: session.state == .connected) { services.refresh() }
        .sheet(item: $opened) { ServiceDetails(services: services, listed: $0.service) }
        .asks($asked)
        .problemAlert(opened == nil ? $services.problem : .constant(nil))
    }

    private var list: some View {
        let shown = services.shown
        return List {
            if shown.isEmpty {
                ToolNote(
                    text: services.query.isEmpty ? String(localized: "没有服务") : String(localized: "没有符合条件的服务"))
            }
            ForEach(shown) { group in
                Section {
                    ForEach(group.services, id: \.name) { row($0) }
                } header: {
                    ToolHeading(
                        title: group.custom ? String(localized: "自定义服务") : String(localized: "系统服务"),
                        count: group.services.count)
                }
            }
        }
        .listStyle(.plain)
        // Another tab is another list, from its top.
        .id(services.filter)
    }

    /// A service: its name and what it is for, how it is doing, and starting
    /// or stopping it.
    private func row(_ service: HostService) -> some View {
        HStack(spacing: 4) {
            Button {
                opened = Opened(service: service)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: service.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(verbatim: Self.description(service))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        StateTag(Describe.serviceState(service.state), Self.color(service.state))
                        if let state = Describe.serviceFileState(service.fileState) {
                            StateTag(state, service.fileState.hasPrefix("enabled") ? .green : .secondary)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if services.busy == service.name {
                ProgressView()
                    .frame(width: 36, height: 36)
            } else {
                ForEach(service.commands, id: \.self) { command in
                    RowButton(title: Describe.serviceCommand(command), icon: command.icon) {
                        ask(services, service, command, $asked)
                    }
                    .disabled(services.busy != nil)
                }
            }
        }
    }

    static func words(_ problem: ToolProblem) -> String {
        switch problem {
        case .notConnected: String(localized: "终端没有连接。连接后这里显示主机的系统服务。")
        case .missing, .unsupported("Linux"): String(localized: "这台主机没有使用 systemd，暂不支持管理它的服务。")
        case .unsupported(let system?):
            String(localized: "暂不支持管理 \(system) 的服务，目前只支持使用 systemd 的 Linux 主机。")
        case .unsupported(nil): String(localized: "暂不支持管理这台主机的服务，目前只支持使用 systemd 的 Linux 主机。")
        case .failed(let why): why
        }
    }

    private static func label(_ filter: ServiceFilter) -> String {
        switch filter {
        case .all: String(localized: "全部")
        case .running: String(localized: "service.state.active", defaultValue: "运行中")
        case .stopped: String(localized: "service.state.inactive", defaultValue: "已停止")
        case .failed: String(localized: "失败")
        }
    }

    static func description(_ service: HostService) -> String {
        service.description.isEmpty ? String(localized: "无描述") : service.description
    }

    /// Green running, red failed, orange on its way up or down, the rest
    /// quiet.
    static func color(_ state: ServiceState) -> Color {
        switch state {
        case .active, .reloading: .green
        case .failed: .red
        case .activating, .deactivating: .orange
        case .inactive, .other: .secondary
        }
    }
}

/// Runs `command` on `service`, once agreed to if it takes something away.
@MainActor
private func ask(
    _ services: ServicesModel, _ service: HostService, _ command: ServiceCommand, _ asked: Binding<Asked?>,
    done: @escaping () -> Void = {}
) {
    let run = { services.control(service, command, done: done) }
    guard let question = ServicesModel.question(service, command) else {
        run()
        return
    }
    asked.wrappedValue = Asked(
        title: question.title, message: question.message, button: Describe.serviceCommand(command), run: run)
}

extension ServiceCommand {
    fileprivate var icon: String {
        switch self {
        case .start: "play.fill"
        case .stop: "stop.fill"
        case .restart: "arrow.clockwise"
        case .enable: "checkmark.circle"
        case .disable: "nosign"
        }
    }
}

/// A service's state in full and its journal, with what can be done to it.
private struct ServiceDetails: View {
    @Bindable var services: ServicesModel
    let listed: HostService
    @State private var journalShown = false
    /// Counts the commands run: both are read again after one.
    @State private var turn = 0
    @State private var status: Result<ServiceStatus, Unread>?
    @State private var journal: Result<String, Unread>?
    @State private var asked: Asked?

    private var service: HostService {
        (try? status?.get())?.service ?? listed
    }

    var body: some View {
        DetailsSheet(
            title: service.name, subtitle: ServicesPane.description(service), notice: $services.notice,
            problem: $services.problem
        ) {
            if journalShown, let text = try? journal?.get() {
                Button(String(localized: "service.copy_journal", defaultValue: "复制日志"), systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = text
                    services.notice = String(localized: "已复制")
                }
            }
        } commands: {
            ForEach(service.commands + [service.bootCommand].compactMap(\.self), id: \.self) { command in
                Button {
                    ask(services, service, command, $asked) { turn += 1 }
                } label: {
                    Label {
                        Text(verbatim: Describe.serviceCommand(command))
                    } icon: {
                        Image(systemName: command.icon)
                    }
                }
                .disabled(services.busy != nil)
            }
        } content: {
            VStack(spacing: 0) {
                Picker(String(), selection: $journalShown) {
                    Text("状态").tag(false)
                    Text(verbatim: String(localized: "service.journal", defaultValue: "日志")).tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal)
                .padding(.vertical, 8)
                if journalShown {
                    ReadDetails(read: journal) { PrintedLog(text: $0) }
                } else {
                    ReadDetails(read: status) { fields($0) }
                }
            }
        }
        .task(id: turn) { status = await services.status(listed) }
        .task(id: [turn, journalShown ? 1 : 0]) {
            if journalShown {
                journal = await services.journal(listed)
            }
        }
        .asks($asked)
    }

    private func fields(_ status: ServiceStatus) -> some View {
        let service = status.service
        return List {
            DetailField(String(localized: "加载状态"), Describe.serviceLoadState(status.load))
            DetailField(
                String(localized: "运行状态"),
                "\(Describe.serviceState(service.state)) / \(Describe.serviceSubState(status.sub))")
            DetailField(String(localized: "开机启动"), Describe.serviceFileState(service.fileState) ?? "—")
            DetailField(String(localized: "主进程 PID"), status.mainPid.map { String($0) } ?? "—")
            DetailField(String(localized: "内存"), status.memory.map(StatusFormat.bytes) ?? "—")
            DetailField(String(localized: "任务数"), status.tasks.map { String($0) } ?? "—")
            DetailField(String(localized: "重启次数"), status.restarts.map { String($0) } ?? "—")
            DetailField(String(localized: "退出状态"), status.exitStatus.map { String($0) } ?? "—")
            DetailField(String(localized: "启动时间"), status.started ?? "—")
            // When it last went down; while it runs, that is history.
            DetailField(String(localized: "停止时间"), service.kind == .running ? "—" : status.stopped ?? "—")
            DetailField(String(localized: "Unit 文件"), status.path ?? "—")
        }
    }
}
