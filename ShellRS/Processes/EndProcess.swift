import ShellRSCore
import SwiftUI

// Ending a process, for 进程管理 and for what computes on a GPU.

/// Sends a process SIGTERM, or SIGKILL with `force`: that it was sent, or
/// why not, in words.
@MainActor
func endProcess(
    _ exec: HostExec, pid: UInt32, name: String, force: Bool
) async -> Result<String, Unread> {
    let why: String?
    do {
        why = endProcessRefusal(output: try await exec(endProcessCommand(pid: pid, force: force)))
            .map(Describe.process)
    } catch {
        why = Describe.ssh(error)
    }
    let pid = String(pid)
    if let why {
        return .failure(Unread(words: String(localized: "无法结束 \(name)（PID \(pid)）：\(why)")))
    }
    return .success(
        force
            ? String(localized: "已强制结束 \(name)（PID \(pid)）")
            : String(localized: "已向 \(name)（PID \(pid)）发送结束信号"))
}

/// 结束进程 and 强制结束, along the bottom of a process's details; each asks
/// first, saying whose it is and what that way of ending it does.
struct EndProcessButtons: View {
    let pid: UInt32
    let name: String
    let user: String?
    @Binding var asked: Asked?
    let end: (_ force: Bool) -> Void

    var body: some View {
        Button {
            ask(force: false)
        } label: {
            Label("结束进程", systemImage: "stop.circle")
        }
        Button(role: .destructive) {
            ask(force: true)
        } label: {
            Label("强制结束", systemImage: "xmark.octagon")
        }
    }

    private func ask(force: Bool) {
        let pid = String(pid)
        let user = user ?? "—"
        asked = Asked(
            title: force
                ? String(localized: "强制结束进程“\(name)”？") : String(localized: "结束进程“\(name)”？"),
            message: force
                ? String(
                    localized:
                        "PID \(pid)，用户 \(user)。进程会立即被终止（SIGKILL），来不及保存数据；只在「结束进程」不起作用时使用。")
                : String(localized: "PID \(pid)，用户 \(user)。进程会收到结束信号（SIGTERM），可以先做完收尾再退出。"),
            button: force ? String(localized: "强制结束") : String(localized: "结束进程")
        ) { end(force) }
    }
}
