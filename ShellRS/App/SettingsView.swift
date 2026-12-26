import ShellRSCore
import SwiftUI

/// What can be pushed in the settings.
enum SettingsRoute: Hashable {
    case credentials
    case sync
    case assistant
    case sideTools
}

/// The settings: the ads, the credentials (a narrow window's: a wide one
/// has them in its sidebar), sync, AI 助手, and what the app is.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.wideWindow) private var wide

    var body: some View {
        @Bindable var model = model
        NavigationStack(path: $model.settingsPath) {
            Form {
                if model.ads.isAvailable {
                    AdsSection()
                }
                if !wide {
                    Section {
                        NavigationLink(value: SettingsRoute.credentials) {
                            LabeledContent {
                                if !model.hosts.credentials.isEmpty {
                                    Text(model.hosts.credentials.count.formatted())
                                }
                            } label: {
                                Label("凭据", systemImage: "key")
                            }
                        }
                    } footer: {
                        Text("用户名和密码或私钥，多台主机可以共用。")
                    }
                }
                Section {
                    NavigationLink(value: SettingsRoute.sync) {
                        LabeledContent {
                            SyncSummary(sync: model.sync)
                        } label: {
                            Label("云同步", systemImage: "arrow.triangle.2.circlepath.icloud")
                        }
                    }
                    NavigationLink(value: SettingsRoute.assistant) {
                        LabeledContent {
                            Text(
                                model.assistant.enabled
                                    ? String(localized: "已启用") : String(localized: "未启用"))
                        } label: {
                            Label("AI 助手", systemImage: "sparkles")
                        }
                    }
                }
                Section("外观") {
                    Picker("模式", selection: $model.appearance) {
                        ForEach(AppAppearance.allCases, id: \.self) { appearance in
                            Text(appearance.title).tag(appearance)
                        }
                    }
                }
                Section("终端") {
                    Stepper(
                        value: $model.fontSize, in: AppModel.fontSizes, step: 1
                    ) {
                        LabeledContent("字号") {
                            Text("\(Int(model.fontSize)) pt")
                                .monospacedDigit()
                        }
                    }
                    NavigationLink(value: SettingsRoute.sideTools) {
                        LabeledContent("侧栏功能") {
                            Text(verbatim: "\(model.sideToolsShown.count)/\(SideTool.allCases.count)")
                                .monospacedDigit()
                        }
                    }
                }
                Section("关于") {
                    LabeledContent("版本", value: Self.version)
                    Link(destination: Self.source) {
                        LabeledContent {
                            HStack(spacing: 6) {
                                Text(verbatim: "GitHub")
                                Image(systemName: "arrow.up.right.square")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .accessibilityHidden(true)
                            }
                        } label: {
                            Text("源代码")
                                .foregroundStyle(Color.primary)
                        }
                    }
                    Link(destination: Self.website) {
                        LabeledContent {
                            HStack(spacing: 6) {
                                Text(verbatim: "shellrs.com")
                                Image(systemName: "arrow.up.right.square")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .accessibilityHidden(true)
                            }
                        } label: {
                            Text("官网")
                                .foregroundStyle(Color.primary)
                        }
                    }
                }
            }
            .navigationTitle("设置")
            .navigationDestination(for: SettingsRoute.self) { route in
                switch route {
                case .credentials:
                    CredentialList()
                case .sync:
                    SyncView(sync: model.sync)
                case .assistant:
                    AssistantSettingsView(assistant: model.assistant)
                case .sideTools:
                    SideToolsSettingsView()
                }
            }
        }
    }

    private static let website = URL(string: "https://shellrs.com")!
    private static let source = URL(string: "https://github.com/since2006/shellrs-ios")!

    private static var version: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }
}

/// The ads: buying them away, restoring that, and changing the answer
/// given to the consent form where the law asks for one.
private struct AdsSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let purchases = model.purchases
        Section {
            if purchases.configuration.isConfigured {
                if purchases.adsRemoved {
                    Label("已去除广告", systemImage: "checkmark.seal.fill")
                } else {
                    Button {
                        Task { await purchases.purchase() }
                    } label: {
                        LabeledContent {
                            if let price = purchases.product?.displayPrice {
                                Text(price)
                            }
                        } label: {
                            Text("去除广告")
                        }
                    }
                    .disabled(purchases.working || purchases.adRemoval == .unknown)
                }
                Button("恢复购买") {
                    Task { await purchases.restore() }
                }
                .disabled(purchases.working)
            }
            if let notice = purchases.notice {
                Text(notice).font(.footnote)
            }
        } footer: {
            Text("ShellRS 的全部功能免费，广告用来支持开发。去除广告是一次性购买，同一 Apple 账户的设备都可以恢复。")
        }
    }
}

/// Sync in a word, beside its row.
private struct SyncSummary: View {
    let sync: SyncModel

    var body: some View {
        if sync.attention != nil {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(.orange)
                .accessibilityLabel(Text("需要处理"))
        } else if sync.location == nil {
            Text("未开启")
        } else if sync.syncing {
            Text("正在同步…")
        } else if case .failed = sync.phase {
            Text("未能同步")
                .foregroundStyle(.red)
        } else {
            Text("已开启")
        }
    }
}
