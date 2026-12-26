import Foundation
import ShellRSCore

/// What the tools beside a terminal say of its host, in the desktop's words
/// (its locales/tmux.yml, services.yml, processes.yml, docker.yml,
/// netstat.yml, gpu.yml and tools.yml).
extension Describe {
    /// Why a command did not do what it was for; `status` words the status
    /// of a program that said nothing.
    private static func refusal(_ refusal: HostRefusal, status: (String) -> String) -> String {
        switch refusal {
        case .noAnswer: String(localized: "主机没有回答")
        case .needsRoot: String(localized: "需要 root 权限：以 root 登录，或给这个用户配置免密码的 sudo")
        case .needsRootNoSudo: String(localized: "需要 root 权限：这台主机没有 sudo，请以 root 登录")
        case .notPermitted: String(localized: "没有权限：只能结束自己的进程，root 才能结束所有进程")
        case .gone: String(localized: "进程已经退出")
        case .said(let words): words
        case .status(let code): status(code)
        }
    }

    /// Why tmux did not do as told, or would not list its sessions.
    static func tmux(_ why: HostRefusal) -> String {
        refusal(why) { String(localized: "tmux 返回 \($0)") }
    }

    /// Why systemd did not do as told.
    static func service(_ why: HostRefusal) -> String {
        refusal(why) { String(localized: "systemctl 返回 \($0)") }
    }

    /// Why a process did not end.
    static func process(_ why: HostRefusal) -> String {
        refusal(why) { String(localized: "kill 返回 \($0)") }
    }

    static func processState(_ state: ProcessState) -> String {
        switch state {
        case .running: String(localized: "运行中")
        case .sleeping: String(localized: "休眠")
        case .uninterruptible: String(localized: "等待 I/O")
        case .stopped: String(localized: "process.state.stopped", defaultValue: "已暂停")
        case .zombie: String(localized: "process.state.zombie", defaultValue: "僵尸进程")
        case .idle: String(localized: "空闲")
        case .other: String(localized: "其他")
        }
    }

    // MARK: 系统服务

    /// What a service is doing: systemd's `ActiveState`.
    static func serviceState(_ state: ServiceState) -> String {
        switch state {
        case .active: String(localized: "service.state.active", defaultValue: "运行中")
        case .reloading: String(localized: "正在重载")
        case .inactive, .other: String(localized: "service.state.inactive", defaultValue: "已停止")
        case .failed: String(localized: "失败")
        case .activating: String(localized: "service.state.activating", defaultValue: "正在启动")
        case .deactivating: String(localized: "service.state.deactivating", defaultValue: "正在停止")
        }
    }

    /// The button: 「停止」「禁用开机启动」.
    static func serviceCommand(_ command: ServiceCommand) -> String {
        switch command {
        case .start: String(localized: "启动")
        case .stop: String(localized: "停止")
        case .restart: String(localized: "重启")
        case .enable: String(localized: "启用开机启动")
        case .disable: String(localized: "禁用开机启动")
        }
    }

    /// What systemd's `SubState` says: 「已退出」 for a one-shot service that
    /// did its work.
    static func serviceSubState(_ state: String) -> String {
        switch state {
        case "running": String(localized: "运行中")
        case "exited": String(localized: "已退出")
        case "dead": String(localized: "未运行")
        case "failed": String(localized: "失败")
        case "waiting": String(localized: "等待中")
        case "listening": String(localized: "监听中")
        case "reload": String(localized: "正在重载")
        case "auto-restart": String(localized: "等待自动重启")
        case "condition": String(localized: "条件不满足")
        case _ where state.hasPrefix("start"): String(localized: "正在启动")
        case _ where state.hasPrefix("stop") || state.hasPrefix("final"): String(localized: "正在停止")
        default: state
        }
    }

    /// Whether a service starts at boot: systemd's `UnitFileState`; none
    /// with nothing to say.
    static func serviceFileState(_ state: String) -> String? {
        switch state {
        case "enabled": String(localized: "service.file.enabled", defaultValue: "已启用")
        case "enabled-runtime": String(localized: "已启用（本次运行）")
        case "disabled": String(localized: "已禁用")
        case "static": String(localized: "静态")
        case "masked", "masked-runtime": String(localized: "已屏蔽")
        case "generated": String(localized: "自动生成")
        case "indirect": String(localized: "间接启用")
        case "linked", "linked-runtime": String(localized: "已链接")
        case "transient": String(localized: "临时")
        case "alias": String(localized: "别名")
        case "bad": String(localized: "出错")
        default: nil
        }
    }

    /// Whether the unit file was found and read: systemd's `LoadState`.
    static func serviceLoadState(_ state: String) -> String {
        switch state {
        case "loaded": String(localized: "已加载")
        case "not-found": String(localized: "未找到")
        case "masked": String(localized: "已屏蔽")
        case "error": String(localized: "出错")
        case "bad-setting": String(localized: "配置有误")
        default: state
        }
    }

    /// How the machine as a whole is doing: 「降级运行」 when some unit
    /// failed.
    static func systemState(_ state: String) -> String {
        switch state {
        case "running": String(localized: "运行正常")
        case "degraded": String(localized: "降级运行")
        case "starting": String(localized: "正在启动")
        case "initializing": String(localized: "正在初始化")
        case "maintenance": String(localized: "维护模式")
        case "stopping": String(localized: "正在关机")
        case "offline": String(localized: "离线")
        default: state
        }
    }

    // MARK: Docker

    /// Why Docker did not answer, or did not do as told.
    static func docker(_ refusal: DockerRefusal) -> String {
        switch refusal {
        case .noAnswer: String(localized: "主机没有回答")
        case .noPermission:
            String(localized: "没有权限：以 root 登录、把这个用户加入 docker 组，或给它配置免密码的 sudo")
        case .notRunning: String(localized: "Docker 没有运行")
        case .said(let words): words
        case .status(let status): String(localized: "docker 返回 \(status)")
        }
    }

    /// What a container is doing.
    static func containerState(_ state: ContainerState) -> String {
        switch state {
        case .running: String(localized: "运行中")
        case .paused: String(localized: "已暂停")
        case .restarting: String(localized: "正在重启")
        case .created: String(localized: "已创建")
        case .exited: String(localized: "docker.state.exited", defaultValue: "已停止")
        case .dead: String(localized: "异常")
        case .removing: String(localized: "正在删除")
        }
    }

    static func containerCommand(_ command: ContainerCommand) -> String {
        switch command {
        case .start: String(localized: "启动")
        case .stop: String(localized: "停止")
        case .restart: String(localized: "重启")
        }
    }

    static func dockerObject(_ object: DockerObject) -> String {
        switch object {
        case .container: String(localized: "docker.container", defaultValue: "容器")
        case .image: String(localized: "docker.image", defaultValue: "镜像")
        case .volume: String(localized: "docker.volume", defaultValue: "卷")
        case .network: String(localized: "网络")
        }
    }

    /// What a volume, an image or a network is called: an image may have no
    /// name.
    static func dockerItem(_ item: DockerItem) -> String {
        item.name ?? String(localized: "未命名镜像")
    }

    /// Whether containers use it, in a word or two; an image nothing runs is
    /// nothing to remark on.
    static func dockerUsage(_ item: DockerItem) -> String? {
        switch item.usage {
        case .unused: item.object == .image ? nil : String(localized: "未使用")
        case .inUse: String(localized: "使用中")
        case .containers(let count): String(localized: "\(Int(count)) 个容器")
        case .builtin: String(localized: "内置")
        }
    }

    /// Why it cannot be deleted; none when it can.
    static func dockerKept(_ usage: DockerUsage) -> String? {
        switch usage {
        case .unused: nil
        case .inUse: String(localized: "有容器在用，不能删除")
        case .containers: String(localized: "有容器连着，不能删除")
        case .builtin: String(localized: "Docker 自带的网络，不能删除")
        }
    }

    /// The heading of a part of the details.
    static func dockerSection(_ section: DockerSection) -> String {
        switch section {
        case .basics: String(localized: "基础信息")
        case .ports: String(localized: "端口映射")
        case .mounts: String(localized: "挂载")
        case .config: String(localized: "运行配置")
        case .environment: String(localized: "环境变量")
        case .users: String(localized: "使用它的容器")
        case .subnets: String(localized: "子网")
        case .containers: String(localized: "容器")
        case .options: String(localized: "选项")
        case .labels: String(localized: "标签")
        }
    }

    /// What a line of the details is labelled with: the host's own as it is.
    static func dockerLabel(_ label: DockerLabel) -> String {
        guard case .field(let field) = label else {
            if case .raw(let text) = label { return text }
            return ""
        }
        return switch field {
        case .name: String(localized: "名称")
        case .image: String(localized: "docker.image", defaultValue: "镜像")
        case .created: String(localized: "创建时间")
        case .entrypoint: String(localized: "入口")
        case .command: String(localized: "命令")
        case .driver: String(localized: "驱动")
        case .mountpoint: String(localized: "挂载点")
        case .scope: String(localized: "范围")
        case .tags: String(localized: "docker.field.tags", defaultValue: "标签")
        case .digests: String(localized: "摘要")
        case .size: String(localized: "大小")
        case .platform: String(localized: "平台")
        case .layers: String(localized: "层数")
        case .author: String(localized: "作者")
        case .workingDir: String(localized: "工作目录")
        case .user: String(localized: "docker.field.user", defaultValue: "用户")
        case .exposedPorts: String(localized: "暴露端口")
        case .internal: String(localized: "内部网络")
        }
    }

    /// A line's value: 「—」 for an empty one.
    static func dockerValue(_ value: DockerValue) -> String {
        switch value {
        case .text(let text): text.isEmpty ? "—" : text
        case .flag(let on): on ? String(localized: "是") : String(localized: "否")
        case .bytes(let bytes): StatusFormat.bytes(bytes)
        case .readOnly(let path): String(localized: "\(path)（只读）")
        case .gateway(let address): String(localized: "网关 \(address)")
        }
    }

    // MARK: 网络连接

    /// 「监听」「已连接」, and the TCP name for the states only the TCP-minded
    /// look for: 「TIME_WAIT」.
    static func socketState(_ socket: HostSocket) -> String {
        switch socket.state {
        case .listen: String(localized: "监听")
        case .established: String(localized: "socket.established", defaultValue: "已连接")
        default: socket.stateName
        }
    }

    static func socketRole(_ role: SocketRole) -> String {
        switch role {
        case .listening: String(localized: "监听端口")
        case .inbound: String(localized: "入站连接")
        case .outbound: String(localized: "出站连接")
        }
    }

    /// 「sshd (PID 891)」「nginx (PID 913756 等 4 个)」; none when no process is
    /// known to hold it.
    static func socketProcesses(_ socket: HostSocket) -> String? {
        guard let first = socket.processes.first else { return nil }
        let pid = String(first.pid)
        return socket.processes.count == 1
            ? "\(first.name) (PID \(pid))"
            : String(localized: "\(first.name) (PID \(pid) 等 \(socket.processes.count) 个)")
    }

    // MARK: GPU/NPU

    /// How a device says it is: 「正常」, its ECC errors, or `npu-smi`'s own
    /// word.
    static func gpuHealth(_ health: GpuHealth) -> String {
        switch health {
        case .ok: String(localized: "正常")
        case .eccErrors(let count): String(localized: "\(Int(clamping: count)) 个 ECC 不可纠正错误")
        case .reported(let word): word
        case .unknown: "—"
        }
    }

    /// What a tool said instead of answering.
    static func gpuError(_ error: GpuError) -> String {
        switch error {
        case .said(let line): line
        case .exited(let tool, let status): String(localized: "\(tool) 出错退出（状态 \(Int(status))）。")
        case .timedOut(let tool, let seconds):
            String(localized: "\(tool) 在 \(Int(seconds)) 秒内没有回答，已被停止。")
        }
    }
}
