import SwiftUI
import AppKit
import Carbon.HIToolbox
import UniformTypeIdentifiers

extension CardStatus {
    var caption: String {
        switch self {
        case .idle: return "未启动"
        case .launching: return "正在唤起"
        case .running: return "后台运行"
        case .docked: return "当前舞台"
        case .poppedOut: return "独立窗口"
        case .failed: return "需要处理"
        }
    }
    var tint: Color {
        switch self {
        case .idle: return Color.secondary.opacity(0.28)
        case .launching, .failed: return Color(red: 0.96, green: 0.65, blue: 0.24)
        case .running: return Color(red: 0.30, green: 0.78, blue: 0.96)
        case .docked: return Color(red: 0.24, green: 0.84, blue: 0.54)
        case .poppedOut: return DeckChrome.accent
        }
    }
}

@MainActor
enum AppArtwork {
    private static let cache = NSCache<NSString, NSImage>()

    static func icon(for item: CardItem) -> NSImage? {
        guard item.kind == .desktopApp else { return nil }
        let key = ((item.bundleIdentifier ?? "") + "|" + (item.appPath ?? "")) as NSString
        if let image = cache.object(forKey: key) { return image }
        guard let url = item.appURL else { return nil }
        let image = NSWorkspace.shared.icon(forFile: url.path)
        cache.setObject(image, forKey: key)
        return image
    }
}

struct CardGlyph: View {
    let item: CardItem
    var size: CGFloat = 34
    var isBusy: Bool = false
    var justCompleted: Bool = false

    private var resolvedHex: String {
        if let hex = item.accentHex, !hex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return hex
        }
        if item.kind == .terminal, let style = CardDiscovery.cliVisualStyle(name: item.name, command: item.command) {
            return style.hex
        }
        return item.kind == .webApp ? "#4B6BFB" : "#2F3542"
    }

    private var resolvedSymbol: String {
        if let sym = item.iconSymbol?.trimmingCharacters(in: .whitespacesAndNewlines), !sym.isEmpty {
            return sym
        }
        if item.kind == .terminal, let style = CardDiscovery.cliVisualStyle(name: item.name, command: item.command) {
            return style.symbol
        }
        return item.kind.defaultSymbol
    }

    private var baseRGB: (Double, Double, Double) {
        let hex = resolvedHex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        let value = Int(hex, radix: 16) ?? 0x3B5BDB
        return (
            Double((value >> 16) & 255) / 255.0,
            Double((value >> 8) & 255) / 255.0,
            Double(value & 255) / 255.0
        )
    }

    private var busyGradient: LinearGradient {
        LinearGradient(
            colors: [
                Color(red: 1.0, green: 0.68, blue: 0.14),
                Color(red: 1.0, green: 0.39, blue: 0.22)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    private static let doneGreen = Color(red: 0.18, green: 0.78, blue: 0.48)

    var body: some View {
        let radius = size * 0.255
        if item.iconSymbol?.isEmpty != false, let icon = AppArtwork.icon(for: item) {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
                .overlay {
                    if isBusy {
                        CAPulsingRing(
                            cornerRadius: radius + 1.5,
                            lineWidth: 1.75,
                            colors: [
                                NSColor(srgbRed: 1.0, green: 0.68, blue: 0.14, alpha: 1),
                                NSColor(srgbRed: 1.0, green: 0.39, blue: 0.22, alpha: 1)
                            ],
                            enabled: true
                        )
                        .padding(-1.5)
                    } else if justCompleted {
                        RoundedRectangle(cornerRadius: radius + 1.5, style: .continuous)
                            .strokeBorder(Self.doneGreen, lineWidth: 1.65)
                            .padding(-1.5)
                    }
                }
                .shadow(color: isBusy ? Color(red: 1.0, green: 0.56, blue: 0.12).opacity(0.45) : (justCompleted ? Self.doneGreen.opacity(0.38) : .clear),
                        radius: (isBusy || justCompleted) ? 4.5 : 0)
                .animation(.easeInOut(duration: 0.25), value: isBusy)
                .animation(.easeInOut(duration: 0.25), value: justCompleted)
        } else {
            let (r, g, b) = baseRGB
            let top = Color(red: min(1, r * 1.18 + 0.05), green: min(1, g * 1.18 + 0.05), blue: min(1, b * 1.18 + 0.05))
            let bottom = Color(red: r * 0.78, green: g * 0.78, blue: b * 0.78)
            ZStack {
                if isBusy {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(busyGradient)
                } else {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(LinearGradient(colors: [top, bottom], startPoint: .topLeading, endPoint: .bottomTrailing))
                }
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color.white.opacity(0.24), Color.white.opacity(0)],
                            startPoint: .top,
                            endPoint: .center
                        )
                    )
                Image(systemName: resolvedSymbol)
                    .font(.system(size: size * 0.44, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.96))
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(isBusy ? Color.white.opacity(0.55) : (justCompleted ? Self.doneGreen : Color.white.opacity(0.28)),
                                  lineWidth: (isBusy || justCompleted) ? 1.2 : 0.6)
            }
            .frame(width: size, height: size)
            .shadow(color: isBusy ? Color(red: 1.0, green: 0.56, blue: 0.12).opacity(0.45) : (justCompleted ? Self.doneGreen.opacity(0.38) : .clear),
                    radius: (isBusy || justCompleted) ? 4.5 : 0)
            .animation(.easeInOut(duration: 0.25), value: isBusy)
            .animation(.easeInOut(duration: 0.25), value: justCompleted)
        }
    }
}

/// Solid refined dock adapting to each active app's visual palette, paired with a razor-sharp Apple Liquid Glass sliding droplet.
struct DeckSidebar: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var controller: DeckController
    @ObservedObject var store: ConfigStore
    @State private var dropping = false

    private var top: Bool { store.config.railPosition == .top }
    private var narrow: Bool { controller.narrow }
    private var forceDark: Bool { store.config.glassStyle == .obsidianGlass }
    private var activeTheme: AppRailTheme { controller.activeRailTheme }
    private var effectiveDark: Bool { forceDark || (activeTheme.forcedDark ?? controller.systemIsDark) }
    private var activeAccent: Color { activeTheme.accent(isDark: effectiveDark) }
    /// Always explicitly return `.dark` or `.light` derived from true `controller.systemIsDark` so macOS SwiftUI
    /// NEVER leaves `NSHostingView`'s appearance stuck on `.darkAqua` after returning from a dark-themed card!
    private var preferredSidebarScheme: ColorScheme {
        effectiveDark ? .dark : .light
    }

    private var modifierPrefix: String {
        [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")].compactMap { flag, glyph in
            (store.config.modifierFlags & UInt32(flag)) != 0 ? glyph : nil
        }.joined()
    }

    private var displayedCards: [CardItem] {
        controller.displayedCards
    }

    var body: some View {
        ZStack {
            GlassContentBacking(
                style: store.config.glassStyle,
                forReadingSurface: false,
                theme: activeTheme
            )
            .animation(.easeInOut(duration: 0.28), value: activeTheme)
            Group {
                if top { topRailBody }
                else if narrow { compactRailBody }
                else { expandedRailBody }
            }
        }
        .preferredColorScheme(preferredSidebarScheme)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: WorkspaceWindows.railCornerRadius - 2, style: .continuous)
                    .strokeBorder(DeckChrome.accent, style: StrokeStyle(lineWidth: 2, dash: [6]))
                    .padding(3)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    if let url { DispatchQueue.main.async { store.importApp(url) } }
                }
            }
            return !providers.isEmpty
        }
    }

    // MARK: - Compact Persistent Glass Rail (68pt)

    private var compactRailBody: some View {
        GeometryReader { geo in
            let tight = geo.size.height < 640
            let toolSize: CGFloat = tight ? 27 : 30
            let rowSpacing: CGFloat = tight ? 3 : 5

            VStack(spacing: 0) {
                VStack(spacing: tight ? 4 : 6) {
                    VStack(spacing: tight ? 4 : 6) {
                        Capsule()
                            .fill(Color.primary.opacity(0.16))
                            .frame(width: 20, height: 3)
                            .padding(.top, tight ? 7 : 9)
                        brandBadge(size: tight ? 30 : 34)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 2)
                    .overlay { dragHandle }

                    HStack(spacing: 4) {
                        ChromeTool(symbol: "sidebar.left", name: "展开卡包栏", size: tight ? 24 : 25) {
                            store.config.collapsed = false
                        }
                        ChromeTool(symbol: "eye.slash", name: "隐藏整个卡包工作台（\(modifierPrefix)H）", size: tight ? 24 : 25) {
                            controller.toggleVisibility()
                        }
                    }

                    // Live background task quick-jump pill with silky 120Hz GPU shimmer (never flickers or washes out!)
                    if let activeTaskCard = controller.busyCards.first(where: { $0.id != controller.left?.id }) ?? controller.busyCards.first {
                        LiveTaskPill(count: controller.busyCards.count, taskName: activeTaskCard.name) {
                            controller.select(activeTaskCard)
                        }
                        .transition(.scale(scale: 0.78).combined(with: .opacity))
                    } else if let doneCard = controller.completedCards.first {
                        Button {
                            controller.select(doneCard)
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 8.5, weight: .bold))
                                Text("完成")
                                    .font(.system(size: 9, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .frame(height: 18)
                            .background(Color(red: 0.16, green: 0.74, blue: 0.46), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .transition(.scale(scale: 0.78).combined(with: .opacity))
                        .help("「\(doneCard.name)」后台任务已完成，点击查看")
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.bottom, tight ? 6 : 8)
                .animation(.spring(response: 0.28, dampingFraction: 0.80), value: controller.busyCards.count)
                .animation(.spring(response: 0.28, dampingFraction: 0.80), value: controller.completedCards.count)
                .background { dragHandle }
                .help("按住拖动卡包（支持跨屏或拖到对侧），双击切换铺满全屏")

                hairlineDivider.padding(.horizontal, 14)

                ScrollView(.vertical, showsIndicators: false) {
                    LiquidGlassCardTrack(
                        controller: controller,
                        store: store,
                        cards: displayedCards,
                        horizontal: false,
                        compact: true,
                        tight: tight,
                        spacing: rowSpacing,
                        accent: activeAccent,
                        forceDark: forceDark
                    )
                    .padding(.vertical, tight ? 6 : 8)
                    .padding(.horizontal, 3)
                    .background(ScrollbarHider())
                }
                .scrollIndicators(.never)

                hairlineDivider.padding(.horizontal, 14)

                // Streamlined 4-button compact bottom dock inside a subtle matte well
                VStack(spacing: tight ? 2 : 3) {
                    if controller.right != nil {
                        ChromeTool(
                            symbol: "rectangle.split.2x1",
                            name: "关闭分屏（恢复单卡）",
                            selected: true,
                            size: toolSize
                        ) {
                            controller.toggleSplit()
                        }
                    }
                    ChromeTool(symbol: "magnifyingglass", name: "极速换卡（\(modifierPrefix)空格）", size: toolSize) {
                        controller.showSwitcher()
                    }
                    quickLayoutMenu(size: toolSize)
                    ChromeTool(symbol: "gearshape", name: "偏好设置", selected: controller.workspacePage == "偏好设置", size: toolSize) {
                        controller.settings()
                    }
                    ChromeTool(symbol: "power", name: "关闭全部打开的应用并退出 AI 卡包（⌘Q）", destructive: true, size: toolSize) {
                        controller.requestQuit()
                    }
                }
                .padding(.vertical, tight ? 5 : 6)
                .padding(.horizontal, 6)
                .background(DeckChrome.recessedWell, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                .padding(.vertical, tight ? 6 : 8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { dragHandle }
        }
    }

    // MARK: - Expanded Persistent Glass Rail (224pt)

    private var expandedRailBody: some View {
        VStack(spacing: 0) {
            Capsule()
                .fill(Color.primary.opacity(0.20))
                .frame(width: 32, height: 3.5)
                .padding(.top, 7)
                .padding(.bottom, 2)
                .frame(maxWidth: .infinity)
                .background { dragHandle }

            HStack(spacing: 9) {
                HStack(spacing: 9) {
                    brandBadge(size: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("AI 卡包")
                            .font(.system(size: 13.5, weight: .semibold))
                            .lineLimit(1)
                        Text("\(store.config.cards.count) 张卡片")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                }
                .overlay { dragHandle }
                ChromeTool(symbol: "eye.slash", name: "隐藏整个卡包工作台（\(modifierPrefix)H）", size: 26) {
                    controller.toggleVisibility()
                }
                ChromeTool(symbol: "sidebar.left", name: "收起为常驻图标栏", size: 26) {
                    store.config.collapsed = true
                }
            }
            .padding(.horizontal, 13)
            .padding(.top, 4)
            .padding(.bottom, 8)
            .background { dragHandle }
            .help("按住拖动卡包（支持跨屏或拖到对侧），双击切换铺满全屏")

            HStack(spacing: 6) {
                groupPicker(compact: false)
                Spacer(minLength: 2)
                ChromeTool(symbol: "magnifyingglass", name: "极速换卡（\(modifierPrefix)空格）", size: 26) {
                    controller.showSwitcher()
                }
                ChromeTool(
                    symbol: controller.showRunningOnly ? "bolt.circle.fill" : "bolt.circle",
                    name: controller.showRunningOnly ? "显示全部卡片" : "仅看运行中的卡片",
                    selected: controller.showRunningOnly,
                    size: 26
                ) {
                    controller.showRunningOnly.toggle()
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)

            hairlineDivider.padding(.horizontal, 12)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 0) {
                    LiquidGlassCardTrack(
                        controller: controller,
                        store: store,
                        cards: displayedCards,
                        horizontal: false,
                        compact: false,
                        tight: false,
                        spacing: 4,
                        accent: activeAccent,
                        forceDark: forceDark
                    )
                    if displayedCards.isEmpty {
                        if controller.showRunningOnly {
                            VStack(spacing: 8) {
                                Text("当前没有运行中的卡片")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Button("显示全部卡片") { controller.showRunningOnly = false }
                                    .buttonStyle(.link)
                            }
                            .padding(.vertical, 20)
                        } else {
                            Button("添加第一张卡片") { controller.edit() }
                                .buttonStyle(.link)
                                .padding(.vertical, 18)
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(ScrollbarHider())
            }
            .scrollIndicators(.never)

            if let rightCard = controller.right {
                HStack(spacing: 6) {
                    Image(systemName: "rectangle.split.2x1")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(DeckChrome.accent)
                    Text("分屏 · \(rightCard.name)")
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button {
                        controller.toggleSplit()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "xmark")
                                .font(.system(size: 9.5, weight: .bold))
                            Text("关闭")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .foregroundStyle(DeckChrome.accent)
                        .padding(.horizontal, 7)
                        .frame(height: 20)
                        .background(DeckChrome.accent.opacity(0.16), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("关闭分屏，恢复单卡视图")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(DeckChrome.accent.opacity(0.08))
            }

            if let info = controller.notice ?? store.errorMessage ??
                controller.shown.compactMap({ $0.kind == .desktopApp ? controller.desktop.detail($0) : nil }).first {
                Text(info)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(DeckChrome.subtleFill)
            }

            hairlineDivider.padding(.horizontal, 12)

            // Streamlined single-row bottom bar
            HStack(spacing: 5) {
                Button { controller.edit() } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "plus")
                            .font(.system(size: 12, weight: .semibold))
                        Text("添加")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 30)
                    .background(DeckChrome.subtleFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                .buttonStyle(ChromeButtonStyle(selected: controller.workspacePage == "添加卡片", cornerRadius: 9))

                quickLayoutMenu(size: 30)

                ChromeTool(symbol: "gearshape", name: "偏好设置", selected: controller.workspacePage == "偏好设置", size: 30) {
                    controller.settings()
                }

                ChromeTool(symbol: "power", name: "关闭全部打开的应用并退出 AI 卡包（⌘Q）", destructive: true, size: 30) {
                    controller.requestQuit()
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
        }
    }

    // MARK: - Top Floating Rail

    private var topRailBody: some View {
        HStack(spacing: 8) {
            brandBadge(size: 32).overlay { dragHandle }.help("拖动调整卡槽栏位置")
            groupPicker(compact: true)
            Rectangle().fill(DeckChrome.hairline).frame(width: 1, height: 22)
            ScrollView(.horizontal, showsIndicators: false) {
                LiquidGlassCardTrack(
                    controller: controller,
                    store: store,
                    cards: displayedCards,
                    horizontal: true,
                    compact: true,
                    tight: false,
                    spacing: 6,
                    accent: activeAccent,
                    forceDark: forceDark
                )
                .padding(.vertical, 4)
                .background(ScrollbarHider())
            }
            .scrollIndicators(.never)
            if controller.right != nil {
                ChromeTool(symbol: "rectangle.split.2x1", name: "关闭分屏（恢复单卡）", selected: true, size: 30) { controller.toggleSplit() }
            }
            ChromeTool(symbol: "magnifyingglass", name: "极速换卡（\(modifierPrefix)空格）", size: 30) { controller.showSwitcher() }
            quickLayoutMenu(size: 30)
            ChromeTool(symbol: "gearshape", name: "偏好设置", selected: controller.workspacePage == "偏好设置", size: 30) { controller.settings() }
            ChromeTool(symbol: "eye.slash", name: "隐藏整个卡包工作台（\(modifierPrefix)H）", size: 30) { controller.toggleVisibility() }
            ChromeTool(symbol: "power", name: "关闭全部打开的应用并退出 AI 卡包（⌘Q）", destructive: true, size: 30) { controller.requestQuit() }
        }
        .padding(.horizontal, 12)
    }

    // MARK: - Shared Controls

    private func brandBadge(size: CGFloat) -> some View {
        Group {
            if let icon = DeckChrome.appIcon {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: size, height: size)
            } else {
                Image(systemName: "square.stack.3d.up.fill")
                    .font(.system(size: size * 0.55, weight: .semibold))
                    .foregroundStyle(DeckChrome.accent)
                    .frame(width: size, height: size)
            }
        }
    }

    private var dragHandle: some View {
        NativeHandle(begin: controller.beginDrag, drag: controller.translate, end: controller.finishDrag, doubleClick: controller.toggleZoomFill)
            .accessibilityHidden(true)
    }

    private var hairlineDivider: some View {
        Rectangle().fill(DeckChrome.hairline).frame(height: 0.75)
    }

    private func groupPicker(compact: Bool) -> some View {
        Menu {
            Button("全部卡片") { store.config.selectedGroup = nil }
            ForEach(store.config.groups, id: \.self) { group in
                Button(group) { store.config.selectedGroup = group }
            }
            Divider()
            Button("管理卡组…") { controller.settings() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "square.stack")
                    .font(.system(size: 11.5, weight: .medium))
                if !compact {
                    Text(store.config.selectedGroup ?? "全部卡片")
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, compact ? 7 : 9)
            .frame(height: 26)
            .background(DeckChrome.subtleFill, in: Capsule())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize(horizontal: true, vertical: true)
        .help("切换卡组")
    }

    private func quickLayoutMenu(size: CGFloat = 28) -> some View {
        let bgCount = controller.backgroundRunningDesktopCount
        return Menu {
            Button {
                controller.switchPrevious()
            } label: {
                if let previous = controller.previousCard {
                    Label("切回「\(previous.name)」  \(modifierPrefix)←", systemImage: "arrow.uturn.backward")
                } else {
                    Label("切回上一张卡  \(modifierPrefix)←", systemImage: "arrow.uturn.backward")
                }
            }.disabled(controller.previousCard == nil)

            Button {
                controller.toggleSplit()
            } label: {
                Label(controller.right == nil ? "双卡分屏" : "退出分屏", systemImage: "rectangle.split.2x1")
            }

            if let target = controller.detachmentCard {
                let detached = controller.status(target) == .poppedOut
                Button {
                    controller.toggleDetached()
                } label: {
                    Label((detached ? "收回卡包" : "弹出独立") + " · " + target.name,
                          systemImage: detached ? "arrow.down.left.square" : "arrow.up.forward.square")
                }
            }

            Button {
                controller.redock()
            } label: {
                Label("归位当前窗口", systemImage: "scope")
            }

            Divider()

            Button {
                controller.draft()
            } label: {
                Label("提示词片段库", systemImage: "square.and.pencil")
            }

            Button {
                controller.edit()
            } label: {
                Label("添加卡片", systemImage: "plus")
            }

            Button {
                controller.sleepBackground()
            } label: {
                Label(bgCount > 0 ? "关闭 \(bgCount) 个后台应用（精简程序坞）" : "清理后台托管应用", systemImage: "moon.zzz")
            }
            .disabled(bgCount == 0)

            Divider()

            Menu("停靠位置") {
                ForEach(RailPosition.allCases) { pos in
                    Button { store.config.railPosition = pos } label: {
                        if store.config.railPosition == pos { Label(pos.title, systemImage: "checkmark") }
                        else { Text(pos.title) }
                    }
                }
            }
            Menu("浮岛形态") {
                ForEach(RailHeightMode.allCases) { mode in
                    Button { store.config.railHeightMode = mode } label: {
                        if store.config.railHeightMode == mode { Label(mode.title, systemImage: "checkmark") }
                        else { Text(mode.title) }
                    }
                }
            }
            Menu("玻璃质感") {
                ForEach(GlassStyle.allCases) { style in
                    Button { store.config.glassStyle = style } label: {
                        if store.config.glassStyle == style { Label(style.title, systemImage: "checkmark") }
                        else { Text(style.title) }
                    }
                }
            }
            Menu("主舞台比例") {
                ForEach(StagePreset.allCases) { preset in
                    Button { store.config.preset = preset; controller.preset(preset) } label: {
                        if store.config.preset == preset { Label(preset.title, systemImage: "checkmark") }
                        else { Text(preset.title) }
                    }
                }
            }
            Button(store.config.pinned ? "取消常驻悬浮" : "开启常驻悬浮") { store.config.pinned.toggle() }
            if controller.right != nil {
                Button("分屏等宽") { controller.equalizeSplit() }
            }

            Divider()

            Button("隐藏卡包（\(modifierPrefix)H）") { controller.toggleVisibility() }
            Button("关闭全部应用并退出 AI 卡包…") { controller.requestQuit() }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: min(14, size * 0.48), weight: .medium))
                .frame(width: size, height: size)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("更多工作台工具、后台清理与外观")
    }

}

private struct CardFramePreferenceKey: PreferenceKey {
    static var defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

/// 1:1 iOS 26 WeChat bottom-bar style Liquid Glass card track + iPhone Home Screen long-press icon reordering:
/// - Clean solid rail base matched to the active app's real sidebar color
/// - Locked-120fps ProMotion Metal GPU Liquid Glass water droplet driven directly via `CADisplayLink` + local mouse monitor
/// - Long-press 0.30s on any icon to lift it with haptic feedback, subtle iPhone-style jiggle on sibling icons,
///   real-time spring-animated slot displacement across vertical/expanded/top-bar layouts, and edge auto-scroll!
private struct LiquidGlassCardTrack: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var controller: DeckController
    @ObservedObject var store: ConfigStore
    let cards: [CardItem]
    let horizontal: Bool
    let compact: Bool
    let tight: Bool
    let spacing: CGFloat
    let accent: Color
    let forceDark: Bool

    @State private var cardFrames: [UUID: CGRect] = [:]
    @State private var hoveredCardID: UUID?

    // iPhone-style long-press reorder state
    @State private var draggingID: UUID?
    @State private var liveCards: [CardItem] = []
    @State private var fixedSlotCenters: [CGPoint] = []
    @State private var dragPointer: CGPoint = .zero
    @State private var dragGrabOffset: CGSize = .zero
    @State private var jiggleActive = false

    private var activeID: UUID? { controller.left?.id }
    private var isDarkLook: Bool { forceDark || (controller.activeRailTheme.forcedDark ?? controller.systemIsDark) }
    private var renderedCards: [CardItem] { draggingID != nil ? liveCards : cards }

    /// Only changes when the underlying static icon artwork or rail backdrop actually changes (NOT on mere active-card switch!),
    /// completely eliminating main-thread `cacheDisplay` stalls during rapid icon switching.
    private var contentRevision: Int {
        var h = Hasher()
        h.combine(controller.sampledThemeRevision)
        h.combine(cards.map(\.id))
        h.combine(controller.right?.id)
        h.combine(store.config.glassStyle)
        h.combine(store.config.adaptRailThemeToActiveApp)
        h.combine(isDarkLook)
        for item in cards {
            h.combine(controller.isBusy(item))
            h.combine(controller.isCompleted(item))
            h.combine(controller.status(item) != .idle)
        }
        return h.finalize()
    }
    private var showSectionHeaders: Bool {
        guard !compact && !horizontal && draggingID == nil else { return false }
        let sections = cards.indices.compactMap { i in i == 0 || cards[i - 1].kind != cards[i].kind ? cards[i].kind : nil }
        return sections.count == Set(sections).count
    }

    private var lensSlots: [LiquidLensSlot] {
        renderedCards.compactMap { item in
            guard let rect = cardFrames[item.id] else { return nil }
            return LiquidLensSlot(id: item.id, frame: rect)
        }
    }

    var body: some View {
        let contentStack = Group {
            if horizontal {
                HStack(spacing: spacing) { cardRows }
            } else {
                VStack(spacing: spacing) { cardRows }
            }
        }
        .padding(.vertical, compact ? 4 : 2)
        .padding(.horizontal, compact ? 3 : 2)
        .padding(.horizontal, compact ? 5 : 2)
        .padding(.vertical, compact ? 4 : 2)

        contentStack
            .coordinateSpace(name: "cardTrackSpace")
            .onPreferenceChange(CardFramePreferenceKey.self) { frames in
                cardFrames = frames
            }
            // Genuine 1:1 120Hz ProMotion Metal GPU Liquid Glass water droplet + 0.30s long-press reorder trigger
            .overlay {
                if !lensSlots.isEmpty {
                    MetalLiquidDropletOverlay(
                        slots: lensSlots,
                        activeID: activeID,
                        horizontal: horizontal,
                        compact: compact,
                        isDark: isDarkLook,
                        contentRevision: contentRevision,
                        isReorderingExternally: draggingID != nil,
                        onPressBegan: { controller.hoverHUD.hideImmediately() },
                        onReorderBegan: { id, origin in beginReorder(cardID: id, pointer: origin) },
                        onReorderChanged: { id, pointer in updateReorder(cardID: id, pointer: pointer) },
                        onReorderEnded: { id in endReorder(cardID: id) }
                    ) { targetID, split in
                        if let target = cards.first(where: { $0.id == targetID }) {
                            controller.select(target, split: split)
                        }
                    }
                    .allowsHitTesting(false)
                }
            }
    }

    private func beginReorder(cardID: UUID, pointer: CGPoint) {
        controller.hoverHUD.hideImmediately()
        hoveredCardID = nil
        liveCards = cards
        fixedSlotCenters = cards.map { item in
            if let f = cardFrames[item.id] {
                return CGPoint(x: f.midX, y: f.midY)
            }
            return pointer
        }
        if let f = cardFrames[cardID] {
            dragGrabOffset = CGSize(width: pointer.x - f.midX, height: pointer.y - f.midY)
        } else {
            dragGrabOffset = .zero
        }
        dragPointer = pointer
        jiggleActive = false
        withAnimation(.spring(response: 0.24, dampingFraction: 0.74)) {
            draggingID = cardID
        }
        DispatchQueue.main.async {
            guard draggingID == cardID else { return }
            jiggleActive = true
        }
    }

    private func updateReorder(cardID: UUID, pointer: CGPoint) {
        guard draggingID == cardID,
              let currentIndex = liveCards.firstIndex(where: { $0.id == cardID }),
              fixedSlotCenters.count == liveCards.count else { return }

        dragPointer = pointer
        let liftedCenter = CGPoint(x: pointer.x - dragGrabOffset.width, y: pointer.y - dragGrabOffset.height)

        // Determine target slot using the static slot center grid with a 4pt hysteresis guard so swaps never jitter.
        let axisValue = horizontal ? liftedCenter.x : liftedCenter.y
        var targetIndex = currentIndex
        var bestDist = abs((horizontal ? fixedSlotCenters[currentIndex].x : fixedSlotCenters[currentIndex].y) - axisValue)
        for idx in fixedSlotCenters.indices where idx != currentIndex {
            let slotAxis = horizontal ? fixedSlotCenters[idx].x : fixedSlotCenters[idx].y
            let d = abs(slotAxis - axisValue)
            if d + 4.0 < bestDist {
                bestDist = d
                targetIndex = idx
            }
        }

        if targetIndex != currentIndex {
            withAnimation(.spring(response: 0.26, dampingFraction: 0.80)) {
                let moved = liveCards.remove(at: currentIndex)
                liveCards.insert(moved, at: targetIndex)
            }
            NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
        }
    }

    private func endReorder(cardID: UUID) {
        guard draggingID == cardID else { return }
        let finalOrder = liveCards.map(\.id)
        jiggleActive = false
        withAnimation(.spring(response: 0.26, dampingFraction: 0.78)) {
            draggingID = nil
        }
        fixedSlotCenters = []
        dragGrabOffset = .zero
        store.applyVisibleOrder(finalOrder)
    }

    private func dragOffset(for itemID: UUID, index: Int) -> CGSize {
        guard draggingID == itemID, fixedSlotCenters.indices.contains(index) else { return .zero }
        let slotCenter = fixedSlotCenters[index]
        let dx = (dragPointer.x - dragGrabOffset.width) - slotCenter.x
        let dy = (dragPointer.y - dragGrabOffset.height) - slotCenter.y
        // Full 1:1 freedom along the track axis, gentle damped lateral float off-axis (tactile iPhone spring feel).
        if horizontal {
            return CGSize(width: dx, height: dy * 0.24)
        } else {
            return CGSize(width: dx * 0.24, height: dy)
        }
    }

    @ViewBuilder
    private var cardRows: some View {
        ForEach(Array(renderedCards.enumerated()), id: \.element.id) { index, item in
            let isDragged = (draggingID == item.id)
            let isSiblingReordering = (draggingID != nil && !isDragged)
            let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            let jiggleDegrees: Double = {
                guard isSiblingReordering && !reduceMotion else { return 0 }
                let amplitude = compact ? 2.2 : 0.65
                let sign: Double = (index % 2 == 0) ? 1.0 : -1.0
                return jiggleActive ? (amplitude * sign) : (-amplitude * sign)
            }()

            if showSectionHeaders && (index == 0 || renderedCards[index - 1].kind != item.kind) {
                Text(item.kind.title)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary.opacity(0.85))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 8)
                    .padding(.top, index == 0 ? 2 : 10)
                    .padding(.bottom, 3)
            }
            CardRow(
                controller: controller,
                store: store,
                item: item,
                number: index + 1,
                totalCount: renderedCards.count,
                compact: compact,
                tight: tight,
                accent: accent,
                suppressHover: draggingID != nil,
                hoveredCardID: $hoveredCardID
            )
            .frame(width: horizontal ? 46 : nil)
            .background {
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: CardFramePreferenceKey.self,
                        value: [item.id: proxy.frame(in: .named("cardTrackSpace"))]
                    )
                }
            }
            .scaleEffect(isDragged ? (compact ? 1.15 : 1.03) : (isSiblingReordering ? 0.96 : 1.0))
            .shadow(
                color: isDragged ? Color.black.opacity(isDarkLook ? 0.45 : 0.22) : .clear,
                radius: isDragged ? 10 : 0,
                x: 0,
                y: isDragged ? 5 : 0
            )
            .animation(.spring(response: 0.24, dampingFraction: 0.76), value: draggingID)
            .rotationEffect(.degrees(jiggleDegrees))
            .animation(
                (isSiblingReordering && jiggleActive)
                    ? .easeInOut(duration: 0.135).repeatForever(autoreverses: true)
                    : .easeOut(duration: 0.18),
                value: jiggleActive
            )
            .offset(dragOffset(for: item.id, index: index))
            .zIndex(isDragged ? 100 : 0)
        }
    }
}

private struct CardRow: View {
    @ObservedObject var controller: DeckController
    @ObservedObject var store: ConfigStore
    let item: CardItem
    let number: Int
    let totalCount: Int
    let compact: Bool
    var tight: Bool = false
    var accent: Color = DeckChrome.accent
    var suppressHover: Bool = false
    @Binding var hoveredCardID: UUID?

    private static let busyAmber = Color(red: 1.0, green: 0.58, blue: 0.12)
    private static let doneGreen = Color(red: 0.18, green: 0.78, blue: 0.48)

    private var state: CardStatus { controller.status(item) }
    private var busy: Bool { controller.isBusy(item) }
    private var completed: Bool { controller.isCompleted(item) }
    private var isPrimaryActive: Bool { controller.left?.id == item.id }
    private var isSecondaryActive: Bool { controller.right?.id == item.id }
    private var active: Bool { isPrimaryActive || isSecondaryActive }
    private var hovered: Bool { hoveredCardID == item.id }

    private var subtleTrayBacking: Color {
        if isPrimaryActive { return .clear } // Liquid Glass sliding droplet renders cleanly over active card
        if isSecondaryActive { return accent.opacity(0.14) }
        if hovered { return DeckChrome.subtleFill }
        return .clear
    }

    var body: some View {
        rowContent
            .padding(.horizontal, compact ? 0 : 10)
            .frame(maxWidth: .infinity)
            .frame(height: compact ? (tight ? 42 : 46) : 42)
            .background(subtleTrayBacking, in: RoundedRectangle(cornerRadius: compact ? 14 : 12, style: .continuous))
            .overlay(alignment: .leading) {
                if active && !compact {
                    Capsule()
                        .fill(busy ? Self.busyAmber : (completed ? Self.doneGreen : accent))
                        .frame(width: 3, height: 18)
                        .padding(.leading, 2)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: compact ? 14 : 12, style: .continuous))
            .animation(.easeOut(duration: 0.16), value: hovered)
            .animation(.easeInOut(duration: 0.25), value: busy)
            .animation(.easeInOut(duration: 0.25), value: completed)
            .onHover { isHovered in
                guard !suppressHover else {
                    if hoveredCardID == item.id { hoveredCardID = nil }
                    return
                }
                if isHovered {
                    hoveredCardID = item.id
                    if item.kind == .desktopApp && state != .idle {
                        controller.desktop.refreshWindowChoicesAsync(for: item)
                    }
                    let barFrame = controller.windows.bar.frame
                    let rowH: CGFloat = compact ? (tight ? 42 : 46) : 42
                    let anchorScreen = HoverTaskHUD.anchorScreenRect(
                        barFrame: barFrame,
                        railPosition: store.config.railPosition,
                        pointer: NSEvent.mouseLocation,
                        itemExtent: rowH
                    )
                    controller.hoverCardEntered(item.id, anchorScreenRect: anchorScreen)
                } else {
                    if hoveredCardID == item.id { hoveredCardID = nil }
                    controller.hoverCardExited(item.id)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(item.name + "，" + (busy ? "任务执行中" : (completed ? "任务已完成" : state.caption)))
            .accessibilityAction { controller.select(item) }
            .contextMenu { menuItems }
    }

    private var tooltipText: String {
        if let detail = controller.desktop.detail(item) { return detail }
        let shortcut = number <= 9 ? "（快捷键 \(number)）" : ""
        let statusLabel = busy ? "任务执行中…" : state.caption
        return "\(item.name)\(shortcut) · \(statusLabel)"
    }

    private var rowContent: some View {
        HStack(spacing: 9) {
            if compact {
                ZStack(alignment: .bottomTrailing) {
                    CardGlyph(item: item, size: tight ? 31 : 33, isBusy: busy, justCompleted: completed)
                    if state == .poppedOut {
                        Image(systemName: "arrow.up.forward.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.white, accent)
                            .offset(x: 3, y: 2)
                    } else if busy {
                        CAPulsingDot(
                            color: NSColor(srgbRed: 1.0, green: 0.58, blue: 0.12, alpha: 1),
                            borderColor: NSColor.black.withAlphaComponent(0.40),
                            borderWidth: 1,
                            pulsing: true
                        )
                        .frame(width: 8, height: 8)
                        .offset(x: 2.5, y: 2.5)
                    } else if completed {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.white, Self.doneGreen)
                            .offset(x: 3, y: 2.5)
                    } else if state != .idle {
                        CAPulsingDot(
                            color: NSColor(state.tint),
                            borderColor: NSColor.black.withAlphaComponent(0.35),
                            borderWidth: 1,
                            pulsing: state == .launching
                        )
                        .frame(width: 7, height: 7)
                        .offset(x: 2, y: 2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .center)
            } else {
                CardGlyph(item: item, size: 30, isBusy: busy, justCompleted: completed)
                Text(item.name)
                    .font(.system(size: 12.5, weight: (active || busy) ? .semibold : .regular))
                    .foregroundStyle(busy ? Self.busyAmber : .primary)
                    .lineLimit(1)
                Spacer(minLength: 2)
                if state == .poppedOut {
                    Button { controller.reclaim(item) } label: {
                        Label(hovered ? "收回" : "独立", systemImage: hovered ? "arrow.down.left" : "arrow.up.forward")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(accent)
                            .padding(.horizontal, 6)
                            .frame(height: 18)
                            .background(accent.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("收回卡包")
                } else if hovered {
                    HStack(spacing: 5) {
                        Button { controller.select(item, split: true) } label: {
                            Image(systemName: "rectangle.righthalf.inset.filled")
                                .font(.system(size: 11))
                        }
                        .buttonStyle(.plain)
                        .help("加入右侧分屏")
                        if state != .idle {
                            Button { controller.quitCard(item) } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 12))
                                    .foregroundStyle(Color(red: 1.0, green: 0.27, blue: 0.23).opacity(0.85))
                            }
                            .buttonStyle(.plain)
                            .help("关闭「\(item.name)」并从程序坞移出")
                        }
                    }
                    .foregroundStyle(.secondary)
                } else if busy {
                    HStack(spacing: 4) {
                        CAPulsingDot(color: NSColor(srgbRed: 1.0, green: 0.58, blue: 0.12, alpha: 1), pulsing: true)
                            .frame(width: 6, height: 6)
                        Text("执行中")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(Self.busyAmber)
                    }
                    .padding(.horizontal, 6)
                    .frame(height: 18)
                    .background(Self.busyAmber.opacity(0.16), in: Capsule())
                } else {
                    if number <= 9 {
                        Text(String(number))
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary.opacity(0.75))
                            .frame(width: 16, height: 16)
                            .background(DeckChrome.subtleFill, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    }
                    if state != .idle {
                        CAPulsingDot(color: NSColor(state.tint), pulsing: state == .launching)
                            .frame(width: 6.5, height: 6.5)
                    }
                }
            }
        }
    }

    @ViewBuilder private var menuItems: some View {
        Button("切换到此卡") { controller.select(item) }
        if controller.right?.id == item.id {
            Button("关闭分屏（移出右侧）") { controller.toggleSplit() }
        } else {
            Button("加入右侧分屏") { controller.select(item, split: true) }
            if controller.right != nil {
                Button("关闭分屏") { controller.toggleSplit() }
            }
        }
        if item.kind == .desktopApp {
            let winChoices = controller.desktop.cachedWindows(for: item)
            if winChoices.count >= 2 {
                Menu("选择托管窗口（\(winChoices.count)）") {
                    ForEach(winChoices) { choice in
                        Button {
                            controller.selectAppWindow(item, choiceID: choice.id)
                        } label: {
                            if choice.isSelected { Label(choice.title, systemImage: "checkmark") }
                            else { Text(choice.title) }
                        }
                    }
                }
            }
            if state == .poppedOut { Button("收回卡包") { controller.reclaim(item) } }
            else { Button("弹出为独立窗口") { controller.pop(item) } }
        }
        Button(item.kind == .desktopApp ? "退出应用，释放内存" : "关闭此会话") { controller.quitCard(item) }
        Divider()
        if number > 1 {
            Button("上移一位") { store.moveBy(item.id, delta: -1) }
        }
        if number < totalCount {
            Button("下移一位") { store.moveBy(item.id, delta: 1) }
        }
        Button("编辑卡片…") { controller.edit(item) }
        Button("移除卡片…", action: remove)
    }

    private func remove() {
        let alert = NSAlert()
        alert.messageText = "移除「" + item.name + "」？"
        if item.kind == .webApp {
            alert.informativeText = "可选择同时清除此网页卡片独立的登录态与缓存数据，或仅移除卡片。"
            alert.addButton(withTitle: "移除并清除网站数据")
            alert.addButton(withTitle: "仅移除卡片")
            alert.addButton(withTitle: "取消")
            let response = alert.runModal()
            if response == .alertFirstButtonReturn {
                controller.removeCard(item, clearWebData: true)
            } else if response == .alertSecondButtonReturn {
                controller.removeCard(item, clearWebData: false)
            }
        } else {
            alert.informativeText = item.kind == .desktopApp ? "本机安装的软件会保留。" : "当前卡片会话将关闭。"
            alert.addButton(withTitle: "取消")
            alert.addButton(withTitle: "移除")
            if alert.runModal() == .alertSecondButtonReturn {
                controller.removeCard(item, clearWebData: false)
            }
        }
    }
}

/// Sleek 120Hz WindowServer GPU-composited lightning pill with diagonal shimmer sweep (0.0% Main Thread CPU!).
private struct LiveTaskPill: View {
    let count: Int
    let taskName: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 8.5, weight: .bold))
                Text("\(count)")
                    .font(.system(size: 9.5, weight: .bold, design: .rounded).monospacedDigit())
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .frame(height: 18)
            .background {
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 1.0, green: 0.60, blue: 0.14),
                                Color(red: 0.98, green: 0.45, blue: 0.12)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay {
                        CAShimmerSweep(duration: 2.0)
                            .clipShape(Capsule())
                    }
            }
            .shadow(color: Color(red: 1.0, green: 0.50, blue: 0.10).opacity(hovering ? 0.45 : 0.28), radius: hovering ? 5 : 3, y: 1)
            .scaleEffect(hovering ? 1.06 : 1.0)
            .animation(.spring(response: 0.24, dampingFraction: 0.74), value: hovering)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("「\(taskName)」正在执行任务，点击直达")
    }
}

/// Liquid Glass stage cover shown when idle, launching, popped out, or awaiting Accessibility trust.
struct StageCover: View {
    @ObservedObject var controller: DeckController
    @ObservedObject var store: ConfigStore
    let itemID: UUID?

    var body: some View {
        ZStack {
            GlassContentBacking(style: store.config.glassStyle, forReadingSurface: true, theme: controller.activeRailTheme)
            GeometryReader { proxy in
                let width = max(0, proxy.size.width)
                let inset: CGFloat = width >= 740 ? 44 : width >= 420 ? 24 : 14
                let available = min(780, max(1, width - inset * 2))
                let item = controller.card(itemID)
                let permission = !controller.trusted && (item == nil || item?.kind == .desktopApp)
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: available < 320 ? 16 : 26) {
                        if permission {
                            permissionPanel(item, compact: available < 360)
                            launchCards(embeddedOnly: true, width: available)
                        } else if let item {
                            desktopCover(item, compact: available < 360)
                        } else {
                            launchCards(embeddedOnly: false, width: available)
                        }
                    }
                    .frame(width: available, alignment: .leading)
                    .frame(maxWidth: .infinity, minHeight: max(0, proxy.size.height - inset * 2), alignment: .center)
                    .padding(.vertical, inset)
                    .background(ScrollbarHider())
                }
                .scrollIndicators(.never)
                .frame(width: width, height: proxy.size.height)
            }
        }
    }

    private func permissionPanel(_ item: CardItem?, compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: compact ? 10 : 14) {
            HStack(spacing: 12) {
                Image(systemName: "macwindow.on.rectangle")
                    .font(.system(size: compact ? 18 : 22, weight: .medium))
                    .foregroundStyle(DeckChrome.accent)
                    .frame(width: compact ? 38 : 46, height: compact ? 38 : 46)
                    .background(DeckChrome.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text("开启辅助功能以托管桌面端")
                        .font(.system(size: compact ? 16 : 20, weight: .semibold))
                    Text("授权后，点击左侧液态玻璃卡槽栏中的任意桌面应用即可在右侧舞台瞬间切换。")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { permissionActions(item) }
                VStack(alignment: .leading, spacing: 8) { permissionActions(item) }
            }
        }
        .padding(compact ? 16 : 22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DeckChrome.cardSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(DeckChrome.hairline, lineWidth: 0.75)
        }
    }

    @ViewBuilder private func permissionActions(_ item: CardItem?) -> some View {
        Button("打开辅助功能设置") { controller.openPermission() }
            .buttonStyle(.borderedProminent)
            .tint(DeckChrome.accent)
        if let item {
            Button("独立打开 " + item.name) { controller.pop(item) }
                .lineLimit(1)
                .buttonStyle(.bordered)
        }
    }

    @ViewBuilder private func launchCards(embeddedOnly: Bool, width: CGFloat) -> some View {
        let available = controller.store.config.cards.filter { !embeddedOnly || $0.kind != .desktopApp }
        let count = min(8, available.count)
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 6) {
                Text(embeddedOnly ? "可直接使用的终端与网页卡" : (available.isEmpty ? "添加第一张卡片" : "从卡包开始"))
                    .font(.system(size: width < 360 ? 16 : 19, weight: .semibold))
                Spacer(minLength: 4)
                if available.count > count, width > 215 {
                    Button("查看全部") { controller.showSwitcher() }
                        .buttonStyle(.link)
                        .tint(DeckChrome.accent)
                }
            }
            if available.isEmpty {
                Text(embeddedOnly ? "添加终端或网页卡，即可直接在这里使用。" : "点击左侧 + 添加本机 AI 应用、CLI 终端或网页。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Button("添加卡片") { controller.edit() }
                    .buttonStyle(.borderedProminent)
                    .tint(DeckChrome.accent)
            } else {
                let cols = width >= 620 && count > 4 ? 3 : width >= 400 ? 2 : 1
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 11), count: cols),
                          alignment: .leading, spacing: 11) {
                    ForEach(available.prefix(count)) { card in
                        Button { controller.select(card) } label: {
                            HStack(spacing: 12) {
                                CardGlyph(item: card, size: 34)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(card.name)
                                        .font(.system(size: 13.5, weight: .medium))
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                    Text(card.kind.title)
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                }
                                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                                if width >= 250 {
                                    Image(systemName: "arrow.up.forward")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .padding(.horizontal, 14)
                            .frame(minHeight: 62)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                        }
                        .buttonStyle(LaunchTileStyle())
                        .accessibilityLabel("打开" + card.name)
                        .help("打开" + card.name)
                    }
                }
            }
        }
    }

    private func desktopCover(_ item: CardItem, compact: Bool) -> some View {
        let state = controller.status(item)
        return VStack(spacing: 16) {
            CardGlyph(item: item, size: compact ? 52 : 68)
            Text(item.name)
                .font(.system(size: compact ? 18 : 23, weight: .semibold))
                .multilineTextAlignment(.center)
            if state == .launching { ProgressView().controlSize(.small) }
            Text(controller.desktop.detail(item) ?? (state == .launching ? "正在等待应用主窗口…" :
                    state == .poppedOut ? "此应用正以独立窗口运行。" :
                    item.kind == .desktopApp ? "准备就绪，打开后将对齐右侧主舞台。" : "当前会话已关闭。"))
                .font(.callout)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { coverActions(item, state: state) }
                VStack(spacing: 8) { coverActions(item, state: state) }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private func coverActions(_ item: CardItem, state: CardStatus) -> some View {
        Button(state == .poppedOut ? "收回卡包" : item.kind == .desktopApp ? "打开并归位" : "重新打开") {
            if state == .poppedOut { controller.reclaim(item) } else { controller.select(item) }
        }
        .buttonStyle(.borderedProminent)
        .tint(DeckChrome.accent)
        .disabled(state == .launching)
        if item.kind == .desktopApp && state != .poppedOut {
            Button("独立打开") { controller.pop(item) }.buttonStyle(.bordered)
        }
    }
}

private struct LaunchTileStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Tile(configuration: configuration) }
    private struct Tile: View {
        let configuration: ButtonStyle.Configuration
        @State private var hover = false
        var body: some View {
            configuration.label
                .background(DeckChrome.cardSurface, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(Color.primary.opacity(configuration.isPressed ? 0.08 : hover ? 0.04 : 0))
                        .overlay {
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .strokeBorder(hover ? DeckChrome.accent.opacity(0.45) : DeckChrome.hairline, lineWidth: 0.75)
                        }
                        .allowsHitTesting(false)
                }
                .animation(.easeOut(duration: 0.12), value: hover)
                .onHover { hover = $0 }
        }
    }
}

/// Multi-snippet Prompt Library + Scratchpad with auto-focus, pin, search, and one-click copy & switch.
struct DraftView: View {
    @ObservedObject var controller: DeckController
    @ObservedObject var store: ConfigStore
    @State private var selectedID: UUID?
    @FocusState private var editorFocused: Bool

    private var sortedSnippets: [PromptSnippet] {
        store.config.snippets.sorted {
            if $0.pinned != $1.pinned { return $0.pinned }
            return $0.updatedAt > $1.updatedAt
        }
    }

    private var activeIndex: Int? {
        guard let selectedID else { return store.config.snippets.indices.first }
        return store.config.snippets.firstIndex(where: { $0.id == selectedID }) ?? store.config.snippets.indices.first
    }

    private var activeSnippet: PromptSnippet? {
        activeIndex.map { store.config.snippets[$0] }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button { controller.closeUtility() } label: {
                    Image(systemName: "chevron.backward")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(ChromeButtonStyle(cornerRadius: 8))
                .help("返回工作台")

                Image(systemName: "square.and.pencil")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(DeckChrome.accent)
                Text("提示词片段库")
                    .font(.title3.weight(.semibold))
                Spacer()
                Button { addSnippet() } label: {
                    Label("新建片段", systemImage: "plus")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.bordered)
                Button("完成") { controller.closeUtility() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 15)

            Rectangle().fill(DeckChrome.hairline).frame(height: 0.75)

            GeometryReader { proxy in
                let wide = proxy.size.width >= 600
                if wide {
                    HStack(spacing: 0) {
                        snippetList
                            .frame(width: 210)
                        Rectangle().fill(DeckChrome.hairline).frame(width: 0.75)
                        snippetEditor
                    }
                } else {
                    snippetEditor
                }
            }
        }
        .onAppear {
            ensureAtLeastOne()
            selectedID = sortedSnippets.first?.id
            DispatchQueue.main.async { editorFocused = true }
        }
    }

    private var snippetList: some View {
        ScrollView {
            LazyVStack(spacing: 4) {
                ForEach(sortedSnippets) { snippet in
                    let isSelected = snippet.id == activeSnippet?.id
                    HStack(spacing: 6) {
                        if snippet.pinned {
                            Image(systemName: "pin.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(DeckChrome.accent)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(snippet.title.isEmpty ? "未命名片段" : snippet.title)
                                .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                                .lineLimit(1)
                            Text(snippet.content.isEmpty ? "空白草稿" : snippet.content)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 2)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(isSelected ? DeckChrome.activeFill : Color.clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .contentShape(Rectangle())
                    .onTapGesture { selectedID = snippet.id }
                    .contextMenu {
                        Button(snippet.pinned ? "取消置顶" : "置顶片段") { togglePin(snippet.id) }
                        if store.config.snippets.count > 1 {
                            Button("删除片段", role: .destructive) { deleteSnippet(snippet.id) }
                        }
                    }
                }
            }
            .padding(10)
        }
    }

    private var snippetEditor: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let idx = activeIndex {
                HStack(spacing: 10) {
                    TextField("片段标题", text: Binding(
                        get: { store.config.snippets[idx].title },
                        set: { store.config.snippets[idx].title = $0; store.config.snippets[idx].updatedAt = Date() }
                    ))
                    .textFieldStyle(.plain)
                    .font(.system(size: 15, weight: .semibold))
                    Spacer()
                    Text("\(store.config.snippets[idx].content.count) 字")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Button {
                        togglePin(store.config.snippets[idx].id)
                    } label: {
                        Image(systemName: store.config.snippets[idx].pinned ? "pin.fill" : "pin")
                            .font(.system(size: 12))
                    }
                    .buttonStyle(ChromeButtonStyle(selected: store.config.snippets[idx].pinned, cornerRadius: 7))
                    .frame(width: 26, height: 26)
                    .help(store.config.snippets[idx].pinned ? "取消置顶" : "置顶此片段")
                }

                TextEditor(text: Binding(
                    get: { store.config.snippets[idx].content },
                    set: { value in
                        store.config.snippets[idx].content = value
                        store.config.snippets[idx].updatedAt = Date()
                        store.config.draft = value
                    }
                ))
                .font(.system(size: 14.5))
                .scrollContentBackground(.hidden)
                .focused($editorFocused)
                .padding(12)
                .frame(maxHeight: .infinity)
                .background(DeckChrome.cardSurface, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .strokeBorder(DeckChrome.hairline, lineWidth: 0.75)
                }

                HStack(spacing: 10) {
                    Text("实时自动保存")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button("清空") {
                        store.config.snippets[idx].content = ""
                        store.config.draft = ""
                    }
                    .disabled(store.config.snippets[idx].content.isEmpty)
                    Button("复制") { copy(store.config.snippets[idx].content) }
                        .disabled(store.config.snippets[idx].content.isEmpty)
                    Button("复制并切卡…") {
                        copy(store.config.snippets[idx].content)
                        controller.closeUtility()
                        controller.showSwitcher()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(DeckChrome.accent)
                    .disabled(store.config.snippets[idx].content.isEmpty)
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func ensureAtLeastOne() {
        if store.config.snippets.isEmpty {
            let initial = PromptSnippet(title: "默认草稿", content: store.config.draft, pinned: true)
            store.config.snippets = [initial]
        }
    }

    private func addSnippet() {
        let item = PromptSnippet(title: "新片段 \(store.config.snippets.count + 1)", content: "")
        store.config.snippets.insert(item, at: 0)
        selectedID = item.id
        editorFocused = true
    }

    private func togglePin(_ id: UUID) {
        guard let idx = store.config.snippets.firstIndex(where: { $0.id == id }) else { return }
        store.config.snippets[idx].pinned.toggle()
    }

    private func deleteSnippet(_ id: UUID) {
        guard store.config.snippets.count > 1 else { return }
        store.config.snippets.removeAll { $0.id == id }
        if selectedID == id { selectedID = sortedSnippets.first?.id }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
