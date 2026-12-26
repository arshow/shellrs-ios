import Foundation
import Observation
import ShellRSCore

/// 进程管理 beside a terminal: its host's processes with their memory and
/// CPU, as the desktop's right sidebar has them, read on a channel of the
/// terminal's own connection every 15 seconds while the tool shows
/// (`watch`). As Android's `ProcessesModel`.
@MainActor
@Observable
final class ProcessesModel {
    struct Read: Equatable {
        let processes: [HostProcess]
        /// Whether the host had more than were listed.
        let truncated: Bool
    }

    /// The host's processes as last read.
    private(set) var read: Read?
    /// Why the last reading gave none.
    private(set) var unread: ToolProblem?
    private(set) var reading = false
    var order = ProcessOrder.memory
    /// What the search box holds: in a process's name, PID or user, in any
    /// case.
    var query = ""
    /// What a command could not do, until the user has seen it.
    var problem: String?
    /// What a command did, until said.
    var notice: String?

    @ObservationIgnored private let exec: HostExec
    /// Seconds since 1970: the processes' starts are dated by it.
    @ObservationIgnored private let now: () -> Int64
    /// One for each connection: a share of the CPU needs the reading before,
    /// of the same machine.
    @ObservationIgnored private var reader = ProcessReader()
    @ObservationIgnored private let pause = Pause()

    static let interval: Duration = .seconds(15)
    private static let secondReading: Duration = .seconds(2)

    init(exec: @escaping HostExec, now: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970) }) {
        self.exec = exec
        self.now = now
    }

    /// The terminal connected again, maybe to another machine.
    func terminalConnected() {
        reader = ProcessReader()
        unread = nil
    }

    func notConnected() {
        unread = .notConnected
    }

    /// Reads the processes now and every 15 seconds, until cancelled: while
    /// the tool shows.
    func watch() async {
        pause.reset()
        defer { reading = false }
        while !Task.isCancelled {
            reading = true
            let next = await readOnce()
            reading = false
            _ = await pause.wait(next)
        }
    }

    /// Reads now, not at the next turn.
    func refresh() {
        pause.end()
    }

    /// One reading, and how long until the next.
    private func readOnce() async -> Duration {
        let reader = reader
        let parsed: Result<ProcessReading, Error>
        do {
            let output = try await exec(processesCommand())
            let at = now()
            parsed = .success(await Task.detached { reader.read(output: output, now: at) }.value)
        } catch {
            parsed = .failure(error)
        }
        // Another connection's, or nobody looks any more.
        guard !Task.isCancelled, reader === self.reader else { return .zero }
        switch parsed {
        case .success(.processes(let processes, let truncated)):
            read = Read(processes: processes, truncated: truncated)
            unread = nil
            // The second comes sooner: a share of the CPU needs two.
            return processes.contains { $0.cpu != nil } ? Self.interval : Self.secondReading
        case .success(.unsupported(let system)):
            unread = .unsupported(system)
        case .failure(let error):
            unread = ToolProblem(error)
        }
        return Self.interval
    }

    /// The processes the search finds, the most of `order`'s first.
    var shown: [HostProcess] {
        let query = query.trimmingCharacters(in: .whitespaces)
        let found = (read?.processes ?? []).filter {
            query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)
                || String($0.pid).contains(query)
                || $0.user?.localizedCaseInsensitiveContains(query) == true
        }
        // A share of the CPU not known yet goes below every known one.
        return switch order {
        case .cpu: found.sorted { ($0.cpu ?? -1, $0.memory) > ($1.cpu ?? -1, $1.memory) }
        case .memory: found.sorted { ($0.memory, $0.cpu ?? -1) > ($1.memory, $1.cpu ?? -1) }
        }
    }

    /// More of a process of the last reading; none once it is gone.
    func details(_ pid: UInt32) -> ProcessDetails? {
        reader.details(pid: pid)
    }

    /// The process's whole command line, or in words why there is none.
    func commandLine(_ pid: UInt32) async -> Result<String, Unread> {
        await askHost(exec, commandLineCommand(pid: pid), unreadable: "") { output throws(Unread) in
            guard let line = parseCommandLine(output: output) else {
                throw Unread(words: String(localized: "没有命令行：进程已经退出，或是僵尸进程"))
            }
            return line
        }
    }

    /// Sends `process` SIGTERM, or SIGKILL with `force`; `done` once it was
    /// sent.
    func end(_ process: HostProcess, force: Bool, done: @escaping () -> Void = {}) {
        Task {
            switch await endProcess(exec, pid: process.pid, name: process.name, force: force) {
            case .success(let said):
                notice = said
                done()
            case .failure(let why):
                problem = why.words
            }
            // One just told to end takes a moment to go.
            pause.end(after: .seconds(1))
        }
    }
}
