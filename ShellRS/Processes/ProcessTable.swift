import ShellRSCore
import SwiftUI

/// Which column sorts a table of processes, biggest first.
enum ProcessOrder: Hashable {
    case cpu
    case memory
}

/// The figures' columns: as wide as 「157.1%」 and 「5.96 GB」.
private let cpuWidth: CGFloat = 64
private let memoryWidth: CGFloat = 76

/// A table of processes' headings: CPU and 内存 choose which sorts it.
struct ProcessHeadings: View {
    @Binding var order: ProcessOrder

    var body: some View {
        HStack(spacing: 8) {
            Text("名称")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            sort(.cpu, Text(verbatim: "CPU"))
                .frame(width: cpuWidth, alignment: .trailing)
            sort(.memory, Text("内存"))
                .frame(width: memoryWidth, alignment: .trailing)
        }
        .font(.footnote.weight(.semibold))
        .textCase(nil)
    }

    /// A heading that sorts by its column: the one sorting in the tint,
    /// with its arrow.
    private func sort(_ column: ProcessOrder, _ title: Text) -> some View {
        let active = order == column
        return Button {
            order = column
        } label: {
            HStack(spacing: 2) {
                title
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.bold))
                    .opacity(active ? 1 : 0)
            }
            .foregroundStyle(active ? Color.accentColor : Color.secondary)
            .frame(minHeight: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityHint(Text("按此列从大到小排列"))
    }
}

/// A process in the table: its name and who runs it, then what it takes,
/// the column sorting by stronger.
struct ProcessRow: View {
    let name: String
    /// 「PID 4242 · www-data · 4 线程」.
    let details: String
    let cpu: Double?
    let memory: UInt64
    let order: ProcessOrder

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: name)
                    .lineLimit(1)
                Text(verbatim: details)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            figure(cpu.map(StatusFormat.percent) ?? "—", sorting: order == .cpu)
                .frame(width: cpuWidth, alignment: .trailing)
            figure(StatusFormat.bytes(memory), sorting: order == .memory)
                .frame(width: memoryWidth, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
    }

    private func figure(_ value: String, sorting: Bool) -> some View {
        Text(verbatim: value)
            .font(.subheadline.weight(sorting ? .semibold : .regular))
            .foregroundStyle(sorting ? Color.primary : Color.secondary)
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.8)
    }
}
