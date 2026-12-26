import ShellRSCore
import SwiftUI
import UIKit

/// Docker beside a terminal or over it, as the desktop's right sidebar has
/// it: the host's containers by compose project, its volumes, images and
/// networks; a tap opens one in full, a container with its output.
struct DockerPane: View {
    @Bindable var docker: DockerModel
    let session: TerminalSession
    let close: () -> Void
    @State private var opened: Opened?
    @State private var asked: Asked?

    private enum Opened: Identifiable {
        case container(DockerContainer)
        case item(DockerItem)

        var id: String {
            switch self {
            case .container(let container): "container \(container.id)"
            case .item(let item): "\(item.object) \(item.id)"
            }
        }
    }

    var body: some View {
        ToolPage(
            title: SideTool.docker.title, subtitle: docker.summary,
            notice: opened == nil ? $docker.notice : .constant(nil), close: close
        ) {
            RefreshButton(reading: docker.reading, action: docker.refresh)
        } content: {
            ToolContent(
                read: docker.read, unread: docker.unread, icon: SideTool.docker.icon, words: Self.words
            ) { read in
                ToolTabs(tabs: DockerTab.allCases, selection: $docker.tab) {
                    "\(Self.label($0)) \(docker.count($0))"
                }
                list(read)
            }
        }
        .task(id: session.state == .connected) { docker.refresh() }
        .sheet(item: $opened) { opened in
            switch opened {
            case .container(let container): ContainerDetails(docker: docker, listed: container)
            case .item(let item): ItemDetails(docker: docker, listed: item)
            }
        }
        .asks($asked)
        .problemAlert(opened == nil ? $docker.problem : .constant(nil))
    }

    private func list(_ read: DockerModel.Read) -> some View {
        List {
            if docker.count(docker.tab) == 0 {
                ToolNote(text: Self.empty(docker.tab))
            }
            switch docker.tab {
            case .containers:
                ForEach(read.projects, id: \.name) { project in
                    self.project(project)
                    if docker.isUnfolded(project) {
                        ForEach(project.containers, id: \.id) { container($0).padding(.leading, 24) }
                    }
                }
                if !read.standalone.isEmpty {
                    Section {
                        ForEach(read.standalone, id: \.id) { container($0) }
                    } header: {
                        ToolHeading(title: String(localized: "独立容器"))
                    }
                }
            case .volumes: ForEach(read.volumes, id: \.id) { item($0) }
            case .images: ForEach(read.images, id: \.id) { item($0) }
            case .networks: ForEach(read.networks, id: \.id) { item($0) }
            }
        }
        .listStyle(.plain)
        // Another tab is another list, from its top.
        .id(docker.tab)
    }

    /// A compose project: how many of its containers run, all of them
    /// started or stopped at once; a tap shows them.
    private func project(_ project: DockerProject) -> some View {
        let running = Int(project.running)
        let total = project.containers.count
        return HStack(spacing: 4) {
            Button {
                withAnimation { docker.toggle(project) }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .rotationEffect(.degrees(docker.isUnfolded(project) ? 90 : 0))
                        .foregroundStyle(.secondary)
                    Dot(color: running == 0 ? .secondary : running == total ? .green : .orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: project.name)
                            .fontWeight(.medium)
                            .lineLimit(1)
                        Text("\(running)/\(total) 运行中")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let folder = project.workingDir {
                            Text(verbatim: folder)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            commands(Containers(project), up: running > 0)
        }
    }

    private func container(_ container: DockerContainer) -> some View {
        HStack(spacing: 4) {
            Button {
                opened = .container(container)
            } label: {
                HStack(spacing: 8) {
                    Dot(color: Self.color(container.state))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: container.name)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(
                            verbatim:
                                "\(Describe.containerState(container.state)) · \(container.ports.isEmpty ? container.image : container.ports)"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            commands(Containers(container), up: container.up)
        }
    }

    /// Stop while something in it is up, else start; and restart.
    @ViewBuilder
    private func commands(_ containers: Containers, up: Bool) -> some View {
        if docker.busy == containers.name {
            ProgressView()
                .frame(width: 72, height: 36)
        } else {
            ForEach(ContainerCommand.offered(up: up), id: \.self) { command in
                RowButton(title: Describe.containerCommand(command), icon: command.icon) {
                    ask(docker, containers, command, $asked)
                }
                .disabled(docker.busy != nil)
            }
        }
    }

    /// A volume, an image or a network, and removing it when nothing uses
    /// it.
    private func item(_ item: DockerItem) -> some View {
        let name = Describe.dockerItem(item)
        return HStack(spacing: 4) {
            Button {
                opened = .item(item)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(verbatim: item.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let usage = Describe.dockerUsage(item) {
                        StateTag(usage, item.usage == .unused || item.usage == .builtin ? .secondary : .green)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if docker.busy == name {
                ProgressView()
                    .frame(width: 36, height: 36)
            } else if item.usage == .unused {
                RowButton(title: String(localized: "删除"), icon: "trash", role: .destructive) {
                    ask(docker, DockerRemoval(item), $asked)
                }
                .disabled(docker.busy != nil)
            }
        }
    }

    static func words(_ problem: ToolProblem) -> String {
        switch problem {
        case .notConnected: String(localized: "终端没有连接。连接后这里显示主机上的容器。")
        case .missing: String(localized: "这台主机没有安装 Docker。")
        case .unsupported: String(localized: "暂不支持这台主机上的 Docker。")
        case .failed(let why): why
        }
    }

    private static func label(_ tab: DockerTab) -> String {
        switch tab {
        case .containers: String(localized: "容器")
        case .volumes: String(localized: "卷")
        case .images: String(localized: "镜像")
        case .networks: String(localized: "docker.networks", defaultValue: "网络")
        }
    }

    private static func empty(_ tab: DockerTab) -> String {
        switch tab {
        case .containers: String(localized: "没有容器")
        case .volumes: String(localized: "没有卷")
        case .images: String(localized: "没有镜像")
        case .networks: String(localized: "没有网络")
        }
    }

    /// Green up, orange on its way or paused, red dead, the rest quiet.
    private static func color(_ state: ContainerState) -> Color {
        switch state {
        case .running: .green
        case .paused, .restarting, .removing: .orange
        case .dead: .red
        case .created, .exited: .secondary
        }
    }
}

private struct Dot: View {
    let color: Color

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .accessibilityHidden(true)
    }
}

extension ContainerCommand {
    fileprivate static func offered(up: Bool) -> [Self] {
        [up ? .stop : .start, .restart]
    }

    fileprivate var icon: String {
        switch self {
        case .start: "play.fill"
        case .stop: "stop.fill"
        case .restart: "arrow.clockwise"
        }
    }
}

extension DockerRemoval {
    fileprivate init(_ item: DockerItem) {
        self.init(object: item.object, id: item.id, name: Describe.dockerItem(item))
    }
}

/// Runs `command` on `containers`, once agreed to if it takes something
/// away.
@MainActor
private func ask(
    _ docker: DockerModel, _ containers: Containers, _ command: ContainerCommand, _ asked: Binding<Asked?>,
    done: @escaping () -> Void = {}
) {
    let run = { docker.control(containers, command, done: done) }
    guard let question = DockerModel.question(containers, command) else {
        run()
        return
    }
    asked.wrappedValue = Asked(
        title: question.title, message: question.message, button: Describe.containerCommand(command), run: run)
}

/// Removes it, once agreed to.
@MainActor
private func ask(
    _ docker: DockerModel, _ removal: DockerRemoval, _ asked: Binding<Asked?>, removed: @escaping () -> Void = {}
) {
    let question = DockerModel.question(removal)
    asked.wrappedValue = Asked(
        title: question.title, message: question.message, button: String(localized: "删除")
    ) { docker.remove(removal, removed: removed) }
}

/// A container in full and its output, with what can be done to it.
private struct ContainerDetails: View {
    @Bindable var docker: DockerModel
    let listed: DockerContainer
    @Environment(\.dismiss) private var dismiss
    @State private var logsShown = false
    /// Counts the commands run: both are read again after one.
    @State private var turn = 0
    @State private var details: Result<[DockerDetails], Unread>?
    @State private var logs: Result<String, Unread>?
    @State private var asked: Asked?

    var body: some View {
        let container = docker.container(listed.id) ?? listed
        DetailsSheet(
            title: container.name, subtitle: "\(Describe.containerState(container.state)) · \(container.image)",
            notice: $docker.notice, problem: $docker.problem
        ) {
            if logsShown, let text = try? logs?.get() {
                Button("复制日志", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = text
                    docker.notice = String(localized: "已复制")
                }
            }
        } commands: {
            if docker.busy == container.name {
                ProgressView()
            }
            ForEach(ContainerCommand.offered(up: container.up), id: \.self) { command in
                Button {
                    ask(docker, Containers(container), command, $asked) { turn += 1 }
                } label: {
                    Label {
                        Text(verbatim: Describe.containerCommand(command))
                    } icon: {
                        Image(systemName: command.icon)
                    }
                }
                .disabled(docker.busy != nil)
            }
            // Docker removes a running container only by force.
            if !container.up {
                Button("删除", systemImage: "trash", role: .destructive) {
                    let removal = DockerRemoval(object: .container, id: container.id, name: container.name)
                    ask(docker, removal, $asked) { dismiss() }
                }
                .disabled(docker.busy != nil)
            }
        } content: {
            VStack(spacing: 0) {
                Picker(String(), selection: $logsShown) {
                    Text("详情").tag(false)
                    Text("日志").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal)
                .padding(.vertical, 8)
                if logsShown {
                    ReadDetails(read: logs) { PrintedLog(text: $0) }
                } else {
                    ReadDetails(read: details) { Sections(sections: $0) }
                }
            }
        }
        .task(id: turn) { details = await docker.details(.container, listed.id) }
        .task(id: [turn, logsShown ? 1 : 0]) {
            if logsShown {
                logs = await docker.logs(listed.id)
            }
        }
        .asks($asked)
    }
}

/// A volume, an image or a network in full, and removing it.
private struct ItemDetails: View {
    @Bindable var docker: DockerModel
    let listed: DockerItem
    @Environment(\.dismiss) private var dismiss
    @State private var details: Result<[DockerDetails], Unread>?
    @State private var asked: Asked?

    var body: some View {
        let item = docker.item(listed.object, listed.id) ?? listed
        let kept = Describe.dockerKept(item.usage)
        DetailsSheet(
            title: Describe.dockerItem(item), subtitle: "\(Describe.dockerObject(item.object)) · \(item.detail)",
            notice: $docker.notice, problem: $docker.problem
        ) {
        } commands: {
            Button("删除", systemImage: "trash", role: .destructive) {
                ask(docker, DockerRemoval(item), $asked) { dismiss() }
            }
            .disabled(kept != nil || docker.busy != nil)
            if let kept {
                Text(verbatim: kept)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } content: {
            ReadDetails(read: details) { Sections(sections: $0) }
        }
        .task(id: item) { details = await docker.details(item.object, item.id, usedBy: item.usedBy) }
        .asks($asked)
    }
}

private struct Sections: View {
    let sections: [DockerDetails]

    var body: some View {
        List {
            // By where they are: a kind of part comes once, but lines and
            // names may repeat.
            ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
                Section {
                    part(section.body)
                } header: {
                    Text(verbatim: Describe.dockerSection(section.section))
                }
            }
        }
    }

    @ViewBuilder
    private func part(_ part: DockerBody) -> some View {
        switch part {
        case .rows(let rows):
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                LongField(label: Describe.dockerLabel(row.label), value: Describe.dockerValue(row.value))
            }
            if rows.isEmpty { nothing }
        case .names(let names):
            ForEach(Array(names.enumerated()), id: \.offset) { _, name in
                Text(verbatim: name).textSelection(.enabled)
            }
            if names.isEmpty { nothing }
        case .lines(let lines):
            if lines.isEmpty { nothing } else { Printed(text: lines.joined(separator: "\n")) }
        }
    }

    private var nothing: some View {
        Text(verbatim: "—").foregroundStyle(.secondary)
    }
}

/// A field with its value under it: IDs, digests, paths and labels are
/// long, on both sides.
private struct LongField: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(verbatim: value)
                .font(.callout)
                .textSelection(.enabled)
        }
    }
}
