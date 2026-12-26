import SwiftUI

/// The tools of a terminal, as the desktop's right sidebar has them and in
/// its order, one at a time: beside the terminal on a wide window with
/// room; otherwise the `docked` ones under it, half the window, so what a
/// tap types in shows above, and the others over it. As Android's
/// `SideTool`.
enum SideTool: String, CaseIterable, Hashable {
    // What the desktop calls them in its settings (`sidebar_tools`), never
    // changed once released.
    case snippets
    case history
    case files
    case assistant
    case tmux
    case docker
    case services
    case processes
    case connections
    case monitor
    case gpu

    var key: String { rawValue }

    /// Its width beside the terminal.
    var width: Double {
        self == .assistant ? AppLayout.assistantMinimum : AppLayout.filesMinimum
    }

    /// Whether it goes under the terminal where there is no room beside it:
    /// what it types in shows above it.
    var docked: Bool {
        switch self {
        case .snippets, .history, .tmux: true
        default: false
        }
    }

    /// The keys of those not offered until 设置 › 侧栏功能 says so, as on the
    /// desktop: few hosts have a GPU.
    static let hiddenAtFirst: Set<String> = [SideTool.gpu.key]

    var icon: String {
        switch self {
        case .snippets: "chevron.left.forwardslash.chevron.right"
        case .history: "clock.arrow.circlepath"
        case .files: "folder"
        case .assistant: "sparkles"
        case .tmux: "rectangle.split.2x2"
        case .docker: "shippingbox"
        case .services: "server.rack"
        case .processes: "list.bullet.rectangle"
        case .connections: "network"
        case .monitor: "waveform.path.ecg"
        case .gpu: "cpu"
        }
    }

    /// The desktop's name for it.
    var title: String {
        switch self {
        case .snippets: String(localized: "命令片段")
        case .history: String(localized: "历史命令")
        case .files: String(localized: "文件")
        case .assistant: String(localized: "AI 助手")
        case .tmux: "tmux"
        case .docker: "Docker"
        case .services: String(localized: "系统服务")
        case .processes: String(localized: "进程管理")
        case .connections: String(localized: "网络连接")
        case .monitor: String(localized: "系统监控")
        case .gpu: "GPU/NPU"
        }
    }

    /// What 设置 › 侧栏功能 says it is for, in the desktop's words.
    var summary: String {
        switch self {
        case .snippets: String(localized: "保存常用命令，点一下输入或执行。")
        case .history: String(localized: "主机上 bash、zsh 或 fish 的历史命令。")
        case .files: String(localized: "终端连接上的远程文件。")
        case .assistant: String(localized: "和模型对话，模型可以读取终端、在这台主机上执行命令。")
        case .tmux: String(localized: "主机上的 tmux 会话：新建、连接、退出、重命名和结束。")
        case .docker: String(localized: "容器、卷、镜像和网络。")
        case .services: String(localized: "systemd 服务的状态和启停。")
        case .processes: String(localized: "进程的内存和 CPU，可以结束进程。")
        case .connections: String(localized: "TCP、UDP 连接和监听端口。")
        case .monitor: String(localized: "CPU、内存、网络和磁盘。")
        case .gpu:
            String(localized: "AI 主机的 GPU 和 NPU：利用率、显存、温度和计算进程。支持 NVIDIA 和华为昇腾。")
        }
    }

    /// Whether it opens beside `session`: those that read the host need it
    /// connected, or to have been opened while it was; 命令片段 are kept on
    /// this device and open whatever the terminal's state.
    @MainActor
    func opens(on session: TerminalSession) -> Bool {
        guard session.isClosed else { return true }
        return switch self {
        case .snippets: true
        case .history: session.history != nil
        case .files: session.files != nil
        case .assistant: session.assistant != nil
        case .tmux: session.tmux != nil
        case .docker: session.docker != nil
        case .services: session.services != nil
        case .processes: session.processes != nil
        case .connections: session.connections != nil
        case .monitor: session.monitor != nil
        case .gpu: session.gpu != nil
        }
    }
}

/// Where a tool's page is: beside the terminal, under it half the window,
/// or over it.
enum ToolPlace {
    case beside
    case docked
    case over
}
