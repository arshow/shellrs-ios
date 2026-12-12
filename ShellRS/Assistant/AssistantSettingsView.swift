import ShellRSCore
import SwiftUI

/// 设置 › AI 助手, as the desktop's: 启用 AI 助手 first, then the model
/// services (which sync), the model new conversations use and 批准方式
/// (this device's own), and deleting every conversation.
struct AssistantSettingsView: View {
    let assistant: AssistantModel

    @Environment(AppModel.self) private var model
    @State private var deleting: AiProvider?
    @State private var askingFullAccess = false
    @State private var askingDeleteAll = false
    @State private var failure: String?

    var body: some View {
        @Bindable var assistant = assistant
        Form {
            Section {
                Toggle("启用 AI 助手", isOn: $assistant.enabled)
            } footer: {
                Text("打开后才能在 SSH 终端旁使用 AI 助手：它读取终端，按批准方式在这台主机上执行命令、读取文件。")
            }

            Section {
                ForEach(assistant.providers, id: \.publicId) { provider in
                    Button {
                        model.sheet = .aiProvider(.edit(provider))
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: provider.name)
                                .foregroundStyle(Color.primary)
                            Text(verbatim: provider.summary)
                                .font(.footnote)
                                .foregroundStyle(Color.secondary)
                                .lineLimit(2)
                        }
                    }
                    .swipeActions {
                        Button("删除", role: .destructive) {
                            deleting = provider
                        }
                    }
                    .contextMenu {
                        Button("编辑", systemImage: "pencil") {
                            model.sheet = .aiProvider(.edit(provider))
                        }
                        Button("删除", systemImage: "trash", role: .destructive) {
                            deleting = provider
                        }
                    }
                }
                Button("新建模型服务…", systemImage: "plus") {
                    model.sheet = .aiProvider(.new)
                }
            } header: {
                Text("模型服务")
            } footer: {
                Text(
                    assistant.providers.isEmpty
                        ? String(localized: "还没有模型服务。添加 Anthropic、OpenAI 或兼容它们的服务，如 DeepSeek、电脑上的 Ollama。")
                        : String(localized: "模型服务和它们的 API Key 开启同步时会同步到其他设备。"))
            }

            if let chosen = assistant.defaultModel {
                Section {
                    Picker(
                        "默认模型",
                        selection: Binding(get: { chosen }, set: { assistant.setDefaultModel($0) })
                    ) {
                        ForEach(assistant.providers, id: \.publicId) { provider in
                            Section(provider.name) {
                                ForEach(provider.models, id: \.self) { name in
                                    Text(verbatim: name)
                                        .tag(ModelChoice(provider: provider, model: name))
                                }
                            }
                        }
                    }
                } footer: {
                    Text("新对话用这个模型，每个对话里也可以换。")
                }
            }

            Section {
                Picker(
                    "批准方式",
                    selection: Binding(
                        get: { assistant.approval },
                        set: { approval in
                            if approval == .fullAccess, assistant.approval != .fullAccess {
                                askingFullAccess = true
                            } else {
                                assistant.approval = approval
                            }
                        })
                ) {
                    ForEach(Approval.all, id: \.self) { approval in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: approval.label)
                            Text(verbatim: approval.note)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        .tag(approval)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } header: {
                Text("批准方式")
            }

            Section {
                Button("删除全部对话…", role: .destructive) {
                    askingDeleteAll = true
                }
            } header: {
                Text("对话")
            } footer: {
                Text("对话只存在这台设备上，不同步。")
            }
        }
        .navigationTitle("AI 助手")
        .confirmation(
            Text("删除模型服务「\(deleting?.name ?? "")」？"),
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            presenting: deleting
        ) { provider in
            Button("删除", role: .destructive) {
                do {
                    try assistant.delete(provider)
                } catch {
                    failure = Describe.store(error)
                }
            }
        } message: { _ in
            Text("它的 API Key 也会从钥匙串删除，开启同步时其他设备上的也会删除。用过它的对话还在。")
        }
        .alert("改为完全访问权限？", isPresented: $askingFullAccess) {
            Button("改为完全访问权限", role: .destructive) {
                assistant.approval = .fullAccess
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("模型执行任何命令、读取任何文件都不再询问，包括删除文件、停止服务和重启。服务器上的内容可能诱导模型做这些事。")
        }
        .confirmation(Text("删除全部对话？"), isPresented: $askingDeleteAll) {
            Button("删除全部对话", role: .destructive) {
                do {
                    try assistant.deleteAllConversations()
                } catch {
                    failure = Describe.assistant(error)
                }
            }
        } message: {
            Text("这台设备上保存的 AI 助手对话都会删除，不能恢复。")
        }
        .alert(
            "出错了", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } }),
            presenting: failure
        ) { _ in
            Button("好") {}
        } message: { failure in
            Text(verbatim: failure)
        }
    }
}
