import AppKit
import ApplicationServices
import SwiftUI
import Combine

/// Opt-in zero-overhead switch latency tracer (active ONLY when `CARDDECK_SWITCH_LOG_PATH` is explicitly set).
enum SwitchPerfTracer {
    private static let logURL: URL? = {
        guard let path = ProcessInfo.processInfo.environment["CARDDECK_SWITCH_LOG_PATH"], !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path)
    }()

    static func mark(_ stage: String, cardID: UUID, cardName: String? = nil, uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard let url = logURL else { return }
        var obj: [String: Any] = [
            "stage": stage,
            "cardID": cardID.uuidString,
            "uptime_ms": (uptime * 1000.0 * 1000.0).rounded() / 1000.0
        ]
        if let cardName { obj["card"] = cardName }
        guard let data = try? JSONSerialization.data(withJSONObject: obj),
              var line = String(data: data, encoding: .utf8) else { return }
        line.append("\n")
        if FileManager.default.fileExists(atPath: url.path) {
            if let fh = try? FileHandle(forWritingTo: url) {
                defer { try? fh.close() }
                _ = try? fh.seekToEnd()
                try? fh.write(contentsOf: Data(line.utf8))
            }
        } else {
            try? Data(line.utf8).write(to: url, options: .atomic)
        }
    }
}

@MainActor
final class DeckController: ObservableObject {
    let store: ConfigStore
    private let testing: Bool
    let desktop = DesktopEngine()
    let embedded = EmbeddedSessions()
    let windows = WorkspaceWindows()
    let keys = HotKeys()
    let dock = DockManager()
    let activity = ActivityMonitor()
    let themeSampler = AppThemeSampler()
    let hoverHUD = HoverTaskHUD()
    @Published var trusted = AXIsProcessTrusted()
    @Published var hidden = false
    @Published var notice: String?
    @Published var showRunningOnly = false
    @Published private(set) var revision = 0
    @Published private(set) var sampledThemeRevision = 0
    @Published private(set) var systemIsDark: Bool = (NSApp?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
    private var appearanceObservation: NSKeyValueObservation?
    private var workspace = CGRect(x: 0, y: 0, width: 1120, height: 740)
    private var dragStart = CGRect.zero
    private var dragOrigins: [(NSWindow, CGPoint)] = []
    private var lastSidebarFingerprint = 0
    private var ratioStart = 0.5
    private var lastConfig: DeckConfig?
    private var closedSessions = Set<UUID>()
    private var userClosedDesktopIDs = Set<UUID>()
    private var effectiveRatio: Double?
    private var peerFollowMove: Task<Void, Never>?
    private var recentCloseGuardUntil = 0.0
    private var visited = [UUID: Date]()
    private var reminded = Set<UUID>()
    private var subscription: AnyCancellable?
    private var clock: Timer?
    private var screens: NSObjectProtocol?
    private var spaceObserver: NSObjectProtocol?
    private var frameBeforeZoom: CGRect?
    private var noticeTask: Task<Void, Never>?
    private var pendingMove: Task<Void, Never>?
    private var pendingRender = false
    private var minimums: [UUID: CGSize] = [:]
    private var finishing = false
    @Published private(set) var workspacePage: String?
    @Published private var previousID: UUID?
    private var lastFocusedID: UUID?
    var previousCard: CardItem? { card(previousID) }
    private var previousWasRight = false
    private var recentIDs = [UUID]()
    private var resumeDesktopAfterSelection = false
    private var switchingUntil = 0.0
    @Published private var independentID: UUID?

    var detachmentCard: CardItem? {
        if let item = card(independentID), desktop.status(item) == .poppedOut { return item }
        if let item = card(lastFocusedID), shown.contains(where: { $0.id == item.id }), item.kind == .desktopApp { return item }
        return shown.first { $0.kind == .desktopApp }
    }

    func switchPrevious() {
        if let previousCard { select(previousCard, split: previousWasRight && right != nil) }
    }

    func toggleDetached() {
        guard let item = detachmentCard else { return }
        if desktop.status(item) == .poppedOut { reclaim(item) } else { pop(item) }
    }

    func reclaim(_ item: CardItem) {
        desktop.reclaim(item)
        independentID = nil
        select(item)
    }

    func selectAppWindow(_ card: CardItem, choiceID: String) {
        if workspacePage != nil { dismissPage() }
        if hidden { hidden = false; desktop.setWorkspaceHidden(false, cards: store.config.cards) }
        userClosedDesktopIDs.remove(card.id)
        if left?.id != card.id && right?.id != card.id {
            select(card)
        }
        let rect = (card.id == right?.id) ? (layout.right ?? layout.left) : layout.left
        if !desktop.selectWindow(for: card, choiceID: choiceID, rect: rect) {
            message("所选窗口已关闭，已刷新窗口列表。")
        }
    }

    var displayedCards: [CardItem] {
        let base = store.visibleCards
        guard showRunningOnly else { return base }
        return base.filter { status($0) != .idle }
    }

    func adjustTerminalFont(delta: Double) {
        let next = delta == 0 ? 13.5 : min(24, max(10, store.config.terminalFontSize + delta))
        store.config.terminalFontSize = next
        embedded.terminalFontSize = next
    }

    private var chooser: Switcher?
    var onMenuBarVisibilityChange: ((Bool) -> Void)?
    var narrow: Bool { store.config.collapsed }
    var left: CardItem? { card(store.config.leftID) }
    var right: CardItem? {
        guard left != nil, store.config.rightID != store.config.leftID else { return nil }
        return card(store.config.rightID)
    }
    var shown: [CardItem] { [left, right].compactMap { $0 } }

    private var preferredRailHeight: CGFloat? {
        guard store.config.railPosition != .top, store.config.railHeightMode == .floatingPill else { return nil }
        let cardsCount = store.visibleCards.count
        let splitExtra: CGFloat = right != nil ? (store.config.collapsed ? 36 : 36) : 0
        if store.config.collapsed {
            let topChrome: CGFloat = 86
            let cardsHeight: CGFloat = CGFloat(max(1, cardsCount)) * 49 + 18
            let bottomChrome: CGFloat = 148 + splitExtra
            return topChrome + cardsHeight + bottomChrome
        } else {
            let topChrome: CGFloat = 104
            let cardsHeight: CGFloat = CGFloat(max(2, cardsCount)) * 44 + 44
            let bottomChrome: CGFloat = 56 + splitExtra
            return topChrome + cardsHeight + bottomChrome
        }
    }

    var layout: StageLayout {
        StageLayout(workspace: workspace, position: store.config.railPosition, narrow: store.config.collapsed,
                    split: right != nil, ratio: effectiveRatio ?? store.config.ratio, railPreferredHeight: preferredRailHeight)
    }

    init(store: ConfigStore, testing: Bool = false) {
        self.store = store
        self.testing = testing
        windows.suppressesPresentation = testing
        windows.glassStyle = store.config.glassStyle
        embedded.terminalFontSize = store.config.terminalFontSize
        embedded.allowProtocolClipboardWrite = store.config.allowTerminalClipboardWrite
        activity.readExternalTaskDetails = store.config.readExternalTaskDetails
    }

    func card(_ id: UUID?) -> CardItem? { store.config.cards.first { $0.id == id } }

    func start() {
        if let initialScreen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
            workspace = presetFrame(for: store.config.preset, in: initialScreen.visibleFrame)
        }
        let barHost = NSHostingView(rootView: DeckSidebar(controller: self, store: store))
        barHost.sizingOptions = []
        windows.setRailContent(barHost)

        let divider = SplitDividerView()
        divider.toolTip = "拖动调整分屏，双击恢复等宽，右键关闭分屏"
        divider.doubleClick = { [weak self] in self?.equalizeSplit() }
        divider.onCloseSplit = { [weak self] in self?.toggleSplit() }
        divider.begin = { [weak self] in self?.ratioStart = self?.effectiveRatio ?? self?.store.config.ratio ?? 0.5 }
        divider.drag = { [weak self] delta in
            guard let self, let rhs = self.layout.right else { return }
            self.effectiveRatio = nil
            self.store.config.ratio = min(0.7, max(0.3, self.ratioStart + delta.x / max(1, self.layout.left.width + rhs.width)))
            self.place()
        }
        divider.end = { [weak self] in self?.place(final: true) }
        windows.divider.contentView = divider

        let corner = ResizeHandle()
        corner.begin = { [weak self] in self?.beginDrag() }
        corner.drag = { [weak self] in self?.resize($0) }
        corner.end = { [weak self] in self?.place(final: true) }
        windows.corner.contentView = corner

        desktop.onChange = { [weak self] in self?.scheduleRender() }
        embedded.onChange = { [weak self] in self?.scheduleRender() }
        embedded.onFontSizeChange = { [weak self] size in self?.store.config.terminalFontSize = size }
        desktop.onFollow = { [weak self] id, rect, phase in self?.follow(id, rect: rect, phase: phase) }
        desktop.onFullScreenIntercept = { [weak self] id in self?.absorbFullScreen(id) }
        desktop.onAppTerminated = { [weak self] ids, _ in self?.handleDesktopTerminated(ids) }
        desktop.onSwitchStage = { [weak self] id, stage, ts in
            SwitchPerfTracer.mark(stage.rawValue, cardID: id, cardName: self?.card(id)?.name, uptime: ts)
        }
        desktop.onExternalActivate = { [weak self] id in
            guard let self, !self.hidden, !self.finishing, self.workspacePage == nil,
                  let item = self.card(id),
                  self.left?.id != id, self.right?.id != id else { return }
            self.select(item)
        }
        desktop.onWindowDocked = { [weak self] id, windowID in
            guard let self, !self.testing, self.store.config.adaptRailThemeToActiveApp,
                  self.themeTargetCard?.id == id else { return }
            self.sampleActiveAppTheme(windowID: windowID, force: true)
        }
        activity.onStatusChange = { [weak self] in self?.scheduleRender() }
        activity.onTelemetryChange = { [weak self] in self?.hoverHUD.refreshTelemetry() }
        if !testing {
            appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.initial, .new]) { [weak self] app, _ in
                let dark = app.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                Task { @MainActor [weak self] in
                    if self?.systemIsDark != dark { self?.systemIsDark = dark }
                }
            }
            hoverHUD.attach(controller: self, store: store)
            dock.syncSelfDockPin()
            activity.start { [weak self] in
                guard let self, !self.hidden else { return [] }
                let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
                return self.desktop.runningManagedApps(for: self.store.config.cards).map { entry in
                    (id: entry.card.id,
                     pid: entry.app.processIdentifier,
                     bundlePrefix: entry.app.bundleIdentifier,
                     isFrontActive: entry.app.processIdentifier == frontPID)
                }
            }
        }
        keys.action = { [weak self] index in
            guard let self else { return }
            if index == 10 { self.showSwitcher() }
            else if index == 11 { self.toggleVisibility() }
            else if index == 12 { self.switchPrevious() }
            else if index == 13 { self.toggleDetached() }
            else {
                let cards = self.displayedCards
                if cards.indices.contains(index - 1) {
                    SwitchPerfTracer.mark("input_hotkey", cardID: cards[index - 1].id, cardName: cards[index - 1].name)
                    self.select(cards[index - 1])
                }
            }
        }
        screens = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.fitToScreen() }
        }
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.hidden, !self.finishing else { return }
                self.hoverHUD.hideImmediately()
                self.windows.bringRailToFront()
                self.desktop.handleSpaceChange()
                self.scheduleRender()
            }
        }
        subscription = store.$config.sink { [weak self] _ in
            Task { @MainActor in self?.refreshConfig(allowLaunch: false) }
        }
        let t = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        t.tolerance = 0.5
        RunLoop.main.add(t, forMode: .common)
        clock = t
        if !store.config.restoreLastSessionOnLaunch && (store.config.leftID != nil || store.config.rightID != nil) {
            var clean = store.config
            clean.leftID = nil
            clean.rightID = nil
            store.config = clean
        }
        refreshConfig(allowLaunch: store.config.restoreLastSessionOnLaunch)
    }

    private func presetFrame(for value: StagePreset, in visible: CGRect) -> CGRect {
        let insetBase = visible.insetBy(dx: 10, dy: 10)
        switch value {
        case .full:
            return insetBase
        case .large:
            return insetBase.insetBy(dx: (insetBase.width * 0.03).rounded(), dy: (insetBase.height * 0.03).rounded())
        case .compact:
            return insetBase.insetBy(dx: (insetBase.width * 0.09).rounded(), dy: (insetBase.height * 0.09).rounded())
        }
    }

    private func refreshConfig(focus: UUID? = nil, force: Bool = false, preserveFocus: Bool = false, allowLaunch: Bool = false) {
        guard !finishing else { return }
        var config = store.config
        let old = lastConfig
        if config.leftID != nil && card(config.leftID) == nil { config.leftID = right?.id ?? config.rightID; config.rightID = nil }
        if card(config.leftID) == nil { config.leftID = nil }
        if config.leftID == nil || card(config.rightID) == nil || config.leftID == config.rightID { config.rightID = nil }
        if config.dockTop != (config.railPosition == .top) { config.dockTop = (config.railPosition == .top) }
        if config.leftID != store.config.leftID || config.rightID != store.config.rightID || config.dockTop != store.config.dockTop { store.config = config }
        if old == config && focus == nil && !force { return }
        lastConfig = config

        if old == nil || old?.glassStyle != config.glassStyle {
            windows.applyGlassStyle(config.glassStyle)
            chooser?.applyStyle(config.glassStyle)
        }
        if old?.terminalFontSize != config.terminalFontSize {
            embedded.terminalFontSize = config.terminalFontSize
        }
        if old == nil || old?.allowTerminalClipboardWrite != config.allowTerminalClipboardWrite {
            embedded.allowProtocolClipboardWrite = config.allowTerminalClipboardWrite
        }
        if old == nil || old?.readExternalTaskDetails != config.readExternalTaskDetails {
            activity.readExternalTaskDetails = config.readExternalTaskDetails
        }
        if !testing && (old == nil || old?.showInDock != config.showInDock) {
            DockManager.applyActivationPolicy(showInDock: config.showInDock)
        }
        if !testing && (old == nil || old?.showInMenuBar != config.showInMenuBar) {
            onMenuBarVisibilityChange?(config.showInMenuBar)
        }
        if !testing && old == nil && config.autoHideSystemDock {
            _ = dock.applyAutoHideDock(true)
        }
        if !testing && old?.modifierFlags != config.modifierFlags {
            let conflicts = keys.register(modifiers: config.modifierFlags)
            if !conflicts.isEmpty { message("快捷键已被占用：" + conflicts.joined(separator: "、")) }
        }
        desktop.followsExternal = config.followExternal

        if old == nil {
            if let saved = config.workspaceFrame, NSScreen.screens.contains(where: { $0.visibleFrame.intersects(saved) }) {
                workspace = saved
                fitToScreen()
            } else {
                preset(config.preset)
            }
        } else if old?.preset != config.preset {
            preset(config.preset)
        } else if let old, old.collapsed != config.collapsed, config.railPosition != .top, let screen = preferredScreen() {
            // Preserve the active stage content width when toggling between compact (68pt) and expanded (224pt) rail,
            // whenever the display has room.
            let oldRailW: CGFloat = old.collapsed ? 68 : 224
            let newRailW: CGFloat = config.collapsed ? 68 : 224
            let deltaW = newRailW - oldRailW
            var adjusted = workspace
            adjusted.size.width += deltaW
            if config.railPosition == .left {
                adjusted.origin.x -= deltaW
            }
            workspace = StageLayout.fit(adjusted, in: screen.visibleFrame.insetBy(dx: 8, dy: 8))
        }

        let cardsChanged = old?.cards != config.cards
        let cardsReorderedOnly: Bool = {
            guard cardsChanged, let old, old.cards.count == config.cards.count else { return false }
            let oldSet = Set(old.cards)
            let newSet = Set(config.cards)
            return oldSet == newSet
        }()
        if cardsChanged && !cardsReorderedOnly, let old {
            for previous in old.cards where previous.kind != .desktopApp {
                let new = card(previous.id)
                if new?.command != previous.command || new?.workingDirectory != previous.workingDirectory ||
                    new?.keepShellOpen != previous.keepShellOpen ||
                    new?.urlString != previous.urlString || new?.kind != previous.kind || new?.arguments != previous.arguments {
                    embedded.close(previous.id)
                    windows.represented.removeAll()
                }
            }
        }
        let selectionChanged = old?.leftID != config.leftID || old?.rightID != config.rightID
        if selectionChanged {
            effectiveRatio = nil
        }
        let layoutChanged = old?.rightID != config.rightID || old?.ratio != config.ratio ||
            old?.collapsed != config.collapsed || old?.railPosition != config.railPosition ||
            old?.railHeightMode != config.railHeightMode || old?.selectedGroup != config.selectedGroup ||
            old?.preset != config.preset || (cardsChanged && !cardsReorderedOnly)
        if old?.railPosition != config.railPosition || old?.adaptRailThemeToActiveApp != config.adaptRailThemeToActiveApp {
            themeSampler.invalidateAll()
            sampledThemeRevision &+= 1
        }
        let needsDock = selectionChanged || (cardsChanged && !cardsReorderedOnly) || force || focus != nil || old?.exclusive != config.exclusive
        if !hidden && needsDock {
            if selectionChanged && config.autoQuitInactiveDesktop {
                for item in config.cards where item.kind == .desktopApp && !shown.contains(where: { $0.id == item.id }) && !config.isQuitProtected(item) {
                    let st = desktop.status(item)
                    if st == .running || st == .docked {
                        desktop.quit(item)
                    }
                }
            }
            desktop.reconcile(cards: config.cards, visible: Set(shown.map(\.id)), exclusive: trusted && !shown.isEmpty && config.exclusive)
        }
        if !testing && !hidden && workspacePage == nil && config.adaptRailThemeToActiveApp &&
            (selectionChanged || old?.railPosition != config.railPosition || old?.adaptRailThemeToActiveApp != config.adaptRailThemeToActiveApp) {
            sampleActiveAppTheme(force: true)
        }
        if resumeDesktopAfterSelection {
            resumeDesktopAfterSelection = false
            desktop.setUtilityVisible(false)
        }
        if old == nil, let initial = left { recentIDs = [initial.id] }
        if old == nil || force || layoutChanged {
            place(final: needsDock || layoutChanged)
        }
        if !hidden && needsDock && workspacePage == nil {
            let chosen = preserveFocus ? nil : focus ?? (selectionChanged || old == nil || force ? left?.id : nil)
            for item in shown {
                let rect = item.id == left?.id ? layout.left : layout.right!
                if item.kind == .desktopApp, trusted, desktop.status(item) != .poppedOut {
                    let canColdLaunch = allowLaunch && !userClosedDesktopIDs.contains(item.id)
                    desktop.present(item, rect: rect, focus: chosen == item.id, allowLaunch: canColdLaunch)
                }
                if visited[item.id] == nil || chosen == item.id { visited[item.id] = Date() }
            }
            render()
            if let chosen, let item = card(chosen), item.kind != .desktopApp, !closedSessions.contains(item.id) {
                focusEmbedded(item)
            }
        } else { render() }
    }

    func select(_ item: CardItem, split: Bool = false) {
        SwitchPerfTracer.mark("select_enter", cardID: item.id, cardName: item.name)
        hoverHUD.hideImmediately()
        activity.noteInteraction(item.id)
        switchingUntil = ProcessInfo.processInfo.systemUptime + 0.45
        if desktopStatusIfNeeded(item) == .poppedOut {
            independentID = item.id
            desktop.focusPoppedOut(item)
            if split { message("先收回这张独立卡片，再加入分屏") }
            return
        }
        if hidden { hidden = false; desktop.setWorkspaceHidden(false, cards: store.config.cards) }
        independentID = nil
        let oldLeft = left?.id, oldRight = right?.id
        closedSessions.remove(item.id)
        userClosedDesktopIDs.remove(item.id)
        var next = store.config
        if split, let lhs = left, lhs.id != item.id {
            if lhs.kind == .desktopApp, item.kind == .desktopApp, lhs.appURL?.standardizedFileURL == item.appURL?.standardizedFileURL {
                message("同一应用的主窗口已在左侧舞台"); return
            }
            next.rightID = item.id
        } else if item.id == right?.id && !split {
            // Focus visible right slot and re-dock if moved.
        } else {
            next.leftID = item.id
            if next.rightID == item.id { next.rightID = nil }
            if let rhs = card(next.rightID), item.kind == .desktopApp, rhs.kind == .desktopApp,
               item.appURL?.standardizedFileURL == rhs.appURL?.standardizedFileURL { next.rightID = nil }
        }
        if workspacePage != nil { dismissPage() }
        if next.leftID != oldLeft, let oldLeft {
            previousID = oldLeft
            previousWasRight = false
        } else if next.rightID != oldRight, let oldRight {
            previousID = oldRight
            previousWasRight = true
        }
        lastFocusedID = item.id
        recentIDs.removeAll { $0 == item.id || card($0) == nil }
        recentIDs.insert(item.id, at: 0)
        store.config = next
        visited[item.id] = Date()
        reminded.remove(item.id)
        let forceRedock = (item.id == oldLeft || item.id == oldRight)
        refreshConfig(focus: item.id, force: forceRedock, allowLaunch: true)
    }

    func equalizeSplit() {
        guard let left, let right, let screen = preferredScreen() else { return }
        let required = 2 * max(minimums[left.id]?.width ?? 0, minimums[right.id]?.width ?? 0) + StageLayout.splitGap
        let chrome = workspace.width - layout.stage.width
        workspace.size.width = min(screen.visibleFrame.width, max(workspace.width, required + chrome))
        workspace = StageLayout.fit(workspace, in: screen.visibleFrame)
        effectiveRatio = nil
        store.config.ratio = 0.5
        place(final: true)
        if layout.stage.width + 1 < required { message("屏幕宽度不足，两侧会按应用支持的最小尺寸排列") }
    }

    func toggleSplit() {
        if right != nil {
            effectiveRatio = nil
            store.config.rightID = nil
            refreshConfig(focus: left?.id, allowLaunch: false)
        } else if left != nil { showSwitcher(split: true) }
        else { message("先选一张左侧卡片，再添加右侧分屏") }
    }

    func redock() {
        if workspacePage != nil { closeUtility(); return }
        guard let first = left else { return }
        refreshConfig(focus: first.id, force: true, allowLaunch: false)
    }

    var backgroundRunningDesktopCount: Int {
        store.config.cards.filter { item in
            item.kind == .desktopApp && !shown.contains(where: { $0.id == item.id }) &&
                !store.config.isQuitProtected(item) && desktop.status(item) == .running
        }.count
    }

    func applyAutoHideSystemDock(_ enabled: Bool) -> DockOperationResult {
        store.config.autoHideSystemDock = enabled
        let result = dock.applyAutoHideDock(enabled)
        message(result.message)
        return result
    }

    func applyDockPruning(_ enabled: Bool) -> DockOperationResult {
        if enabled {
            let result = dock.pruneManagedApps(cards: store.config.cards, keepSelfInDock: store.config.showInDock)
            store.config.pruneManagedDockIcons = true
            let bg = backgroundRunningDesktopCount
            let text = bg > 0
                ? "\(result.message) 后台仍有 \(bg) 个正在运行的托管应用（macOS 会为运行中进程显示图标，点「关闭后台应用」即可清出程序坞）。"
                : result.message
            message(text)
            return DockOperationResult(changedCount: result.changedCount, message: text)
        } else {
            let result = dock.restorePrunedApps()
            store.config.pruneManagedDockIcons = false
            message(result.message)
            return result
        }
    }

    private func desktopStatusIfNeeded(_ item: CardItem) -> CardStatus {
        item.kind == .desktopApp ? desktop.status(item) : .idle
    }

    /// The active card directly adjacent to CardDeck's rail (right pane when docked on the right in split mode, otherwise left).
    var themeTargetCard: CardItem? {
        if store.config.railPosition == .right, let right { return right }
        return left
    }

    var activeSampledSurface: SampledAppSurface? {
        _ = sampledThemeRevision
        guard store.config.adaptRailThemeToActiveApp else { return nil }
        return themeSampler.surface(for: themeTargetCard?.id)
    }

    var activeRailTheme: AppRailTheme {
        _ = sampledThemeRevision
        guard store.config.adaptRailThemeToActiveApp else { return .default }
        let target = themeTargetCard
        return AppRailTheme.resolve(for: target, sampled: themeSampler.surface(for: target?.id))
    }

    func sampleActiveAppTheme(windowID: CGWindowID? = nil, force: Bool = false) {
        guard !testing, store.config.adaptRailThemeToActiveApp, !hidden,
              let target = themeTargetCard, target.kind == .desktopApp else { return }
        let wid = windowID ?? desktop.cgWindowID(for: target)
        let pid = desktop.processID(for: target)
        guard wid != nil || pid != nil else { return }
        themeSampler.sample(
            cardID: target.id,
            windowID: wid,
            pid: pid,
            railPosition: store.config.railPosition,
            force: force
        ) { [weak self] in
            self?.sampledThemeRevision &+= 1
            self?.revision &+= 1
        }
    }

    func refreshActiveThemeSampleNow() {
        themeSampler.invalidateAll()
        sampledThemeRevision &+= 1
        sampleActiveAppTheme(force: true)
    }

    func isBusy(_ item: CardItem) -> Bool {
        if item.kind == .desktopApp {
            return activity.busyCardIDs.contains(item.id)
        }
        return embedded.isBusy(item.id)
    }

    func isCompleted(_ item: CardItem) -> Bool {
        guard item.kind == .desktopApp else { return false }
        return activity.completedCardIDs.contains(item.id) && !isBusy(item)
    }

    func telemetry(for item: CardItem) -> CardTelemetry {
        if item.kind == .desktopApp {
            return activity.telemetry(for: item.id)
        }
        return CardTelemetry(
            isBusy: embedded.isBusy(item.id),
            startedAt: embedded.startedAt(item.id)
        )
    }

    var busyCards: [CardItem] {
        store.config.cards.filter { isBusy($0) }
    }

    var completedCards: [CardItem] {
        store.config.cards.filter { isCompleted($0) }
    }

    func hoverCardEntered(_ id: UUID, anchorScreenRect: CGRect) {
        guard !testing, !hidden else { return }
        hoverHUD.hoverEntered(cardID: id, anchorScreenRect: anchorScreenRect, railPosition: store.config.railPosition)
    }

    func hoverCardExited(_ id: UUID) {
        hoverHUD.hoverExited(cardID: id)
    }

    func status(_ item: CardItem) -> CardStatus {
        if item.kind == .desktopApp { return desktop.status(item) }
        let state = embedded.status(item.id)
        return state == .running && !hidden && shown.contains(where: { $0.id == item.id }) ? .docked : state
    }

    func pop(_ item: CardItem) {
        guard item.kind == .desktopApp else { return }
        if workspacePage != nil { dismissPage() }
        desktop.popOut(item)
        independentID = item.id
        let replacement = recentIDs.compactMap(card).first {
            $0.id != item.id && $0.id != right?.id && (status($0) == .running || status($0) == .docked)
        }
        var next = store.config
        if next.rightID == item.id { next.rightID = nil }
        if next.leftID == item.id { next.leftID = next.rightID ?? replacement?.id; next.rightID = nil }
        lastFocusedID = next.leftID
        store.config = next
        refreshConfig(force: true, preserveFocus: true)
    }

    func removeCard(_ item: CardItem, clearWebData: Bool) {
        if item.kind != .desktopApp {
            embedded.close(item.id)
        }
        if item.kind == .webApp && clearWebData {
            embedded.clearWebsiteData(for: item.id)
        }
        store.remove(item.id)
    }

    func quitCard(_ item: CardItem) {
        if item.kind == .desktopApp {
            desktop.quit(item)
            userClosedDesktopIDs.insert(item.id)
            if independentID == item.id { independentID = nil }
            var next = store.config
            var selectionCleared = false
            if next.rightID == item.id {
                next.rightID = nil
                selectionCleared = true
            }
            if next.leftID == item.id {
                next.leftID = next.rightID
                next.rightID = nil
                selectionCleared = true
            }
            if selectionCleared {
                recentCloseGuardUntil = ProcessInfo.processInfo.systemUptime + 1.5
                lastFocusedID = next.leftID
                store.config = next
                refreshConfig(focus: next.leftID, force: true, preserveFocus: next.leftID == nil, allowLaunch: false)
                return
            }
        } else {
            closedSessions.insert(item.id)
            embedded.close(item.id)
        }
        render()
    }

    private func handleDesktopTerminated(_ ids: [UUID]) {
        guard !finishing, !ids.isEmpty else { return }
        let idSet = Set(ids)
        for id in idSet {
            userClosedDesktopIDs.insert(id)
            if independentID == id { independentID = nil }
        }
        var next = store.config
        var changed = false
        if let r = next.rightID, idSet.contains(r) {
            next.rightID = nil
            changed = true
        }
        if let l = next.leftID, idSet.contains(l) {
            next.leftID = next.rightID
            next.rightID = nil
            changed = true
        }
        if changed {
            recentCloseGuardUntil = ProcessInfo.processInfo.systemUptime + 1.5
            lastFocusedID = next.leftID
            store.config = next
            refreshConfig(focus: next.leftID, force: false, preserveFocus: next.leftID == nil, allowLaunch: false)
        } else {
            scheduleRender()
        }
    }

    @discardableResult
    func sleepBackground() -> Int {
        var count = 0
        var skipped: [String] = []
        for item in store.config.cards where item.kind == .desktopApp && !shown.contains(where: { $0.id == item.id }) && desktop.status(item) == .running {
            if store.config.isQuitProtected(item) {
                skipped.append(item.name)
                continue
            }
            desktop.quit(item)
            count += 1
        }
        if store.config.pruneManagedDockIcons && count > 0 {
            _ = dock.pruneManagedApps(cards: store.config.cards, keepSelfInDock: store.config.showInDock)
        }
        render()
        if count > 0 {
            let suffix = skipped.isEmpty ? "" : "（已保护白名单：\(skipped.joined(separator: "、"))）"
            message("已关闭 \(count) 个后台托管应用，其程序坞图标将随之移出。\(suffix)")
        } else if !skipped.isEmpty {
            message("后台仅余白名单保护应用（\(skipped.joined(separator: "、"))），已保持运行。")
        } else {
            message("当前没有后台运行的托管桌面应用。")
        }
        return count
    }

    /// Lightweight lifecycle exit diagnostic (timestamp, PID, reason only — never stores chat titles or user content).
    private func recordLifecycleEvent(_ reason: String) {
        guard !testing else { return }
        let parent = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CardDeck", isDirectory: true)
        let logURL = parent.appendingPathComponent("lifecycle.log")
        let stamp = ISO8601DateFormatter().string(from: Date())
        let line = "[\(stamp)] pid=\(ProcessInfo.processInfo.processIdentifier) event=\(reason)\n"
        do {
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            var existing = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
            var lines = existing.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            lines.append(line.trimmingCharacters(in: .newlines))
            if lines.count > 40 { lines = Array(lines.suffix(40)) }
            existing = lines.joined(separator: "\n") + "\n"
            try existing.write(to: logURL, atomically: true, encoding: .utf8)
        } catch {}
    }

    /// Closes all non-whitelisted managed apps & embedded sessions when quitting from the sidebar,
    /// always keeping whitelisted apps (such as Clash) alive.
    func requestQuit(fromShortcut: Bool = false) {
        // Protect against accidental Cmd+Q sent right as focus is handing off to a hosted desktop app.
        if fromShortcut && !testing && ProcessInfo.processInfo.systemUptime < switchingUntil {
            recordLifecycleEvent("ignored_cmd_q_during_switch")
            return
        }
        let allRunningDesktop = desktop.runningManagedApps(for: store.config.cards)
        let protectedDesktop = allRunningDesktop.filter { store.config.isQuitProtected($0.card) }
        let runningDesktop = allRunningDesktop.filter { !store.config.isQuitProtected($0.card) }
        let runningTerminals = store.config.cards.filter {
            $0.kind == .terminal && !store.config.isQuitProtected($0) &&
                (embedded.status($0.id) == .running || embedded.status($0.id) == .launching)
        }
        let runningWebs = store.config.cards.filter {
            $0.kind == .webApp && !store.config.isQuitProtected($0) && embedded.status($0.id) == .running
        }

        let total = runningDesktop.count + runningTerminals.count + runningWebs.count
        guard total > 0 else {
            recordLifecycleEvent(fromShortcut ? "quit_no_running_shortcut" : "quit_no_running_button")
            NSApp.terminate(nil)
            return
        }

        var lines: [String] = []
        for entry in runningDesktop {
            lines.append("• \(entry.card.name)")
        }
        for term in runningTerminals {
            let busy = embedded.hasActiveForegroundProcess(term.id)
            lines.append("• \(term.name)（\(busy ? "终端进程运行中" : "终端会话")）")
        }
        for web in runningWebs {
            lines.append("• \(web.name)（网页会话）")
        }
        let displayed = lines.prefix(10).joined(separator: "\n") + (lines.count > 10 ? "\n…等共 \(lines.count) 项" : "")
        let protectedNote = protectedDesktop.isEmpty
            ? ""
            : "\n\n以下白名单应用将保持运行、不会被退出：\n• " + protectedDesktop.map(\.card.name).joined(separator: "、")

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "检测到 \(total) 个正在运行的应用 / 进程"
        alert.informativeText = "点击「全部关闭并退出」将优雅关闭以下应用与会话，并退出 AI 卡包：\n\n\(displayed)\(protectedNote)\n\n如有未保存的对话或正在执行的任务，请先确认。"
        let closeAll = alert.addButton(withTitle: "全部关闭并退出")
        closeAll.hasDestructiveAction = true
        alert.addButton(withTitle: "仅退出 AI 卡包")
        alert.addButton(withTitle: "取消")

        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        switch response {
        case .alertFirstButtonReturn:
            recordLifecycleEvent("quit_close_all_confirmed")
            let apps = desktop.quitAllManaged(cards: runningDesktop.map(\.card))
            embedded.shutdown()
            Task { @MainActor in
                // Give apps up to 0.6s to exit cleanly; unhide any app that paused on a save confirmation sheet.
                for _ in 0..<12 {
                    if apps.allSatisfy(\.isTerminated) { break }
                    try? await Task.sleep(nanoseconds: 50_000_000)
                }
                for app in apps where !app.isTerminated {
                    app.unhide()
                }
                NSApp.terminate(nil)
            }
        case .alertSecondButtonReturn:
            recordLifecycleEvent("quit_carddeck_only_confirmed")
            NSApp.terminate(nil)
        default:
            break
        }
    }

    func toggleVisibility() {
        if hidden {
            hidden = false
            desktop.setWorkspaceHidden(false, cards: store.config.cards)
            refreshConfig(focus: left?.id, force: true, allowLaunch: false)
            if left == nil && !testing {
                windows.bringRailToFront()
            }
        } else {
            hoverHUD.hideImmediately()
            chooser?.dismiss()
            hidden = true
            desktop.setWorkspaceHidden(true, cards: store.config.cards)
            embedded.setVisibleCards([])
            windows.hide()
        }
    }

    func show() {
        if hidden { toggleVisibility() }
        else if workspacePage != nil { windows.utility.makeKeyAndOrderFront(nil) }
        else {
            if left != nil { redock() }
            if !testing {
                if left == nil { NSApp.activate(ignoringOtherApps: true) }
                windows.bringRailToFront()
            }
        }
    }

    func showSwitcher(split: Bool = false, afterSelect: (() -> Void)? = nil) {
        hoverHUD.hideImmediately()
        if chooser == nil { chooser = Switcher() }
        let current = lastFocusedID ?? left?.id
        let recents = recentIDs.compactMap(card).filter { $0.id != current }
        let known = Set(recents.map(\.id))
        let rest = store.config.cards.filter { !known.contains($0.id) && $0.id != current }
        let ordered = (recents + rest + [card(current)].compactMap { $0 }).filter { !split || $0.id != left?.id }
        let states = Dictionary(uniqueKeysWithValues: ordered.map { ($0.id, status($0)) })
        let digits = Dictionary(uniqueKeysWithValues: displayedCards.prefix(9).enumerated().map { ($0.element.id, $0.offset + 1) })
        chooser?.show(cards: ordered, split: split, screen: preferredScreen(), states: states,
                      visible: Set(shown.map(\.id)), digits: digits, style: store.config.glassStyle) { [weak self] item, alternative in
            afterSelect?()
            self?.select(item, split: split || alternative)
        }
    }

    func openPermission() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if let link = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") { NSWorkspace.shared.open(link) }
    }

    func edit(_ item: CardItem? = nil) {
        utility(title: item == nil ? "添加卡片" : "编辑卡片",
                content: CardEditor(store: store, card: item, onDone: { [weak self] in self?.closeUtility() }))
    }

    func settings() {
        utility(title: "偏好设置", content: DeckSettings(controller: self, store: store, onDone: { [weak self] in self?.closeUtility() }))
    }

    func draft() {
        utility(title: "提示词草稿", content: DraftView(controller: self, store: store))
    }

    private func dismissPage() {
        windows.utility.orderOut(nil)
        windows.utility.contentView = nil
        workspacePage = nil
        resumeDesktopAfterSelection = true
        if !hidden { windows.showTools(split: right != nil, showCornerHandle: showsEmbeddedSurface) }
    }

    func closeUtility() {
        guard workspacePage != nil else { return }
        dismissPage()
        let desired = shown.contains(where: { $0.id == lastFocusedID }) ? lastFocusedID : left?.id
        refreshConfig(focus: desired, force: true, allowLaunch: false)
        if !testing && store.config.adaptRailThemeToActiveApp {
            sampleActiveAppTheme(force: true)
        }
    }

    private func utility<V: View>(title: String, content: V) {
        hoverHUD.hideImmediately()
        if hidden { toggleVisibility() }
        workspacePage = title
        desktop.setUtilityVisible(true)
        let host = NSHostingView(rootView: UtilityShellView(controller: self, store: store) { content })
        host.sizingOptions = []
        windows.setGlassContent(host, in: windows.utility, radius: WorkspaceWindows.stageCornerRadius)
        windows.utility.title = "AI 卡包 · " + title
        place(final: true)
        render()
        if !testing {
            NSApp.activate(ignoringOtherApps: true)
            windows.utility.makeKeyAndOrderFront(nil)
        }
    }

    func message(_ value: String) {
        notice = value
        noticeTask?.cancel()
        noticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if !Task.isCancelled { self?.notice = nil }
        }
    }

    private func tick() {
        let nowTrusted = AXIsProcessTrusted()
        if trusted != nowTrusted {
            trusted = nowTrusted
            refreshConfig(focus: left?.id, force: true, allowLaunch: false)
        }
        if let screen = preferredScreen(), !testing, store.config.adaptRailThemeToActiveApp,
           !hidden, workspacePage == nil, screen.visibleFrame.width > 0 {
            sampleActiveAppTheme(force: false)
        }
        let idle = store.config.idleMinutes
        if idle > 0, !hidden {
            let front = NSWorkspace.shared.frontmostApplication
            for item in store.config.cards where item.kind == .desktopApp && desktop.status(item) == .running && !shown.contains(where: { $0.id == item.id }) {
                if let id = item.bundleIdentifier, front?.bundleIdentifier == id {
                    visited[item.id] = Date()
                    reminded.remove(item.id)
                    continue
                }
                if visited[item.id] == nil { visited[item.id] = Date() }
                if let date = visited[item.id], Date().timeIntervalSince(date) >= Double(idle) * 60, reminded.insert(item.id).inserted {
                    message("「" + item.name + "」已空闲 " + String(idle) + " 分钟，可右键退出释放内存")
                }
            }
        }
    }

    func beginDrag() {
        hoverHUD.hideImmediately()
        dragStart = workspace
        dragOrigins = windows.captureVisibleOrigins()
    }

    func translate(_ delta: CGPoint) {
        workspace = dragStart.offsetBy(dx: delta.x, dy: delta.y)
        windows.shiftVisibleOrigins(dragOrigins, by: delta)
        // Glide hosted desktop apps at 60Hz alongside the rail so dragging the sidebar feels welded together.
        if pendingMove == nil {
            pendingMove = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 16_700_000)
                guard !Task.isCancelled, let self else { return }
                self.pendingMove = nil
                self.moveVisible()
            }
        }
    }

    func finishDrag() {
        dragOrigins.removeAll()
        let drop = NSEvent.mouseLocation
        let delta = CGPoint(x: workspace.minX - dragStart.minX, y: workspace.minY - dragStart.minY)
        let movedDistance = hypot(delta.x, delta.y)
        let startScreen = preferredScreen(for: dragStart)
        let targetScreen = NSScreen.screens.first { $0.frame.contains(drop) } ?? preferredScreen()
        guard let targetScreen else {
            place(final: true)
            return
        }
        let visible = targetScreen.visibleFrame.insetBy(dx: 8, dy: 8)

        // 1. Cross-monitor transfer: follow the cursor cleanly onto the destination display.
        if startScreen != nil && targetScreen != startScreen {
            workspace = StageLayout.fit(workspace, in: visible)
            place(final: true)
            return
        }

        // 2. Dragging the rail across to the opposite side of the same display flips left/right docking naturally.
        if store.config.railPosition == .left && delta.x > visible.width * 0.35 && drop.x > visible.minX + visible.width * 0.62 {
            store.config.railPosition = .right
            workspace = StageLayout.fit(dragStart, in: visible)
            place(final: true)
            return
        }
        if store.config.railPosition == .right && delta.x < -visible.width * 0.35 && drop.x < visible.minX + visible.width * 0.38 {
            store.config.railPosition = .left
            workspace = StageLayout.fit(dragStart, in: visible)
            place(final: true)
            return
        }

        // 3. Dragging a full-screen / near-full-screen workspace un-maximizes it to the dragged spot instead of snapping back!
        let wasNearFull = dragStart.width >= visible.width - 28 || dragStart.height >= visible.height - 28
        if wasNearFull && movedDistance > 28 {
            let newW = min(dragStart.width, max(680, (visible.width * 0.85).rounded()))
            let newH = min(dragStart.height, max(460, (visible.height * 0.86).rounded()))
            let anchored = CGRect(
                x: workspace.minX,
                y: workspace.maxY - newH,
                width: newW,
                height: newH
            )
            workspace = StageLayout.fit(anchored, in: visible)
        } else {
            workspace = StageLayout.fit(workspace, in: visible)
        }
        place(final: true)
    }

    func resize(_ delta: CGPoint) {
        let target = CGRect(x: dragStart.minX, y: dragStart.minY + delta.y,
                            width: max(560, dragStart.width + delta.x), height: max(380, dragStart.height - delta.y))
        let rect = CGRect(x: target.minX, y: dragStart.maxY - target.height, width: target.width, height: target.height)
        if let screen = preferredScreen() { workspace = StageLayout.fit(rect, in: screen.visibleFrame) }
        place()
    }

    private func preferredScreen(for frame: CGRect? = nil) -> NSScreen? {
        let bounds = frame ?? workspace
        let screens = NSScreen.screens
        func area(_ s: NSScreen) -> CGFloat {
            let r = s.frame.intersection(bounds)
            return r.isNull ? 0 : r.width * r.height
        }
        return screens.max(by: { area($0) < area($1) }) ?? NSScreen.main
    }

    func fitToScreen() {
        if let screen = preferredScreen() {
            workspace = StageLayout.fit(workspace, in: screen.visibleFrame.insetBy(dx: 8, dy: 8))
        }
        place(final: true)
    }

    func preset(_ value: StagePreset) {
        guard let screen = preferredScreen() else { return }
        workspace = presetFrame(for: value, in: screen.visibleFrame)
        place(final: true)
    }

    /// Double-clicking the rail drag handle toggles seamless full-screen fill without leaving CardDeck.
    func toggleZoomFill() {
        guard let screen = preferredScreen() else { return }
        let full = screen.visibleFrame.insetBy(dx: 6, dy: 6)
        let alreadyFull = abs(workspace.width - full.width) <= 12 && abs(workspace.height - full.height) <= 12
        if alreadyFull, let previous = frameBeforeZoom {
            workspace = StageLayout.fit(previous, in: screen.visibleFrame)
            frameBeforeZoom = nil
        } else {
            frameBeforeZoom = workspace
            workspace = full
        }
        place(final: true)
    }

    private func absorbFullScreen(_ id: UUID) {
        guard !hidden, !finishing, let item = card(id), shown.contains(where: { $0.id == id }) else { return }
        let screen = preferredScreen() ?? NSScreen.main
        if let screen {
            let full = screen.visibleFrame.insetBy(dx: 6, dy: 6)
            if abs(workspace.width - full.width) > 12 || abs(workspace.height - full.height) > 12 {
                frameBeforeZoom = workspace
            }
            workspace = full
        }
        place(final: true)
        let targetRect = (id == right?.id) ? (layout.right ?? layout.left) : layout.left
        desktop.realign(item, rect: targetRect)
        windows.bringRailToFront()
        message("已将「\(item.name)」铺满当前屏幕并保持卡槽贴合（需独立原生全屏请先点「弹出独立」）。")
    }

    private func follow(_ id: UUID, rect: CGRect, phase: DesktopEngine.FollowPhase) {
        guard store.config.followExternal, !hidden, workspacePage == nil, shown.contains(where: { $0.id == id }) else { return }
        let activeRatio = effectiveRatio ?? store.config.ratio
        let resting = StageLayout(workspace: workspace, position: store.config.railPosition, narrow: store.config.collapsed,
                                  split: right != nil, ratio: activeRatio, railPreferredHeight: preferredRailHeight)
        let target = resting.following(rect, rightHand: id == right?.id, ratio: activeRatio)
        let peerCard: CardItem? = (id == left?.id) ? right : left
        let screen: NSScreen?
        switch phase {
        case .dragging:
            // Pure GPU origin glide for the rail — never write AX back into the window the user is dragging!
            // Meanwhile, smoothly throttle-sync the non-dragged split peer so both native windows stay welded together.
            workspace = target
            windows.place(layout)
            if let peer = peerCard, peer.kind == .desktopApp, trusted, peerFollowMove == nil {
                peerFollowMove = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 25_000_000)
                    guard !Task.isCancelled, let self else { return }
                    self.peerFollowMove = nil
                    let currentPeer: CardItem? = (id == self.left?.id) ? self.right : self.left
                    let currentPeerRect: CGRect? = (id == self.left?.id) ? self.layout.right : self.layout.left
                    if let currentPeer, currentPeer.kind == .desktopApp, let currentPeerRect {
                        self.desktop.move(currentPeer, rect: currentPeerRect)
                    }
                }
            }
            return
        case .released(let point):
            peerFollowMove?.cancel()
            peerFollowMove = nil
            screen = NSScreen.screens.first { $0.frame.contains(point) } ?? preferredScreen(for: target)
        case .moved:
            peerFollowMove?.cancel()
            peerFollowMove = nil
            screen = preferredScreen(for: target)
        }
        let fitted = screen.map { StageLayout.fit(target, in: $0.visibleFrame) } ?? target
        if workspace != fitted {
            workspace = fitted
            windows.place(layout)
            windows.showTools(split: right != nil, editing: false, showCornerHandle: showsEmbeddedSurface)
        }
        // Always realign the non-dragged split peer (works for both same-screen and cross-display drops).
        if let peer = peerCard, peer.kind == .desktopApp, trusted,
           let peerRect = (id == left?.id) ? layout.right : layout.left {
            desktop.realign(peer, rect: peerRect)
        }
        // Only gently realign the dragged external app if dropping it flush against the screen edge would push the rail off-screen.
        let final = id == left?.id ? layout.left : (layout.right ?? layout.left)
        let clampedOffEdge = abs(target.minX - fitted.minX) > 2 || abs(target.minY - fitted.minY) > 2 ||
            abs(target.width - fitted.width) > 2 || abs(target.height - fitted.height) > 2
        if clampedOffEdge && (abs(rect.minX - final.minX) > 4 || abs(rect.minY - final.minY) > 4), let item = card(id) {
            desktop.realign(item, rect: final)
        }
    }

    private var showsEmbeddedSurface: Bool {
        if workspacePage != nil { return true }
        guard !shown.isEmpty else { return false }
        return shown.contains { $0.kind != .desktopApp || !trusted || desktop.status($0) != .docked }
    }

    func place(final: Bool = false, moveApps: Bool = true) {
        guard !hidden && !finishing else { return }
        windows.place(layout)
        windows.roundCorners()
        windows.showTools(split: right != nil, editing: workspacePage != nil, showCornerHandle: showsEmbeddedSurface)
        guard moveApps else { return }
        if final {
            pendingMove?.cancel(); pendingMove = nil
            moveVisible()
        } else if pendingMove == nil {
            pendingMove = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 16_700_000)
                guard !Task.isCancelled, let self else { return }
                self.pendingMove = nil
                self.moveVisible()
            }
        }
    }

    private func moveVisible() {
        guard trusted && !hidden else { return }
        if let left, left.kind == .desktopApp { desktop.move(left, rect: layout.left) }
        if let right, right.kind == .desktopApp, let frame = layout.right { desktop.move(right, rect: frame) }
    }

    private func scheduleRender() {
        guard !pendingRender && !finishing else { return }
        pendingRender = true
        let inSwitchBurst = ProcessInfo.processInfo.systemUptime < switchingUntil
        Task { @MainActor [weak self] in
            if inSwitchBurst {
                // Coalesce bursty NSWorkspace/AX state notifications during an active switch into a single smooth render pass.
                try? await Task.sleep(nanoseconds: 24_000_000)
            }
            guard let self, !self.finishing else { return }
            self.pendingRender = false
            self.render()
        }
    }

    private func sidebarFingerprint() -> Int {
        var hasher = Hasher()
        hasher.combine(hidden)
        hasher.combine(workspacePage)
        hasher.combine(notice)
        hasher.combine(store.errorMessage)
        hasher.combine(left?.id)
        hasher.combine(right?.id)
        hasher.combine(previousID)
        hasher.combine(independentID)
        for item in store.config.cards {
            hasher.combine(item.id)
            hasher.combine(status(item))
            hasher.combine(isBusy(item))
            hasher.combine(isCompleted(item))
            if item.kind == .desktopApp {
                hasher.combine(desktop.cachedWindows(for: item).count)
            }
        }
        return hasher.finalize()
    }

    private func render() {
        guard !finishing else { return }
        embedded.setVisibleCards(hidden || workspacePage != nil ? [] : Set(shown.map(\.id)))
        let fp = sidebarFingerprint()
        if fp != lastSidebarFingerprint {
            lastSidebarFingerprint = fp
            revision &+= 1
        }
        guard !hidden else { return }
        let front = NSWorkspace.shared.frontmostApplication
        let managedFront = shown.contains { item in
            guard item.kind == .desktopApp else { return false }
            if let id = item.bundleIdentifier { return front?.bundleIdentifier == id }
            return item.appPath != nil && front?.bundleURL?.path == item.appPath
        }
        let ownFront = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier
        let now = ProcessInfo.processInfo.systemUptime
        let switching = now < switchingUntil
        let recentClose = now < recentCloseGuardUntil
        // Keep rail accessible during switches and right after closing a card; `pinned` strictly pins the rail only,
        // never floating embedded web/terminal content windows over unrelated apps.
        let railPinned = store.config.pinned || managedFront || ownFront || switching || recentClose
        let contentPinned = false
        let wasRailNormal = windows.bar.level == .normal
        windows.levels(railPinned: railPinned, contentPinned: contentPinned)
        if railPinned && wasRailNormal {
            windows.bringRailToFront()
        }

        if workspacePage != nil {
            if windows.left.isVisible { windows.left.orderOut(nil) }
            if windows.right.isVisible { windows.right.orderOut(nil) }
            if !testing && !windows.utility.isVisible { windows.utility.orderFrontRegardless() }
            windows.showTools(split: right != nil, editing: true, showCornerHandle: true)
            return
        }
        adaptToAppMinimums()
        surface(windows.left, item: left)
        if let right { surface(windows.right, item: right) }
        else { windows.right.orderOut(nil) }
        windows.showTools(split: right != nil, editing: false, showCornerHandle: showsEmbeddedSurface)
    }

    private func adaptToAppMinimums() {
        guard !desktop.isFollowingDrag else { return }
        var constrained = false
        for item in shown where item.kind == .desktopApp && desktop.detail(item)?.contains("最小窗口") == true {
            guard let actual = desktop.observedFrame(for: item) else { continue }
            let slot = item.id == left?.id ? layout.left : layout.right!
            var limit = minimums[item.id] ?? .zero
            if actual.width > slot.width + 4 { limit.width = actual.width; constrained = true }
            if actual.height > slot.height + 4 { limit.height = actual.height; constrained = true }
            minimums[item.id] = limit
        }
        guard constrained, let screen = preferredScreen(), let left else { return }
        let baseRatio = effectiveRatio ?? store.config.ratio
        let resting = StageLayout(workspace: workspace, position: store.config.railPosition, narrow: store.config.collapsed,
                                  split: right != nil, ratio: baseRatio)
        let pair = resting.accommodating(leftMinimum: minimums[left.id] ?? .zero,
            rightMinimum: right.flatMap { minimums[$0.id] } ?? .zero, ratio: baseRatio, screen: screen.visibleFrame)
        let changeRatio = abs(pair.1 - baseRatio) > 0.0001
        guard pair.0 != workspace || changeRatio else { return }
        workspace = pair.0
        // Store coerced ratio transiently so switching away restores the user's configured split ratio.
        if changeRatio { effectiveRatio = pair.1 }
        place(final: true)
    }

    private func surface(_ window: NSWindow, item: CardItem?) {
        // Standby mode (no active card selected on launch or after closing): keep desktop completely unobstructed.
        guard let item else {
            if window.isVisible { window.orderOut(nil) }
            return
        }
        if item.kind == .desktopApp, trusted, desktop.hasWarmPresentation(item) || desktop.status(item) == .docked {
            if window.isVisible { window.orderOut(nil) }
            return
        }
        if item.kind != .desktopApp, !closedSessions.contains(item.id) {
            windows.content(window, key: "embedded-" + item.id.uuidString, useGlass: false) { embedded.view(for: item) }
        } else {
            let key = "cover-" + item.id.uuidString
            windows.content(window, key: key, useGlass: true) {
                let host = NSHostingView(rootView: StageCover(controller: self, store: store, itemID: item.id))
                host.sizingOptions = []
                return host
            }
        }
    }

    private func focusEmbedded(_ item: CardItem) {
        let window = item.id == left?.id ? windows.left : windows.right
        if !testing {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        }
        embedded.focus(item)
    }

    func stop() {
        finishing = true
        if !store.config.restoreLastSessionOnLaunch {
            store.config.leftID = nil
            store.config.rightID = nil
        }
        store.config.workspaceFrame = workspace
        store.flush()
        clock?.invalidate()
        appearanceObservation?.invalidate()
        appearanceObservation = nil
        noticeTask?.cancel(); pendingMove?.cancel(); peerFollowMove?.cancel()
        subscription?.cancel()
        if let screens { NotificationCenter.default.removeObserver(screens) }
        if let spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver) }
        keys.shutdown(); chooser?.dismiss()
        activity.stop()
        themeSampler.stop()
        hoverHUD.hideImmediately()
        if !testing { _ = dock.restoreAutoHideDockIfNeeded() }
        desktop.shutdown(); embedded.shutdown()
        windows.hide()
    }
}

private struct UtilityShellView<Content: View>: View {
    @ObservedObject var controller: DeckController
    @ObservedObject var store: ConfigStore
    @ViewBuilder var content: () -> Content

    private var resolvedScheme: ColorScheme {
        if store.config.glassStyle == .obsidianGlass { return .dark }
        if let forced = controller.activeRailTheme.forcedDark { return forced ? .dark : .light }
        return controller.systemIsDark ? .dark : .light
    }

    var body: some View {
        ZStack {
            GlassContentBacking(style: store.config.glassStyle, forReadingSurface: true, theme: controller.activeRailTheme)
                .animation(.easeInOut(duration: 0.28), value: controller.activeRailTheme)
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .preferredColorScheme(resolvedScheme)
        .tint(DeckChrome.accent)
    }
}
