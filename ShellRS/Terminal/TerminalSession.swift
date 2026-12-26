import Foundation
import Observation
import ShellRSCore

/// A terminal on a saved host: its connection, the shell on it and the
/// screen. It keeps the host as it was when opened, as the desktop's tabs
/// do; reconnecting reads the saved host again.
@MainActor
@Observable
final class TerminalSession: Identifiable {
    enum State: Equatable {
        case connecting
        case connected
        /// Why it ended, if something went wrong.
        case closed(String?)
    }

    let host: Host
    @ObservationIgnored let surface: TerminalSurface
    private(set) var state = State.connecting
    /// What the login asks the user now.
    private(set) var prompt: Prompt?
    /// The last round trip to the server, in milliseconds.
    private(set) var latency: UInt64?
    /// What to do when the user closes the terminal from its own keys.
    @ObservationIgnored var onClose: () -> Void = {}
    /// The host's files over SFTP on this terminal's connection, once
    /// asked for; it outlives reconnecting, its transfers with it.
    private(set) var files: FilesModel?
    /// AI 助手 beside this terminal, once asked for; its conversation
    /// outlives reconnecting.
    private(set) var assistant: ChatModel?
    /// 历史命令 beside this terminal, once asked for: read on its
    /// connection, again once it connects if it could not be.
    private(set) var history: HistoryModel?
    // The other tools beside this terminal, each once asked for: what they
    // read is its host's, on its connection.
    private(set) var tmux: TmuxModel?
    private(set) var docker: DockerModel?
    private(set) var services: ServicesModel?
    private(set) var processes: ProcessesModel?
    private(set) var connections: ConnectionsModel?
    private(set) var monitor: TerminalMonitor?
    private(set) var gpu: GpuModel?

    @ObservationIgnored private let core: Core
    @ObservationIgnored private var connection: Connection?
    @ObservationIgnored private var terminal: Terminal?
    /// Events from an earlier attempt are dropped.
    @ObservationIgnored private var attempt = 0

    init(host: Host, core: Core, fontSize: Double = AppModel.defaultFontSize) {
        self.host = host
        self.core = core
        surface = TerminalSurface(fontSize: fontSize)
        surface.onInput = { [weak self] bytes in
            self?.input(bytes)
        }
        surface.onResize = { [weak self] size in
            self?.resize(size)
        }
    }

    var isClosed: Bool {
        if case .closed = state {
            return true
        }
        return false
    }

    /// Connects, or connects again after the terminal closed.
    func start() {
        tmux?.disconnected()
        attempt += 1
        let attempt = attempt
        state = .connecting
        prompt = nil
        latency = nil
        let connection: Connection
        do {
            connection = try core.connectHost(id: host.id)
        } catch {
            end(Describe.store(error))
            return
        }
        self.connection = connection
        Task { [weak self] in
            while let event = await connection.nextEvent() {
                guard let self, self.attempt == attempt else {
                    return
                }
                handle(event, on: connection, attempt: attempt)
            }
        }
    }

    /// Ends the terminal and its connection; the screen stays.
    func disconnect() {
        attempt += 1
        terminal?.end()
        connection?.disconnect()
        end(nil)
    }

    /// Whether the connection survived the time the app was away: one the
    /// system closed meanwhile ends the terminal now, through its events.
    /// One that does not answer in time stays open with no latency shown
    /// (it may only be slow, and ending it would end the programs running
    /// there) until the core's keepalive gives up on it.
    @discardableResult
    func checkAlive() async -> Bool {
        guard case .connected = state, let connection else {
            return false
        }
        let attempt = attempt
        do {
            let milliseconds = try await connection.checkAlive()
            if self.attempt == attempt {
                latency = milliseconds
            }
            return true
        } catch {
            if self.attempt == attempt {
                latency = nil
            }
            return false
        }
    }

    /// The files on the host, opening on this terminal's connection; what
    /// comes down goes into the host's folder in 已下载的文件, unless
    /// `downloadsFolder` says where.
    func openFiles(downloadsFolder: URL? = nil) -> FilesModel {
        if let files {
            return files
        }
        let files = FilesModel(
            downloadsFolder: downloadsFolder ?? LocalFolders.downloads(for: host)
        ) { [weak self] in
            guard let self else { throw SshError.NotConnected }
            guard let connection = self.connection else { throw SshError.NotConnected }
            return try await connection.openSftp()
        }
        self.files = files
        return files
    }

    /// 历史命令 beside this terminal, read on its connection.
    func openHistory(store: HostStore) -> HistoryModel {
        if let history {
            return history
        }
        let history = HistoryModel(host: host, store: store, exec: beside)
        self.history = history
        return history
    }

    func openTmux() -> TmuxModel {
        if let tmux { return tmux }
        let tmux = TmuxModel(exec: beside) { [weak self] command in
            guard let self else { return String(localized: "终端没有连接") }
            return enterCommand(command, run: true)
        }
        self.tmux = tmux
        return tmux
    }

    func openDocker() -> DockerModel {
        if let docker { return docker }
        let docker = DockerModel(exec: beside) { [weak self] command, seconds in
            guard let self else { throw SshError.NotConnected }
            return try await connected().execWithin(command: command, seconds: seconds).stdout
        }
        self.docker = docker
        return docker
    }

    func openServices() -> ServicesModel {
        if let services { return services }
        let services = ServicesModel(exec: beside)
        self.services = services
        return services
    }

    func openProcesses() -> ProcessesModel {
        if let processes { return processes }
        let processes = ProcessesModel(exec: beside)
        self.processes = processes
        return processes
    }

    func openConnections() -> ConnectionsModel {
        if let connections { return connections }
        let connections = ConnectionsModel(exec: beside)
        self.connections = connections
        return connections
    }

    func openMonitor() -> TerminalMonitor {
        if let monitor { return monitor }
        let monitor = TerminalMonitor(host: host, exec: beside)
        self.monitor = monitor
        return monitor
    }

    func openGpu() -> GpuModel {
        if let gpu { return gpu }
        let gpu = GpuModel(exec: beside)
        self.gpu = gpu
        return gpu
    }

    /// `exec` for the tools, which the terminal holds.
    private var beside: HostExec {
        { [weak self] command in
            guard let self else { throw SshError.NotConnected }
            return try await exec(command)
        }
    }

    private func connected() throws -> Connection {
        guard state == .connected, let connection else {
            throw SshError.NotConnected
        }
        return connection
    }

    /// Runs `command` on a channel of the terminal's connection, beside the
    /// shell, as the desktop's right sidebar does: its output. Fails while
    /// the terminal is not connected.
    func exec(_ command: String) async throws -> Data {
        try await connected().exec(command: command).stdout
    }

    /// Puts `command` on the shell's line in place of what is typed there,
    /// and with `run` runs it, as a tap in 命令片段 or 历史命令 does; why
    /// not, in words, when it cannot. As Android's `enterCommand`.
    func enterCommand(_ command: String, run: Bool) -> String? {
        guard state == .connected else {
            return String(localized: "终端没有连接")
        }
        switch surface.insertCommand(command, run: run) {
        case .fullScreen:
            return String(localized: "终端里正在运行全屏程序，先退出它")
        case .multiline:
            return String(localized: "这是一条多行命令，在这个终端里只能直接执行")
        case nil:
            return nil
        }
    }

    /// AI 助手 beside this terminal: its sessions run on the terminal's
    /// connection, as it is when each starts.
    func openAssistant(_ app: AssistantModel, savedHost: @escaping () -> Host?) -> ChatModel {
        if let assistant {
            return assistant
        }
        let assistant = ChatModel(
            assistant: app, core: core, host: host, savedHost: savedHost, surface: surface
        ) { [weak self] in
            guard let self, self.state == .connected else { return nil }
            return self.connection
        }
        self.assistant = assistant
        return assistant
    }

    func answer(_ reply: PromptReply) {
        guard let prompt else {
            return
        }
        self.prompt = nil
        connection?.answer(promptId: prompt.id, reply: reply)
    }

    private func handle(_ event: ConnectionEvent, on connection: Connection, attempt: Int) {
        switch event {
        case .prompt(let prompt):
            self.prompt = prompt
        case .connected:
            prompt = nil
            Task {
                await openTerminal(on: connection, attempt: attempt)
            }
        case .latency(let milliseconds):
            latency = milliseconds
        case .closed(let failure):
            end(failure.map(Describe.failure))
        }
    }

    private func openTerminal(on connection: Connection, attempt: Int) async {
        let size = surface.size
        let options = TerminalOptions(
            term: "xterm-256color", columns: size.columns, rows: size.rows,
            width: size.width, height: size.height)
        do {
            let terminal = try await connection.openTerminal(options: options)
            guard self.attempt == attempt else {
                terminal.end()
                return
            }
            self.terminal = terminal
            state = .connected
            files?.terminalConnected()
            assistant?.terminalConnected()
            history?.terminalConnected()
            processes?.terminalConnected()
            monitor?.terminalConnected()
            gpu?.terminalConnected()
            // The screen may have changed while the shell started.
            resize(surface.size)
            surface.focus()
            pump(terminal, attempt: attempt)
        } catch {
            guard self.attempt == attempt else {
                return
            }
            connection.disconnect()
            end(Describe.ssh(error))
        }
    }

    private func pump(_ terminal: Terminal, attempt: Int) {
        Task { [weak self] in
            while let event = await terminal.nextEvent() {
                guard let self, self.attempt == attempt else {
                    return
                }
                switch event {
                case .output(let bytes):
                    surface.feed(bytes)
                case .outputDropped(let count):
                    surface.notice(String(localized: "输出太快，跳过了 \(String(count)) 字节"))
                case .exited:
                    connection?.disconnect()
                    end(nil)
                case .failed(let failure):
                    connection?.disconnect()
                    end(Describe.failure(failure))
                }
            }
        }
    }

    /// The terminal has ended: say why in it, as the desktop does.
    private func end(_ reason: String?) {
        if isClosed {
            return
        }
        state = .closed(reason)
        prompt = nil
        terminal = nil
        connection = nil
        tmux?.disconnected()
        files?.terminalClosed()
        assistant?.terminalClosed()
        if let reason {
            surface.notice(reason)
        }
        surface.notice(String(localized: "已断开连接。按 Enter 重新连接，按 Space 关闭"))
    }

    private func input(_ bytes: Data) {
        switch state {
        case .connected:
            try? terminal?.write(bytes: bytes)
        case .closed:
            // The desktop's keys on a closed terminal.
            if bytes == Data([0x0d]) {
                start()
            } else if bytes == Data([0x20]) {
                onClose()
            }
        case .connecting:
            break
        }
    }

    private func resize(_ size: TerminalSize) {
        guard size.isValid else { return }
        try? terminal?.resize(
            columns: size.columns, rows: size.rows, width: size.width, height: size.height)
    }
}
