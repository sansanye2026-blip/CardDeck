import AppKit
import SwiftUI

/// Floating native macOS HUD popover that slides and un-blurs smoothly beside any hovered sidebar icon
/// with refined Apple/Linear-grade typography, live task progress, formatted CPU/RAM telemetry,
/// multi-window quick jump, terminal preview, and understated action bar — with zero clipping.
@MainActor
final class HoverTaskHUD {
    /// Generous transparent margin around the card inside the panel (`36pt` > full shadow tail `~26pt`)
    /// so multi-layer shadows and blur-in/scale animations fade to 0.000 alpha with ZERO rectangular edge cutoff!
    static let canvasPadding: CGFloat = 36
    static let cardWidth: CGFloat = 292

    private let panel: DeckPanel
    private let state = HoverTaskHUDState()
    private var showWork: DispatchWorkItem?
    private var hideWork: DispatchWorkItem?
    private var anchorRect = CGRect.zero
    private var railPosition: RailPosition = .left
    private var measuredCardHeight: CGFloat = 178

    init() {
        let initialSize = CGSize(
            width: Self.cardWidth + Self.canvasPadding * 2,
            height: 220 + Self.canvasPadding * 2
        )
        panel = DeckPanel(contentRect: NSRect(origin: .zero, size: initialSize),
                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // Render crisp multi-layer continuous-corner shadow in SwiftUI inside `canvasPadding` so it never clips!
        panel.hasShadow = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.ignoresMouseEvents = false
    }

    func attach(controller: DeckController, store: ConfigStore) {
        let root = HoverTaskHUDCard(
            state: state,
            controller: controller,
            store: store,
            onPointerChanged: { [weak self] inside in
                self?.state.pointerInHUD = inside
                if inside {
                    self?.hideWork?.cancel()
                } else {
                    self?.scheduleHide(delay: 0.16)
                }
            },
            onMeasuredHeight: { [weak self] h in
                guard let self, h > 40 else { return }
                let clamped = min(380, max(120, ceil(h)))
                if abs(clamped - self.measuredCardHeight) > 1 {
                    self.measuredCardHeight = clamped
                    if self.panel.isVisible {
                        self.positionPanel(animated: self.state.visible)
                    }
                }
            },
            onDismiss: { [weak self] in self?.hideImmediately() }
        )
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        panel.contentView = host
    }

    func hoverEntered(cardID: UUID, anchorScreenRect: CGRect, railPosition: RailPosition) {
        hideWork?.cancel()
        self.anchorRect = anchorScreenRect
        self.railPosition = railPosition
        state.railPosition = railPosition

        if panel.isVisible && state.visible {
            // Already open: smoothly glide to the newly hovered card without closing!
            if state.cardID != cardID {
                state.cardID = cardID
            }
            positionPanel(animated: true)
            return
        }

        showWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.state.cardID = cardID
            self.state.visible = false
            self.positionPanel(animated: false)
            self.panel.alphaValue = 1
            self.panel.orderFrontRegardless()
            // Trigger silky blur-in + spring scale + slide entrance on the next runloop tick
            DispatchQueue.main.async { [weak self] in
                guard let self, self.panel.isVisible else { return }
                self.positionPanel(animated: false)
                self.state.visible = true
            }
        }
        showWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16, execute: work)
    }

    func hoverExited(cardID: UUID) {
        if state.cardID == cardID || !panel.isVisible {
            showWork?.cancel()
            scheduleHide(delay: 0.20)
        }
    }

    var isVisible: Bool { panel.isVisible && state.visible }

    func refreshTelemetry() {
        guard isVisible else { return }
        state.telemetryTick &+= 1
    }

    func hideImmediately() {
        showWork?.cancel()
        hideWork?.cancel()
        state.visible = false
        state.pointerInHUD = false
        panel.orderOut(nil)
    }

    private func scheduleHide(delay: TimeInterval) {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.state.pointerInHUD else { return }
            self.state.visible = false
            // Let SwiftUI's silky blur-out + fade animation play out cleanly before ordering out
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.19) { [weak self] in
                guard let self, !self.state.visible, !self.state.pointerInHUD else { return }
                self.panel.orderOut(nil)
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func positionPanel(animated: Bool) {
        let pad = Self.canvasPadding
        let cardSize = CGSize(width: Self.cardWidth, height: measuredCardHeight)
        let panelSize = CGSize(width: cardSize.width + pad * 2, height: cardSize.height + pad * 2)

        let screen = NSScreen.screens.first { $0.frame.intersects(anchorRect) } ?? NSScreen.main
        let bounds = (screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)).insetBy(dx: 8, dy: 8)
        let gap: CGFloat = 10

        var cardOrigin: CGPoint
        switch railPosition {
        case .left:
            cardOrigin = CGPoint(x: anchorRect.maxX + gap, y: anchorRect.midY - cardSize.height / 2)
            if cardOrigin.x + cardSize.width > bounds.maxX {
                cardOrigin.x = anchorRect.minX - gap - cardSize.width
            }
        case .right:
            cardOrigin = CGPoint(x: anchorRect.minX - gap - cardSize.width, y: anchorRect.midY - cardSize.height / 2)
            if cardOrigin.x < bounds.minX {
                cardOrigin.x = anchorRect.maxX + gap
            }
        case .top:
            cardOrigin = CGPoint(x: anchorRect.midX - cardSize.width / 2, y: anchorRect.minY - gap - cardSize.height)
        }

        cardOrigin.x = min(max(bounds.minX, cardOrigin.x), bounds.maxX - cardSize.width).rounded()
        cardOrigin.y = min(max(bounds.minY, cardOrigin.y), bounds.maxY - cardSize.height).rounded()

        let frame = CGRect(
            x: cardOrigin.x - pad,
            y: cardOrigin.y - pad,
            width: panelSize.width,
            height: panelSize.height
        )

        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.20, 1.0, 0.34, 1.0)
                panel.animator().setFrame(frame, display: true)
            }
        } else {
            panel.setFrame(frame, display: true)
        }
    }
}

@MainActor
private final class HoverTaskHUDState: ObservableObject {
    @Published var cardID: UUID?
    @Published var visible = false
    @Published var railPosition: RailPosition = .left
    @Published var telemetryTick: Int = 0
    var pointerInHUD = false
}

private struct HUDCardHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 { value = next }
    }
}

private struct HoverTaskHUDCard: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var state: HoverTaskHUDState
    @ObservedObject var controller: DeckController
    @ObservedObject var store: ConfigStore
    let onPointerChanged: (Bool) -> Void
    let onMeasuredHeight: (CGFloat) -> Void
    let onDismiss: () -> Void

    private static let busyAmber = Color(red: 0.96, green: 0.56, blue: 0.12)
    private static let doneGreen = Color(red: 0.16, green: 0.74, blue: 0.46)

    private var item: CardItem? {
        guard let id = state.cardID else { return nil }
        return controller.card(id)
    }

    private var theme: AppRailTheme { controller.activeRailTheme }
    private var isDark: Bool {
        if store.config.glassStyle == .obsidianGlass { return true }
        if let forced = theme.forcedDark { return forced }
        return controller.systemIsDark
    }
    private var preferredHUDScheme: ColorScheme {
        isDark ? .dark : .light
    }

    private var cardBackground: Color {
        isDark
            ? Color(red: 0.118, green: 0.122, blue: 0.138)
            : Color(red: 0.992, green: 0.992, blue: 0.996)
    }

    private var recessedSurface: Color {
        isDark ? Color.white.opacity(0.05) : Color.black.opacity(0.036)
    }

    private var dividerColor: Color {
        isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.065)
    }

    private var slideOffset: CGSize {
        guard !state.visible else { return .zero }
        switch state.railPosition {
        case .left: return CGSize(width: -12, height: 0)
        case .right: return CGSize(width: 12, height: 0)
        case .top: return CGSize(width: 0, height: -10)
        }
    }

    private var scaleAnchor: UnitPoint {
        switch state.railPosition {
        case .left: return .leading
        case .right: return .trailing
        case .top: return .top
        }
    }

    var body: some View {
        ZStack {
            if let item {
                cardBody(for: item)
                    .id(item.id)
                    .transition(.opacity.combined(with: .scale(scale: 0.985)))
                    .background {
                        GeometryReader { geo in
                            Color.clear.preference(key: HUDCardHeightKey.self, value: geo.size.height)
                        }
                    }
                    .onHover { inside in
                        onPointerChanged(inside)
                    }
                    // Silky Apple-style Gaussian blur-in + spring scale + directional glide
                    .opacity(state.visible ? 1.0 : 0.0)
                    .blur(radius: state.visible ? 0.0 : 12.0)
                    .scaleEffect(state.visible ? 1.0 : 0.93, anchor: scaleAnchor)
                    .offset(slideOffset)
                    .animation(
                        state.visible
                            ? .spring(response: 0.34, dampingFraction: 0.84)
                            : .easeIn(duration: 0.16),
                        value: state.visible
                    )
                    .animation(.easeOut(duration: 0.18), value: state.cardID)
            }
        }
        .padding(HoverTaskHUD.canvasPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onPreferenceChange(HUDCardHeightKey.self) { height in
            onMeasuredHeight(height)
        }
        .preferredColorScheme(preferredHUDScheme)
    }

    @ViewBuilder
    private func cardBody(for item: CardItem) -> some View {
        let _ = state.telemetryTick
        let status = controller.status(item)
        let tel = controller.telemetry(for: item)
        let busy = controller.isBusy(item)
        let done = tel.justCompleted && !busy
        let windows = item.kind == .desktopApp ? controller.desktop.cachedWindows(for: item) : []
        let latestLines = item.kind == .terminal ? controller.embedded.latestLines(item.id) : []
        let webProgress = item.kind == .webApp ? controller.embedded.webProgress(item.id) : nil
        let sessionTitle = sessionHeadline(for: item, windows: windows)
        let outerStroke = isDark ? Color.white.opacity(0.13) : Color.black.opacity(0.085)

        VStack(alignment: .leading, spacing: 0) {
            // 1. Editorial Header
            HStack(alignment: .center, spacing: 11) {
                CardGlyph(item: item, size: 36, isBusy: busy, justCompleted: done)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name)
                        .font(.system(size: 14, weight: .semibold))
                        .tracking(-0.2)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("\(item.group) · \(item.kind.title)")
                        .font(.system(size: 10.5, weight: .regular))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                statusBadge(status: status, busy: busy, done: done)
            }
            .padding(.horizontal, 15)
            .padding(.top, 14)
            .padding(.bottom, 12)

            Rectangle().fill(dividerColor).frame(height: 0.5)

            // 2. Main Task / Context / Telemetry Content
            VStack(alignment: .leading, spacing: 10) {
                if busy {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 6) {
                            CAPulsingDot(color: NSColor(Self.busyAmber), pulsing: true)
                                .frame(width: 6, height: 6)
                            Text(taskDescription(for: item, telemetry: tel, headline: sessionTitle))
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            if let started = tel.startedAt ?? controller.embedded.startedAt(item.id) {
                                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                                    Text(formatElapsed(ctx.date.timeIntervalSince(started)))
                                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                        .foregroundStyle(Self.busyAmber)
                                }
                            }
                        }

                        LiveProgressBar(progress: webProgress, tint: Self.busyAmber, isDark: isDark)

                        if !tel.activeWorkers.isEmpty {
                            HStack(spacing: 5) {
                                ForEach(tel.activeWorkers, id: \.self) { worker in
                                    Text(worker)
                                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(recessedSurface, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                }
                            }
                        }
                    }
                    .padding(10)
                    .background(Self.busyAmber.opacity(isDark ? 0.11 : 0.075), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(Self.busyAmber.opacity(isDark ? 0.28 : 0.22), lineWidth: 0.6)
                    }
                } else if done {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(Self.doneGreen)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("后台任务已完成")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(Self.doneGreen)
                            if let dur = tel.lastDuration {
                                Text("耗时 \(formatDurationChinese(dur)) · 点击立即查看结果")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(10)
                    .background(Self.doneGreen.opacity(isDark ? 0.12 : 0.08), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(Self.doneGreen.opacity(isDark ? 0.28 : 0.22), lineWidth: 0.6)
                    }
                } else if let sessionTitle, !sessionTitle.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.kind == .terminal ? "工作命令" : (item.kind == .webApp ? "当前页面" : "当前会话"))
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.tertiary)
                        Text(sessionTitle)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.primary.opacity(0.88))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(recessedSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                // Built-in CLI terminal live output preview
                if !latestLines.isEmpty {
                    VStack(alignment: .leading, spacing: 2.5) {
                        ForEach(Array(latestLines.suffix(2).enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(isDark ? Color.black.opacity(0.30) : Color.black.opacity(0.045),
                                in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                }

                // Clean 2-column telemetry card (when running)
                if status != .idle && item.kind == .desktopApp && (tel.memoryMB > 0 || tel.cpuPercent > 0) {
                    HStack(spacing: 0) {
                        telemetryCell(
                            label: "处理器",
                            value: String(format: "%.1f%%", tel.cpuPercent),
                            highlight: busy ? Self.busyAmber : nil
                        )
                        Rectangle()
                            .fill(dividerColor)
                            .frame(width: 0.5, height: 24)
                        telemetryCell(
                            label: "内存占用",
                            value: formatMemory(tel.memoryMB),
                            highlight: nil
                        )
                    }
                    .padding(.vertical, 8)
                    .background(recessedSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                // Multi-window quick switcher (when > 1 open windows)
                if windows.count > 1 {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("打开的窗口（\(windows.count)）")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.tertiary)
                            .padding(.leading, 2)
                        ForEach(windows.prefix(3)) { win in
                            Button {
                                controller.selectAppWindow(item, index: win.index)
                                onDismiss()
                            } label: {
                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(win.isSelected ? theme.accent(isDark: isDark) : Color.secondary.opacity(0.35))
                                        .frame(width: 5, height: 5)
                                    Text(win.title)
                                        .font(.system(size: 11, weight: win.isSelected ? .medium : .regular))
                                        .foregroundStyle(win.isSelected ? .primary : .secondary)
                                        .lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(recessedSurface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(.horizontal, 15)
            .padding(.vertical, 12)

            Rectangle().fill(dividerColor).frame(height: 0.5)

            // 3. Understated Apple-Native Bottom Action Bar
            HStack(spacing: 6) {
                let isCurrent = controller.left?.id == item.id
                HUDActionButton(
                    symbol: isCurrent ? "scope" : "arrow.right.circle",
                    label: isCurrent ? "归位" : "切换",
                    isDark: isDark,
                    accent: isCurrent ? nil : theme.accent(isDark: isDark)
                ) {
                    if isCurrent { controller.redock() } else { controller.select(item) }
                    onDismiss()
                }

                if controller.left?.id != item.id {
                    HUDActionButton(symbol: "rectangle.split.2x1", label: "分屏", isDark: isDark) {
                        controller.select(item, split: true)
                        onDismiss()
                    }
                }

                if item.kind == .desktopApp {
                    let detached = status == .poppedOut
                    HUDActionButton(
                        symbol: detached ? "arrow.down.left.square" : "arrow.up.forward.square",
                        label: detached ? "收回" : "独立",
                        isDark: isDark
                    ) {
                        if detached { controller.reclaim(item) } else { controller.pop(item) }
                        onDismiss()
                    }
                }

                Spacer(minLength: 4)

                if status != .idle {
                    HUDActionButton(symbol: "power", label: nil, isDark: isDark, destructive: true) {
                        controller.quitCard(item)
                        onDismiss()
                    }
                    .help("关闭「\(item.name)」释放内存")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
        }
        .frame(width: HoverTaskHUD.cardWidth)
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(cardBackground)
                .overlay {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(isDark ? 0.16 : 0.85),
                                    outerStroke
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.75
                        )
                }
        }
        .shadow(color: Color.black.opacity(isDark ? 0.38 : 0.11), radius: 11, x: 0, y: 4)
        .shadow(color: Color.black.opacity(isDark ? 0.20 : 0.05), radius: 2.5, x: 0, y: 1)
    }

    @ViewBuilder
    private func statusBadge(status: CardStatus, busy: Bool, done: Bool) -> some View {
        let label = busy ? "执行中" : (done ? "已完成" : status.caption)
        let color: Color = busy ? Self.busyAmber : (done ? Self.doneGreen : status.tint)
        HStack(spacing: 4.5) {
            CAPulsingDot(color: NSColor(color), pulsing: busy)
                .frame(width: 5.5, height: 5.5)
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(busy || done ? color : .secondary)
        }
        .padding(.horizontal, 7.5)
        .padding(.vertical, 3.5)
        .background(
            (busy || done ? color.opacity(isDark ? 0.16 : 0.11) : recessedSurface),
            in: Capsule()
        )
    }

    private func telemetryCell(label: String, value: String, highlight: Color?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.tertiary)
            Text(value)
                .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(highlight ?? .primary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
    }

    private func sessionHeadline(for item: CardItem, windows: [DesktopEngine.WindowChoice]) -> String? {
        switch item.kind {
        case .desktopApp:
            return (windows.first(where: \.isSelected) ?? windows.first)?.title
        case .terminal:
            let cmd = item.command?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return cmd.isEmpty ? (item.workingDirectory ?? "交互终端") : cmd
        case .webApp:
            return controller.embedded.sessionTitle(item.id) ?? item.urlString
        }
    }

    private func taskDescription(for item: CardItem, telemetry: CardTelemetry, headline: String?) -> String {
        if let title = telemetry.taskTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return title
        }
        if let firstWorker = telemetry.activeWorkers.first {
            return "正在执行任务（\(firstWorker)）"
        }
        if item.kind == .terminal { return "终端持续输出中…" }
        if item.kind == .webApp { return "正在加载 / 生成响应…" }
        if let headline, !headline.isEmpty { return headline }
        return "AI 任务执行中…"
    }

    private func formatMemory(_ mb: Int) -> String {
        if mb >= 1024 {
            return String(format: "%.2f GB", Double(mb) / 1024.0)
        }
        return "\(mb) MB"
    }

    private func formatElapsed(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    private func formatDurationChinese(_ seconds: TimeInterval) -> String {
        let total = max(1, Int(seconds.rounded()))
        if total < 60 { return "\(total) 秒" }
        return "\(total / 60) 分 \(total % 60) 秒"
    }
}

private struct HUDActionButton: View {
    let symbol: String
    let label: String?
    let isDark: Bool
    var accent: Color? = nil
    var destructive: Bool = false
    let action: () -> Void
    @State private var hovering = false

    private static let dangerRed = Color(red: 0.94, green: 0.28, blue: 0.25)

    var body: some View {
        let fg: Color = {
            if destructive { return hovering ? Self.dangerRed : .secondary }
            if let accent { return accent }
            return hovering ? .primary : .secondary
        }()
        let bg: Color = {
            if destructive {
                return hovering ? Self.dangerRed.opacity(isDark ? 0.18 : 0.10) : .clear
            }
            if let accent {
                return accent.opacity(hovering ? (isDark ? 0.22 : 0.15) : (isDark ? 0.14 : 0.09))
            }
            return hovering
                ? (isDark ? Color.white.opacity(0.11) : Color.black.opacity(0.075))
                : (isDark ? Color.white.opacity(0.05) : Color.black.opacity(0.038))
        }()

        Button(action: action) {
            HStack(spacing: 4.5) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .medium))
                if let label, !label.isEmpty {
                    Text(label)
                        .font(.system(size: 11, weight: .medium))
                }
            }
            .foregroundStyle(fg)
            .padding(.horizontal, (label?.isEmpty == false) ? 9.5 : 7.5)
            .frame(height: 26)
            .background(bg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .scaleEffect(hovering ? 1.03 : 1.0)
            .animation(.spring(response: 0.22, dampingFraction: 0.78), value: hovering)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// Ultra-thin flowing progress bar (exact determinate bar when `progress != nil`, 0%-CPU CoreAnimation bar otherwise).
private struct LiveProgressBar: View {
    let progress: Double?
    let tint: Color
    let isDark: Bool

    var body: some View {
        if let progress {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.07))
                    Capsule()
                        .fill(tint)
                        .frame(width: max(8, geo.size.width * min(1, max(0.05, progress))))
                        .animation(.easeOut(duration: 0.2), value: progress)
                }
            }
            .frame(height: 3.2)
            .clipShape(Capsule())
        } else {
            CAFlowingBar(
                tint: NSColor(tint),
                trackColor: isDark ? NSColor.white.withAlphaComponent(0.10) : NSColor.black.withAlphaComponent(0.07)
            )
            .frame(height: 3.2)
        }
    }
}
