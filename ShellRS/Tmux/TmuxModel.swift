import Foundation
import Observation
import ShellRSCore

/// tmux beside a terminal: its host's sessions with the one the terminal is
/// in, as the desktop's right sidebar has them: those of the user the
/// terminal is now, another than the login after `sudo -i`. Read on a
/// channel of the terminal's own connection when the tool shows, on 刷新 and
/// after a command.
///
/// A terminal not in tmux is attached by typing the command into it
/// (`type`, which says why not): only the terminal can hold the session. In
/// one that is, what is typed goes to the program in the pane, so its tmux
/// client is told beside the shell. As Android's `TmuxModel`.
@MainActor
@Observable
final class TmuxModel {
    struct Read: Equatable {
        let version: String
        let sessions: [TmuxSession]
        /// The id of the session the terminal is in.
        let current: String?
        /// The terminal's own tmux client, while it is in one.
        let client: String?
        /// Whose sessions they are, when not the login's.
        let user: TmuxUser?
        let generation: Int
    }

    /// The host's sessions as last read; none before, without tmux there, and
    /// where they are not the login's to see.
    private(set) var read: Read?
    /// Why the last reading gave none.
    private(set) var unread: ToolProblem?
    private(set) var reading = false
    /// What a command could not do, until the user has seen it.
    var problem: String?
    /// What a command did that nothing else shows, until said.
    var notice: String?

    @ObservationIgnored private let exec: HostExec
    @ObservationIgnored private let type: (String) -> String?
    @ObservationIgnored private var job: Task<Void, Never>?

    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var action: Task<Void, Never>?

    init(exec: @escaping HostExec, type: @escaping (String) -> String?) {
        self.exec = exec
        self.type = type
    }

    /// Reads the sessions again, `after` a while.
    func refresh(after: Duration = .zero) {
        guard action == nil else { return }
        job?.cancel()
        reading = true
        if unread == .notConnected {
            unread = nil
        }
        job = Task {
            try? await Task.sleep(for: after)
            let parsed: Result<Reading, Error>
            do {
                parsed = .success(try await fetch())
            } catch {
                parsed = .failure(error)
            }
            guard !Task.isCancelled else { return }
            reading = false
            switch parsed {
            case .success(let reading): apply(reading)
            case .failure(let error): unread = ToolProblem(error)
            }
        }
    }

    func disconnected() {
        generation += 1
        job?.cancel()
        job = nil
        action?.cancel()
        action = nil
        reading = false
        read = nil
        unread = .notConnected
    }

    private struct Reading {
        let result: TmuxReading
        let tty: String?
    }

    private func fetch() async throws -> Reading {
        try Task.checkCancellation()
        let output = try await exec(tmuxCommand())
        try Task.checkCancellation()
        let lines = String(decoding: output, as: UTF8.self).split(whereSeparator: \.isNewline)
        let tty = lines.firstIndex(of: "@@tty").flatMap { lines.dropFirst($0 + 1).first }
        return Reading(result: parseTmux(output: output), tty: tty.map(String.init))
    }

    private func apply(_ reading: Reading) {
        switch reading.result {
        case .sessions(let version, let sessions, let current, let client, let user):
            read = Read(version: version, sessions: sessions, current: current, client: client, user: user, generation: generation)
            unread = nil
        case .missing:
            read = nil
            unread = .missing
        case .denied(let user):
            read = nil
            unread = .failed(String(localized: "终端当前是 \(user.name)，登录用户无权查看它的 tmux 会话。"))
        case .failed(let refusal):
            unread = .failed(String(localized: "无法列出 tmux 会话：\(Describe.tmux(refusal))"))
        case .unsupported:
            unread = .unsupported(nil)
        }
    }

    func attach(_ session: TmuxSession, expected: Read, entered: @escaping () -> Void) {
        let failed = { (why: String) in String(localized: "无法连接 tmux 会话“\(session.name)”：\(why)") }
        verify(expected, session: session) { [self] fresh, tty in
            if fresh.current == session.id {
                entered()
            } else if let client = fresh.client {
                try await tell(tmuxSwitchCommand(client: client, id: session.id, user: fresh.user?.uid), failed: failed, done: entered)
            } else {
                try await enter(tmuxAttachTyped(session: session), tty: tty, user: fresh.user, failed: failed) {
                    $0.current == session.id
                } done: { entered() }
            }
        }
    }

    func start(_ name: String?, expected: Read, entered: @escaping () -> Void) {
        let failed = { (why: String) in String(localized: "无法新建 tmux 会话：\(why)") }
        verify(expected) { [self] fresh, tty in
            if let issue = nameProblem(name ?? "") {
                problem = failed(issue)
            } else if let client = fresh.client {
                try await tell(tmuxNewCommand(name: name, client: client, user: fresh.user?.uid), failed: failed, done: entered)
            } else if let command = tmuxNewTyped(name: name) {
                try await enter(command, tty: tty, user: fresh.user, failed: failed) { snapshot in
                    snapshot.sessions.contains { $0.id == snapshot.current && (name == nil || $0.name == name) }
                } done: { entered() }
            }
        }
    }

    func detach() {
        guard let expected = read, let client = expected.client else { return }
        verify(expected) { [self] fresh, _ in
            guard fresh.client == client, fresh.current == expected.current else {
                problem = Self.changed
                return
            }
            try await tell(tmuxDetachCommand(client: client, user: fresh.user?.uid), failed: {
                String(localized: "无法退出 tmux 会话：\($0)")
            })
        }
    }

    func rename(_ session: TmuxSession, to name: String, expected: Read) {
        let failed = { (why: String) in String(localized: "无法重命名 tmux 会话“\(session.name)”：\(why)") }
        verify(expected, session: session) { [self] fresh, _ in
            if let issue = nameProblem(name, renaming: session) {
                problem = failed(issue)
                return
            }
            try await tell(tmuxRenameCommand(id: session.id, name: name, user: fresh.user?.uid), failed: failed)
        }
    }

    func kill(_ session: TmuxSession, expected: Read) {
        verify(expected, session: session) { [self] fresh, _ in
            try await tell(tmuxKillCommand(id: session.id, user: fresh.user?.uid), failed: {
                String(localized: "无法结束 tmux 会话“\(session.name)”：\($0)")
            }) {
                self.notice = String(localized: "tmux 会话“\(session.name)”已结束")
            }
        }
    }

    private static var changed: String {
        String(localized: "tmux 会话已变化，请重新选择。")
    }

    /// Dialogs retain the reading the user saw. Re-read before using any
    /// client or session ID, which another user's tmux server can reuse.
    private func verify(
        _ expected: Read, session: TmuxSession? = nil,
        perform: @escaping (Read, String?) async throws -> Void
    ) {
        guard action == nil else { return }
        job?.cancel()
        reading = true
        problem = nil
        action = Task {
            defer {
                if !Task.isCancelled {
                    action = nil
                    refresh()
                }
            }
            do {
                let reading = try await fetch()
                apply(reading)
                guard case .sessions = reading.result, let fresh = read, fresh.user == expected.user,
                    fresh.generation == expected.generation,
                    session.map({ target in fresh.sessions.contains { $0.id == target.id && $0.name == target.name } }) ?? true
                else {
                    problem = Self.changed
                    return
                }
                try await perform(fresh, reading.tty)
            } catch {
                if !Task.isCancelled { problem = Describe.ssh(error) }
            }
        }
    }

    /// Why a session cannot be called `name`, a new one or `renaming`: none
    /// when it can. An empty name lets tmux number a new one.
    func nameProblem(_ name: String, renaming: TmuxSession? = nil) -> String? {
        if name.isEmpty {
            return renaming == nil ? nil : String(localized: "请输入会话名称")
        }
        if !isTmuxName(name: name) {
            return String(localized: "名称只能用字母、数字、- 和 _，且不能以 - 开头")
        }
        if read?.sessions.contains(where: { $0.name == name && $0.id != renaming?.id }) == true {
            return String(localized: "已有名为“\(name)”的会话")
        }
        return nil
    }

    /// Ask the PTY for its foreground processes. Refuse to type when it
    /// cannot be identified, or when a foreground leaf is not a shell.
    private func enter(
        _ command: String, tty: String?, user: TmuxUser?, failed: (String) -> String,
        attached: (Read) -> Bool, done: () -> Void
    ) async throws {
        let unavailable = String(localized: "请先让终端回到 shell 提示符，再试一次。")
        guard let tty, !tty.isEmpty, tty.utf8.allSatisfy({
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 47
        }) else {
            problem = failed(unavailable)
            return
        }
        let probe = "sh -c 'id -u; ps -t \"\(tty)\" -o pid= -o ppid= -o uid= -o stat= -o args='"
        let output = try await exec(probe)
        try Task.checkCancellation()
        guard Self.shellInForeground(output, uid: user?.uid) else {
            problem = failed(unavailable)
            return
        }
        if let why = type(command) {
            problem = failed(why)
            return
        }
        for delay in [Duration.milliseconds(350), .milliseconds(650), .seconds(1)] {
            try await Task.sleep(for: delay)
            let reading = try await fetch()
            apply(reading)
            if case .sessions = reading.result, let snapshot = read, snapshot.user == user, attached(snapshot) {
                done()
                return
            }
        }
        problem = failed(String(localized: "未检测到此终端进入 tmux 会话，请查看终端输出。"))
    }

    static func shellInForeground(_ output: Data, uid: UInt32?) -> Bool {
        let lines = String(decoding: output, as: UTF8.self).split(whereSeparator: \.isNewline)
        guard let login = lines.first.flatMap({ UInt32($0.trimmingCharacters(in: .whitespaces)) }) else { return false }
        let foreground = lines.dropFirst().compactMap { line -> [Substring]? in
            let fields = line.split(maxSplits: 4, whereSeparator: \.isWhitespace)
            return fields.count == 5 && fields[3].contains("+") ? fields : nil
        }
        let parents = Set(foreground.map { $0[1] })
        let leaves = foreground.filter { !parents.contains($0[0]) }
        let shells: Set<String> = ["sh", "bash", "zsh", "fish", "dash", "ash", "ksh", "mksh", "csh", "tcsh", "yash", "osh", "elvish", "xonsh", "nu", "pwsh"]
        return !leaves.isEmpty && leaves.allSatisfy { fields in
            let arguments = fields[4].split(whereSeparator: \.isWhitespace)
            let name = arguments.first?.split(separator: "/").last?.drop(while: { $0 == "-" }) ?? ""
            let interactiveFlags = ["-i", "-l", "-il", "-li", "--login", "--interactive"]
            return UInt32(fields[2]) == (uid ?? login) && shells.contains(String(name))
                && arguments.dropFirst().allSatisfy { interactiveFlags.contains(String($0)) }
        }
    }

    private func tell(
        _ command: String?, failed: (String) -> String, done: () -> Void = {}
    ) async throws {
        guard let command else { return }
        try Task.checkCancellation()
        let output = try await exec(command)
        try Task.checkCancellation()
        if let refusal = tmuxRefusal(output: output) {
            problem = failed(Describe.tmux(refusal))
        } else {
            done()
        }
    }
}
