import Foundation
import Observation
import ShellRSCore

/// GPU/NPU beside a terminal: its host's accelerators and what computes on
/// them, as the desktop's right sidebar has them, read on a channel of the
/// terminal's own connection every two seconds while the tool shows
/// (`watch`).
///
/// A reading that fails, or a tool that had to be stopped, stops the
/// readings until 刷新: a GPU fallen off the bus can leave `nvidia-smi`
/// stuck in the driver past being killed, and reading on would leave one
/// more stuck every two seconds. As Android's `GpuModel`.
@MainActor
@Observable
final class GpuModel {
    /// The host's devices as last read.
    private(set) var read: GpuReading?
    /// Why the last reading gave none.
    private(set) var unread: ToolProblem?
    /// A reading asked for is on its way: 刷新 turns for that one, not every
    /// two seconds.
    private(set) var reading = false
    /// The readings stopped, until 刷新.
    private(set) var paused = false
    /// What a command could not do, until the user has seen it.
    var problem: String?
    /// What a command did, until said.
    var notice: String?
    /// 全部展开 or 全部收起, the last one used; until then a host of one
    /// device shows it unfolded, of more folded.
    private var allUnfolded: Bool?
    /// The devices folded the other way since, by key.
    private var toggled: Set<String> = []

    @ObservationIgnored private let exec: HostExec
    @ObservationIgnored private let interval: Duration
    @ObservationIgnored private let pause = Pause()
    /// Counts the connections: a reading of an earlier one is dropped.
    @ObservationIgnored private var connection = 0

    init(exec: @escaping HostExec, interval: Duration = .seconds(2)) {
        self.exec = exec
        self.interval = interval
    }

    /// The terminal connected again, maybe to another machine.
    func terminalConnected() {
        connection += 1
        read = nil
        unread = nil
        paused = false
    }

    func notConnected() {
        unread = .notConnected
    }

    /// Reads the devices now and every two seconds, until cancelled: while
    /// the tool shows.
    func watch() async {
        pause.reset()
        reading = true
        defer { reading = false }
        while !Task.isCancelled {
            let next = await readOnce()
            reading = false
            reading = await pause.wait(next ? interval : nil)
        }
    }

    /// Reads now, also after the readings stopped.
    func refresh() {
        pause.end()
    }

    /// One reading; whether another should follow by itself.
    private func readOnce() async -> Bool {
        paused = false
        let connection = connection
        let parsed: Result<GpuReading?, Error>
        do {
            let output = try await exec(gpuCommand())
            parsed = .success(await Task.detached { parseGpu(output: output) }.value)
        } catch {
            parsed = .failure(error)
        }
        guard !Task.isCancelled, connection == self.connection else { return true }
        switch parsed {
        case .success(let reading):
            read = reading
            // No tool turns up by itself: showing the page again looks again.
            unread = reading == nil ? .missing : nil
            paused = reading?.timedOut == true
            return reading != nil && !paused
        case .failure(let error):
            let why = ToolProblem(error)
            unread = why
            paused = why != .notConnected
            return false
        }
    }

    func isUnfolded(_ device: GpuDevice) -> Bool {
        (allUnfolded ?? (read?.devices.count == 1)) != toggled.contains(device.key)
    }

    func toggle(_ device: GpuDevice) {
        toggled.formSymmetricDifference([device.key])
    }

    var everyUnfolded: Bool {
        (read?.devices ?? []).allSatisfy(isUnfolded)
    }

    /// 全部展开, or 全部收起 when every device is unfolded already.
    func toggleAll() {
        allUnfolded = !everyUnfolded
        toggled = []
    }

    /// Sends `process` SIGTERM, or SIGKILL with `force`; `done` once it was
    /// sent.
    func end(_ process: GpuProcess, force: Bool, done: @escaping () -> Void = {}) {
        Task {
            switch await endProcess(exec, pid: process.pid, name: process.program, force: force) {
            case .success(let said):
                notice = said
                done()
            case .failure(let why):
                problem = why.words
            }
            // One just told to end takes a moment to let go of its device.
            pause.end(after: .seconds(1))
        }
    }
}

/// Figures of GPUs and NPUs as the desktop writes them: amounts as cards
/// are sold. As Android's `GpuFormat`.
enum GpuFormat {
    private static let gib = 1024.0 * 1024 * 1024
    private static let mib = 1024.0 * 1024

    private static func number(_ value: Double, _ places: Int) -> String {
        String(format: "%.\(places)f", value)
    }

    /// 「61.2 / 80 GB」, 「512 MB / 24 GB」: memory in use and in all. A total
    /// of tens of GB reads whole; what is in use in GB goes without its
    /// unit, which the total gives.
    static func memory(_ used: UInt64?, _ total: UInt64?) -> String {
        guard let total else { return amount(used) }
        let all = Double(total)
        let whole =
            if all >= 10 * gib {
                "\(number(all / gib, 0)) GB"
            } else if all >= gib {
                "\(number(all / gib, 1)) GB"
            } else {
                "\(number(all / mib, 0)) MB"
            }
        let part = used.map { Double($0) }.map {
            $0 >= gib ? number($0 / gib, 1) : "\(number($0 / mib, 0)) MB"
        }
        return "\(part ?? "—") / \(whole)"
    }

    /// 「12.4 GB」: a process's share of a device's memory.
    static func amount(_ bytes: UInt64?) -> String {
        guard let bytes = bytes.map({ Double($0) }) else { return "—" }
        return bytes >= gib ? "\(number(bytes / gib, 1)) GB" : "\(number(bytes / mib, 0)) MB"
    }

    /// 「65 °C」.
    static func temperature(_ celsius: Float?) -> String {
        celsius.map { "\(number(Double($0), 0)) °C" } ?? "—"
    }

    /// 「512 W」, or 「512 / 700 W」 with the most it may draw.
    static func power(_ watts: Float?, limit: Float? = nil) -> String {
        guard let watts else { return "—" }
        let drawn = number(Double(watts), 0)
        return limit.map { "\(drawn) / \(number(Double($0), 0)) W" } ?? "\(drawn) W"
    }

    /// 「92%」.
    static func share(_ percent: Float?) -> String {
        percent.map { "\(number(Double($0), 0))%" } ?? "—"
    }
}
