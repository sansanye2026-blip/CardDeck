import AppKit
import SwiftUI

extension NSWindow {
    func center(on screen: NSScreen?) {
        guard let screen else { center(); return }
        let area = screen.visibleFrame
        setFrameOrigin(NSPoint(x: (area.midX - frame.width / 2).rounded(), y: (area.midY - frame.height / 2).rounded()))
    }
}

final class DeckPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class StageWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

class DragSurface: NSView {
    var cursor: NSCursor = .openHand
    var begin: (() -> Void)?
    var drag: ((CGPoint) -> Void)?
    var end: (() -> Void)?
    var doubleClick: (() -> Void)?
    private var didDoubleClick = false
    private var dragging = false
    private var initial = CGPoint.zero

    override func resetCursorRects() { addCursorRect(bounds, cursor: cursor) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        didDoubleClick = event.clickCount == 2 && doubleClick != nil
        if didDoubleClick { doubleClick?(); return }
        dragging = true
        initial = NSEvent.mouseLocation
        if cursor == .openHand { NSCursor.closedHand.push() }
        begin?()
    }
    override func mouseDragged(with event: NSEvent) {
        guard !didDoubleClick, dragging else { return }
        let position = NSEvent.mouseLocation
        drag?(CGPoint(x: position.x - initial.x, y: position.y - initial.y))
    }
    override func mouseUp(with event: NSEvent) {
        if dragging && cursor == .openHand { NSCursor.pop() }
        if !didDoubleClick && dragging { end?() }
        dragging = false
        didDoubleClick = false
    }
}

struct NativeHandle: NSViewRepresentable {
    let begin: () -> Void
    let drag: (CGPoint) -> Void
    let end: () -> Void
    var doubleClick: (() -> Void)? = nil
    func makeNSView(context: Context) -> DragSurface { DragSurface() }
    func updateNSView(_ view: DragSurface, context: Context) {
        view.begin = begin
        view.drag = drag
        view.end = end
        view.doubleClick = doubleClick
    }
}

final class SplitDividerView: DragSurface {
    private var hovering = false
    private var tracking: NSTrackingArea?
    var onCloseSplit: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        cursor = .resizeLeftRight
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        let equalItem = NSMenuItem(title: "恢复分屏等宽", action: #selector(handleEqualize), keyEquivalent: "")
        equalItem.target = self
        menu.addItem(equalItem)
        let closeItem = NSMenuItem(title: "关闭分屏", action: #selector(handleCloseSplit), keyEquivalent: "")
        closeItem.target = self
        menu.addItem(closeItem)
        return menu
    }

    @objc private func handleEqualize() { doubleClick?() }
    @objc private func handleCloseSplit() { onCloseSplit?() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(1.0 / 255.0).setFill()
        dirtyRect.fill()

        let pillHeight: CGFloat = hovering ? 52 : 32
        let pillWidth: CGFloat = hovering ? 4 : 3
        let pillRect = NSRect(
            x: (bounds.width - pillWidth) / 2,
            y: (bounds.height - pillHeight) / 2,
            width: pillWidth,
            height: pillHeight
        )
        let alpha: CGFloat = hovering ? 0.52 : 0.18
        NSColor.labelColor.withAlphaComponent(alpha).setFill()
        NSBezierPath(roundedRect: pillRect, xRadius: pillWidth / 2, yRadius: pillWidth / 2).fill()
    }
}

/// Hosts content directly inside a top-level `NSGlassEffectView` on macOS 26+ (without outer layer masking
/// that would clip Apple Liquid Glass optical refraction edges), falling back to `NSVisualEffectView` on macOS 14–25.
@MainActor
enum LiquidGlassContainer {
    static func wrap(_ content: NSView, cornerRadius: CGFloat, style: GlassStyle) -> NSView {
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: .zero)
            glass.cornerRadius = cornerRadius
            apply(style: style, to: glass)
            glass.contentView = content
            return glass
        }
        let blur = NSVisualEffectView(frame: .zero)
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.material = (style == .obsidianGlass) ? .hudWindow : .popover
        blur.wantsLayer = true
        blur.layer?.cornerRadius = cornerRadius
        blur.layer?.cornerCurve = .continuous
        blur.layer?.masksToBounds = true
        content.translatesAutoresizingMaskIntoConstraints = false
        blur.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: blur.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: blur.trailingAnchor),
            content.topAnchor.constraint(equalTo: blur.topAnchor),
            content.bottomAnchor.constraint(equalTo: blur.bottomAnchor)
        ])
        return blur
    }

    static func updateStyle(_ style: GlassStyle, in window: NSWindow) {
        if #available(macOS 26.0, *), let glass = window.contentView as? NSGlassEffectView {
            apply(style: style, to: glass)
        } else if let blur = window.contentView as? NSVisualEffectView {
            blur.material = (style == .obsidianGlass) ? .hudWindow : .popover
        }
    }

    @available(macOS 26.0, *)
    private static func apply(style: GlassStyle, to glass: NSGlassEffectView) {
        switch style {
        case .liquidRegular:
            glass.style = .regular
            glass.tintColor = nil
        case .liquidClear:
            glass.style = .clear
            glass.tintColor = nil
        case .obsidianGlass:
            glass.style = .regular
            glass.tintColor = NSColor(srgbRed: 0.05, green: 0.06, blue: 0.09, alpha: 0.34)
        }
    }
}

@MainActor
final class WorkspaceWindows {
    static let railCornerRadius: CGFloat = 24
    static let stageCornerRadius: CGFloat = 20

    let bar = DeckPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    let left = StageWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
    let right = StageWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
    let utility = StageWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
    let divider = DeckPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    let corner = DeckPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    var represented: [ObjectIdentifier: String] = [:]
    var suppressesPresentation = false
    var glassStyle: GlassStyle = .liquidRegular
    private var barHostedView: NSView?
    private var utilityHostedView: NSView?

    init() {
        for panel in [bar, divider, corner] {
            panel.hidesOnDeactivate = false
            panel.isFloatingPanel = true
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.isReleasedWhenClosed = false
            panel.animationBehavior = .none
        }
        bar.hasShadow = true
        bar.title = "AI 卡包 · 常驻卡槽"
        divider.hasShadow = false
        corner.hasShadow = false

        for (window, title) in [(left, "主舞台"), (right, "右侧舞台"), (utility, "工作台页面")] {
            window.title = "AI 卡包 · " + title
            window.isReleasedWhenClosed = false
            window.backgroundColor = .clear
            window.isOpaque = false
            window.hasShadow = true
            window.animationBehavior = .none
            window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        }
    }

    func setRailContent(_ view: NSView) {
        barHostedView = view
        applySurface(hosted: view, in: bar, radius: Self.railCornerRadius, style: glassStyle)
    }

    func setGlassContent(_ view: NSView, in window: NSWindow, radius: CGFloat) {
        if window === utility { utilityHostedView = view }
        applySurface(hosted: view, in: window, radius: radius, style: glassStyle)
    }

    private func applySurface(hosted: NSView, in window: NSWindow, radius: CGFloat, style: GlassStyle) {
        let slot = window.frame
        if style == .liquidClear {
            if window.contentView === hosted {
                window.contentView = nil
            } else if #available(macOS 26.0, *), let g = window.contentView as? NSGlassEffectView, g.contentView === hosted {
                LiquidGlassContainer.updateStyle(style, in: window)
                return
            }
            hosted.layer?.masksToBounds = false
            hosted.layer?.cornerRadius = 0
            window.contentView = LiquidGlassContainer.wrap(hosted, cornerRadius: radius, style: style)
        } else {
            // Unified solid surface across rail, settings, drafts, and stage cover (zero translucent background bleed-through).
            if #available(macOS 26.0, *), let g = window.contentView as? NSGlassEffectView, g.contentView === hosted {
                g.contentView = nil
            } else if let blur = window.contentView as? NSVisualEffectView, hosted.superview === blur {
                hosted.removeFromSuperview()
            }
            hosted.translatesAutoresizingMaskIntoConstraints = true
            hosted.autoresizingMask = [.width, .height]
            hosted.wantsLayer = true
            hosted.layer?.cornerRadius = radius
            hosted.layer?.cornerCurve = .continuous
            hosted.layer?.masksToBounds = true
            if window.contentView !== hosted {
                window.contentView = hosted
            }
        }
        if window.frame != slot { window.setFrame(slot, display: true) }
        window.invalidateShadow()
    }

    func applyGlassStyle(_ style: GlassStyle) {
        glassStyle = style
        if let barHostedView {
            applySurface(hosted: barHostedView, in: bar, radius: Self.railCornerRadius, style: style)
        }
        if let utilityHostedView, utility.isVisible {
            applySurface(hosted: utilityHostedView, in: utility, radius: Self.stageCornerRadius, style: style)
        }
        for window in [left, right] {
            LiquidGlassContainer.updateStyle(style, in: window)
        }
    }

    func roundCorners() {
        // For NSGlassEffectView windows, cornerRadius is owned natively by the glass view so refraction edges stay intact.
        for (window, radius) in [
            (left as NSWindow, Self.stageCornerRadius),
            (right as NSWindow, Self.stageCornerRadius),
            (utility as NSWindow, Self.stageCornerRadius)
        ] {
            if #available(macOS 26.0, *), window.contentView is NSGlassEffectView { continue }
            guard let view = window.contentView else { continue }
            view.wantsLayer = true
            guard let layer = view.layer else { continue }
            let all: CACornerMask = [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
            if layer.cornerRadius != radius || layer.maskedCorners != all || !layer.masksToBounds {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                layer.maskedCorners = all
                layer.cornerRadius = radius
                layer.cornerCurve = .continuous
                layer.masksToBounds = true
                CATransaction.commit()
            }
        }
    }

    func bringRailToFront() {
        guard !suppressesPresentation else { return }
        bar.orderFrontRegardless()
    }

    func levels(railPinned: Bool, contentPinned: Bool) {
        let railLevel: NSWindow.Level = railPinned ? .floating : .normal
        let contentLevel: NSWindow.Level = contentPinned ? .floating : .normal
        for panel in [bar, corner, divider] where panel.level != railLevel { panel.level = railLevel }
        for window in [left, right, utility] where window.level != contentLevel { window.level = contentLevel }
    }

    func captureVisibleOrigins() -> [(NSWindow, CGPoint)] {
        let all: [NSWindow] = [bar, left, right, divider, utility, corner]
        return all.compactMap { $0.isVisible ? ($0, $0.frame.origin) : nil }
    }

    /// Zero-redraw GPU-only origin shift during active dragging (120Hz silky smooth).
    func shiftVisibleOrigins(_ origins: [(NSWindow, CGPoint)], by delta: CGPoint) {
        for (window, start) in origins where window.isVisible {
            window.setFrameOrigin(NSPoint(x: (start.x + delta.x).rounded(), y: (start.y + delta.y).rounded()))
        }
    }

    func place(_ layout: StageLayout) {
        let placements: [(NSWindow, CGRect?)] = [
            (bar, layout.bar),
            (left, layout.left),
            (right, layout.right),
            (divider, layout.divider),
            (utility, layout.stage)
        ]
        for (window, frame) in placements {
            if let frame {
                if window.frame.size == frame.size {
                    if window.frame.origin != frame.origin {
                        window.setFrameOrigin(frame.origin)
                    }
                } else {
                    window.setFrame(frame, display: true)
                }
            } else if window.isVisible {
                window.orderOut(nil)
            }
        }
        let last = layout.right ?? layout.left
        let handle = CGRect(x: last.maxX - 14, y: last.minY, width: 14, height: 14)
        if corner.frame != handle { corner.setFrame(handle, display: false) }
    }

    func showTools(split: Bool, editing: Bool = false, showCornerHandle: Bool = true) {
        guard !suppressesPresentation else { return }
        if !bar.isVisible { bar.orderFrontRegardless() }
        if showCornerHandle && !corner.isVisible { corner.orderFrontRegardless() }
        if !showCornerHandle && corner.isVisible { corner.orderOut(nil) }
        if split && !editing && !divider.isVisible { divider.orderFrontRegardless() }
        if (!split || editing) && divider.isVisible { divider.orderOut(nil) }
    }

    func hide() {
        [bar as NSWindow, left, right, utility, divider, corner].forEach { $0.orderOut(nil) }
    }

    func content(_ window: NSWindow, key: String, useGlass: Bool = false, make: () -> NSView) {
        let identity = ObjectIdentifier(window)
        if represented[identity] != key || window.contentView == nil {
            let content = make()
            if let previous = content.window, previous !== window {
                if previous.contentView === content {
                    previous.contentView = nil
                    represented.removeValue(forKey: ObjectIdentifier(previous))
                } else if #available(macOS 26.0, *), let g = previous.contentView as? NSGlassEffectView, g.contentView === content {
                    g.contentView = nil
                    previous.contentView = nil
                    represented.removeValue(forKey: ObjectIdentifier(previous))
                }
            }
            let slot = window.frame
            if useGlass && glassStyle == .liquidClear {
                window.contentView = LiquidGlassContainer.wrap(content, cornerRadius: Self.stageCornerRadius, style: glassStyle)
            } else {
                window.contentView = content
                roundCorners()
            }
            if window.frame != slot { window.setFrame(slot, display: true) }
            represented[identity] = key
            window.invalidateShadow()
        }
        if !suppressesPresentation && !window.isVisible { window.orderFrontRegardless() }
    }
}

final class ResizeHandle: DragSurface {
    private static let diagonal: NSCursor = {
        if #available(macOS 15.0, *) { return .frameResize(position: .bottomRight, directions: .all) }
        let icon = NSImage(systemSymbolName: "arrow.up.left.and.arrow.down.right", accessibilityDescription: nil)
            ?? NSCursor.crosshair.image
        return NSCursor(image: icon, hotSpot: NSPoint(x: icon.size.width / 2, y: icon.size.height / 2))
    }()

    override func resetCursorRects() { addCursorRect(bounds, cursor: Self.diagonal) }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(1.0 / 255.0).setFill()
        dirtyRect.fill()
    }
}
