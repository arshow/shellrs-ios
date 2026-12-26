import SwiftUI

/// 设置 › 侧栏功能: which tools a terminal offers, and in what order. This
/// device's own, not synced.
struct SideToolsSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        List {
            Section {
                ForEach(model.orderedSideTools, id: \.self) { tool in
                    Toggle(
                        isOn: Binding(
                            get: { model.isSideToolShown(tool) },
                            set: { model.setSideToolShown(tool, $0) })
                    ) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: tool.title)
                                Text(verbatim: tool.summary)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: tool.icon)
                        }
                    }
                }
                .onMove { from, to in
                    guard let index = from.first else { return }
                    // `to` counts the row moved, still in its old place.
                    model.moveSideTool(model.orderedSideTools[index], to: to > index ? to - 1 : to)
                }
            } footer: {
                Text("显示或隐藏侧栏功能，按住拖动可调整顺序。")
            }
        }
        .navigationTitle("侧栏功能")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("恢复默认") { model.resetSideTools() }
                    .disabled(model.sideToolsAreDefault)
            }
        }
    }
}
