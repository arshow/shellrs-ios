import Foundation
import Observation
import ShellRSCore
import UIKit

/// What the window shows: a narrow one's tabs, or the page chosen in the
/// sidebar of a wide one, as an admin console's menu. A narrow window has
/// no tab for the credentials: they are in its settings.
enum AppTab: Hashable {
    case status
    case hosts
    /// The terminals open, one of them shown in their place until 收起;
    /// on a wide window the hosts connected lately while none is open.
    case terminals
    case credentials
    case settings
}

/// What a command asks of the host list.
enum HostListRequest: Equatable {
    case newHost
    case newGroup
    case search
}

/// What the app holds while it runs: the core, the saved hosts, sync and
/// the terminals open.
@MainActor
@Observable
final class AppModel {
    let core: Core
    let hosts: HostsModel
    let purchases: PurchaseModel
    let ads: AdsModel
    let sync: SyncModel
    let status: StatusModel
    /// AI 助手: the model services and this device's choices.
    let assistant: AssistantModel
    /// 命令片段, kept with the hosts and synced with them.
    let snippets: SnippetsModel
    /// 状态 first, once it has hosts to show; the hosts until then. A wide
    /// window opens on its terminals: the hosts connected lately.
    var tab = AppTab.hosts
    var settingsPath: [SettingsRoute] = []
    var statusPath: [StatusRoute] = []
    /// The terminals open, oldest first.
    private(set) var sessions: [TerminalSession] = []
    /// The terminal chosen last: over the tabs of a narrow window, in the
    /// place of the list on a wide window's terminals' page.
    var shownSession: TerminalSession? {
        didSet {
            if shownSession !== oldValue {
                oldValue?.surface.dismissInput()
                terminalPresented = shownSession != nil
                // A wide window shows it on its terminals' page.
                if isWide, shownSession != nil {
                    tab = .terminals
                }
            }
        }
    }
    /// Whether the terminal chosen is shown rather than the list of them,
    /// in either layout. The choice survives 收起 and changes of layout.
    var terminalPresented = false
    private(set) var layout = AppLayout.compact
    /// Whether the window has been measured: the first time, a wide one
    /// opens on its terminals.
    @ObservationIgnored private var laidOut = false
    var sheet: AppSheet?
    let hostListState = HostListState()
    let credentialListState = CredentialListState()
    /// Whether the window is a wide one: a sidebar and the page chosen in
    /// it beside, rather than the iPhone's tabs.
    var isWide: Bool { layout.isWide }
    /// Whether a wide window shows its sidebar; hidden, the page has the
    /// width.
    var sidebarShown = true
    /// The tool that shows with the terminal shown: beside it on a wide
    /// window as the desktop's right sidebar, under or over it otherwise.
    /// Kept by host as the desktop keeps its right sidebar: a terminal shown
    /// shows what its host's showed, and a host never shown one shows none.
    var sideTool: SideTool? {
        get {
            shownSession.flatMap { sideTools[$0.host.id] }
        }
        set {
            guard let host = shownSession?.host.id else {
                return
            }
            sideTools[host] = newValue
        }
    }
    /// What each host's terminals show beside them, while the app runs: its
    /// terminals do not outlive it either.
    private var sideTools: [UInt64: SideTool] = [:] {
        didSet {
            for (host, tool) in sideTools where oldValue[host] != tool {
                lastSideTools[host] = tool
            }
        }
    }
    /// The tool each host showed last, for the right sidebar to open on again.
    @ObservationIgnored private var lastSideTools: [UInt64: SideTool] = [:]

    /// 设置 › 侧栏功能: the tools' order, by `SideTool.key`; empty for the
    /// desktop's. This device's own, not synced.
    private var toolOrder: [String] {
        didSet { defaults.set(toolOrder, forKey: Self.sideToolOrderKey) }
    }
    /// 设置 › 侧栏功能: the tools not offered, by `SideTool.key`.
    private var hiddenTools: Set<String> {
        didSet {
            // As it came is no choice of the user's.
            defaults.set(
                hiddenTools == SideTool.hiddenAtFirst ? nil : hiddenTools.sorted(),
                forKey: Self.hiddenSideToolsKey)
        }
    }

    /// Every tool in the order 设置 › 侧栏功能 gives them: the keys it
    /// keeps, unknown ones passed over, the rest after in the desktop's order.
    var orderedSideTools: [SideTool] {
        var tools: [SideTool] = []
        for tool in toolOrder.compactMap(SideTool.init(rawValue:)) + SideTool.allCases
        where !tools.contains(tool) {
            tools.append(tool)
        }
        return tools
    }

    /// The tools a terminal offers, in their order.
    var sideToolsShown: [SideTool] {
        orderedSideTools.filter { !hiddenTools.contains($0.key) }
    }

    func isSideToolShown(_ tool: SideTool) -> Bool {
        !hiddenTools.contains(tool.key)
    }

    /// Offers `tool` beside the terminals or not; one put away while beside
    /// a terminal goes.
    func setSideToolShown(_ tool: SideTool, _ shown: Bool) {
        if shown {
            hiddenTools.remove(tool.key)
        } else {
            hiddenTools.insert(tool.key)
            sideTools = sideTools.filter { $0.value != tool }
        }
    }

    /// Moves `tool` to `index` among them all, as 设置 › 侧栏功能 orders them.
    func moveSideTool(_ tool: SideTool, to index: Int) {
        var order = orderedSideTools
        order.removeAll { $0 == tool }
        order.insert(tool, at: min(max(index, 0), order.count))
        // The desktop's own order is no choice of the user's.
        toolOrder = order == SideTool.allCases ? [] : order.map(\.key)
    }

    /// Whether 侧栏功能 is as it came: the desktop's tools, in its order.
    var sideToolsAreDefault: Bool {
        orderedSideTools == SideTool.allCases && hiddenTools == SideTool.hiddenAtFirst
    }

    func resetSideTools() {
        toolOrder = []
        hiddenTools = SideTool.hiddenAtFirst
    }

    /// Whether the files of the terminal shown are shown beside or over it.
    var showsFiles: Bool {
        get { sideTool == .files }
        set { show(.files, newValue) }
    }

    /// Whether AI 助手 is shown beside or over the terminal shown.
    var showsAssistant: Bool {
        get { sideTool == .assistant }
        set { show(.assistant, newValue) }
    }

    private func show(_ tool: SideTool, _ shown: Bool) {
        if shown {
            sideTool = tool
        } else if sideTool == tool {
            sideTool = nil
        }
    }

    /// One stable sheet host outside both layout branches. Authentication can wait
    /// behind an editor, but a fold never answers or cancels its prompt.
    var presentedSheet: AppSheet? {
        if let sheet { return sheet }
        if let session = shownSession, terminalPresented,
            let prompt = session.prompt
        {
            return .login(session, prompt)
        }
        return nil
    }

    func dismissSheet() {
        // Authentication has explicit buttons and disallows interactive dismissal.
        // A system presentation update must never be treated as a user cancellation.
        sheet = nil
    }

    func updateLayout(_ layout: AppLayout) {
        let wasWide = isWide
        let first = !laidOut
        laidOut = true
        self.layout = layout
        if first, isWide {
            // As the desktop's start page: the hosts connected lately.
            tab = .terminals
        } else if wasWide && !isWide {
            // The terminal over the tabs only if it was the page shown.
            terminalPresented = terminalPresented && shownSession != nil && tab == .terminals
            if tab == .credentials {
                tab = .settings
                settingsPath = [.credentials]
            }
        } else if !wasWide && isWide {
            if terminalPresented {
                tab = .terminals
            } else if tab == .settings, settingsPath.first == .credentials {
                tab = .credentials
                settingsPath = []
            }
        }
    }

    /// Shows `session` in the place of the list, as a tap on it does.
    func show(_ session: TerminalSession) {
        shownSession = session
        terminalsForward()
    }

    /// 收起: back to the list, the terminal still chosen and connected.
    func hideTerminal() {
        shownSession?.surface.dismissInput()
        terminalPresented = false
    }

    /// The tool beside the terminal in sight, if one is.
    private var toolInSight: SideTool? {
        terminalShown ? sideTool : nil
    }

    /// The tool in sight that takes room beside the terminal: one docked
    /// under it takes none.
    private var toolBeside: SideTool? {
        sideToolDocked ? nil : toolInSight
    }

    /// Whether the sidebar is in sight: put away for the tool beside the
    /// terminal where there is no room for both.
    var sidebarVisible: Bool {
        layout.showsSidebar(requested: sidebarShown, pane: toolBeside?.width)
    }

    /// Whether a wide window has room for a tool beside the terminal: its
    /// bar has 侧栏 then, else a narrow window's 工具 menu.
    var sideToolsFitBeside: Bool {
        layout.fitsFilesBesideTerminal
    }

    /// Whether the tool shown is beside the terminal, with room for both.
    var sideToolBeside: Bool {
        toolInSight.map { layout.fitsBesideTerminal(pane: $0.width) } ?? false
    }

    /// Whether the tool shown is under the terminal, as on an iPhone: no
    /// room beside it, and one of those that dock.
    var sideToolDocked: Bool {
        toolInSight.map { $0.docked && !layout.fitsBesideTerminal(pane: $0.width) } ?? false
    }

    /// Whether the terminal chosen is in sight: over a narrow window's
    /// tabs, or on a wide window's terminals' page.
    var terminalShown: Bool {
        shownSession != nil && terminalPresented && (!isWide || tab == .terminals)
    }

    /// Whether the tool beside the terminal takes the whole window: the two
    /// do not fit side by side, and it does not dock.
    var sideToolCoversTerminal: Bool {
        toolInSight.map { !$0.docked && !layout.fitsBesideTerminal(pane: $0.width) } ?? false
    }

    var filesCoverTerminal: Bool {
        showsFiles && sideToolCoversTerminal
    }

    var terminalInputAllowed: Bool {
        guard presentedSheet == nil, !sideToolCoversTerminal else { return false }
        if showsFiles, let files = shownSession?.files {
            let folder = files.folderState(for: files.path.last ?? "/")
            if folder.naming != nil || folder.importing || !folder.deleting.isEmpty
                || files.question != nil || files.preview != nil || files.notice != nil
            {
                return false
            }
        }
        return hostListState.deleting == nil && credentialListState.deleting == nil
    }

    func setSidebarVisible(_ visible: Bool) {
        // Automatic space budgeting is temporary, not a change in preference.
        if let beside = toolBeside, !layout.fitsThreeColumns(pane: beside.width) {
            if !visible { return }
            sideTool = nil
        }
        sidebarShown = visible
    }
    /// What a command asks of the host list, which does it once shown.
    var hostListRequest: HostListRequest?
    /// The terminals' text size in points, the same in all of them; this
    /// device's own, not synced.
    var fontSize: Double {
        didSet {
            defaults.set(fontSize, forKey: Self.fontSizeKey)
            for session in sessions {
                session.surface.fontSize = fontSize
            }
        }
    }

    /// Kept locally with the terminal size, independent of cloud sync.
    var appearance: AppAppearance {
        didSet { defaults.set(appearance.rawValue, forKey: Self.appearanceKey) }
    }

    /// The desktop's default text size and range.
    static let defaultFontSize = 13.0
    static let fontSizes = 10.0...28.0
    private static let fontSizeKey = "terminalFontSize"
    private static let appearanceKey = "appAppearance"
    private static let sideToolOrderKey = "sideToolOrder"
    private static let hiddenSideToolsKey = "hiddenSideTools"
    @ObservationIgnored private let defaults: UserDefaults

    init(
        core: Core, deviceName: String, defaults: UserDefaults = .standard,
        purchases: PurchaseModel = PurchaseModel(), ads: AdsModel = AdsModel()
    ) {
        self.purchases = purchases
        self.ads = ads
        self.core = core
        self.defaults = defaults
        appearance = defaults.string(forKey: Self.appearanceKey).flatMap(AppAppearance.init(rawValue:)) ?? .system
        let saved = defaults.double(forKey: Self.fontSizeKey)
        fontSize = Self.fontSizes.contains(saved) ? saved : Self.defaultFontSize
        toolOrder = defaults.stringArray(forKey: Self.sideToolOrderKey) ?? []
        hiddenTools = defaults.stringArray(forKey: Self.hiddenSideToolsKey).map(Set.init) ?? SideTool.hiddenAtFirst
        hosts = HostsModel(store: core.store())
        let snippets = SnippetsModel(store: hosts.store)
        self.snippets = snippets
        sync = SyncModel(service: core.sync(), deviceName: deviceName)
        let status = StatusModel(core: core, hosts: hosts, defaults: defaults)
        self.status = status
        let assistant = AssistantModel(core: core, store: hosts.store, defaults: defaults)
        self.assistant = assistant
        hosts.onChange = { [sync, status, assistant, snippets] in
            sync.storeChanged()
            status.hostsChanged()
            assistant.reload()
            snippets.reload()
        }
        if !status.shownHosts.isEmpty {
            tab = .status
        }
        assistant.onConversationDeleted = { [weak self] id in
            for session in self?.sessions ?? [] {
                session.assistant?.conversationGone(id)
            }
        }
    }

    /// Opens the core on the app's data folder and keychain.
    static func open() throws -> AppModel {
        LocalFolders.clearLeftovers()
        let deviceName = UIDevice.current.name
        let config = CoreConfig(
            dataDir: DataFolder.url.path,
            deviceName: deviceName,
            platform: "ios",
            appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
                as? String ?? "0"
        )
        return AppModel(
            core: try Core(config: config, keychain: AppKeychain()), deviceName: deviceName)
    }

    /// Opens a terminal on `host` and shows it. Only SSH connects here: a
    /// Telnet host fails with `StoreError.NotSsh`.
    func connect(_ host: Host) throws {
        guard host.isSsh else {
            throw StoreError.NotSsh
        }
        let session = TerminalSession(host: host, core: core, fontSize: fontSize)
        session.onClose = { [weak self, weak session] in
            if let self, let session {
                close(session)
            }
        }
        sessions.append(session)
        shownSession = session
        session.start()
    }

    /// The host a terminal is wanted on that has some open already, until the
    /// user chose one of them or another.
    var askingToOpen: Host?

    /// The terminals open on `host`, the disconnected ones too, in the list's
    /// order.
    func sessions(on host: Host) -> [TerminalSession] {
        sessions.filter { $0.host.id == host.id }
    }

    /// Opens a terminal on `host`, as a tap on it in the hosts does. One with
    /// terminals open already asks first, through `askingToOpen`.
    func openTerminal(on host: Host) throws {
        if host.isSsh, !sessions(on: host).isEmpty {
            askingToOpen = host
        } else {
            try connect(host)
        }
    }

    /// The app came back to the foreground: the connections may have died
    /// while it was away, and sync may be due.
    func cameForward() {
        Task {
            await purchases.refresh()
            await ads.cameForward()
        }
        for session in sessions {
            Task {
                await session.checkAlive()
            }
        }
        sync.cameForward()
        status.cameForward()
    }

    /// The app is going to the background, where iOS soon suspends it.
    func wentToBackground() {
        sync.goingToBackground()
        status.wentToBackground()
    }

    /// Whether a command may show the host list or the settings now: not
    /// under the terminal over a narrow window, nor behind a sheet.
    var canPresent: Bool {
        presentedSheet == nil && (isWide || !terminalPresented)
    }

    /// Shows the host list, and has it do `request`: ⌘N, ⌘⇧N, ⌘K.
    func request(_ request: HostListRequest) {
        guard canPresent else {
            return
        }
        tab = .hosts
        hostListRequest = request
    }

    /// ⌘,: the settings' page or tab.
    func openSettings() {
        guard canPresent else {
            return
        }
        tab = .settings
    }

    /// 去除广告 under an ad: the settings, where the purchase is.
    func openAdSettings() {
        settingsPath = []
        openSettings()
    }

    /// ⌘B: only a wide window has the sidebar.
    func toggleSidebar() {
        if isWide {
            setSidebarVisible(!sidebarVisible)
        }
    }

    /// The terminal bar's 工具 menu and the sidebar's icons: `tool` shown, or
    /// put away if it is the one shown.
    func pick(_ tool: SideTool) {
        if terminalShown {
            show(tool, sideTool != tool)
        }
    }

    /// The terminal bar's 侧栏 and ⌘⌥B: the right sidebar of the terminal
    /// shown on a wide window put away, or shown on the tool its host showed
    /// last, else the first offered.
    func toggleRightSidebar() {
        guard isWide, terminalShown else {
            return
        }
        if sideTool != nil {
            sideTool = nil
            return
        }
        let shown = sideToolsShown
        let last = shownSession.flatMap { lastSideTools[$0.host.id] }
        sideTool = last.flatMap { shown.contains($0) ? $0 : nil } ?? shown.first
    }

    /// The AI 助手 settings, as the panel beside a terminal opens them to
    /// set it up: a narrow window puts the terminal away first.
    func openAssistantSettings() {
        if !isWide {
            hideTerminal()
        }
        tab = .settings
        settingsPath = [.assistant]
    }

    /// ⌘W: closes the terminal in sight, not one put away or behind
    /// another page of a wide window.
    func closeShown() {
        if let shownSession, terminalShown {
            close(shownSession)
        }
    }

    /// ⌘= / ⌘- / ⌘0: a point bigger or smaller, within the range, or back
    /// to the default.
    func biggerText() {
        fontSize = min(fontSize + 1, Self.fontSizes.upperBound)
    }

    func smallerText() {
        fontSize = max(fontSize - 1, Self.fontSizes.lowerBound)
    }

    func defaultText() {
        fontSize = Self.defaultFontSize
    }

    /// Opens the sync page on what sync waits for the user to settle.
    func reviewSync() {
        tab = .settings
        settingsPath = [.sync]
        sync.reviewRequested = true
    }

    /// Ends `session` and forgets it. Closing the terminal shown goes back
    /// to the list, in either layout.
    func close(_ session: TerminalSession) {
        guard let index = sessions.firstIndex(where: { $0 === session }) else {
            return
        }
        end(session)
        sessions.remove(at: index)
        if shownSession === session {
            shownSession = nil
        }
    }

    /// Shows the `number`th terminal, from 1: ⌘1 to ⌘8 go to that one and
    /// ⌘9 to the last, as in a browser. One that is not there does nothing.
    func selectTerminal(_ number: Int) {
        if number == 9 {
            shownSession = sessions.last ?? shownSession
        } else if sessions.indices.contains(number - 1) {
            shownSession = sessions[number - 1]
        } else {
            return
        }
        terminalsForward()
    }

    /// Shows the next terminal, round to the first.
    func selectNext() {
        step(by: 1)
    }

    /// Shows the previous terminal, round to the last.
    func selectPrevious() {
        step(by: -1)
    }

    private func step(by offset: Int) {
        guard !sessions.isEmpty else {
            return
        }
        defer { terminalsForward() }
        guard let index = sessions.firstIndex(where: { $0 === shownSession }) else {
            shownSession = offset > 0 ? sessions.first : sessions.last
            return
        }
        let count = sessions.count
        shownSession = sessions[(index + offset + count) % count]
    }

    /// A terminal chosen is shown, even the one chosen already: over a
    /// narrow window's tabs, on a wide window's terminals' page.
    private func terminalsForward() {
        guard shownSession != nil else { return }
        terminalPresented = true
        if isWide {
            tab = .terminals
        }
    }

    private func end(_ session: TerminalSession) {
        if case .login(let owner, _) = sheet, owner === session { sheet = nil }
        if let files = session.files {
            switch sheet {
            case .transfers(let owner), .downloads(let owner), .file(let owner, _):
                if owner === files { sheet = nil }
            default: break
            }
        }
        session.files?.end()
        session.assistant?.end()
        session.disconnect()
    }
}

/// Where the core keeps its data: Application Support/ShellRS.
enum DataFolder {
    static var url: URL {
        URL.applicationSupportDirectory.appending(path: "ShellRS", directoryHint: .isDirectory)
    }
}
