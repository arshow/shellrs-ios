import Foundation
import Observation
import ShellRSCore

/// What the sections of a host's details show of it, whoever read it:
/// 状态's own connection or a terminal's.
@MainActor
protocol HostReadings: AnyObject {
    var host: Host { get }
    var system: HostSystem? { get }
    var snapshot: HostSnapshot? { get }
    var disks: [DiskUsage]? { get }
    var failedUnits: [String]? { get }
    /// The last few minutes, oldest first.
    var history: [HostMonitor.Point] { get }
}

/// 系统监控 beside a terminal: what 状态's detail page shows of a host, read
/// on a channel of the terminal's own connection every few seconds while
/// the tool shows (`watch`), with no login of its own as `HostMonitor` has.
/// As Android's `TerminalMonitor`.
@MainActor
@Observable
final class TerminalMonitor: HostReadings {
    let host: Host
    private var status: HostStatus?
    private(set) var history: [HostMonitor.Point] = []
    /// Why the last reading gave nothing.
    private(set) var unread: ToolProblem?

    var system: HostSystem? { status?.system }
    var snapshot: HostSnapshot? { status?.snapshot }
    var disks: [DiskUsage]? { status?.disks }
    var failedUnits: [String]? { status?.failedUnits }

    @ObservationIgnored private let exec: HostExec
    @ObservationIgnored private let interval: Duration
    @ObservationIgnored private var reader = newReader()

    init(host: Host, interval: Duration = HostMonitor.interval, exec: @escaping HostExec) {
        self.host = host
        self.interval = interval
        self.exec = exec
    }

    private static func newReader() -> StatusReader {
        let reader = StatusReader()
        reader.setDetails(shown: true)
        return reader
    }

    /// The terminal connected again, maybe to another machine: all of it is
    /// read again.
    func terminalConnected() {
        reader = Self.newReader()
        status = nil
        history = []
        unread = nil
    }

    func notConnected() {
        unread = .notConnected
    }

    /// Reads the host every few seconds until cancelled, or it turns out to
    /// be none it can read.
    func watch() async {
        while await readOnce(), !Task.isCancelled {
            try? await Task.sleep(for: interval)
        }
    }

    private func readOnce() async -> Bool {
        let reader = reader
        let request = reader.request(nowMs: Self.now())
        let outcome: Result<StatusOutcome, Error>
        do {
            let output = try await exec(request.command)
            let now = Self.now()
            outcome = .success(
                await Task.detached(priority: .utility) {
                    reader.read(parts: request.parts, output: output, nowMs: now)
                }.value)
        } catch {
            outcome = .failure(error)
        }
        guard !Task.isCancelled else { return false }
        guard reader === self.reader else { return true }
        switch outcome {
        case .success(.unsupported(let system)):
            unread = .unsupported(system)
            return false
        case .success(.read):
            let status = reader.status()
            self.status = status
            history = status.history.map(HostMonitor.Point.init)
            unread = nil
            return true
        case .failure(let error):
            unread = ToolProblem(error)
            return unread != .notConnected
        }
    }

    /// Milliseconds since 1970: the readings' clock.
    private static func now() -> UInt64 {
        UInt64(Date().timeIntervalSince1970 * 1000)
    }
}
