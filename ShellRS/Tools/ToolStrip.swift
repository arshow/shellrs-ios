import SwiftUI

/// The row of tools at the top of the sidebar beside a terminal on a wide
/// window, as the desktop's right sidebar has it: a tap shows another tool
/// in its place. The icons close up for all of them to be in sight; more
/// than that scroll, with half of one at the edge to say so.
struct ToolStrip: View {
    let tools: [SideTool]
    let shown: SideTool
    let session: TerminalSession
    let select: (SideTool) -> Void

    /// How wide each of `count` tools' icons is in `room`: 44, or as little
    /// as 32 for all of them to fit; else 44 or so, for the last in sight to
    /// be cut in half.
    static func iconWidth(room: Double, count: Int) -> Double {
        let even = room / Double(max(count, 1))
        return even >= 32 ? min(even, 44) : room / ((room / 44 - 0.5).rounded(.down) + 0.5)
    }

    var body: some View {
        GeometryReader { geometry in
            let width = Self.iconWidth(room: geometry.size.width - 8, count: tools.count)
            ScrollViewReader { scroll in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 0) {
                        ForEach(tools, id: \.self) { tool in
                            button(tool, width: width)
                        }
                    }
                    .padding(.horizontal, 4)
                }
                .onChange(of: shown, initial: true) {
                    scroll.scrollTo(shown, anchor: .center)
                }
            }
        }
        .frame(height: 44)
        .overlay(alignment: .bottom) { Divider() }
    }

    private func button(_ tool: SideTool, width: Double) -> some View {
        let selected = tool == shown
        return Button {
            select(tool)
        } label: {
            Image(systemName: tool.icon)
                .symbolVariant(selected ? .fill : .none)
                .font(.system(size: 15))
                .foregroundStyle(selected ? Color.accentColor : Color.primary)
                .frame(width: min(width, 40), height: 32)
                .background(
                    selected ? Color.accentColor.opacity(0.14) : .clear,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .frame(width: width, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect()
        .disabled(!selected && !tool.opens(on: session))
        .accessibilityLabel(Text(verbatim: tool.title))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The terminal bar's 工具, where there is no room beside the terminal: a
/// menu of what it offers, the one shown ticked.
struct ToolsMenu: View {
    let session: TerminalSession
    @Environment(AppModel.self) private var model

    var body: some View {
        Menu("工具", systemImage: "wrench.and.screwdriver") {
            ForEach(model.sideToolsShown, id: \.self) { tool in
                Toggle(
                    isOn: Binding(get: { model.sideTool == tool }, set: { _ in model.pick(tool) })
                ) {
                    Label { Text(verbatim: tool.title) } icon: { Image(systemName: tool.icon) }
                }
                .disabled(!tool.opens(on: session))
            }
        }
        .disabled(model.sideToolsShown.isEmpty)
    }
}

/// The terminal bar's way to its tools: 侧栏 where one goes beside it, the
/// 工具 menu otherwise.
struct ToolsButton: View {
    let session: TerminalSession
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.sideToolsFitBeside {
            Toggle(
                isOn: Binding(get: { model.sideTool != nil }, set: { _ in model.toggleRightSidebar() })
            ) {
                Label("侧栏", systemImage: "sidebar.right")
            }
            .toggleStyle(.button)
            .disabled(model.sideToolsShown.isEmpty && model.sideTool == nil)
        } else {
            ToolsMenu(session: session)
        }
    }
}

/// A terminal's page with the tool docked under it, half the window each,
/// in the app's own appearance: the terminal is dark whatever that is.
struct DockingTools<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 0) {
            content()
                .frame(maxHeight: .infinity)
            if model.sideToolDocked, let tool = model.sideTool, let session = model.shownSession {
                SideToolPane(tool: tool, session: session, place: .docked)
                    .environment(\.colorScheme, colorScheme)
                    .background(Color(.systemBackground).environment(\.colorScheme, colorScheme))
                    // Both are black in the dark.
                    .overlay(alignment: .top) {
                        Divider().environment(\.colorScheme, colorScheme)
                    }
                    .frame(maxHeight: .infinity)
                    .transition(.move(edge: .bottom))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: model.sideToolDocked)
    }
}
