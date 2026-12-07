import AppKit
import Metal
import QuartzCore
import SwiftUI

struct LiquidLensSlot: Equatable {
    let id: UUID
    let frame: CGRect
}

/// Genuine 1:1 120Hz ProMotion Metal GPU Liquid Glass water-droplet lens + iPhone-style long-press reorder trigger:
/// - Driven directly by VSync-locked `CADisplayLink` + local AppKit mouse monitor -> ZERO SwiftUI re-renders during drag/glide!
/// - Pre-warmed Retina backdrop texture -> ZERO `cacheDisplay` main-thread stalls on touch-down or switching!
/// - Unified tap / scrub / 0.30s long-press reorder state machine with edge auto-scrolling & haptic feedback!
/// - Staggered WindowServer handoff so 120Hz droplet flight never stalls behind heavy Electron window unhide/activate!
struct MetalLiquidDropletOverlay: NSViewRepresentable {
    var slots: [LiquidLensSlot]
    var activeID: UUID?
    var horizontal: Bool
    var compact: Bool
    var isDark: Bool
    var contentRevision: Int
    var isReorderingExternally: Bool = false
    var onPressBegan: (() -> Void)? = nil
    var onReorderBegan: ((UUID, CGPoint) -> Void)? = nil
    var onReorderChanged: ((UUID, CGPoint) -> Void)? = nil
    var onReorderEnded: ((UUID) -> Void)? = nil
    var onSelectCard: (UUID, Bool) -> Void

    func makeNSView(context: Context) -> MetalLiquidLensNSView {
        MetalLiquidLensNSView(frame: .zero)
    }

    func updateNSView(_ view: MetalLiquidLensNSView, context: Context) {
        view.update(
            slots: slots,
            activeID: activeID,
            horizontal: horizontal,
            compact: compact,
            isDark: isDark,
            contentRevision: contentRevision,
            isReorderingExternally: isReorderingExternally,
            onPressBegan: onPressBegan,
            onReorderBegan: onReorderBegan,
            onReorderChanged: onReorderChanged,
            onReorderEnded: onReorderEnded,
            onSelectCard: onSelectCard
        )
    }
}

@MainActor
final class MetalLiquidLensNSView: NSView {
    private struct LensUniforms {
        var viewSize: SIMD2<Float>
        var center: SIMD2<Float>
        var halfSize: SIMD2<Float>
        var cornerRadius: Float
        var motion: Float
        var isDark: Float
        var magnification: Float
        var refraction: Float
        var dispersion: Float
    }

    private let metalLayer = CAMetalLayer()
    private var device: MTLDevice?
    private var queue: MTLCommandQueue?
    private var pipeline: MTLRenderPipelineState?
    private var backdropTexture: MTLTexture?

    private var slots: [LiquidLensSlot] = []
    private var activeID: UUID?
    private var horizontal = false
    private var compact = true
    private var isDark = false
    private var isReorderingExternally = false
    private var onPressBegan: (() -> Void)?
    private var onReorderBegan: ((UUID, CGPoint) -> Void)?
    private var onReorderChanged: ((UUID, CGPoint) -> Void)?
    private var onReorderEnded: ((UUID) -> Void)?
    private var onSelectCard: ((UUID, Bool) -> Void)?

    private var cachedRevision = -1
    private var cachedBoundsSize = CGSize.zero
    private var cachedDark = false
    private var needsSnapshot = true
    private var settledCaptureWork: DispatchWorkItem?
    private var pendingSelectWork: DispatchWorkItem?
    private var pendingSelectTargetID: UUID?

    // Native AppKit local event monitor -> zero SwiftUI overhead during press/scrub/tap/reorder
    private var mouseMonitor: Any?
    private var isPressed = false
    private var pressedSlotID: UUID?
    private var pressOrigin = CGPoint.zero
    private var didDrag = false
    private var glideBoostUntil: TimeInterval = 0

    // iPhone-style long-press icon reorder state
    private var longPressWork: DispatchWorkItem?
    private var isReordering = false
    private var reorderingCardID: UUID?
    private var lastWindowMousePoint = CGPoint.zero
    private var reorderScrollVelocity: CGFloat = 0

    // Locked-120fps VSync CADisplayLink spring physics (0% CPU at rest)
    private var displayLink: CADisplayLink?
    private var lastFrameTime: TimeInterval = 0
    private var hasInitialized = false

    private var curCenter = CGPoint.zero
    private var velCenter = CGPoint.zero
    private var tgtCenter = CGPoint.zero

    private var curSize = CGSize.zero
    private var baseSlotSize = CGSize(width: 48, height: 46)
    private var curMotion: CGFloat = 0
    private var curStretch: CGFloat = 0

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer = metalLayer
        metalLayer.isOpaque = false
        metalLayer.backgroundColor = NSColor.clear.cgColor
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.framebufferOnly = true
        metalLayer.presentsWithTransaction = false
        metalLayer.displaySyncEnabled = false
        metalLayer.maximumDrawableCount = 3
        metalLayer.allowsNextDrawableTimeout = false
        setupMetal()
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    deinit {
        displayLink?.invalidate()
        settledCaptureWork?.cancel()
        pendingSelectWork?.cancel()
        longPressWork?.cancel()
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            installMouseMonitorIfNeeded()
            updateDrawableMetrics()
            needsSnapshot = true
            scheduleIdleCapture(delay: 0.05)
        } else {
            stopDisplayLink()
            removeMouseMonitor()
        }
    }

    override func layout() {
        super.layout()
        updateDrawableMetrics()
        if bounds.size != cachedBoundsSize {
            cachedBoundsSize = bounds.size
            needsSnapshot = true
            if !isAnimating && !isReordering {
                scheduleIdleCapture(delay: 0.08)
            }
        }
    }

    private var isAnimating: Bool {
        isPressed || displayLink != nil || pendingSelectWork != nil
    }

    private var shouldRenderDroplet: Bool {
        guard !isReordering && !isReorderingExternally else { return false }
        if isPressed || pendingSelectTargetID != nil { return true }
        guard let activeID, hasInitialized else { return false }
        return slots.contains(where: { $0.id == activeID })
    }

    private var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// Pure hit/release resolver:
    /// - Tap selects the tapped slot (if inside expanded track bounds).
    /// - Drag released outside the card track (`±36pt` margin) cancels selection (`nil`) instead of firing the last card.
    nonisolated static func resolvedReleaseSlot(
        at local: CGPoint,
        slots: [LiquidLensSlot],
        horizontal: Bool,
        wasTap: Bool,
        pressedSlotID: UUID?
    ) -> LiquidLensSlot? {
        guard !slots.isEmpty else { return nil }
        var trackBounds = slots[0].frame
        for slot in slots.dropFirst() {
            trackBounds = trackBounds.union(slot.frame)
        }
        let cancelFence = trackBounds.insetBy(dx: -36, dy: -36)
        guard cancelFence.contains(local) else { return nil }
        if wasTap, let pressedSlotID, let pressed = slots.first(where: { $0.id == pressedSlotID }) {
            return pressed
        }
        return slots.min { a, b in
            let da = horizontal ? abs(a.frame.midX - local.x) : abs(a.frame.midY - local.y)
            let db = horizontal ? abs(b.frame.midX - local.x) : abs(b.frame.midY - local.y)
            return da < db
        }
    }

    private func installMouseMonitorIfNeeded() {
        guard mouseMonitor == nil else { return }
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
            guard let self else { return event }
            return self.handleLocalMouse(event)
        }
    }

    private func removeMouseMonitor() {
        if let mouseMonitor {
            NSEvent.removeMonitor(mouseMonitor)
            self.mouseMonitor = nil
        }
        longPressWork?.cancel()
        longPressWork = nil
        isPressed = false
        isReordering = false
        reorderingCardID = nil
        reorderScrollVelocity = 0
    }

    private func handleLocalMouse(_ event: NSEvent) -> NSEvent? {
        guard let window, event.window === window, !isHiddenOrHasHiddenAncestor, !slots.isEmpty else {
            return event
        }
        let local = convert(event.locationInWindow, from: nil)

        switch event.type {
        case .leftMouseDown:
            guard visibleRect.contains(local) else { return event }
            if let scroll = enclosingScrollView {
                let scrollRectInWindow = scroll.convert(scroll.bounds, to: nil)
                guard scrollRectInWindow.contains(event.locationInWindow) else { return event }
            }
            if !compact && local.x > bounds.width - 54 { return event }
            guard let hitSlot = slotContaining(local) else { return event }

            onPressBegan?()
            pendingSelectWork?.cancel()
            pendingSelectWork = nil
            pendingSelectTargetID = nil
            settledCaptureWork?.cancel()
            longPressWork?.cancel()

            isPressed = true
            isReordering = false
            reorderingCardID = nil
            reorderScrollVelocity = 0
            pressedSlotID = hitSlot.id
            didDrag = false
            pressOrigin = local
            lastWindowMousePoint = event.locationInWindow
            baseSlotSize = hitSlot.frame.size

            // Immediate 0ms bloom into liquid water droplet + smooth glide toward press point!
            let wasAlreadyActive = (activeID != nil && hasInitialized)
            if !wasAlreadyActive {
                hasInitialized = true
                curCenter = CGPoint(x: hitSlot.frame.midX, y: hitSlot.frame.midY)
                velCenter = .zero
                curSize = hitSlot.frame.size
                curMotion = 0.25
            }
            tgtCenter = clampedCenter(for: local)
            glideBoostUntil = ProcessInfo.processInfo.systemUptime + 0.14
            startDisplayLink()

            // Arm 0.30s iPhone-style long-press reorder trigger (cancelled immediately if user scrubs >= 6pt or releases early).
            if slots.count > 1 && !event.modifierFlags.contains(.option) {
                let targetID = hitSlot.id
                let origin = local
                let work = DispatchWorkItem { [weak self] in
                    guard let self, self.isPressed, !self.didDrag, self.pressedSlotID == targetID else { return }
                    self.enterReorderMode(cardID: targetID, origin: origin)
                }
                longPressWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: work)
            }
            return nil

        case .leftMouseDragged:
            guard isPressed else { return event }
            lastWindowMousePoint = event.locationInWindow
            if isReordering, let cardID = reorderingCardID {
                updateReorderEdgeScroll(windowPoint: event.locationInWindow)
                onReorderChanged?(cardID, local)
                return nil
            }
            if hypot(local.x - pressOrigin.x, local.y - pressOrigin.y) >= 6 {
                didDrag = true
                longPressWork?.cancel()
                longPressWork = nil
            }
            tgtCenter = clampedCenter(for: local)
            startDisplayLink()
            return nil

        case .leftMouseUp:
            guard isPressed else { return event }
            longPressWork?.cancel()
            longPressWork = nil

            if isReordering, let cardID = reorderingCardID {
                finishReorderMode(cardID: cardID)
                return nil
            }

            isPressed = false
            let releasedFromID = pressedSlotID
            pressedSlotID = nil
            let wasTap = !didDrag
            didDrag = false
            let target = Self.resolvedReleaseSlot(
                at: local,
                slots: slots,
                horizontal: horizontal,
                wasTap: wasTap,
                pressedSlotID: releasedFromID
            )

            if let target {
                baseSlotSize = target.frame.size
                tgtCenter = CGPoint(x: target.frame.midX, y: target.frame.midY)
                let dist = hypot(tgtCenter.x - curCenter.x, tgtCenter.y - curCenter.y)
                if reduceMotion {
                    curCenter = tgtCenter
                    velCenter = .zero
                    curMotion = 0
                    curStretch = 0
                    curSize = desiredSize(forMotion: 0)
                    stopDisplayLink()
                    drawFrame()
                } else {
                    if wasTap && (target.id != activeID || dist > 10) {
                        glideBoostUntil = ProcessInfo.processInfo.systemUptime + (dist > 60 ? 0.24 : 0.18)
                    }
                    settledCaptureWork?.cancel()
                    startDisplayLink()
                    drawFrame()
                }

                if wasTap || target.id != activeID {
                    let split = event.modifierFlags.contains(.option)
                    let targetID = target.id
                    pendingSelectWork?.cancel()
                    pendingSelectWork = nil
                    pendingSelectTargetID = nil
                    // Fire selection immediately (0ms artificial delay) in parallel with the 120Hz Metal droplet glide!
                    SwitchPerfTracer.mark("input_mouse_up", cardID: targetID)
                    onSelectCard?(targetID, split)
                }
            } else {
                // Drag released outside track bounds: cancel selection and return droplet to current active card.
                if let activeSlot = slots.first(where: { $0.id == activeID }) {
                    baseSlotSize = activeSlot.frame.size
                    tgtCenter = CGPoint(x: activeSlot.frame.midX, y: activeSlot.frame.midY)
                    if reduceMotion {
                        curCenter = tgtCenter
                        velCenter = .zero
                        curMotion = 0
                        curStretch = 0
                        curSize = desiredSize(forMotion: 0)
                        stopDisplayLink()
                        drawFrame()
                    } else {
                        startDisplayLink()
                    }
                } else {
                    hasInitialized = false
                    stopDisplayLink()
                    clearDrawable()
                }
            }
            return nil

        default:
            return event
        }
    }

    private func enterReorderMode(cardID: UUID, origin: CGPoint) {
        isReordering = true
        reorderingCardID = cardID
        didDrag = true
        longPressWork = nil
        reorderScrollVelocity = 0
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        clearDrawable()
        onReorderBegan?(cardID, origin)
        // Keep displayLink alive only if we need edge auto-scroll during drag.
        startDisplayLink()
    }

    private func finishReorderMode(cardID: UUID) {
        isReordering = false
        reorderingCardID = nil
        isPressed = false
        pressedSlotID = nil
        didDrag = false
        reorderScrollVelocity = 0
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        onReorderEnded?(cardID)
        needsSnapshot = true
        stopDisplayLink()
        // Wait for SwiftUI drop-spring animation to land cleanly before re-capturing backdrop texture.
        scheduleIdleCapture(delay: 0.34)
    }

    private func updateReorderEdgeScroll(windowPoint: CGPoint) {
        guard let scroll = enclosingScrollView else {
            reorderScrollVelocity = 0
            return
        }
        let rect = scroll.convert(scroll.bounds, to: nil)
        let edgeZone: CGFloat = 34
        if horizontal {
            let leftDist = windowPoint.x - rect.minX
            let rightDist = rect.maxX - windowPoint.x
            if leftDist < edgeZone {
                reorderScrollVelocity = -max(0.25, (edgeZone - leftDist) / edgeZone) * 340
            } else if rightDist < edgeZone {
                reorderScrollVelocity = max(0.25, (edgeZone - rightDist) / edgeZone) * 340
            } else {
                reorderScrollVelocity = 0
            }
        } else {
            // Window coordinates: minY is bottom, maxY is top; documentView is flipped (0 = top).
            let bottomDist = windowPoint.y - rect.minY
            let topDist = rect.maxY - windowPoint.y
            if topDist < edgeZone {
                reorderScrollVelocity = -max(0.25, (edgeZone - topDist) / edgeZone) * 340
            } else if bottomDist < edgeZone {
                reorderScrollVelocity = max(0.25, (edgeZone - bottomDist) / edgeZone) * 340
            } else {
                reorderScrollVelocity = 0
            }
        }
    }

    private func stepReorderAutoScroll(dt: CGFloat) {
        guard isReordering, abs(reorderScrollVelocity) > 1,
              let scroll = enclosingScrollView,
              let doc = scroll.documentView,
              let cardID = reorderingCardID else { return }
        let clip = scroll.contentView
        var origin = clip.bounds.origin
        if horizontal {
            let maxX = max(0, doc.bounds.width - clip.bounds.width)
            let nextX = min(maxX, max(0, origin.x + reorderScrollVelocity * dt))
            guard abs(nextX - origin.x) > 0.2 else { return }
            origin.x = nextX
        } else {
            let maxY = max(0, doc.bounds.height - clip.bounds.height)
            let nextY = min(maxY, max(0, origin.y + reorderScrollVelocity * dt))
            guard abs(nextY - origin.y) > 0.2 else { return }
            origin.y = nextY
        }
        clip.scroll(to: origin)
        scroll.reflectScrolledClipView(clip)
        let local = convert(lastWindowMousePoint, from: nil)
        onReorderChanged?(cardID, local)
    }

    private func slotContaining(_ point: CGPoint) -> LiquidLensSlot? {
        for slot in slots {
            if slot.frame.insetBy(dx: -6, dy: -4).contains(point) {
                return slot
            }
        }
        return nil
    }

    private func nearestSlot(to point: CGPoint) -> LiquidLensSlot? {
        slots.min { a, b in
            let da = horizontal ? abs(a.frame.midX - point.x) : abs(a.frame.midY - point.y)
            let db = horizontal ? abs(b.frame.midX - point.x) : abs(b.frame.midY - point.y)
            return da < db
        }
    }

    private func clampedCenter(for point: CGPoint) -> CGPoint {
        guard let first = slots.first?.frame, let last = slots.last?.frame else { return point }
        let base = slots.first(where: { $0.id == activeID })?.frame ?? first
        if horizontal {
            let x = rubberBand(point.x, min: first.midX, max: last.midX, limit: 15)
            return CGPoint(x: x, y: base.midY)
        } else {
            let y = rubberBand(point.y, min: first.midY, max: last.midY, limit: 15)
            return CGPoint(x: base.midX, y: y)
        }
    }

    private func rubberBand(_ value: CGFloat, min low: CGFloat, max high: CGFloat, limit: CGFloat) -> CGFloat {
        if value < low {
            let over = low - value
            return low - limit * (1 - exp(-over / (limit * 2.1)))
        }
        if value > high {
            let over = value - high
            return high + limit * (1 - exp(-over / (limit * 2.1)))
        }
        return value
    }

    func update(
        slots: [LiquidLensSlot],
        activeID: UUID?,
        horizontal: Bool,
        compact: Bool,
        isDark: Bool,
        contentRevision: Int,
        isReorderingExternally: Bool,
        onPressBegan: (() -> Void)?,
        onReorderBegan: ((UUID, CGPoint) -> Void)?,
        onReorderChanged: ((UUID, CGPoint) -> Void)?,
        onReorderEnded: ((UUID) -> Void)?,
        onSelectCard: @escaping (UUID, Bool) -> Void
    ) {
        let prevActiveID = self.activeID
        let prevSlots = self.slots
        let prevReorderingExternal = self.isReorderingExternally
        self.slots = slots
        self.activeID = activeID
        self.horizontal = horizontal
        self.compact = compact
        self.isReorderingExternally = isReorderingExternally
        self.onPressBegan = onPressBegan
        self.onReorderBegan = onReorderBegan
        self.onReorderChanged = onReorderChanged
        self.onReorderEnded = onReorderEnded
        self.onSelectCard = onSelectCard

        if isReordering || isReorderingExternally {
            clearDrawable()
            return
        }

        if prevReorderingExternal && !isReorderingExternally {
            needsSnapshot = true
            if let activeSlot = slots.first(where: { $0.id == activeID }) {
                baseSlotSize = activeSlot.frame.size
                let pt = CGPoint(x: activeSlot.frame.midX, y: activeSlot.frame.midY)
                curCenter = pt
                tgtCenter = pt
                velCenter = .zero
                hasInitialized = true
            }
            scheduleIdleCapture(delay: 0.28)
        }

        // Keep droplet aligned smoothly if an external layout change shifts all slots uniformly (e.g. top badge appear/hide)
        if hasInitialized, prevActiveID == activeID, pendingSelectTargetID == nil, !isPressed,
           let oldActive = prevSlots.first(where: { $0.id == activeID }),
           let newActive = slots.first(where: { $0.id == activeID }) {
            let dy = newActive.frame.midY - oldActive.frame.midY
            let dx = newActive.frame.midX - oldActive.frame.midX
            if abs(dx) > 0.5 || abs(dy) > 0.5 {
                curCenter.x += dx
                curCenter.y += dy
                tgtCenter.x += dx
                tgtCenter.y += dy
            }
        }

        // Do not overwrite an in-flight tap target while `pendingSelectWork` is still gliding to `pendingSelectTargetID`!
        let desiredID = pendingSelectTargetID ?? activeID
        if let activeSlot = slots.first(where: { $0.id == desiredID }) {
            baseSlotSize = activeSlot.frame.size
            let activeCenter = CGPoint(x: activeSlot.frame.midX, y: activeSlot.frame.midY)
            if (!hasInitialized || reduceMotion) && activeSlot.frame.width > 1 && activeSlot.frame.height > 1 {
                hasInitialized = true
                curCenter = activeCenter
                tgtCenter = activeCenter
                velCenter = .zero
                curMotion = 0
                curStretch = 0
                curSize = desiredSize(forMotion: 0)
            } else if !isPressed {
                tgtCenter = activeCenter
                if pendingSelectTargetID == nil && prevActiveID != nil && prevActiveID != activeID {
                    glideBoostUntil = max(glideBoostUntil, ProcessInfo.processInfo.systemUptime + 0.22)
                }
            }
        } else if !isPressed && pendingSelectTargetID == nil {
            // Active card is nil OR filtered out of the visible card track (e.g. group / showRunningOnly filter):
            // immediately hide/clear the droplet so it never hovers over a stale slot!
            hasInitialized = false
            velCenter = .zero
            curMotion = 0
            curStretch = 0
            stopDisplayLink()
            clearDrawable()
        }

        let visualChanged = (contentRevision != cachedRevision) || (isDark != cachedDark)
        if visualChanged {
            cachedRevision = contentRevision
            cachedDark = isDark
            self.isDark = isDark
            needsSnapshot = true
        } else {
            self.isDark = isDark
        }

        if needsAnimation {
            settledCaptureWork?.cancel()
            startDisplayLink()
        } else {
            if backdropTexture == nil {
                captureBackdropIfNeeded()
            } else if visualChanged {
                scheduleIdleCapture(delay: 0.45)
            }
            if shouldRenderDroplet {
                drawFrame()
            } else {
                clearDrawable()
            }
        }
    }

    private func desiredSize(forMotion motion: CGFloat) -> CGSize {
        let m = min(1, max(0, motion))
        if compact {
            return CGSize(
                width: baseSlotSize.width + 2 + 11 * m,
                height: baseSlotSize.height + 0 + 13 * m
            )
        } else {
            return CGSize(
                width: baseSlotSize.width + 8 * m,
                height: baseSlotSize.height + 8 * m
            )
        }
    }

    private var targetMotion: CGFloat {
        if isPressed { return 1.0 }
        let now = ProcessInfo.processInfo.systemUptime
        let dist = hypot(tgtCenter.x - curCenter.x, tgtCenter.y - curCenter.y)
        if now < glideBoostUntil || dist > 10 {
            return 0.94
        }
        return 0.0
    }

    private var needsAnimation: Bool {
        if isReordering { return true }
        guard shouldRenderDroplet, hasInitialized, baseSlotSize.width > 1, baseSlotSize.height > 1 else { return false }
        if isPressed { return true }
        let now = ProcessInfo.processInfo.systemUptime
        if now < glideBoostUntil { return true }
        let tgtM = targetMotion
        let tgtSz = desiredSize(forMotion: curMotion)
        return hypot(curCenter.x - tgtCenter.x, curCenter.y - tgtCenter.y) > 0.12 ||
            hypot(velCenter.x, velCenter.y) > 1.5 ||
            abs(curMotion - tgtM) > 0.005 ||
            abs(curStretch) > 0.003 ||
            abs(curSize.width - tgtSz.width) > 0.15 ||
            abs(curSize.height - tgtSz.height) > 0.15
    }

    private func startDisplayLink() {
        guard displayLink == nil else { return }
        lastFrameTime = CACurrentMediaTime()
        let link = self.displayLink(target: self, selector: #selector(handleDisplayLink(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func handleDisplayLink(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        let dt = CGFloat(min(0.025, max(0.002, now - lastFrameTime)))
        lastFrameTime = now

        // Self-healing guard: if left mouse was released outside our event stream, exit cleanly.
        if isPressed && (NSEvent.pressedMouseButtons & 1) == 0 {
            longPressWork?.cancel()
            longPressWork = nil
            if isReordering, let cardID = reorderingCardID {
                finishReorderMode(cardID: cardID)
                return
            }
            isPressed = false
            pressedSlotID = nil
            didDrag = false
            if let activeSlot = slots.first(where: { $0.id == activeID }) {
                baseSlotSize = activeSlot.frame.size
                tgtCenter = CGPoint(x: activeSlot.frame.midX, y: activeSlot.frame.midY)
            }
        }

        if isReordering {
            stepReorderAutoScroll(dt: dt)
            return
        }

        guard shouldRenderDroplet else {
            clearDrawable()
            stopDisplayLink()
            return
        }

        let stiffness: CGFloat = (isPressed && didDrag) ? 460 : 385
        let damping: CGFloat = (isPressed && didDrag) ? 28.5 : 26.0

        let ax = (tgtCenter.x - curCenter.x) * stiffness - velCenter.x * damping
        let ay = (tgtCenter.y - curCenter.y) * stiffness - velCenter.y * damping
        velCenter.x += ax * dt
        velCenter.y += ay * dt
        curCenter.x += velCenter.x * dt
        curCenter.y += velCenter.y * dt

        let tgtM = targetMotion
        let motionRate: CGFloat = tgtM > curMotion ? 22.0 : 10.5
        curMotion += (tgtM - curMotion) * min(1.0, dt * motionRate)

        let axisSpeed = horizontal ? abs(velCenter.x) : abs(velCenter.y)
        let targetStretch = min(0.22, axisSpeed / 2150.0) * max(0.35, curMotion)
        curStretch += (targetStretch - curStretch) * min(1.0, dt * 19.0)

        let tgtSz = desiredSize(forMotion: curMotion)
        let sizeRate = min(1.0, dt * 20.0)
        curSize.width += (tgtSz.width - curSize.width) * sizeRate
        curSize.height += (tgtSz.height - curSize.height) * sizeRate

        if !needsAnimation {
            curCenter = tgtCenter
            velCenter = .zero
            curMotion = 0
            curStretch = 0
            curSize = desiredSize(forMotion: 0)
            drawFrame()
            stopDisplayLink()
            if needsSnapshot {
                scheduleIdleCapture(delay: 0.45)
            }
            return
        }

        drawFrame()
    }

    private func updateDrawableMetrics() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        metalLayer.contentsScale = scale
        let pw = max(1, Int((bounds.width * scale).rounded()))
        let ph = max(1, Int((bounds.height * scale).rounded()))
        if Int(metalLayer.drawableSize.width) != pw || Int(metalLayer.drawableSize.height) != ph {
            metalLayer.drawableSize = CGSize(width: pw, height: ph)
        }
    }

    private func scheduleIdleCapture(delay: TimeInterval = 0.0) {
        settledCaptureWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, (!self.isAnimating && !self.isReordering && !self.isReorderingExternally) || self.backdropTexture == nil else { return }
            self.needsSnapshot = true
            self.captureBackdropIfNeeded()
            if self.shouldRenderDroplet {
                self.drawFrame()
            } else {
                self.clearDrawable()
            }
        }
        settledCaptureWork = work
        if delay <= 0 {
            DispatchQueue.main.async(execute: work)
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    private func captureBackdropIfNeeded() {
        guard needsSnapshot, let device, let window, let root = window.contentView,
              bounds.width > 2, bounds.height > 2 else { return }
        let rectInRoot = convert(bounds, to: root)
        guard rectInRoot.width > 2, rectInRoot.height > 2 else { return }

        let prevHidden = isHidden
        isHidden = true
        defer { isHidden = prevHidden }

        guard let rep = root.bitmapImageRepForCachingDisplay(in: rectInRoot) else { return }
        root.cacheDisplay(in: rectInRoot, to: rep)

        let pw = rep.pixelsWide
        let ph = rep.pixelsHigh
        guard pw > 0, ph > 0, let pixels = rep.bitmapData else { return }

        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: pw, height: ph, mipmapped: false)
        desc.usage = [.shaderRead]
        guard let tex = device.makeTexture(descriptor: desc) else { return }
        tex.replace(region: MTLRegionMake2D(0, 0, pw, ph), mipmapLevel: 0, withBytes: pixels, bytesPerRow: rep.bytesPerRow)
        backdropTexture = tex
        needsSnapshot = false
    }

    private func clearDrawable() {
        guard let queue, bounds.width > 2, bounds.height > 2 else { return }
        updateDrawableMetrics()
        guard let drawable = metalLayer.nextDrawable(),
              let cmd = queue.makeCommandBuffer() else { return }
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = drawable.texture
        rp.colorAttachments[0].loadAction = .clear
        rp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        rp.colorAttachments[0].storeAction = .store
        if let enc = cmd.makeRenderCommandEncoder(descriptor: rp) {
            enc.endEncoding()
        }
        cmd.present(drawable)
        cmd.commit()
    }

    private func drawFrame() {
        guard shouldRenderDroplet, let pipeline, let queue else {
            if !shouldRenderDroplet { clearDrawable() }
            return
        }
        if backdropTexture == nil && needsSnapshot { captureBackdropIfNeeded() }
        guard let tex = backdropTexture, bounds.width > 2, bounds.height > 2,
              curSize.width > 2, curSize.height > 2 else { return }
        updateDrawableMetrics()
        guard let drawable = metalLayer.nextDrawable(),
              let cmd = queue.makeCommandBuffer() else { return }

        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = drawable.texture
        rp.colorAttachments[0].loadAction = .clear
        rp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        rp.colorAttachments[0].storeAction = .store

        let stretch = 1.0 + curStretch
        let squash = 1.0 / sqrt(stretch)
        let sx: CGFloat = horizontal ? stretch : squash
        let sy: CGFloat = horizontal ? squash : stretch

        let halfW = Float((curSize.width * sx) * 0.5)
        let halfH = Float((curSize.height * sy) * 0.5)
        let restRadius: Float = compact ? 15.0 : 12.0
        let activeRadius: Float = compact ? min(halfW, halfH) : 18.0
        let radius = min(min(halfW, halfH), restRadius + (activeRadius - restRadius) * Float(min(1, max(0, curMotion))))

        var uniforms = LensUniforms(
            viewSize: SIMD2<Float>(Float(bounds.width), Float(bounds.height)),
            center: SIMD2<Float>(Float(curCenter.x), Float(curCenter.y)),
            halfSize: SIMD2<Float>(halfW, halfH),
            cornerRadius: radius,
            motion: Float(min(1, max(0, curMotion))),
            isDark: isDark ? 1.0 : 0.0,
            magnification: 1.16,
            refraction: 16.5,
            dispersion: 4.2
        )

        if let enc = cmd.makeRenderCommandEncoder(descriptor: rp) {
            enc.setRenderPipelineState(pipeline)
            enc.setFragmentTexture(tex, index: 0)
            enc.setFragmentBytes(&uniforms, length: MemoryLayout<LensUniforms>.stride, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            enc.endEncoding()
        }
        cmd.present(drawable)
        cmd.commit()
    }

    private func setupMetal() {
        guard let dev = MTLCreateSystemDefaultDevice(),
              let q = dev.makeCommandQueue() else { return }
        device = dev
        queue = q
        metalLayer.device = dev
        do {
            let lib = try dev.makeLibrary(source: Self.shaderSource, options: nil)
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = lib.makeFunction(name: "lensVertex")
            desc.fragmentFunction = lib.makeFunction(name: "lensFragment")
            desc.colorAttachments[0].pixelFormat = .bgra8Unorm
            desc.colorAttachments[0].isBlendingEnabled = true
            desc.colorAttachments[0].sourceRGBBlendFactor = .one
            desc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
            desc.colorAttachments[0].sourceAlphaBlendFactor = .one
            desc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
            pipeline = try dev.makeRenderPipelineState(descriptor: desc)
        } catch {
            pipeline = nil
        }
    }

    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct VertexOut {
        float4 position [[position]];
        float2 uv;
    };

    struct LensUniforms {
        float2 viewSize;
        float2 center;
        float2 halfSize;
        float cornerRadius;
        float motion;
        float isDark;
        float magnification;
        float refraction;
        float dispersion;
    };

    vertex VertexOut lensVertex(uint vid [[vertex_id]]) {
        float2 pos[4] = {
            float2(-1.0, -1.0),
            float2( 1.0, -1.0),
            float2(-1.0,  1.0),
            float2( 1.0,  1.0)
        };
        float2 uv[4] = {
            float2(0.0, 1.0),
            float2(1.0, 1.0),
            float2(0.0, 0.0),
            float2(1.0, 0.0)
        };
        VertexOut out;
        out.position = float4(pos[vid], 0.0, 1.0);
        out.uv = uv[vid];
        return out;
    }

    float sdRoundedBox(float2 p, float2 b, float r) {
        float2 q = abs(p) - b + r;
        return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;
    }

    float2 sdNormal(float2 p, float2 b, float r) {
        const float eps = 0.75;
        float dx = sdRoundedBox(p + float2(eps, 0.0), b, r) - sdRoundedBox(p - float2(eps, 0.0), b, r);
        float dy = sdRoundedBox(p + float2(0.0, eps), b, r) - sdRoundedBox(p - float2(0.0, eps), b, r);
        float2 g = float2(dx, dy);
        float len = length(g);
        return len > 1e-5 ? g / len : float2(0.0, -1.0);
    }

    fragment float4 lensFragment(
        VertexOut in [[stage_in]],
        texture2d<float> backdrop [[texture(0)]],
        constant LensUniforms& u [[buffer(0)]]
    ) {
        constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
        float2 px = in.uv * u.viewSize;
        float2 rel = px - u.center;
        float sd = sdRoundedBox(rel, u.halfSize, u.cornerRadius);

        if (sd > 0.0) {
            float shadowRadius = mix(3.5, 9.5, u.motion);
            float shadowSd = sdRoundedBox(rel - float2(0.0, mix(0.8, 2.5, u.motion)), u.halfSize, u.cornerRadius);
            float sh = exp(-max(0.0, shadowSd) / shadowRadius) * mix(0.06, 0.18, u.motion) * mix(1.0, 2.4, u.isDark);
            return float4(0.0, 0.0, 0.0, sh);
        }

        float aa = clamp(-sd / 1.2, 0.0, 1.0);
        float bezelWidth = mix(6.5, 14.5, u.motion);
        float edgeDist = clamp(-sd / bezelWidth, 0.0, 1.0);
        float rimCurve = pow(1.0 - edgeDist, 2.0);
        float2 normal = sdNormal(rel, u.halfSize, u.cornerRadius);

        float mag = mix(1.015, u.magnification, u.motion);
        float2 zoomedPx = u.center + rel / mag;

        float refractPx = u.refraction * mix(0.22, 1.0, u.motion) * rimCurve;
        float dispPx = u.dispersion * mix(0.16, 1.0, u.motion) * pow(1.0 - edgeDist, 1.55);

        float2 uvR = (zoomedPx - normal * (refractPx + dispPx)) / u.viewSize;
        float2 uvG = (zoomedPx - normal * refractPx) / u.viewSize;
        float2 uvB = (zoomedPx - normal * max(0.0, refractPx - dispPx)) / u.viewSize;

        float r = backdrop.sample(s, uvR).r;
        float g = backdrop.sample(s, uvG).g;
        float b = backdrop.sample(s, uvB).b;
        float3 col = float3(r, g, b);

        float2 lightDir = normalize(float2(-0.58, -0.81));
        float ndl = dot(normal, lightDir);
        float fresnel = pow(1.0 - edgeDist, 3.2);
        float rimLine = exp(-abs(sd + 0.8) * 2.1);

        float topSpec = max(0.0, ndl) * fresnel * mix(0.32, 0.86, u.motion);
        float botBounce = max(0.0, -ndl) * fresnel * mix(0.16, 0.44, u.motion);
        float subtleRestLift = mix(0.035, 0.025, u.motion);

        float3 glassCol = col;
        if (u.isDark > 0.5) {
            glassCol += float3(1.0, 1.0, 1.0) * (subtleRestLift * 1.15 + topSpec * 0.48 + botBounce * 0.24 + rimLine * mix(0.22, 0.46, u.motion));
        } else {
            glassCol = mix(glassCol, float3(1.0, 1.0, 1.0), subtleRestLift);
            glassCol += float3(1.0, 1.0, 1.0) * (topSpec * 0.72 + botBounce * 0.34 + rimLine * mix(0.28, 0.62, u.motion));
            glassCol -= float3(0.04, 0.04, 0.045) * pow(1.0 - edgeDist, 2.2) * (1.0 - max(0.0, ndl)) * mix(0.18, 0.52, u.motion);
        }

        glassCol = clamp(glassCol, 0.0, 1.0);
        return float4(glassCol * aa, aa);
    }
    """
}
