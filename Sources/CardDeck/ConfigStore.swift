import AppKit
import Carbon
import Foundation

enum CardKind: String, Codable, CaseIterable, Identifiable {
    case desktopApp, terminal, webApp
    var id: Self { self }
    var title: String {
        switch self {
        case .desktopApp: return "桌面应用"
        case .terminal: return "终端"
        case .webApp: return "网页"
        }
    }
    var defaultSymbol: String {
        switch self {
        case .desktopApp: return "macwindow"
        case .terminal: return "terminal.fill"
        case .webApp: return "globe"
        }
    }
}

enum CardStatus: String {
    case idle, launching, running, docked, poppedOut, failed
}

enum StagePreset: String, Codable, CaseIterable, Identifiable {
    case full, large, compact
    var id: Self { self }
    var title: String {
        switch self {
        case .full: return "铺满主工作区"
        case .large: return "舒展留白 · 94%"
        case .compact: return "居中聚焦 · 82%"
        }
    }
}

enum GlassStyle: String, Codable, CaseIterable, Identifiable {
    case liquidRegular, liquidClear, obsidianGlass
    var id: Self { self }
    var title: String {
        switch self {
        case .liquidRegular: return "纯色底座 · 液态滑块"
        case .liquidClear: return "全透液态玻璃"
        case .obsidianGlass: return "纯黑底座 · 液态滑块"
        }
    }
    var subtitle: String {
        switch self {
        case .liquidRegular: return "左侧栏纯色实底（自动适配浅/深色），滑动与选中模块呈现原生 Apple 液态玻璃弹性质感（默认推荐）"
        case .liquidClear: return "底座与滑块均采用高通透液态玻璃，最大程度透出桌面壁纸色彩"
        case .obsidianGlass: return "固定深墨纯色底座搭配晶透液态玻璃滑块，浅色模式下也保持沉稳暗色风格"
        }
    }
}

enum RailPosition: String, Codable, CaseIterable, Identifiable {
    case left, right, top
    var id: Self { self }
    var title: String {
        switch self {
        case .left: return "左侧常驻"
        case .right: return "右侧常驻"
        case .top: return "顶部悬浮"
        }
    }
}

enum RailHeightMode: String, Codable, CaseIterable, Identifiable {
    case floatingPill, fullHeight
    var id: Self { self }
    var title: String {
        switch self {
        case .floatingPill: return "居中悬浮浮岛"
        case .fullHeight: return "与舞台等高"
        }
    }
    var subtitle: String {
        switch self {
        case .floatingPill: return "按卡片数量自适应高度并垂直居中悬浮，视觉更轻盈，不与右侧应用侧栏硬拼对齐（推荐）"
        case .fullHeight: return "与右侧主舞台保持相同高度，贴满上下边缘"
        }
    }
}

struct PromptSnippet: Identifiable, Codable, Equatable, Hashable {
    var id = UUID()
    var title: String
    var content: String
    var pinned = false
    var updatedAt = Date()
}

struct CardItem: Identifiable, Codable, Equatable, Hashable {
    var id = UUID()
    var name: String
    var kind: CardKind
    var group: String
    var bundleIdentifier: String? = nil
    var appPath: String? = nil
    var command: String? = nil
    var workingDirectory: String? = nil
    var keepShellOpen = false
    var urlString: String? = nil
    var iconSymbol: String? = nil
    var accentHex: String? = nil
    var autoHideWhenInactive = true
    var arguments: [String] = []

    var appURL: URL? {
        guard kind == .desktopApp else { return nil }
        if let appPath, !appPath.isEmpty, FileManager.default.fileExists(atPath: appPath) {
            return URL(fileURLWithPath: appPath).standardizedFileURL
        }
        if let bundleIdentifier, !bundleIdentifier.isEmpty,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier),
           FileManager.default.fileExists(atPath: url.path) {
            return url.standardizedFileURL
        }
        return nil
    }
}

extension CardItem {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        kind = try c.decode(CardKind.self, forKey: .kind)
        name = try c.decode(String.self, forKey: .name)
        group = try c.decodeIfPresent(String.self, forKey: .group) ?? DeckConfig.ungrouped
        bundleIdentifier = try c.decodeIfPresent(String.self, forKey: .bundleIdentifier)
        appPath = try c.decodeIfPresent(String.self, forKey: .appPath)
        command = try c.decodeIfPresent(String.self, forKey: .command)
        workingDirectory = try c.decodeIfPresent(String.self, forKey: .workingDirectory)
        keepShellOpen = try c.decodeIfPresent(Bool.self, forKey: .keepShellOpen) ?? false
        urlString = try c.decodeIfPresent(String.self, forKey: .urlString)
        iconSymbol = try c.decodeIfPresent(String.self, forKey: .iconSymbol)
        accentHex = try c.decodeIfPresent(String.self, forKey: .accentHex)
        autoHideWhenInactive = try c.decodeIfPresent(Bool.self, forKey: .autoHideWhenInactive) ?? true
        arguments = try c.decodeIfPresent([String].self, forKey: .arguments) ?? []
    }
}

struct DeckConfig: Codable, Equatable {
    static let ungrouped = "未分组"
    static let creativeGroup = "AI 创作平台"
    static let proxyGroup = "网络代理"
    static let standardGroups = ["编程 Agent", "对话与综合", creativeGroup, "办公协作", proxyGroup]
    static let defaultQuitAllWhitelist = [
        "io.github.clash-verge-rev.clash-verge-rev",
        "com.west2online.ClashXPro",
        "com.west2online.ClashX",
        "com.follow.clash",
        "party.mihomo.app"
    ]
    static let currentVersion = 10
    private(set) var version = currentVersion
    var cards: [CardItem] = []
    var groups = standardGroups
    var selectedGroup: String?
    var exclusive = true
    var pinned = false
    var collapsed = true
    var dockTop = false
    var railPosition: RailPosition = .left
    var railHeightMode: RailHeightMode = .fullHeight
    var glassStyle: GlassStyle = .liquidRegular
    var adaptRailThemeToActiveApp = true
    var restoreLastSessionOnLaunch = false
    var quitAllWhitelist: [String] = defaultQuitAllWhitelist
    var readExternalTaskDetails = true
    var allowTerminalClipboardWrite = false
    var preset: StagePreset = .full
    var ratio = 0.5
    var modifierFlags = UInt32(controlKey | optionKey)
    var followExternal = true
    var hoverExpand = false
    var showInDock = true
    var showInMenuBar = true
    var pruneManagedDockIcons = false
    var autoQuitInactiveDesktop = false
    var autoHideSystemDock = false
    var terminalFontSize: Double = 13.5
    var idleMinutes = 0
    var draft = ""
    var snippets: [PromptSnippet] = []
    var leftID: UUID?
    var rightID: UUID?
    var workspaceFrame: CGRect?

    static func whitelistKey(for card: CardItem) -> String {
        if let bid = card.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines), !bid.isEmpty {
            return bid
        }
        if let path = card.appPath?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty {
            return URL(fileURLWithPath: path).standardizedFileURL.path
        }
        return card.id.uuidString
    }

    func isQuitProtected(_ card: CardItem) -> Bool {
        let keys = Set(quitAllWhitelist.map { $0.lowercased() })
        if let bid = card.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !bid.isEmpty, keys.contains(bid) {
            return true
        }
        if let path = card.appPath?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty {
            let std = URL(fileURLWithPath: path).standardizedFileURL.path.lowercased()
            if keys.contains(std) { return true }
        }
        return keys.contains(card.id.uuidString.lowercased())
    }

    mutating func setQuitProtected(_ protected: Bool, for card: CardItem) {
        let targetKey = Self.whitelistKey(for: card)
        let matchers: Set<String> = {
            var set = Set<String>([targetKey.lowercased(), card.id.uuidString.lowercased()])
            if let bid = card.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines), !bid.isEmpty {
                set.insert(bid.lowercased())
            }
            if let path = card.appPath?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty {
                set.insert(URL(fileURLWithPath: path).standardizedFileURL.path.lowercased())
            }
            return set
        }()
        quitAllWhitelist.removeAll { matchers.contains($0.lowercased()) }
        if protected {
            quitAllWhitelist.append(targetKey)
        }
    }

    mutating func normalize() {
        var cardIDs = Set<UUID>()
        cards = cards.filter { cardIDs.insert($0.id).inserted }
        var seen = Set<String>()
        groups = (groups + cards.map(\.group)).filter { !$0.isEmpty && seen.insert($0).inserted }
        if let selectedGroup, !seen.contains(selectedGroup) { self.selectedGroup = nil }
        if let leftID, !cardIDs.contains(leftID) { self.leftID = nil }
        if let rightID, !cardIDs.contains(rightID) || rightID == leftID { self.rightID = nil }
        var seenWhitelist = Set<String>()
        quitAllWhitelist = quitAllWhitelist
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seenWhitelist.insert($0.lowercased()).inserted }
        ratio = min(max(0.3, ratio), 0.7)
        terminalFontSize = min(max(10, terminalFontSize), 24)
        idleMinutes = max(0, idleMinutes)
        modifierFlags &= UInt32(controlKey | optionKey | shiftKey | cmdKey)
        if modifierFlags == 0 { modifierFlags = UInt32(controlKey | optionKey) }
        // Keep dockTop synchronized with railPosition for backwards compatibility.
        if dockTop && railPosition != .top { railPosition = .top }
        dockTop = (railPosition == .top)
    }
}

extension DeckConfig {
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let savedVersion = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        version = max(savedVersion, Self.currentVersion)
        cards = try c.decode([CardItem].self, forKey: .cards)
        groups = try c.decodeIfPresent([String].self, forKey: .groups) ?? groups
        selectedGroup = try c.decodeIfPresent(String.self, forKey: .selectedGroup)
        exclusive = try c.decodeIfPresent(Bool.self, forKey: .exclusive) ?? exclusive
        if savedVersion >= 7 {
            pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        } else {
            // 2.5.0: Smart contextual pinning (floats beside CardDeck & hosted AI apps, never covers unrelated apps).
            pinned = false
        }
        collapsed = try c.decodeIfPresent(Bool.self, forKey: .collapsed) ?? collapsed
        dockTop = try c.decodeIfPresent(Bool.self, forKey: .dockTop) ?? dockTop
        railPosition = try c.decodeIfPresent(RailPosition.self, forKey: .railPosition) ?? (dockTop ? .top : .left)
        if savedVersion >= 6 {
            railHeightMode = try c.decodeIfPresent(RailHeightMode.self, forKey: .railHeightMode) ?? .fullHeight
        } else {
            railHeightMode = .fullHeight
        }
        glassStyle = try c.decodeIfPresent(GlassStyle.self, forKey: .glassStyle) ?? .liquidRegular
        adaptRailThemeToActiveApp = try c.decodeIfPresent(Bool.self, forKey: .adaptRailThemeToActiveApp) ?? true
        if savedVersion >= 8 {
            restoreLastSessionOnLaunch = try c.decodeIfPresent(Bool.self, forKey: .restoreLastSessionOnLaunch) ?? false
            quitAllWhitelist = try c.decodeIfPresent([String].self, forKey: .quitAllWhitelist) ?? Self.defaultQuitAllWhitelist
        } else {
            restoreLastSessionOnLaunch = false
            quitAllWhitelist = Self.defaultQuitAllWhitelist
        }
        readExternalTaskDetails = try c.decodeIfPresent(Bool.self, forKey: .readExternalTaskDetails) ?? true
        allowTerminalClipboardWrite = try c.decodeIfPresent(Bool.self, forKey: .allowTerminalClipboardWrite) ?? false
        preset = try c.decodeIfPresent(StagePreset.self, forKey: .preset) ?? preset
        ratio = try c.decodeIfPresent(Double.self, forKey: .ratio) ?? ratio
        modifierFlags = try c.decodeIfPresent(UInt32.self, forKey: .modifierFlags) ?? modifierFlags
        terminalFontSize = try c.decodeIfPresent(Double.self, forKey: .terminalFontSize) ?? 13.5
        if savedVersion >= 5 {
            followExternal = try c.decodeIfPresent(Bool.self, forKey: .followExternal) ?? true
        } else {
            // 2.2.2: Enable smooth zero-writeback rail following when moving hosted windows.
            followExternal = true
        }
        if savedVersion >= 3 {
            hoverExpand = try c.decodeIfPresent(Bool.self, forKey: .hoverExpand) ?? hoverExpand
            showInDock = try c.decodeIfPresent(Bool.self, forKey: .showInDock) ?? showInDock
            showInMenuBar = try c.decodeIfPresent(Bool.self, forKey: .showInMenuBar) ?? true
            pruneManagedDockIcons = try c.decodeIfPresent(Bool.self, forKey: .pruneManagedDockIcons) ?? pruneManagedDockIcons
            autoQuitInactiveDesktop = try c.decodeIfPresent(Bool.self, forKey: .autoQuitInactiveDesktop) ?? autoQuitInactiveDesktop
            autoHideSystemDock = try c.decodeIfPresent(Bool.self, forKey: .autoHideSystemDock) ?? autoHideSystemDock
        } else {
            hoverExpand = false
            dockTop = false
            railPosition = .left
            for idx in cards.indices where cards[idx].kind == .terminal {
                if let style = CardDiscovery.cliVisualStyle(name: cards[idx].name, command: cards[idx].command),
                   cards[idx].accentHex == nil || cards[idx].accentHex == "#2AA084" {
                    cards[idx].accentHex = style.hex
                    if cards[idx].iconSymbol == nil || cards[idx].iconSymbol?.isEmpty == true {
                        cards[idx].iconSymbol = style.symbol
                    }
                }
            }
        }
        idleMinutes = try c.decodeIfPresent(Int.self, forKey: .idleMinutes) ?? idleMinutes
        draft = try c.decodeIfPresent(String.self, forKey: .draft) ?? draft
        snippets = try c.decodeIfPresent([PromptSnippet].self, forKey: .snippets) ?? []
        if savedVersion < 4 && snippets.isEmpty && !draft.isEmpty {
            snippets = [PromptSnippet(title: "默认草稿", content: draft, pinned: true)]
        }
        leftID = try c.decodeIfPresent(UUID.self, forKey: .leftID)
        rightID = try c.decodeIfPresent(UUID.self, forKey: .rightID)
        if let frame = try c.decodeIfPresent(CGRect.self, forKey: .workspaceFrame),
           frame.minX.isFinite, frame.minY.isFinite, frame.width.isFinite, frame.height.isFinite,
           frame.width >= 520, frame.height >= 340 { workspaceFrame = frame }
        normalize()
    }
}

struct InstalledDeckApp: Identifiable {
    let url: URL
    let name: String
    let bundleID: String?
    var id: URL { url }

    init?(url: URL) {
        let app = url.standardizedFileURL
        guard app.pathExtension.lowercased() == "app", let bundle = Bundle(url: app),
              let executable = bundle.executableURL,
              FileManager.default.isExecutableFile(atPath: executable.path),
              bundle.bundleIdentifier != "com.sansanye.carddeck" else { return nil }
        self.url = app
        self.bundleID = bundle.bundleIdentifier
        self.name = FileManager.default.displayName(atPath: app.path)
            .replacingOccurrences(of: "\\.app$", with: "", options: [.regularExpression, .caseInsensitive])
    }

    func card(group: String) -> CardItem {
        CardItem(name: name, kind: .desktopApp, group: group, bundleIdentifier: bundleID, appPath: url.path)
    }
}

enum CardDiscovery {
    static let home = FileManager.default.homeDirectoryForCurrentUser
    static let roots = [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")]
    private static let desktop: [(String, [String], String, Int)] = [
        ("Antigravity", ["Antigravity"], "com.google.antigravity", 0),
        ("Antigravity IDE", ["Antigravity IDE"], "com.google.antigravity-ide", 0),
        ("Codex / ChatGPT", ["Codex", "ChatGPT"], "com.openai.codex", 0),
        ("MiniMax Code", ["MiniMax Code"], "com.minimax.agent.cn", 0),
        ("OpenCode", ["OpenCode"], "ai.opencode.desktop", 0),
        ("Claude", ["Claude"], "com.anthropic.claudefordesktop", 1),
        ("Gemini", ["Gemini"], "com.google.GeminiMacOS", 1),
        ("Grok Bot", ["Grok Bot"], "com.anysphere.sand", 1),
        ("Cherry Studio", ["Cherry Studio"], "com.kangfenmao.CherryStudio", 1),
        ("WorkBuddy", ["WorkBuddy"], "com.tencent.workbuddy.mac", 3)
    ]
    private static let creativeDesktop: [(String, [String], String, Int)] = [
        ("Flova", ["Flova", "Flova Koda"], "app.flova.desktop", 2)
    ]
    private static let proxyDesktop: [(String, [String], String, Int)] = [
        ("Clash Verge", ["Clash Verge", "Clash Verge Rev"], "io.github.clash-verge-rev.clash-verge-rev", 4),
        ("ClashX Pro", ["ClashX Pro"], "com.west2online.ClashXPro", 4),
        ("ClashX", ["ClashX"], "com.west2online.ClashX", 4),
        ("FlClash", ["FlClash"], "com.follow.clash", 4),
        ("Mihomo Party", ["Mihomo Party"], "party.mihomo.app", 4),
        ("CatBox", ["CatBox"], "com.cbox.app", 4),
        ("二猫云", ["二猫云"], "com.tcatcloud", 4),
        ("Stash", ["Stash"], "ws.stash.app.mac", 4),
        ("Surge", ["Surge"], "com.nssurge.surge-mac", 4)
    ]
    private static let cli: [(name: String, command: String, symbol: String, hex: String)] = [
        ("Claude Code", "claude", "sparkle", "#D97757"),
        ("Codex CLI", "codex", "chevron.left.forwardslash.chevron.right", "#2F3542"),
        ("OpenCode CLI", "opencode", "terminal.fill", "#4B6BFB"),
        ("Gemini CLI", "gemini", "sparkles", "#6C5CE7")
    ]

    static func cliVisualStyle(name: String, command: String?) -> (symbol: String, hex: String)? {
        let lowerName = name.lowercased()
        let lowerCmd = (command ?? "").lowercased()
        if lowerName.contains("claude") || lowerCmd.contains("claude") { return ("sparkle", "#D97757") }
        if lowerName.contains("codex") || lowerCmd.contains("codex") { return ("chevron.left.forwardslash.chevron.right", "#2F3542") }
        if lowerName.contains("opencode") || lowerCmd.contains("opencode") { return ("terminal.fill", "#4B6BFB") }
        if lowerName.contains("gemini") || lowerCmd.contains("gemini") { return ("sparkles", "#6C5CE7") }
        return nil
    }

    private static func discoverDesktop(_ entries: [(String, [String], String, Int)]) -> [CardItem] {
        entries.compactMap { name, filenames, bundleID, group -> CardItem? in
            let known = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            let paths = roots.flatMap { root in filenames.map { root.appendingPathComponent($0 + ".app") } }
            guard let app = ([known].compactMap { $0 } + paths).lazy.compactMap(InstalledDeckApp.init(url:)).first else { return nil }
            var card = app.card(group: DeckConfig.standardGroups[group])
            card.name = name
            return card
        }
    }

    static func creativePresets() -> [CardItem] {
        discoverDesktop(creativeDesktop)
    }

    static func proxyPresets() -> [CardItem] {
        discoverDesktop(proxyDesktop)
    }

    static func presets() -> [CardItem] {
        var cards = discoverDesktop(desktop + creativeDesktop + proxyDesktop)
        let searchPaths = [home.appendingPathComponent(".local/bin").path, "/opt/homebrew/bin", "/usr/local/bin"]
            + (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        for entry in cli {
            let paths = searchPaths.filter { $0.hasPrefix("/") }.map { URL(fileURLWithPath: $0).appendingPathComponent(entry.command) }
            guard let executable = paths.first(where: { url in
                var directory: ObjCBool = false
                return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory)
                    && !directory.boolValue && FileManager.default.isExecutableFile(atPath: url.path)
            }) else { continue }
            let path = executable.path
            let shellPath = path.range(of: "^[a-zA-Z0-9_./-]+$", options: .regularExpression) != nil
                ? path : "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
            cards.append(CardItem(
                name: entry.name, kind: .terminal, group: DeckConfig.standardGroups[0],
                command: shellPath, workingDirectory: "~",
                iconSymbol: entry.symbol, accentHex: entry.hex
            ))
        }
        return cards
    }

    static func installedApps() -> [InstalledDeckApp] {
        var apps: [InstalledDeckApp] = []
        var paths = Set<URL>()
        for root in roots + [URL(fileURLWithPath: "/System/Applications")] {
            guard let entries = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, _ in true }) else { continue }
            for case let url as URL in entries {
                if Task.isCancelled { return [] }
                if url.pathExtension.lowercased() == "app" {
                    entries.skipDescendants()
                    if let app = InstalledDeckApp(url: url), paths.insert(app.url.resolvingSymlinksInPath()).inserted { apps.append(app) }
                } else if entries.level >= 3 { entries.skipDescendants() }
            }
        }
        return apps.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

@MainActor
final class ConfigStore: ObservableObject {
    private struct SavedFile: Decodable {
        enum Key: String, CodingKey { case version }
        let config: DeckConfig
        let savedVersion: Int
        let needsMigration: Bool

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: Key.self)
            let version = try fields.decodeIfPresent(Int.self, forKey: .version) ?? 1
            savedVersion = version
            needsMigration = version < DeckConfig.currentVersion
            config = try DeckConfig(from: decoder)
        }
    }

    @Published var config: DeckConfig {
        didSet {
            guard oldValue != config else { return }
            dirty = true
            var previous = oldValue
            previous.leftID = config.leftID
            previous.rightID = config.rightID
            previous.selectedGroup = config.selectedGroup
            previous.ratio = config.ratio
            previous.draft = config.draft
            previous.snippets = config.snippets
            if previous == config { scheduleSave() } else { flush() }
        }
    }
    @Published var errorMessage: String?
    @Published private(set) var isReadOnlyFutureVersion = false
    let configurationURL: URL
    private var canSave = true
    private var dirty = false
    private var pendingSave: Task<Void, Never>?

    init(configurationURL: URL? = nil) {
        let parent = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        self.configurationURL = configurationURL ?? parent.appendingPathComponent("CardDeck/config.json")
        let url = self.configurationURL
        if FileManager.default.fileExists(atPath: url.path) {
            do {
                let file = try JSONDecoder().decode(SavedFile.self, from: Data(contentsOf: url))
                var loaded = file.config
                if file.savedVersion > DeckConfig.currentVersion {
                    config = loaded
                    canSave = false
                    isReadOnlyFutureVersion = true
                    errorMessage = "检测到更高版本的配置文件（v\(file.savedVersion)，当前支持 v\(DeckConfig.currentVersion)）。已以只读兼容模式载入，本次会话不会覆盖原配置文件，以避免丢失新版本字段。"
                    return
                }
                // On real user upgrade from < v8, seamlessly enroll installed proxy apps (Clash Verge, CatBox, 二猫云, etc.).
                if configurationURL == nil && file.savedVersion < 8 {
                    let proxies = CardDiscovery.proxyPresets()
                    if !proxies.isEmpty {
                        if !loaded.groups.contains(DeckConfig.proxyGroup) {
                            loaded.groups.append(DeckConfig.proxyGroup)
                        }
                        for card in proxies {
                            let exists = loaded.cards.contains { existing in
                                guard existing.kind == .desktopApp else { return false }
                                if let bid = card.bundleIdentifier, existing.bundleIdentifier == bid { return true }
                                return card.appPath != nil && existing.appPath == card.appPath
                            }
                            if !exists { loaded.cards.append(card) }
                        }
                        loaded.normalize()
                    }
                }
                // On real user upgrade from < v9, seamlessly enroll installed AI creative platforms (e.g. Flova).
                if configurationURL == nil && file.savedVersion < 9 {
                    let creatives = CardDiscovery.creativePresets()
                    if !creatives.isEmpty {
                        if !loaded.groups.contains(DeckConfig.creativeGroup) {
                            loaded.groups.append(DeckConfig.creativeGroup)
                        }
                        for card in creatives {
                            let exists = loaded.cards.contains { existing in
                                guard existing.kind == .desktopApp else { return false }
                                if let bid = card.bundleIdentifier, existing.bundleIdentifier == bid { return true }
                                return card.appPath != nil && existing.appPath == card.appPath
                            }
                            if !exists { loaded.cards.append(card) }
                        }
                        loaded.normalize()
                    }
                }
                config = loaded
                if file.needsMigration {
                    dirty = true
                    flush()
                }
                return
            } catch {
                let backup = url.deletingLastPathComponent().appendingPathComponent("config-recovery-\(UUID().uuidString.prefix(8)).json")
                do {
                    try FileManager.default.copyItem(at: url, to: backup)
                    errorMessage = "配置文件无法读取，已保留原件副本 \(backup.lastPathComponent)。已载入本机默认卡片。"
                } catch {
                    canSave = false
                    errorMessage = "配置无法读取，也无法备份。本次更改仅保留在内存中。\n\(url.path)"
                }
            }
        }
        var initial = DeckConfig()
        initial.cards = CardDiscovery.presets()
        self.config = initial
        dirty = true
        flush()
    }

    private func scheduleSave() {
        pendingSave?.cancel()
        pendingSave = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(320)) }
            catch { return }
            self?.flush()
        }
    }

    func flush() {
        pendingSave?.cancel()
        pendingSave = nil
        guard canSave, dirty else { return }
        do {
            try FileManager.default.createDirectory(at: configurationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try encoder.encode(config).write(to: configurationURL, options: .atomic)
            dirty = false
        } catch {
            errorMessage = "无法保存卡包配置。\(error.localizedDescription)"
        }
    }

    var visibleCards: [CardItem] {
        guard let group = config.selectedGroup else { return config.cards }
        return config.cards.filter { $0.group == group }
    }

    func resolvedURL(for card: CardItem) -> URL? { card.appURL }

    func importApp(_ url: URL) {
        guard let app = InstalledDeckApp(url: url) else {
            errorMessage = "请选择可运行的 macOS 应用（.app）。"
            return
        }
        let card = app.card(group: config.selectedGroup ?? DeckConfig.ungrouped)
        guard duplicateApp(for: card) == nil else { errorMessage = "「\(app.name)」已在卡包中。"; return }
        upsert(card)
    }

    func duplicateApp(for card: CardItem) -> CardItem? {
        guard card.kind == .desktopApp else { return nil }
        return config.cards.first { existing in
            guard existing.kind == .desktopApp, existing.id != card.id else { return false }
            if let pathA = card.appPath, !pathA.isEmpty, let pathB = existing.appPath, !pathB.isEmpty {
                return URL(fileURLWithPath: pathA).standardizedFileURL == URL(fileURLWithPath: pathB).standardizedFileURL
            }
            if let id = card.bundleIdentifier, !id.isEmpty, existing.bundleIdentifier == id { return true }
            return card.appPath != nil && existing.appPath == card.appPath
        }
    }

    func upsert(_ card: CardItem) {
        var next = config
        if let idx = next.cards.firstIndex(where: { $0.id == card.id }) { next.cards[idx] = card }
        else { next.cards.append(card) }
        if !next.groups.contains(card.group) { next.groups.append(card.group) }
        config = next
    }

    func remove(_ id: UUID) {
        var next = config
        next.cards.removeAll { $0.id == id }
        if next.rightID == id { next.rightID = nil }
        if next.leftID == id { next.leftID = next.rightID; next.rightID = nil }
        config = next
    }

    func move(_ id: UUID, onto target: UUID) {
        guard id != target, let from = config.cards.firstIndex(where: { $0.id == id }),
              let destination = config.cards.firstIndex(where: { $0.id == target }) else { return }
        var next = config
        let moved = next.cards.remove(at: from)
        next.cards.insert(moved, at: destination)
        config = next
    }

    func moveBy(_ id: UUID, delta: Int) {
        let visible = visibleCards
        guard let pos = visible.firstIndex(where: { $0.id == id }) else { return }
        let targetPos = pos + delta
        guard visible.indices.contains(targetPos) else { return }
        move(id, onto: visible[targetPos].id)
    }

    /// Commits a reordered visible card subset (e.g. from iPhone-style long-press drag reordering)
    /// back into `config.cards` while preserving the relative slots of any filtered-out cards.
    func applyVisibleOrder(_ orderedVisibleIDs: [UUID]) {
        let currentVisible = visibleCards
        let currentIDs = currentVisible.map(\.id)
        guard orderedVisibleIDs.count == currentIDs.count,
              Set(orderedVisibleIDs) == Set(currentIDs),
              orderedVisibleIDs != currentIDs else { return }
        let lookup = Dictionary(uniqueKeysWithValues: currentVisible.map { ($0.id, $0) })
        let orderedCards = orderedVisibleIDs.compactMap { lookup[$0] }
        let visibleSet = Set(currentIDs)
        var next = config
        var cursor = 0
        for idx in next.cards.indices where visibleSet.contains(next.cards[idx].id) {
            next.cards[idx] = orderedCards[cursor]
            cursor += 1
        }
        config = next
    }

    func addDiscoveredCards() -> Int {
        var next = config
        let previous = next.cards.count
        for card in CardDiscovery.presets() {
            let exists = next.cards.contains { c in
                guard c.kind == card.kind else { return false }
                if card.kind == .desktopApp { return c.bundleIdentifier == card.bundleIdentifier || c.appPath == card.appPath }
                return c.command == card.command
            }
            if !exists { next.cards.append(card) }
        }
        next.normalize()
        config = next
        return next.cards.count - previous
    }

    func renameGroup(_ old: String?, to rawName: String) -> Bool {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != "全部", name != "全部卡片", !config.groups.contains(name) || name == old else { return false }
        var next = config
        if let old, let idx = next.groups.firstIndex(of: old) {
            next.groups[idx] = name
            for index in next.cards.indices where next.cards[index].group == old { next.cards[index].group = name }
            if next.selectedGroup == old { next.selectedGroup = name }
        } else { next.groups.append(name) }
        config = next
        return true
    }

    func removeGroup(_ name: String) {
        guard name != DeckConfig.ungrouped else { return }
        var next = config
        next.groups.removeAll { $0 == name }
        for index in next.cards.indices where next.cards[index].group == name { next.cards[index].group = DeckConfig.ungrouped }
        if next.selectedGroup == name { next.selectedGroup = nil }
        next.normalize()
        config = next
    }
}
