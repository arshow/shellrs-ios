import ShellRSCore
import SwiftUI

/// GPU/NPU beside a terminal or over it, as the desktop's right sidebar has
/// it: the figures over every device, the devices, each unfolding to its
/// details, and what computes on them, to end one from its details.
struct GpuPane: View {
    @Bindable var gpu: GpuModel
    let session: TerminalSession
    let close: () -> Void
    @State private var opened: Opened?

    private struct Opened: Identifiable {
        let process: GpuProcess
        var id: String { "\(process.pid) \(process.device ?? "")" }
    }

    var body: some View {
        ToolPage(
            title: SideTool.gpu.title, subtitle: gpu.read.map(Self.summary),
            notice: opened == nil ? $gpu.notice : .constant(nil), close: close
        ) {
            RefreshButton(reading: gpu.reading, action: gpu.refresh)
        } content: {
            ToolContent(read: gpu.read, unread: gpu.unread, icon: SideTool.gpu.icon, words: Self.words) { read in
                List {
                    about(read)
                    if !read.devices.isEmpty {
                        overview(read.summary)
                        devices(read)
                        processes(read)
                    } else if read.errors.isEmpty {
                        ToolNote(text: String(localized: "没有找到设备"))
                    }
                }
            }
        }
        .whileConnected(session, away: gpu.notConnected, watch: gpu.watch)
        .sheet(item: $opened) { GpuProcessDetails(gpu: gpu, process: $0.process) }
        .problemAlert(opened == nil ? $gpu.problem : .constant(nil))
    }

    /// 「共 8 个设备 · 已运行 32 天」.
    private static func summary(_ read: GpuReading) -> String {
        [
            String(localized: "共 \(read.devices.count) 个设备"),
            read.uptimeSeconds.map { String(localized: "已运行 \(StatusFormat.uptime(TimeInterval($0)))") },
        ].compactMap(\.self).joined(separator: " · ")
    }

    static func words(_ problem: ToolProblem) -> String {
        switch problem {
        case .notConnected: String(localized: "终端没有连接。连接后这里显示主机的 GPU 和 NPU。")
        case .missing, .unsupported:
            String(localized: "这台主机上没有 nvidia-smi 或 npu-smi。目前支持 NVIDIA GPU 和华为昇腾 NPU。")
        case .failed(let why): why
        }
    }

    /// The model and the driver, that the readings stopped, and what a tool
    /// said instead of answering.
    @ViewBuilder
    private func about(_ read: GpuReading) -> some View {
        let driver =
            read.drivers.isEmpty ? nil : String(localized: "驱动 \(read.drivers.joined(separator: ", "))")
        let what = [read.model, driver].compactMap(\.self)
        if !what.isEmpty || gpu.paused || !read.errors.isEmpty {
            Section {
                if !what.isEmpty {
                    Text(verbatim: what.joined(separator: " · "))
                        .font(.subheadline)
                }
                if gpu.paused {
                    Text("已停止自动读取，点刷新按钮重试。")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
                ForEach(Array(read.errors.enumerated()), id: \.offset) { _, error in
                    Text(verbatim: Describe.gpuError(error))
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
        }
    }

    /// The four figures over every device, two by two.
    private func overview(_ summary: GpuSummary) -> some View {
        Section {
            Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 12) {
                GridRow {
                    Figure(title: String(localized: "平均利用率"), value: GpuFormat.share(summary.utilization))
                    Figure(
                        title: String(localized: "显存"), value: GpuFormat.share(summary.memoryPercent),
                        under: GpuFormat.memory(summary.memoryUsed, summary.memoryTotal))
                }
                GridRow {
                    Figure(
                        title: String(localized: "最高温度"), value: GpuFormat.temperature(summary.temperature),
                        color: summary.heat.color)
                    Figure(title: String(localized: "总功耗"), value: GpuFormat.power(summary.power))
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func devices(_ read: GpuReading) -> some View {
        Section {
            ForEach(read.devices, id: \.key) { device in
                // One model for all of them is said above already.
                DeviceRow(device: device, named: read.model == nil, unfolded: gpu.isUnfolded(device)) {
                    withAnimation { gpu.toggle(device) }
                }
            }
        } header: {
            HStack {
                Text(verbatim: "\(String(localized: "设备")) \(read.devices.count)")
                Spacer()
                // With one device there is nothing to do all at once.
                if read.devices.count > 1 {
                    Button(gpu.everyUnfolded ? String(localized: "全部收起") : String(localized: "全部展开")) {
                        withAnimation { gpu.toggleAll() }
                    }
                    .font(.footnote)
                }
            }
            .textCase(nil)
        }
    }

    private func processes(_ read: GpuReading) -> some View {
        Section {
            if read.processes.isEmpty {
                Text("没有计算进程")
                    .foregroundStyle(.secondary)
            }
            // By where they are: one process may compute on several devices,
            // or on two slices of one.
            ForEach(Array(read.processes.enumerated()), id: \.offset) { _, process in
                Button {
                    opened = Opened(process: process)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            Text(verbatim: process.title)
                                .font(.system(.subheadline, design: .monospaced))
                                .lineLimit(1)
                            Spacer(minLength: 0)
                            Text(verbatim: GpuFormat.amount(process.memory))
                                .font(.subheadline)
                                .monospacedDigit()
                                .foregroundStyle(Color.accentColor)
                        }
                        Text(verbatim: "\(process.device ?? "—") · PID \(process.pid) · \(process.user ?? "—")")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        } header: {
            Text(verbatim: "\(String(localized: "计算进程")) \(read.processes.count)")
                .textCase(nil)
        }
    }
}

extension LoadLevel {
    /// Only what is worth a look stands out.
    fileprivate var color: Color {
        switch self {
        case .normal: .primary
        case .high: .orange
        case .critical: .red
        }
    }
}

private struct Figure: View {
    let title: String
    let value: String
    var under: String?
    var color = Color.primary

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(verbatim: value)
                .font(.title3.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(color)
            if let under {
                Text(verbatim: under)
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// A device: its heat and power, how busy it is and its memory; a tap
/// unfolds what it is.
private struct DeviceRow: View {
    let device: GpuDevice
    let named: Bool
    let unfolded: Bool
    let toggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: toggle) {
                VStack(alignment: .leading, spacing: 8) {
                    heading
                    if device.healthLevel != .normal {
                        StateTag(Describe.gpuHealth(device.health), device.healthLevel.color)
                    }
                    // Busy or full is how training and serving run, so
                    // neither is coloured as a worry.
                    Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                        bar(
                            String(localized: "利用率"), device.utilization, GpuFormat.share(device.utilization),
                            .green)
                        bar(
                            String(localized: "显存"), device.memoryPercent,
                            GpuFormat.memory(device.memoryUsed, device.memoryTotal), .accentColor)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if unfolded {
                Group {
                    DetailField(String(localized: "型号"), device.name)
                    if let uuid = device.uuid { DetailField("UUID", uuid) }
                    if let bus = device.busId { DetailField(String(localized: "总线 ID"), bus) }
                    if let pstate = device.pstate { DetailField(String(localized: "性能状态"), pstate) }
                    DetailField(String(localized: "功耗"), GpuFormat.power(device.power, limit: device.powerLimit))
                    if let fan = device.fan { DetailField(String(localized: "风扇"), GpuFormat.share(fan)) }
                    if device.showsHealth {
                        DetailField(String(localized: "健康状态"), Describe.gpuHealth(device.health))
                    }
                }
                .font(.footnote)
            }
        }
        .padding(.vertical, 2)
    }

    private var heading: some View {
        HStack(spacing: 6) {
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .rotationEffect(.degrees(unfolded ? 90 : 0))
                .foregroundStyle(.secondary)
            Text(verbatim: device.label)
                .fontWeight(.medium)
            Text(verbatim: named ? device.name : "")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
            Text(verbatim: GpuFormat.temperature(device.temperature))
                .foregroundStyle(device.heat.color)
            Text(verbatim: GpuFormat.power(device.power))
                .foregroundStyle(.secondary)
        }
        .font(.subheadline)
        .monospacedDigit()
        .lineLimit(1)
    }

    private func bar(_ title: String, _ percent: Float?, _ text: String, _ color: Color) -> some View {
        GridRow {
            Text(verbatim: title)
                .foregroundStyle(.secondary)
            ThinMeter(percent: percent.map(Double.init), fill: color)
            Text(verbatim: text)
                .monospacedDigit()
                .gridColumnAlignment(.trailing)
        }
        .font(.caption)
        .lineLimit(1)
    }
}

/// A process with its whole command line, and ending it.
private struct GpuProcessDetails: View {
    @Bindable var gpu: GpuModel
    let process: GpuProcess
    @Environment(\.dismiss) private var dismiss
    @State private var asked: Asked?

    var body: some View {
        DetailsSheet(
            title: process.program, subtitle: "PID \(process.pid) · \(process.user ?? "—")", notice: $gpu.notice,
            problem: $gpu.problem
        ) {
        } commands: {
            EndProcessButtons(pid: process.pid, name: process.program, user: process.user, asked: $asked) { force in
                gpu.end(process, force: force) { dismiss() }
            }
        } content: {
            List {
                Section {
                    Printed(text: process.title)
                } header: {
                    Text("完整命令")
                }
                Section {
                    DetailField(String(localized: "gpu.device", defaultValue: "设备"), process.device ?? "—")
                    DetailField(String(localized: "显存"), GpuFormat.amount(process.memory))
                }
            }
        }
        .asks($asked)
    }
}
