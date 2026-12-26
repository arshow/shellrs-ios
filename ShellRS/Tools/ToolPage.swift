import SwiftUI
import UIKit

/// A tool's page, wherever it is: its bar, with what it is on under its
/// name, what it does, and a way out; then what it shows, `notice` said
/// over it for a moment.
struct ToolPage<Actions: View, Content: View>: View {
    let title: String
    var subtitle: String?
    /// The subtitle's colour, where it says something is not well.
    var subtitleColor = Color.secondary
    @Binding var notice: String?
    let close: () -> Void
    @ViewBuilder let actions: () -> Actions
    @ViewBuilder let content: () -> Content

    var body: some View {
        NavigationStack {
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("关闭", systemImage: "xmark", action: close)
                    }
                    ToolbarItem(placement: .principal) {
                        ToolTitle(title: title, subtitle: subtitle, color: subtitleColor)
                    }
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        actions()
                    }
                }
                .toolNotice($notice)
        }
    }
}

struct ToolTitle: View {
    let title: String
    var subtitle: String?
    var color = Color.secondary

    var body: some View {
        VStack(spacing: 0) {
            Text(verbatim: title)
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.middle)
            if let subtitle, !subtitle.isEmpty {
                Text(verbatim: subtitle)
                    .font(.caption2)
                    .foregroundStyle(color)
                    .lineLimit(1)
            }
        }
    }
}

/// A tool's 刷新, turning while it reads.
struct RefreshButton: View {
    let reading: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            if reading {
                ProgressView()
            } else {
                Label("刷新", systemImage: "arrow.clockwise")
            }
        }
        .disabled(reading)
    }
}

/// The bar's 搜索, which shows or puts away the box under the bar; put
/// away, it searches for nothing.
struct SearchButton: View {
    @Binding var searching: Bool
    @Binding var query: String

    var body: some View {
        Button {
            searching.toggle()
            if !searching { query = "" }
        } label: {
            Label("搜索", systemImage: searching ? "magnifyingglass.circle.fill" : "magnifyingglass")
        }
    }
}

/// The search box under a tool's bar, focused when it opens.
struct ToolSearchField: View {
    let prompt: String
    @Binding var query: String
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(text: $query, prompt: Text(verbatim: prompt)) { Text(verbatim: prompt) }
                .focused($focused)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
            if !query.isEmpty {
                Button("清除", systemImage: "xmark.circle.fill") { query = "" }
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.secondary)
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.horizontal)
        .padding(.vertical, 6)
        .onAppear { focused = true }
    }
}

/// What a tool shows of its host: `content` of what it `read`, under why a
/// later reading failed; with nothing to show, why (`words` says it for the
/// tool), or that it is reading.
struct ToolContent<Read, Content: View>: View {
    let read: Read?
    let unread: ToolProblem?
    let icon: String
    let words: (ToolProblem) -> String
    @ViewBuilder let content: (Read) -> Content

    var body: some View {
        if let read, stillSays {
            VStack(spacing: 0) {
                if let unread {
                    Text(verbatim: words(unread))
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal)
                        .padding(.vertical, 8)
                }
                content(read)
            }
        } else if let unread {
            ContentUnavailableView {
                Label {
                    Text(verbatim: words(unread)).font(.callout)
                } icon: {
                    Image(systemName: unread == .notConnected ? "bolt.horizontal" : icon)
                }
            }
        } else {
            ProgressView()
        }
    }

    /// What was read before a failed reading still says something.
    private var stillSays: Bool {
        switch unread {
        case nil, .failed: true
        case .notConnected, .missing, .unsupported: false
        }
    }
}

/// A line in an empty list: nothing the search or the tab lets through.
struct ToolNote: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .listRowSeparator(.hidden)
    }
}

/// A line over a list that says something of all of it.
struct ToolRemark: View {
    let text: String
    var color = Color.secondary

    var body: some View {
        Text(verbatim: text)
            .font(.footnote)
            .foregroundStyle(color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal)
            .padding(.vertical, 4)
    }
}

/// A state in a soft tag of its colour.
struct StateTag: View {
    let text: String
    let color: Color

    init(_ text: String, _ color: Color) {
        self.text = text
        self.color = color
    }

    var body: some View {
        Text(verbatim: text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(color)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
    }
}

/// Tabs over a list as a row of chips that scrolls, each with how many are
/// under it.
struct ToolTabs<Tab: Hashable>: View {
    let tabs: [Tab]
    @Binding var selection: Tab
    let label: (Tab) -> String

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(tabs, id: \.self) { tab in
                    let selected = tab == selection
                    Button {
                        selection = tab
                    } label: {
                        Text(verbatim: label(tab))
                            .font(.subheadline)
                            .monospacedDigit()
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .foregroundStyle(selected ? Color.white : Color.primary)
                            .background(
                                selected ? Color.accentColor : Color.secondary.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 6)
        }
    }
}

/// A heading in a tool's list, with how many are under it.
struct ToolHeading: View {
    let title: String
    var count: Int?

    var body: some View {
        Text(verbatim: count.map { "\(title) \($0)" } ?? title)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            .textCase(nil)
    }
}

/// An icon's button in a row of a list, whose rest opens the row; it turns
/// while `busy`.
struct RowButton: View {
    let title: String
    let icon: String
    var role: ButtonRole?
    let action: () -> Void

    var body: some View {
        Button(role: role, action: action) {
            Image(systemName: icon)
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(Text(verbatim: title))
    }
}

// MARK: Details

/// A field of a thing's details: what it is, and its value to select from.
struct DetailField: View {
    let label: String
    let value: String

    init(_ label: String, _ value: String) {
        self.label = label
        self.value = value
    }

    var body: some View {
        LabeledContent {
            Text(verbatim: value)
                .textSelection(.enabled)
                .multilineTextAlignment(.trailing)
        } label: {
            Text(verbatim: label)
        }
    }
}

/// What a program printed, in its own face, to select from.
struct Printed: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .font(.system(.caption, design: .monospaced))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A log, shown from its newest lines, the last.
struct PrintedLog: View {
    let text: String

    var body: some View {
        ScrollView {
            Printed(text: text)
                .padding()
        }
        .defaultScrollAnchor(.bottom)
    }
}

/// A thing's details or its log, `read` in full, why it could not be, or
/// that it is on its way.
struct ReadDetails<T, Content: View>: View {
    let read: Result<T, Unread>?
    @ViewBuilder let content: (T) -> Content

    var body: some View {
        Group {
            switch read {
            case nil:
                ProgressView()
            case .success(let read):
                content(read)
            case .failure(let why):
                Text(verbatim: why.words)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The details of one thing of a tool's list, in a sheet: what can be done
/// to it along the bottom. What a command did or could not do is said here
/// while it shows.
struct DetailsSheet<Actions: View, Commands: View, Content: View>: View {
    let title: String
    let subtitle: String
    @Binding var notice: String?
    @Binding var problem: String?
    @ViewBuilder var actions: () -> Actions
    @ViewBuilder let commands: () -> Commands
    @ViewBuilder let content: () -> Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            content()
                // Above the commands, not over them.
                .toolNotice($notice)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            commands()
                        }
                        .buttonStyle(.bordered)
                        .padding(.horizontal)
                        .padding(.vertical, 10)
                    }
                    .background(.bar)
                }
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("关闭", systemImage: "xmark") { dismiss() }
                    }
                    ToolbarItem(placement: .principal) {
                        ToolTitle(title: title, subtitle: subtitle)
                    }
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        actions()
                    }
                }
        }
        .problemAlert($problem)
    }
}

// MARK: Saying and asking

/// Something that takes something away, done once the user agrees.
struct Asked {
    let title: String
    let message: String
    let button: String
    let run: () -> Void
}

extension View {
    func asks(_ asked: Binding<Asked?>) -> some View {
        confirmation(
            Text(verbatim: asked.wrappedValue?.title ?? ""),
            isPresented: Binding(get: { asked.wrappedValue != nil }, set: { if !$0 { asked.wrappedValue = nil } }),
            presenting: asked.wrappedValue
        ) { each in
            Button(role: .destructive, action: each.run) { Text(verbatim: each.button) }
        } message: { each in
            Text(verbatim: each.message)
        }
    }

    /// What a command could not do, until the user has seen it.
    func problemAlert(_ problem: Binding<String?>) -> some View {
        alert(
            "出错了",
            isPresented: Binding(get: { problem.wrappedValue != nil }, set: { if !$0 { problem.wrappedValue = nil } }),
            presenting: problem.wrappedValue
        ) { _ in
            Button("好") {}
        } message: { problem in
            Text(verbatim: problem)
        }
    }

    /// Says `notice` along the bottom for a moment, as Android's toast.
    func toolNotice(_ notice: Binding<String?>) -> some View {
        modifier(ToolNotice(notice: notice))
    }

    /// Runs `watch` while the tool shows, `session` is connected and the
    /// app is in front: nothing runs on the host for a list nobody looks
    /// at. `away` when the terminal is not connected.
    func whileConnected(
        _ session: TerminalSession, away: @escaping @MainActor () -> Void,
        watch: @escaping @MainActor () async -> Void
    ) -> some View {
        modifier(WhileConnected(session: session, away: away, watch: watch))
    }
}

private struct ToolNotice: ViewModifier {
    @Binding var notice: String?

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let notice {
                    Text(verbatim: notice)
                        .font(.footnote)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .shadow(color: .black.opacity(0.15), radius: 8, y: 2)
                        .padding()
                        .transition(.opacity)
                        .allowsHitTesting(false)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: notice)
            .task(id: notice) {
                guard let notice else { return }
                UIAccessibility.post(notification: .announcement, argument: notice)
                try? await Task.sleep(for: .seconds(3))
                if !Task.isCancelled { self.notice = nil }
            }
    }
}

private struct WhileConnected: ViewModifier {
    let session: TerminalSession
    let away: @MainActor () -> Void
    let watch: @MainActor () async -> Void
    @Environment(\.scenePhase) private var phase

    private struct Turn: Equatable {
        let connected: Bool
        let front: Bool
    }

    func body(content: Content) -> some View {
        let turn = Turn(connected: session.state == .connected, front: phase != .background)
        content.task(id: turn) {
            if !turn.connected {
                away()
            } else if turn.front {
                await watch()
            }
        }
    }
}
