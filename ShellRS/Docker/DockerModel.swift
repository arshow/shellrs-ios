import Foundation
import Observation
import ShellRSCore

/// The tabs over the lists, in the desktop's order.
enum DockerTab: CaseIterable, Hashable {
    case containers
    case volumes
    case images
    case networks
}

/// What a command starts, stops or restarts: a container, or a compose
/// project's all at once.
struct Containers: Equatable {
    let name: String
    let ids: [String]
    let project: Bool

    init(_ container: DockerContainer) {
        name = container.name
        ids = [container.id]
        project = false
    }

    init(_ project: DockerProject) {
        name = project.name
        ids = project.containers.map(\.id)
        self.project = true
    }
}

/// Something to remove, by what Docker knows it by.
struct DockerRemoval: Equatable {
    let object: DockerObject
    let id: String
    let name: String
}

/// Docker beside a terminal: its host's containers by compose project,
/// volumes, images and networks, as the desktop's right sidebar has them,
/// read on a channel of the terminal's own connection when the tool shows,
/// on 刷新 and after a command. `execWithin` waits as many seconds as it is
/// told: a container has ten to stop by itself. As Android's `DockerModel`.
@MainActor
@Observable
final class DockerModel {
    struct Read: Equatable {
        let version: String?
        let compose: String?
        let projects: [DockerProject]
        let standalone: [DockerContainer]
        let volumes: [DockerItem]
        let images: [DockerItem]
        let networks: [DockerItem]

        var containers: [DockerContainer] {
            projects.flatMap(\.containers) + standalone
        }
    }

    /// What the host has, as last read.
    private(set) var read: Read?
    /// Why the last reading gave nothing.
    private(set) var unread: ToolProblem?
    private(set) var reading = false
    var tab = DockerTab.containers
    /// The projects folded or unfolded by hand, by name.
    private var unfolded: [String: Bool] = [:]
    /// The name of what a command is running on.
    private(set) var busy: String?
    /// What a command could not do, until the user has seen it.
    var problem: String?
    /// What a command did, until said.
    var notice: String?

    @ObservationIgnored private let exec: HostExec
    @ObservationIgnored private let execWithin: @MainActor (String, UInt32) async throws -> Data
    @ObservationIgnored private var job: Task<Void, Never>?

    init(exec: @escaping HostExec, execWithin: @escaping @MainActor (String, UInt32) async throws -> Data) {
        self.exec = exec
        self.execWithin = execWithin
    }

    func refresh() {
        job?.cancel()
        reading = true
        if unread == .notConnected {
            unread = nil
        }
        job = Task {
            let parsed: Result<DockerReading, Error>
            do {
                let output = try await exec(dockerCommand())
                parsed = .success(await Task.detached { parseDocker(output: output) }.value)
            } catch {
                parsed = .failure(error)
            }
            guard !Task.isCancelled else { return }
            reading = false
            switch parsed {
            case .success(
                .engine(
                    let version, let compose, let projects, let standalone, let volumes, let images, let networks)):
                read = Read(
                    version: version, compose: compose, projects: projects, standalone: standalone,
                    volumes: volumes, images: images, networks: networks)
                unread = nil
            case .success(.unreachable(let why)):
                unread = .failed(String(localized: "无法读取 Docker：\(Describe.docker(why))"))
            case .success(.missing):
                unread = .missing
            case .success(.unsupported):
                unread = .unsupported(nil)
            case .failure(let error):
                unread = ToolProblem(error)
            }
        }
    }

    /// 「Docker 26.0.0 · Compose 2.25.0」.
    var summary: String? {
        read.map { read in
            [read.version.map { "Docker \($0)" }, read.compose.map { "Compose \($0)" }]
                .compactMap(\.self).joined(separator: " · ")
        }
    }

    func count(_ tab: DockerTab) -> Int {
        guard let read else { return 0 }
        return switch tab {
        case .containers: read.containers.count
        case .volumes: read.volumes.count
        case .images: read.images.count
        case .networks: read.networks.count
        }
    }

    func isUnfolded(_ project: DockerProject) -> Bool {
        unfolded[project.name] ?? project.unfoldedAtFirst
    }

    func toggle(_ project: DockerProject) {
        unfolded[project.name] = !isUnfolded(project)
    }

    /// The container of the last reading, as it is now; none once it is gone.
    func container(_ id: String) -> DockerContainer? {
        read?.containers.first { $0.id == id }
    }

    /// The volume, image or network of the last reading, as it is now; none
    /// once it is gone.
    func item(_ object: DockerObject, _ id: String) -> DockerItem? {
        read.flatMap { read in
            (read.volumes + read.images + read.networks).first { $0.object == object && $0.id == id }
        }
    }

    /// Runs `command` on `containers`, and reads the lists again; `done`
    /// once it ran, whether it did it or not.
    func control(_ containers: Containers, _ command: ContainerCommand, done: @escaping () -> Void = {}) {
        run(
            dockerControlCommand(ids: containers.ids, command: command), containers: containers.ids.count,
            name: containers.name, did: Self.did(containers, command),
            failed: { Self.failed(containers, command, $0) }
        ) { _ in done() }
    }

    /// Removes it, and reads the lists again; `removed` once it is gone.
    func remove(_ removal: DockerRemoval, removed: @escaping () -> Void = {}) {
        run(
            dockerRemoveCommand(object: removal.object, id: removal.id), containers: 0, name: removal.name,
            did: Self.did(removal), failed: { Self.failed(removal, $0) }
        ) { if $0 { removed() } }
    }

    /// One command at a time, on that many `containers`; `then` with whether
    /// it did it.
    private func run(
        _ script: String?, containers: Int, name: String, did: String,
        failed: @escaping (String) -> String, then: @escaping (Bool) -> Void
    ) {
        guard let script, busy == nil else { return }
        busy = name
        Task {
            var wrong: String?
            do {
                let patience = dockerPatienceSeconds(containers: UInt32(containers))
                wrong = dockerRefusal(output: try await execWithin(script, patience))
                    .map { failed(Describe.docker($0)) }
            } catch {
                // Given up waiting for: it runs on, and did not fail.
                wrong =
                    Self.isTimeout(error)
                    ? String(localized: "还没有等到“\(name)”的结果，操作可能仍在进行，请稍后刷新查看。")
                    : failed(Describe.ssh(error))
            }
            busy = nil
            if let wrong {
                problem = wrong
            } else {
                notice = did
            }
            then(wrong == nil)
            refresh()
        }
    }

    /// Whether a command had not ended in the time it was given.
    private static func isTimeout(_ error: Error) -> Bool {
        guard case SshError.Failed(let failure) = error else { return false }
        return failure.links.contains { $0 == .channel(error: .execTimeout) }
    }

    /// A container, a volume, an image or a network in full, or why it could
    /// not be read; `usedBy` as its item has it.
    func details(
        _ object: DockerObject, _ id: String, usedBy: [String] = []
    ) async -> Result<[DockerDetails], Unread> {
        let gone = Self.gone(object)
        return await askHost(exec, dockerInspectCommand(object: object, id: id), unreadable: gone) {
            output throws(Unread) in
            guard let details = parseDockerDetails(object: object, output: output, usedBy: usedBy) else {
                throw Unread(words: gone)
            }
            return details
        }
    }

    /// The last of a container's output, the newest last, or why there is
    /// none.
    func logs(_ id: String) async -> Result<String, Unread> {
        await askHost(exec, dockerLogsCommand(id: id), unreadable: Self.gone(.container)) {
            output throws(Unread) in
            let text = String(decoding: output, as: UTF8.self).trimmingTrailingBlank
            guard !text.isEmpty else { throw Unread(words: String(localized: "没有输出")) }
            return text
        }
    }
}

// MARK: Words

extension DockerModel {
    /// What to ask before `command`: stopping and restarting take something
    /// away, if only for a moment; starting asks nothing.
    static func question(
        _ containers: Containers, _ command: ContainerCommand
    ) -> (title: String, message: String)? {
        let name = containers.name
        return switch (command, containers.project) {
        case (.start, _): nil
        case (.stop, false):
            (String(localized: "停止容器“\(name)”？"), String(localized: "停止后它提供的服务就不可用了，直到再次启动。"))
        case (.stop, true):
            (
                String(localized: "停止项目“\(name)”？"),
                String(localized: "docker.project.stop.message", defaultValue: "停止后它提供的服务就不可用了，直到再次启动。")
            )
        case (.restart, false):
            (String(localized: "重启容器“\(name)”？"), String(localized: "会先停止再启动，中间短暂不可用。"))
        case (.restart, true):
            (
                String(localized: "重启项目“\(name)”？"),
                String(localized: "docker.project.restart.message", defaultValue: "会先停止再启动，中间短暂不可用。")
            )
        }
    }

    /// What to ask before something is removed.
    static func question(_ removal: DockerRemoval) -> (title: String, message: String) {
        let name = removal.name
        return switch removal.object {
        case .container:
            (String(localized: "删除容器“\(name)”？"), String(localized: "容器和它里面没有存进卷的数据会一起删除，不能恢复。"))
        case .image:
            (String(localized: "删除镜像“\(name)”？"), String(localized: "删除后再要用它，需要重新拉取或构建。"))
        case .volume:
            (String(localized: "删除卷“\(name)”？"), String(localized: "卷里的数据会一起删除，不能恢复。"))
        case .network:
            (String(localized: "删除网络“\(name)”？"), String(localized: "删除后再要用它，需要重新创建。"))
        }
    }

    private static func did(_ containers: Containers, _ command: ContainerCommand) -> String {
        let name = containers.name
        return switch (command, containers.project) {
        case (.start, false): String(localized: "容器“\(name)”已启动")
        case (.stop, false): String(localized: "容器“\(name)”已停止")
        case (.restart, false): String(localized: "容器“\(name)”已重启")
        case (.start, true): String(localized: "项目“\(name)”已启动")
        case (.stop, true): String(localized: "项目“\(name)”已停止")
        case (.restart, true): String(localized: "项目“\(name)”已重启")
        }
    }

    private static func failed(_ containers: Containers, _ command: ContainerCommand, _ why: String) -> String {
        let name = containers.name
        return switch (command, containers.project) {
        case (.start, false): String(localized: "无法启动容器“\(name)”：\(why)")
        case (.stop, false): String(localized: "无法停止容器“\(name)”：\(why)")
        case (.restart, false): String(localized: "无法重启容器“\(name)”：\(why)")
        case (.start, true): String(localized: "无法启动项目“\(name)”：\(why)")
        case (.stop, true): String(localized: "无法停止项目“\(name)”：\(why)")
        case (.restart, true): String(localized: "无法重启项目“\(name)”：\(why)")
        }
    }

    private static func did(_ removal: DockerRemoval) -> String {
        let name = removal.name
        return switch removal.object {
        case .container: String(localized: "容器“\(name)”已删除")
        case .image: String(localized: "镜像“\(name)”已删除")
        case .volume: String(localized: "卷“\(name)”已删除")
        case .network: String(localized: "网络“\(name)”已删除")
        }
    }

    private static func failed(_ removal: DockerRemoval, _ why: String) -> String {
        let name = removal.name
        return switch removal.object {
        case .container: String(localized: "无法删除容器“\(name)”：\(why)")
        case .image: String(localized: "无法删除镜像“\(name)”：\(why)")
        case .volume: String(localized: "无法删除卷“\(name)”：\(why)")
        case .network: String(localized: "无法删除网络“\(name)”：\(why)")
        }
    }

    private static func gone(_ object: DockerObject) -> String {
        switch object {
        case .container: String(localized: "读不到这个容器：它可能已经被删除")
        case .image: String(localized: "读不到这个镜像：它可能已经被删除")
        case .volume: String(localized: "读不到这个卷：它可能已经被删除")
        case .network: String(localized: "读不到这个网络：它可能已经被删除")
        }
    }
}
