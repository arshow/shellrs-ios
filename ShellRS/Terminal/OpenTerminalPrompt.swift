import ShellRSCore
import SwiftUI

/// Asks, when a host tapped has terminals open already, whether to go to one
/// of them or open another. Over the whole window: the hosts, 状态 and a
/// host's details all open terminals.
struct OpenTerminalPrompt: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content.confirmation(
            Text(
                verbatim: model.askingToOpen.map { String(localized: "“\($0.title)”已有打开的终端") }
                    ?? ""),
            isPresented: Binding(
                get: { model.askingToOpen != nil }, set: { if !$0 { model.askingToOpen = nil } }),
            presenting: model.askingToOpen
        ) { host in
            let open = model.sessions(on: host)
            ForEach(open.indices, id: \.self) { index in
                let name =
                    open.count == 1
                    ? String(localized: "进入已打开的终端")
                    : String(localized: "进入终端 \(String(index + 1))")
                Button("\(name) · \(state(of: open[index]))" as String) {
                    model.show(open[index])
                }
            }
            Button("新开终端") {
                do {
                    try model.connect(host)
                } catch {
                    model.hostListState.failure = Describe.store(error)
                }
            }
        } message: { _ in
            Text("进入已打开的终端，还是新开一个？")
        }
    }

    /// In a word: why one ended is too long for a button.
    private func state(of session: TerminalSession) -> String {
        switch session.state {
        case .connecting: String(localized: "正在连接…")
        case .connected: String(localized: "已连接")
        case .closed: String(localized: "已断开连接")
        }
    }
}
