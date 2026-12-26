import Foundation
import Observation
import ShellRSCore

/// The tabs over the services.
enum ServiceFilter: CaseIterable, Hashable {
    case all
    case running
    case stopped
    case failed

    func letsThrough(_ service: HostService) -> Bool {
        switch self {
        case .all: true
        case .running: service.kind == .running
        case .stopped: service.kind == .stopped
        case .failed: service.kind == .failed
        }
    }
}

/// 系统服务 beside a terminal: its host's systemd services, as the desktop's
/// right sidebar has them, read on a channel of the terminal's own
/// connection when the tool shows, on 刷新 and after a command: they change
/// seldom, and a reading starts a handful of `systemctl`s. As Android's
/// `ServicesModel`.
@MainActor
@Observable
final class ServicesModel {
    struct Read: Equatable {
        /// systemd's version.
        let version: String?
        /// How the machine as a whole is doing.
        let state: String?
        let services: [HostService]
    }

    /// The host's services as last read.
    private(set) var read: Read?
    /// Why the last reading gave none.
    private(set) var unread: ToolProblem?
    private(set) var reading = false
    var filter = ServiceFilter.all
    /// What the search box holds: in a service's name or description, in
    /// any case.
    var query = ""
    /// The service a command is running on, by name.
    private(set) var busy: String?
    /// What a command could not do, until the user has seen it.
    var problem: String?
    /// What a command did, until said.
    var notice: String?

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
            let parsed: Result<ServiceReading, Error>
            do {
                let output = try await exec(servicesCommand())
                parsed = .success(await Task.detached { parseServices(output: output) }.value)
            } catch {
                parsed = .failure(error)
            }
            guard !Task.isCancelled else { return }
            reading = false
            switch parsed {
            case .success(.services(let version, let state, let services)):
                read = Read(version: version, state: state, services: services)
                unread = nil
            case .success(.unsupported(let system)):
                unread = .unsupported(system)
            case .failure(let error):
                unread = ToolProblem(error)
            }
        }
    }

    /// 「systemd 249 · 降级运行」.
    var summary: String? {
        read.map { [$0.version, $0.state.map(Describe.systemState)].compactMap(\.self).joined(separator: " · ") }
    }

    /// Whether some unit failed, so the machine is not quite well.
    var degraded: Bool {
        read?.state == "degraded"
    }

    private var found: [HostService] {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard let services = read?.services, !query.isEmpty else { return read?.services ?? [] }
        return services.filter {
            $0.name.localizedCaseInsensitiveContains(query)
                || $0.description.localizedCaseInsensitiveContains(query)
        }
    }

    /// How many services the search finds under `filter`.
    func count(_ filter: ServiceFilter) -> Int {
        found.count(where: filter.letsThrough)
    }

    struct Group: Identifiable, Equatable {
        /// The administrator's own.
        let custom: Bool
        let services: [HostService]
        var id: Bool { custom }
    }

    /// The services under the tab and the search: the administrator's own
    /// first, then the rest, each only if there are any.
    var shown: [Group] {
        let found = found.filter(filter.letsThrough)
        return [true, false].map { custom in
            Group(custom: custom, services: found.filter { $0.custom == custom })
        }.filter { !$0.services.isEmpty }
    }

    /// Runs `command` on `service`, and reads the services again; `done`
    /// once it ran, whether it did it or not.
    func control(_ service: HostService, _ command: ServiceCommand, done: @escaping () -> Void = {}) {
        guard busy == nil, let script = serviceControlCommand(name: service.name, command: command) else {
            return
        }
        busy = service.name
        Task {
            let why: String?
            do {
                why = serviceRefusal(output: try await exec(script)).map(Describe.service)
            } catch {
                why = Describe.ssh(error)
            }
            busy = nil
            if let why {
                problem = Self.failed(command, service.name, why)
            } else {
                notice = Self.done(command, service.name)
            }
            done()
            refresh()
        }
    }

    /// `service`'s state in full, or why it could not be read.
    func status(_ service: HostService) async -> Result<ServiceStatus, Unread> {
        let unreadable = String(localized: "读不到这个服务的状态")
        return await askHost(exec, serviceStatusCommand(name: service.name), unreadable: unreadable) {
            output throws(Unread) in
            guard let status = parseServiceStatus(service: service, output: output) else {
                throw Unread(words: unreadable)
            }
            return status
        }
    }

    /// The last of `service`'s journal, the newest last, or why there is
    /// none.
    func journal(_ service: HostService) async -> Result<String, Unread> {
        await askHost(
            exec, serviceLogCommand(name: service.name), unreadable: String(localized: "读不到这个服务的状态")
        ) { output throws(Unread) in
            let text = String(decoding: output, as: UTF8.self).trimmingTrailingBlank
            guard !text.isEmpty else { throw Unread(words: String(localized: "没有日志")) }
            return text
        }
    }

    /// What to ask before `command` on `service`: stopping and restarting
    /// take something away, if only for a moment; the rest ask nothing.
    static func question(_ service: HostService, _ command: ServiceCommand) -> (title: String, message: String)? {
        switch command {
        case .stop:
            let ssh = ["ssh.service", "sshd.service"].contains(service.name)
            return (
                String(localized: "停止服务“\(service.name)”？"),
                ssh
                    ? String(localized: "这是 SSH 服务：停止后新的连接都连不上这台主机，直到它再次启动。")
                    : String(localized: "停止后它提供的功能就不可用了，直到再次启动。")
            )
        case .restart:
            return (
                String(localized: "重启服务“\(service.name)”？"),
                String(localized: "服务会先停止再启动，中间短暂不可用。")
            )
        case .start, .enable, .disable:
            return nil
        }
    }

    private static func done(_ command: ServiceCommand, _ name: String) -> String {
        switch command {
        case .start: String(localized: "\(name) 已启动")
        case .stop: String(localized: "\(name) 已停止")
        case .restart: String(localized: "\(name) 已重启")
        case .enable: String(localized: "\(name) 已设为开机启动")
        case .disable: String(localized: "\(name) 已取消开机启动")
        }
    }

    private static func failed(_ command: ServiceCommand, _ name: String, _ why: String) -> String {
        switch command {
        case .start: String(localized: "无法启动 \(name)：\(why)")
        case .stop: String(localized: "无法停止 \(name)：\(why)")
        case .restart: String(localized: "无法重启 \(name)：\(why)")
        case .enable: String(localized: "无法启用开机启动 \(name)：\(why)")
        case .disable: String(localized: "无法禁用开机启动 \(name)：\(why)")
        }
    }
}

extension String {
    /// Without the blank lines and spaces a program ends with.
    var trimmingTrailingBlank: String {
        String(self[..<(lastIndex { !$0.isWhitespace }.map(index(after:)) ?? startIndex)])
    }
}
