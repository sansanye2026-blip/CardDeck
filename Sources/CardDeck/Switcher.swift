import AppKit
import SwiftUI

private final class SwitchPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    var splitSelection: (() -> Void)?
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, [36, 76].contains(event.keyCode),
           event.modifierFlags.contains(.option), (firstResponder as? NSTextView)?.hasMarkedText() != true {
            splitSelection?()
            return
        }
        super.sendEvent(event)
    }
}

@MainActor
final class Switcher: NSObject, NSTableViewDelegate, NSTableViewDataSource, NSSearchFieldDelegate, NSWindowDelegate {
    private let panel = SwitchPanel(contentRect: NSRect(x: 0, y: 0, width: 520, height: 420),
                                    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    private let search = NSSearchField()
    private let table = NSTableView()
    private let empty = NSTextField(labelWithString: "没有匹配的卡片")
    private let footer = NSTextField(labelWithString: "↵ 切换   ·   ⌥↵ 右侧分屏   ·   Esc 关闭")
    private var cards: [CardItem] = []
    private var matches: [CardItem] = []
    private var states = [UUID: CardStatus]()
    private var visible = Set<UUID>()
    private var digits = [UUID: Int]()
    private var choose: ((CardItem, Bool) -> Void)?

    override init() {
        super.init()
        panel.title = "极速换卡"
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.splitSelection = { [weak self] in self?.pick(alternative: true) }
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let inner = NSView(frame: panel.contentRect(forFrameRect: panel.frame))
        search.delegate = self
        search.font = .systemFont(ofSize: 17, weight: .regular)
        search.focusRingType = .none
        search.bezelStyle = .roundedBezel

        table.addTableColumn(NSTableColumn(identifier: .init("cards")))
        table.headerView = nil
        table.delegate = self
        table.dataSource = self
        table.rowHeight = 48
        table.style = .inset
        table.backgroundColor = .clear
        table.target = self
        table.action = #selector(pickRow)
        table.allowsEmptySelection = false

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false

        empty.alignment = .center
        empty.textColor = .secondaryLabelColor
        empty.font = .systemFont(ofSize: 13)

        footer.alignment = .center
        footer.textColor = .tertiaryLabelColor
        footer.font = .systemFont(ofSize: 11)

        for view in [search as NSView, scroll, empty, footer] {
            view.translatesAutoresizingMaskIntoConstraints = false
            inner.addSubview(view)
        }
        NSLayoutConstraint.activate([
            search.topAnchor.constraint(equalTo: inner.topAnchor, constant: 18),
            search.leadingAnchor.constraint(equalTo: inner.leadingAnchor, constant: 18),
            search.trailingAnchor.constraint(equalTo: inner.trailingAnchor, constant: -18),
            search.heightAnchor.constraint(equalToConstant: 36),

            scroll.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: inner.leadingAnchor, constant: 10),
            scroll.trailingAnchor.constraint(equalTo: inner.trailingAnchor, constant: -10),
            scroll.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -6),

            footer.leadingAnchor.constraint(equalTo: inner.leadingAnchor, constant: 16),
            footer.trailingAnchor.constraint(equalTo: inner.trailingAnchor, constant: -16),
            footer.bottomAnchor.constraint(equalTo: inner.bottomAnchor, constant: -14),

            empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor)
        ])
        panel.contentView = LiquidGlassContainer.wrap(inner, cornerRadius: 24, style: .liquidRegular)
    }

    func applyStyle(_ style: GlassStyle) {
        LiquidGlassContainer.updateStyle(style, in: panel)
    }

    func show(cards: [CardItem], split: Bool, screen: NSScreen?, states: [UUID: CardStatus],
              visible: Set<UUID>, digits: [UUID: Int], style: GlassStyle = .liquidRegular,
              onChoose: @escaping (CardItem, Bool) -> Void) {
        applyStyle(style)
        self.states = states
        self.visible = visible
        self.digits = digits
        self.cards = cards
        choose = onChoose
        search.placeholderString = split ? "搜索要加入右侧分屏的卡片…" : "搜索卡片名称、首字母或分组…"
        search.toolTip = "回车切换，Option + 回车加入右侧分屏"
        search.stringValue = ""
        filter()
        panel.center(on: screen)
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(search)
    }

    func dismiss() { panel.orderOut(nil); choose = nil }
    func windowDidResignKey(_ notification: Notification) { if panel.isVisible { dismiss() } }
    func controlTextDidChange(_ obj: Notification) { filter() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) { dismiss(); return true }
        if selector == #selector(NSResponder.insertNewline(_:)) { pickRow(); return true }
        let delta: Int
        if selector == #selector(NSResponder.moveDown(_:)) { delta = 1 }
        else if selector == #selector(NSResponder.moveUp(_:)) { delta = -1 }
        else { return false }
        if !matches.isEmpty {
            let row = min(max(table.selectedRow + delta, 0), matches.count - 1)
            table.selectRowIndexes([row], byExtendingSelection: false)
            table.scrollRowToVisible(row)
        }
        return true
    }

    private func filter() {
        let query = search.stringValue
        matches = cards.enumerated().compactMap { index, card -> (Int, Int, CardItem)? in
            CardSearch.rank(query, name: card.name, group: card.group).map { ($0, index, card) }
        }.sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map { $0.2 }
        table.reloadData()
        if !matches.isEmpty { table.selectRowIndexes([0], byExtendingSelection: false); table.scrollRowToVisible(0) }
        empty.isHidden = !matches.isEmpty
    }

    @objc private func pickRow() { pick(alternative: false) }

    private func pick(alternative: Bool) {
        guard matches.indices.contains(table.selectedRow) else { return }
        let item = matches[table.selectedRow], callback = choose
        dismiss()
        callback?(item, alternative)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { matches.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard matches.indices.contains(row) else { return nil }
        let item = matches[row]
        let state = states[item.id] ?? .idle
        let rowView = HStack(spacing: 12) {
            CardGlyph(item: item, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(.system(size: 13.5, weight: .medium)).lineLimit(1)
                HStack(spacing: 5) {
                    if state != .idle {
                        Circle().fill(state.tint).frame(width: 6, height: 6)
                    }
                    Text(state.caption)
                    if !item.group.isEmpty { Text("·"); Text(item.group).lineLimit(1) }
                }
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if visible.contains(item.id) {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(DeckChrome.accent)
                    .accessibilityLabel("舞台中")
            }
            if let digit = digits[item.id] {
                Text(String(digit))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .background(DeckChrome.subtleFill, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
        }
        .padding(.horizontal, 8)
        .allowsHitTesting(false)
        let host = NSHostingView(rootView: rowView)
        host.sizingOptions = []
        return host
    }
}
