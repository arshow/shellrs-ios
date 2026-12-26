import ShellRSCore
import SwiftUI

/// A host's processes, over the 状态 list or a host's details: a popover
/// where there is room, a sheet on a phone. A table whose CPU and 内存
/// headings choose which column sorts it, biggest first. While it shows,
/// the readings take the processes.
struct ProcessPanel: View {
    let monitor: HostMonitor

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var order = ProcessOrder.cpu
    /// A phone's sheet: some 80% of the screen at first.
    @State private var detent = Self.mostOfTheScreen

    /// A share of the tallest a sheet can be, which leaves the status bar
    /// out: 0.88 of it is about 80% of an iPhone's screen.
    static let mostOfTheScreen = PresentationDetent.fraction(0.88)

    var body: some View {
        NavigationStack {
            content
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        VStack(spacing: 0) {
                            Text("进程")
                                .font(.headline)
                            Text(verbatim: subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { dismiss() }
                    }
                }
        }
        // Not the colour of what presents it: a card's row is a button,
        // which colours what it holds with the tint.
        .foregroundStyle(Color.primary)
        .frame(minWidth: 320, idealWidth: 420, minHeight: 360, idealHeight: 560)
        .presentationDetents([Self.mostOfTheScreen, .large], selection: $detent)
        .onAppear {
            model.status.pageAppeared()
            monitor.showDetails()
        }
        .onDisappear {
            monitor.hideDetails()
            model.status.pageDisappeared()
        }
    }

    /// 「web-01 · 共 268 个」.
    private var subtitle: String {
        guard let count = monitor.snapshot?.processes?.count else {
            return monitor.host.title
        }
        return "\(monitor.host.title) · \(String(localized: "共 \(count) 个"))"
    }

    @ViewBuilder
    private var content: some View {
        if let processes = monitor.snapshot?.processes {
            // They come by CPU.
            let sorted =
                order == .cpu
                ? processes
                : processes.sorted { ($0.memory, $0.cpu ?? 0) > ($1.memory, $1.cpu ?? 0) }
            List {
                Section {
                    ForEach(sorted, id: \.pid) { process in
                        ProcessRow(
                            name: process.name, details: process.summary, cpu: process.cpu,
                            memory: process.memory, order: order
                        )
                            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                    }
                } header: {
                    ProcessHeadings(order: $order)
                } footer: {
                    Text("CPU 按单个核计，多线程的进程可以超过一个核；内存为常驻内存。")
                }
            }
            .listStyle(.plain)
        } else if monitor.state == .live || monitor.state == .connecting {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView {
                Label("读不到进程", systemImage: "list.bullet.rectangle")
            } description: {
                StatusLine(monitor: monitor)
            }
        }
    }
}

extension ProcessLoad {
    /// 「PID 4242 · www-data · 4 线程」, and the state when it is one worth
    /// knowing.
    fileprivate var summary: String {
        var parts = ["PID \(pid)"]
        // None when it went before its owner could be read.
        if let user {
            parts.append(user)
        }
        if threads > 1 {
            parts.append(String(localized: "\(Int(threads)) 线程"))
        }
        switch state {
        case .uninterruptible: parts.append(String(localized: "等待磁盘"))
        case .zombie: parts.append(String(localized: "僵尸进程"))
        default: break
        }
        return parts.joined(separator: " · ")
    }
}
