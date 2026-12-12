import AppKit

@main
@MainActor
enum CardDeckApp {
    static let displayName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "AI 卡包"

    static func main() {
        let application = NSApplication.shared
        let delegate = DeckAppDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { application.run() }
    }
}

@MainActor
final class DeckAppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var deck: DeckController?
    private var item: NSStatusItem?
    private var tray = NSMenu()
    func applicationDidFinishLaunching(_ notification: Notification) {
        let store = ConfigStore()
        DockManager.applyActivationPolicy(showInDock: store.config.showInDock)
        let deck = DeckController(store: store)
        self.deck = deck
        NSApp.mainMenu = makeMainMenu()
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "square.stack.3d.up.fill", accessibilityDescription: CardDeckApp.displayName)
        item.button?.image?.isTemplate = true
        item.button?.toolTip = CardDeckApp.displayName
        tray.delegate = self
        item.menu = tray
        item.isVisible = store.config.showInMenuBar
        self.item = item
        deck.onMenuBarVisibilityChange = { [weak self] visible in
            self?.item?.isVisible = visible
        }
        deck.start()
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        deck?.show()
        return true
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ notification: Notification) { deck?.stop() }
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === tray, let deck else { return }
        tray.removeAllItems()
        add(deck.hidden ? "显示卡包工作台" : "隐藏卡包工作台", action: #selector(toggleDeck), to: tray)
        add("极速换卡…", action: #selector(switchCard), to: tray)
        if let previous = deck.previousCard { add("切回「" + previous.name + "」", action: #selector(previousCard), to: tray) }
        if deck.right != nil { add("关闭分屏（恢复单卡）", action: #selector(toggleSplit), to: tray) }
        let pin = add("常驻悬浮卡槽栏", action: #selector(pinWorkspace), to: tray)
        pin.state = deck.store.config.pinned ? .on : .off
        let pill = add("居中悬浮浮岛形态", action: #selector(togglePillMode), to: tray)
        pill.state = deck.store.config.railHeightMode == .floatingPill ? .on : .off
        add(deck.store.config.collapsed ? "展开卡槽栏" : "收起为精简图标栏", action: #selector(toggleRail), to: tray)
        tray.addItem(.separator())
        for card in deck.store.config.cards {
            let state = deck.status(card)
            let entry = add(card.name + "  ·  " + state.caption, action: #selector(selectCard(_:)), to: tray)
            entry.representedObject = card.id.uuidString
            if deck.shown.contains(where: { $0.id == card.id }) { entry.state = .on }
            if let icon = AppArtwork.icon(for: card)?.copy() as? NSImage {
                icon.size = NSSize(width: 18, height: 18); entry.image = icon
            }
        }
        tray.addItem(.separator())
        add("归位当前窗口", action: #selector(redock), to: tray)
        let bgCount = deck.backgroundRunningDesktopCount
        add(bgCount > 0 ? "关闭 \(bgCount) 个后台应用（精简程序坞）" : "全部休眠（退出后台应用）", action: #selector(sleepApps), to: tray)
        add("偏好设置…", action: #selector(settings), to: tray)
        add("退出 AI 卡包…", action: #selector(quitDeck), to: tray)
    }
    @discardableResult
    private func add(_ title: String, action: Selector, to menu: NSMenu, key: String = "", target: AnyObject? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = target ?? self
        menu.addItem(item)
        return item
    }
    private func makeMainMenu() -> NSMenu {
        let menu = NSMenu()
        func submenu(_ title: String) -> NSMenu {
            let entry = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            menu.addItem(entry)
            let child = NSMenu(title: title)
            entry.submenu = child
            return child
        }
        let app = submenu(CardDeckApp.displayName)
        add("关于" + CardDeckApp.displayName, action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), to: app, target: NSApp)
        app.addItem(.separator())
        add("偏好设置…", action: #selector(settings), to: app, key: ",")
        app.addItem(.separator())
        add("隐藏卡包工作台", action: #selector(toggleDeck), to: app, key: "h")
        add("退出 AI 卡包…", action: #selector(quitDeck), to: app, key: "q")
        let cards = submenu("卡片")
        add("添加卡片…", action: #selector(newCard), to: cards, key: "n")
        add("极速换卡…", action: #selector(switchCard), to: cards, key: "k")
        add("归位当前窗口", action: #selector(redock), to: cards)
        let term = submenu("终端")
        add("放大字号", action: #selector(zoomInTerminal), to: term, key: "=")
        add("缩小字号", action: #selector(zoomOutTerminal), to: term, key: "-")
        add("默认字号", action: #selector(resetTerminalZoom), to: term, key: "0")
        let edit = submenu("编辑")
        for (title, selector, key) in [("撤销", "undo:", "z"), ("重做", "redo:", "Z"), ("剪切", "cut:", "x"), ("复制", "copy:", "c"), ("粘贴", "paste:", "v"), ("全选", "selectAll:", "a")] {
            edit.addItem(withTitle: title, action: NSSelectorFromString(selector), keyEquivalent: key)
        }
        WebCardMenu.populate(submenu("网页"))
        return menu
    }
    @objc private func redock() { deck?.redock() }
    @objc private func toggleDeck() { deck?.toggleVisibility() }
    @objc private func switchCard() { deck?.showSwitcher() }
    @objc private func previousCard() { deck?.switchPrevious() }
    @objc private func toggleSplit() { deck?.toggleSplit() }
    @objc private func togglePillMode() {
        guard let deck else { return }
        deck.store.config.railHeightMode = deck.store.config.railHeightMode == .floatingPill ? .fullHeight : .floatingPill
    }
    @objc private func pinWorkspace() { deck?.store.config.pinned.toggle() }
    @objc private func toggleRail() { deck?.store.config.collapsed.toggle() }
    @objc private func newCard() { deck?.edit() }
    @objc private func settings() { deck?.settings() }
    @objc private func quitDeck() { deck?.requestQuit(fromShortcut: NSApp.currentEvent?.type == .keyDown) }
    @objc private func sleepApps() { deck?.sleepBackground() }
    @objc private func zoomInTerminal() { deck?.adjustTerminalFont(delta: 1.5) }
    @objc private func zoomOutTerminal() { deck?.adjustTerminalFont(delta: -1.5) }
    @objc private func resetTerminalZoom() { deck?.adjustTerminalFont(delta: 0) }
    @objc private func selectCard(_ sender: NSMenuItem) {
        guard let id = (sender.representedObject as? String).flatMap(UUID.init(uuidString:)), let item = deck?.card(id) else { return }
        deck?.select(item)
    }
}
