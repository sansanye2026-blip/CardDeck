import AppKit
@preconcurrency import ApplicationServices

// AX uses the upper-left of the primary display even for windows on other screens.
enum DesktopCoordinates {
    static func flipped(_ rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    /// A cross-display titlebar drop can briefly publish the native launch size.
    /// A nil translation screen marks an actual edge resize or an unobserved gesture.
    static func releasedFrame(reported: CGRect, lastHeld: CGRect?, translationScreen: CGRect?,
                              lastPointer: CGPoint?, drop: CGPoint) -> CGRect {
        guard let held = lastHeld, let source = translationScreen, !source.contains(drop),
              let lastPointer,
              abs(reported.width - held.width) > 2 || abs(reported.height - held.height) > 2 else { return reported }
        return held.offsetBy(dx: drop.x - lastPointer.x, dy: drop.y - lastPointer.y)
    }

    /// Returns true if `pointer` (AppKit bottom-left screen coordinates) falls inside the top titlebar
    /// drag band or near any of the four window borders/corners (resize handles) of `appFrame`.
    static func isWindowManipulationPoint(_ pointer: CGPoint, for appFrame: CGRect) -> Bool {
        let outer = appFrame.insetBy(dx: -18, dy: -18)
        guard outer.contains(pointer) else { return false }
        // Top titlebar / toolbar drag zone (covers native macOS titlebars + Electron unified headers)
        if pointer.y >= appFrame.maxY - 80 && pointer.y <= appFrame.maxY + 14 {
            return true
        }
        // Any window edge or corner resize zone
        let inner = appFrame.insetBy(dx: 18, dy: 18)
        return inner.isNull || !inner.contains(pointer)
    }
}

/// Public CoreGraphics compositor window queries (0-IPC against Electron/Chromium during live titlebar drags).
private enum DesktopCG {
    static func findWindowID(pid: pid_t, matching expected: CGRect?) -> CGWindowID? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        var bestID: CGWindowID?
        var bestScore = CGFloat.greatestFiniteMagnitude
        var fallbackID: CGWindowID?
        var fallbackArea: CGFloat = 0

        for entry in list {
            guard let ownerPID = entry[kCGWindowOwnerPID as String] as? pid_t, ownerPID == pid,
                  let layer = entry[kCGWindowLayer as String] as? Int, layer == 0,
                  let num = entry[kCGWindowNumber as String] as? CGWindowID,
                  let dict = entry[kCGWindowBounds as String] as? NSDictionary else { continue }
            var rect = CGRect.zero
            guard CGRectMakeWithDictionaryRepresentation(dict, &rect),
                  rect.width >= 120, rect.height >= 100 else { continue }
            let area = rect.width * rect.height
            if area > fallbackArea {
                fallbackArea = area
                fallbackID = num
            }
            if let expected {
                let score = abs(rect.minX - expected.minX) + abs(rect.minY - expected.minY) +
                    abs(rect.width - expected.width) + abs(rect.height - expected.height)
                if score < bestScore {
                    bestScore = score
                    bestID = num
                }
            }
        }
        if let bestID, bestScore < 120 { return bestID }
        return fallbackID
    }

    static func bounds(for windowID: CGWindowID) -> CGRect? {
        guard let list = CGWindowListCopyWindowInfo(.optionIncludingWindow, windowID) as? [[String: Any]],
              let entry = list.first,
              let dict = entry[kCGWindowBounds as String] as? NSDictionary else { return nil }
        var rect = CGRect.zero
        guard CGRectMakeWithDictionaryRepresentation(dict, &rect),
              rect.width >= 80, rect.height >= 80 else { return nil }
        return rect
    }
}

private enum DesktopAX {
    static func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }

    static func frame(_ window: AXUIElement, validateCached: Bool = false) -> CGRect? {
        var result: CFArray?
        let keys = (validateCached ? [kAXPositionAttribute, kAXSizeAttribute, kAXMinimizedAttribute]
                                   : [kAXPositionAttribute, kAXSizeAttribute]) as CFArray
        guard AXUIElementCopyMultipleAttributeValues(window, keys, [], &result) == .success,
              let values = result as? [CFTypeRef], values.count == (validateCached ? 3 : 2) else { return nil }
        if validateCached, values[2] as? Bool != false { return nil }
        let p = values[0], s = values[1]
        guard CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &point),
              AXValueGetValue(s as! AXValue, .cgSize, &size), size.width > 0, size.height > 0 else { return nil }
        return CGRect(origin: point, size: size)
    }

    static func select(pid: pid_t, excluding: [AXUIElement]) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        guard let windows = attribute(app, kAXWindowsAttribute) as? [AXUIElement] else { return nil }
        var choices: [(window: AXUIElement, minimized: Bool, main: Bool, area: CGFloat)] = []
        for win in windows where !excluding.contains(where: { CFEqual($0, win) }) {
            AXUIElementSetMessagingTimeout(win, 0.25)
            guard attribute(win, kAXRoleAttribute) as? String == kAXWindowRole,
                  attribute(win, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
                  let frame = frame(win) else { continue }
            choices.append((win,
                            attribute(win, kAXMinimizedAttribute) as? Bool == true,
                            attribute(win, kAXMainAttribute) as? Bool == true,
                            frame.width * frame.height))
        }
        let best = choices.sorted {
            if $0.minimized != $1.minimized { return !$0.minimized }
            if $0.main != $1.main { return $0.main }
            return $0.area > $1.area
        }.first
        if let best, best.minimized {
            AXUIElementSetAttributeValue(best.window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
        return best?.window
    }

    struct Placement {
        var actual: CGRect?
        var message: String?
        var succeeded: Bool
    }

    static let fullScreenAttribute = "AXFullScreen"

    /// Raises any active sheets, login popups, or dialog windows of `pid` above `parent`
    /// so modal/auth prompts are never buried when CardDeck refocuses the hosted main window.
    static func raiseAuxiliaryWindows(pid: pid_t, parent: AXUIElement) {
        if let sheets = attribute(parent, "AXSheets") as? [AXUIElement] {
            for sheet in sheets { AXUIElementPerformAction(sheet, kAXRaiseAction as CFString) }
        }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.08)
        guard let windows = attribute(app, kAXWindowsAttribute) as? [AXUIElement], windows.count > 1 else { return }
        let auxSubroles: Set<String> = [
            kAXDialogSubrole, kAXSystemDialogSubrole, kAXFloatingWindowSubrole, kAXSystemFloatingWindowSubrole
        ]
        for win in windows where !CFEqual(win, parent) {
            AXUIElementSetMessagingTimeout(win, 0.06)
            if let sub = attribute(win, kAXSubroleAttribute) as? String, auxSubroles.contains(sub) {
                AXUIElementPerformAction(win, kAXRaiseAction as CFString)
            }
        }
    }

    static func isFullScreen(_ window: AXUIElement) -> Bool {
        (attribute(window, fullScreenAttribute) as? Bool) == true
    }

    @discardableResult
    static func exitFullScreen(_ window: AXUIElement) -> Bool {
        guard isFullScreen(window) else { return false }
        let ok = AXUIElementSetAttributeValue(window, fullScreenAttribute as CFString, kCFBooleanFalse) == .success
        guard ok else { return false }
        // Wait briefly on the AX worker queue for macOS's Full Screen Space exit transition to finish.
        for _ in 0..<28 {
            Thread.sleep(forTimeInterval: 0.05)
            if !isFullScreen(window) {
                Thread.sleep(forTimeInterval: 0.14)
                return true
            }
        }
        return !isFullScreen(window)
    }

    static func place(_ window: AXUIElement, in rect: CGRect, validateCached: Bool) -> Placement? {
        if isFullScreen(window) {
            _ = exitFullScreen(window)
        }
        let existing = frame(window, validateCached: validateCached)
        if validateCached, existing == nil { return nil }
        if let existing, existing == rect {
            return Placement(actual: existing, message: nil, succeeded: true)
        }
        var origin = rect.origin
        var size = rect.size
        guard let point = AXValueCreate(.cgPoint, &origin), let extent = AXValueCreate(.cgSize, &size) else {
            return Placement(message: "无法转换窗口位置。", succeeded: false)
        }
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, point)
        let resized = AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, extent)
        let moved = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, point)
        guard let actual = frame(window) else {
            return Placement(message: "无法读取主窗口，请检查辅助功能权限，再点归位。", succeeded: false)
        }
        if actual.width > rect.width + 4 || actual.height > rect.height + 4 {
            let info = "此应用当前可用的最小窗口约为 \(Int(actual.width)) × \(Int(actual.height)) 点，可调整分屏比例或舞台大小。"
            return Placement(actual: actual, message: info, succeeded: true)
        }
        let close = abs(actual.width - rect.width) <= 4 && abs(actual.height - rect.height) <= 4
        let aligned = abs(actual.minX - rect.minX) <= 4 && abs(actual.minY - rect.minY) <= 4
        if (!aligned && moved != .success) || (!close && resized != .success) {
            return Placement(actual: actual, message: "应用拒绝移动或缩放窗口。可退出它的全屏模式后归位。", succeeded: false)
        }
        let info = aligned && close ? nil : "应用调整了窗口边界，可更改舞台大小或重新归位。"
        return Placement(actual: actual, message: info, succeeded: true)
    }
}

private final class DockTicket: @unchecked Sendable {
    private let lock = NSLock()
    private var active = true
    var isActive: Bool { lock.withLock { active } }
    func cancel() { lock.withLock { active = false } }
}

private final class AXWatch: @unchecked Sendable {
    let observer: AXObserver
    let window: AXUIElement
    let source: CFRunLoopSource
    var notify: ((String) -> Void)?
    private var attached = false

    /// Runs all blocking `AXObserverCreate` + 5× `AXObserverAddNotification` IPCs off `@MainActor` (on `slot.queue`).
    init?(pid: pid_t, window: AXUIElement) {
        var observer: AXObserver?
        guard AXObserverCreate(pid, { _, _, event, refcon in
            guard let refcon else { return }
            let watch = Unmanaged<AXWatch>.fromOpaque(refcon).takeUnretainedValue()
            watch.notify?(event as String)
        }, &observer) == .success, let observer else { return nil }
        self.observer = observer
        self.window = window
        source = AXObserverGetRunLoopSource(observer)
        for event in [kAXWindowMovedNotification, kAXWindowResizedNotification, kAXMovedNotification,
                      kAXResizedNotification, kAXUIElementDestroyedNotification] {
            AXObserverAddNotification(observer, window, event as CFString, Unmanaged.passUnretained(self).toOpaque())
        }
    }

    @MainActor
    func attach(notify: @escaping (String) -> Void) {
        self.notify = notify
        guard !attached else { return }
        attached = true
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }

    deinit {
        if attached {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
    }
}

@MainActor
final class DesktopEngine {
    enum SwitchStage: String { case focusIssued, placed, oldHidden }

    var onChange: (() -> Void)?
    var onSnapBack: (() -> Void)?
    var onFullScreenIntercept: ((UUID) -> Void)?
    var onExternalActivate: ((UUID) -> Void)?
    var onWindowDocked: ((UUID, CGWindowID) -> Void)?
    var onAppTerminated: (([UUID], pid_t) -> Void)?
    var onSwitchStage: ((UUID, SwitchStage, TimeInterval) -> Void)?
    enum FollowPhase { case moved, dragging, released(CGPoint) }
    var onFollow: ((UUID, CGRect, FollowPhase) -> Void)?
    var isFollowingDrag: Bool { slots.values.contains { $0.followingDrag } }
    var followsExternal = true {
        didSet {
            if followsExternal {
                if !stageSuspended && visible.contains(where: { slots[$0]?.state == .docked }) {
                    startGeometryClock()
                }
            } else {
                stopGeometryClock()
            }
        }
    }

    private final class Slot {
        var ticket = DockTicket()
        var task: Task<Void, Never>?
        var timeout: Task<Void, Never>?
        var follow: Task<Void, Never>?
        var geometryDirty = false
        var geometryUseLiveCG = false
        var followingDrag = false
        var handlingFullScreen = false
        var reportSnapBack = false
        var releasePoint: CGPoint?
        var translationScreen: CGRect?
        var lastDragPointer: CGPoint?
        var lastGeometryProbe = 0.0
        var reportedExternalFrame: CGRect?
        var focusRepair: Task<Void, Never>?
        var focusWasGranted = false
        var focusTicket = DockTicket()
        var watch: AXWatch?
        var app: NSRunningApplication?
        var window: AXUIElement?
        var cachedWindow: AXUIElement?
        var cgWindowID: CGWindowID?
        var target = CGRect.zero
        var lastActual: CGRect?
        var lastSent = 0.0
        var ignoreUntil = 0.0
        var focus = false
        var state = CardStatus.idle
        var message: String?
        let queue = DispatchQueue(label: "com.sansanye.carddeck.windowAX", qos: .userInteractive)

        func stop(keepingWindowWatch: Bool = false) {
            ticket.cancel()
            task?.cancel()
            timeout?.cancel()
            follow?.cancel()
            focusRepair?.cancel()
            focusTicket.cancel()
            task = nil
            timeout = nil
            follow = nil
            geometryDirty = false
            geometryUseLiveCG = false
            followingDrag = false
            handlingFullScreen = false
            reportSnapBack = false
            releasePoint = nil
            translationScreen = nil
            lastDragPointer = nil
            reportedExternalFrame = nil
            if !keepingWindowWatch {
                watch = nil
                cgWindowID = nil
            }
            window = nil
            focus = false
            focusWasGranted = false
        }

        func work<T>(_ block: @escaping () -> T) async -> T {
            await withCheckedContinuation { continuation in
                queue.async { continuation.resume(returning: block()) }
            }
        }
    }

    private var slots: [UUID: Slot] = [:]
    private var cards: [CardItem] = []
    private var visible = Set<UUID>()
    private var popped = Set<UUID>()
    private var hiddenByUs: [pid_t: NSRunningApplication] = [:]
    private var lastUnhideRequest: [pid_t: TimeInterval] = [:]
    private var settlingLaunches: [UUID: Task<Void, Never>] = [:]
    private var exclusive = true
    private var deferActiveHideUntil = 0.0
    private var deferredHide: Task<Void, Never>?
    private var waitingToHide: [pid_t: NSRunningApplication] = [:]
    private var hidden = false
    private var utilityVisible = false
    private var stageSuspended: Bool { hidden || utilityVisible }
    private var stopped = false
    private var observers: [NSObjectProtocol] = []
    private var dragMonitor: Any?
    private var dragPollTimer: Timer?
    private var dragSettleTask: Task<Void, Never>?
    private var activeDragCardIDs = Set<UUID>()
    private var lastInternalActivation = 0.0
    private var cachedApps: [UUID: NSRunningApplication] = [:]
    private var missingAppIDs = Set<UUID>()
    private var cachedWindowChoices: [UUID: [WindowChoice]] = [:]
    private var cachedWindowHandles: [UUID: [String: AXUIElement]] = [:]
    private var lastWindowChoiceProbe: [UUID: TimeInterval] = [:]
    private let windowChoiceQueue = DispatchQueue(label: "com.sansanye.carddeck.windowChoices", qos: .userInitiated)
    private var launchGeneration: [UUID: UInt64] = [:]
    private var activeColdLaunch: [UUID: (generation: UInt64, preExistingPIDs: Set<pid_t>)] = [:]
    private var cancelledColdLaunch: [UUID: (generation: UInt64, preExistingPIDs: Set<pid_t>)] = [:]

    init() {
        let center = NSWorkspace.shared.notificationCenter
        let events = [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                      NSWorkspace.didHideApplicationNotification, NSWorkspace.didUnhideApplicationNotification,
                      NSWorkspace.didActivateApplicationNotification]
        for event in events {
            observers.append(center.addObserver(forName: event, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self, !self.stopped else { return }
                    if event == NSWorkspace.didLaunchApplicationNotification {
                        self.missingAppIDs.removeAll()
                    }
                    if event == NSWorkspace.didTerminateApplicationNotification,
                       let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                        self.terminated(app)
                    }
                    if event == NSWorkspace.didActivateApplicationNotification,
                       let front = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, front.isActive {
                        self.respectForegroundChange(to: front)
                        if !self.waitingToHide.isEmpty { self.drainPendingHides() }
                        self.syncActivatedManagedApp(front)
                    }
                    self.onChange?()
                }
            })
        }
    }

    /// Pure helper for matching a running application to a desktop card.
    /// When `card.appPath` points to an existing bundle on disk, exact standardized URL matching takes strict
    /// precedence over `bundleIdentifier` so multiple copies/versions of the same bundle ID never collide.
    nonisolated static func matchesApplication(
        appBundleURL: URL?,
        appBundleIdentifier: String?,
        cardAppPath: String?,
        cardBundleIdentifier: String?,
        cardAppPathExists: Bool
    ) -> Bool {
        if let path = cardAppPath, !path.isEmpty {
            let expectedURL = URL(fileURLWithPath: path).standardizedFileURL
            if let actualURL = appBundleURL?.standardizedFileURL, actualURL == expectedURL {
                return true
            }
            if cardAppPathExists {
                return false
            }
        }
        if let bid = cardBundleIdentifier, !bid.isEmpty, appBundleIdentifier == bid {
            return true
        }
        return false
    }

    private func appMatchesCard(_ app: NSRunningApplication, _ card: CardItem) -> Bool {
        let pathExists = card.appPath.map { !$0.isEmpty && FileManager.default.fileExists(atPath: $0) } ?? false
        return Self.matchesApplication(
            appBundleURL: app.bundleURL,
            appBundleIdentifier: app.bundleIdentifier,
            cardAppPath: card.appPath,
            cardBundleIdentifier: card.bundleIdentifier,
            cardAppPathExists: pathExists
        )
    }

    private func matchingRunningPIDs(for card: CardItem) -> Set<pid_t> {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        return Set(
            NSWorkspace.shared.runningApplications
                .filter { !$0.isTerminated && $0.processIdentifier != selfPID && appMatchesCard($0, card) }
                .map(\.processIdentifier)
        )
    }

    private func application(for card: CardItem) -> NSRunningApplication? {
        if let app = slots[card.id]?.app, !app.isTerminated { return app }
        if let cached = cachedApps[card.id], !cached.isTerminated { return cached }
        if missingAppIDs.contains(card.id) { return nil }
        if let path = card.appPath, !path.isEmpty {
            let url = URL(fileURLWithPath: path).standardizedFileURL
            if let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleURL?.standardizedFileURL == url && !$0.isTerminated }) {
                cachedApps[card.id] = app
                return app
            }
            if FileManager.default.fileExists(atPath: path) {
                missingAppIDs.insert(card.id)
                return nil
            }
        }
        if let id = card.bundleIdentifier, !id.isEmpty,
           let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first(where: { !$0.isTerminated }) {
            cachedApps[card.id] = app
            return app
        }
        missingAppIDs.insert(card.id)
        return nil
    }

    private func terminated(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        hiddenByUs.removeValue(forKey: pid)
        lastUnhideRequest.removeValue(forKey: pid)
        var terminatedIDs = Set<UUID>()
        for (id, cached) in cachedApps where cached == app {
            cachedApps.removeValue(forKey: id)
            cachedWindowChoices.removeValue(forKey: id)
            cachedWindowHandles.removeValue(forKey: id)
            lastWindowChoiceProbe.removeValue(forKey: id)
            terminatedIDs.insert(id)
        }
        for (id, slot) in slots where slot.app == app {
            terminatedIDs.insert(id)
        }
        for card in cards where appMatchesCard(app, card) {
            terminatedIDs.insert(card.id)
        }
        for id in terminatedIDs {
            popped.remove(id)
            cachedWindowChoices.removeValue(forKey: id)
            cachedWindowHandles.removeValue(forKey: id)
            lastWindowChoiceProbe.removeValue(forKey: id)
        }
        missingAppIDs.removeAll()
        for slot in slots.values where slot.app == app {
            slot.stop()
            slot.state = .idle
            slot.message = nil
            slot.app = nil
            slot.cachedWindow = nil
        }
        if !terminatedIDs.isEmpty {
            onAppTerminated?(Array(terminatedIDs), pid)
        }
    }

    func status(_ card: CardItem) -> CardStatus {
        if popped.contains(card.id) { return .poppedOut }
        if let slot = slots[card.id], !stageSuspended && visible.contains(card.id),
           slot.state == .launching || slot.state == .failed { return slot.state }
        guard let app = application(for: card) else { return .idle }
        if let slot = slots[card.id], slot.state == .docked, visible.contains(card.id), !stageSuspended, !app.isHidden { return .docked }
        return .running
    }

    /// A cached real window is already coming forward. Raising a fresh cover here
    /// would add a competing WindowServer transaction during the focus handoff.
    func hasWarmPresentation(_ card: CardItem) -> Bool {
        guard !stageSuspended, visible.contains(card.id), let slot = slots[card.id] else { return false }
        return slot.state == .launching && (slot.cachedWindow != nil || application(for: card) != nil)
    }

    func detail(_ card: CardItem) -> String? { slots[card.id]?.message }

    func observedFrame(for card: CardItem) -> CGRect? {
        guard !stageSuspended, visible.contains(card.id), let slot = slots[card.id], slot.state == .docked,
              let actual = slot.lastActual, let primary = NSScreen.screens.first else { return nil }
        return DesktopCoordinates.flipped(actual, primaryHeight: primary.frame.height)
    }

    func cgWindowID(for card: CardItem) -> CGWindowID? {
        slots[card.id]?.cgWindowID
    }

    func processID(for card: CardItem) -> pid_t? {
        guard card.kind == .desktopApp else { return nil }
        if let app = slots[card.id]?.app, !app.isTerminated { return app.processIdentifier }
        return application(for: card)?.processIdentifier
    }

    struct WindowChoice: Identifiable, Equatable {
        let id: String
        let index: Int
        let title: String
        let isSelected: Bool
    }

    /// Pure identity matcher so closing one window never redirects a menu click to an unrelated window at the old index.
    nonisolated static func resolveWindowChoiceIndex(targetID: String, liveIDs: [String]) -> Int? {
        liveIDs.firstIndex(of: targetID)
    }

    /// Instant O(1) read of cached window list — zero MainActor AX IPCs during SwiftUI body evaluation.
    func cachedWindows(for card: CardItem) -> [WindowChoice] {
        cachedWindowChoices[card.id] ?? []
    }

    /// Asynchronously refreshes multi-window choices off the MainActor (throttled to 3s per card).
    func refreshWindowChoicesAsync(for card: CardItem, force: Bool = false) {
        guard card.kind == .desktopApp, AXIsProcessTrusted(), let app = application(for: card) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if !force, let last = lastWindowChoiceProbe[card.id], now - last < 3.0 { return }
        lastWindowChoiceProbe[card.id] = now
        let pid = app.processIdentifier
        let cardID = card.id
        let cardName = card.name
        let current = slots[cardID]?.window ?? slots[cardID]?.cachedWindow
        let existingHandles = cachedWindowHandles[cardID] ?? [:]
        windowChoiceQueue.async { [weak self] in
            let axApp = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(axApp, 0.15)
            guard let list = DesktopAX.attribute(axApp, kAXWindowsAttribute) as? [AXUIElement] else { return }
            var choices: [WindowChoice] = []
            var handles: [String: AXUIElement] = [:]
            var idx = 0
            for win in list {
                AXUIElementSetMessagingTimeout(win, 0.1)
                guard DesktopAX.attribute(win, kAXRoleAttribute) as? String == kAXWindowRole,
                      DesktopAX.attribute(win, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
                      DesktopAX.frame(win) != nil else { continue }
                let rawTitle = (DesktopAX.attribute(win, kAXTitleAttribute) as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let label = rawTitle.isEmpty ? "\(cardName) 窗口 \(idx + 1)" : rawTitle
                let stableID: String = {
                    if let matched = existingHandles.first(where: { CFEqual($0.value, win) }) {
                        return matched.key
                    }
                    let base = "\(pid)-\(CFHash(win))"
                    var candidate = base
                    var suffix = 1
                    while handles[candidate] != nil {
                        candidate = "\(base)-\(suffix)"
                        suffix += 1
                    }
                    return candidate
                }()
                let selected = current.map { CFEqual($0, win) } ?? false
                choices.append(WindowChoice(id: stableID, index: idx, title: label, isSelected: selected))
                handles[stableID] = win
                idx += 1
            }
            Task { @MainActor [weak self] in
                guard let self, !self.stopped else { return }
                self.cachedWindowHandles[cardID] = handles
                if self.cachedWindowChoices[cardID] != choices {
                    self.cachedWindowChoices[cardID] = choices
                    self.onChange?()
                }
            }
        }
    }

    @discardableResult
    func selectWindow(for card: CardItem, choiceID: String, rect: CGRect) -> Bool {
        guard card.kind == .desktopApp, AXIsProcessTrusted(), let app = application(for: card) else { return false }
        guard let expected = cachedWindowHandles[card.id]?[choiceID] else {
            refreshWindowChoicesAsync(for: card, force: true)
            return false
        }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(axApp, 0.2)
        guard let list = DesktopAX.attribute(axApp, kAXWindowsAttribute) as? [AXUIElement] else {
            refreshWindowChoicesAsync(for: card, force: true)
            return false
        }
        var chosen: AXUIElement?
        for win in list {
            AXUIElementSetMessagingTimeout(win, 0.15)
            guard DesktopAX.attribute(win, kAXRoleAttribute) as? String == kAXWindowRole,
                  DesktopAX.attribute(win, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
                  DesktopAX.frame(win) != nil else { continue }
            if CFEqual(win, expected) {
                chosen = win
                break
            }
        }
        guard let chosen else {
            refreshWindowChoicesAsync(for: card, force: true)
            return false
        }
        let slot = slots[card.id] ?? Slot()
        slot.stop()
        slot.ticket = DockTicket()
        slot.focusTicket = DockTicket()
        slot.app = app
        slot.window = chosen
        slot.cachedWindow = chosen
        slot.target = rect
        slot.focus = true
        slot.state = .launching
        slots[card.id] = slot
        popped.remove(card.id)
        unhide(app)
        beginActivation(app, cardID: card.id)
        schedulePlacement(slot, card: card)
        refreshWindowChoicesAsync(for: card, force: true)
        onChange?()
        return true
    }

    private func fail(_ slot: Slot, _ message: String) {
        slot.stop()
        slot.state = .failed
        slot.cachedWindow = nil
        slot.message = message
        onChange?()
    }

    private func hide(_ app: NSRunningApplication) {
        guard app.processIdentifier != ProcessInfo.processInfo.processIdentifier, !app.isTerminated, !app.isHidden else { return }
        // AppKit can report false before WindowServer publishes the new hidden state.
        // Remember ownership from the pre-request state for a reliable later restore.
        hiddenByUs[app.processIdentifier] = app
        lastUnhideRequest.removeValue(forKey: app.processIdentifier)
        app.hide()
        if let probe = onSwitchStage, let card = cards.first(where: { appMatchesCard(app, $0) }) {
            probe(card.id, .oldHidden, ProcessInfo.processInfo.systemUptime)
        }
    }

    private func unhide(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        let now = ProcessInfo.processInfo.systemUptime
        if (app.isHidden || hiddenByUs[pid] != nil), now - (lastUnhideRequest[pid] ?? 0) > 0.05 {
            app.unhide()
            lastUnhideRequest[pid] = now
        }
        hiddenByUs.removeValue(forKey: pid)
    }

    /// Apply policy to app identities, not card IDs: two cards may refer to one process.
    func reconcile(cards: [CardItem], visible: Set<UUID>, exclusive: Bool) {
        guard !stopped else { return }
        let previousCards = self.cards
        self.cards = cards.filter { $0.kind == .desktopApp }
        for card in self.cards {
            guard let old = previousCards.first(where: { $0.id == card.id }),
                  card.bundleIdentifier != old.bundleIdentifier || card.appPath != old.appPath else { continue }
            slots.removeValue(forKey: card.id)?.stop()
            cachedApps.removeValue(forKey: card.id)
            missingAppIDs.remove(card.id)
            cachedWindowChoices.removeValue(forKey: card.id)
            popped.remove(card.id)
            settlingLaunches.removeValue(forKey: card.id)?.cancel()
        }
        if self.visible != visible && !stageSuspended && self.cards.contains(where: { visible.contains($0.id) }) {
            // Hiding the frontmost app makes macOS activate a fallback. Let the
            // incoming window take focus before hiding its predecessor.
            deferActiveHideUntil = ProcessInfo.processInfo.systemUptime + 0.25
        }
        self.visible = visible
        self.exclusive = exclusive
        if stageSuspended || !self.cards.contains(where: { visible.contains($0.id) }) {
            stopGeometryClock()
        }
        let ids = Set(self.cards.map(\.id))
        popped.formIntersection(ids)
        for id in Array(slots.keys) where !ids.contains(id) || !visible.contains(id) {
            guard let slot = slots[id] else { continue }
            if slot.state == .launching, ids.contains(id) { monitorLateLaunch(id) }
            slot.stop(keepingWindowWatch: ids.contains(id) && slot.cachedWindow != nil)
            slot.state = .idle
            slot.message = nil
            if !ids.contains(id) { slots.removeValue(forKey: id) }
        }
        updateHiding()
    }

    // Some apps reveal their first window several seconds after launch completes,
    // undoing an earlier hide. Respect the current selection throughout that interval.
    private func monitorLateLaunch(_ id: UUID) {
        settlingLaunches[id]?.cancel()
        settlingLaunches[id] = Task { [weak self] in
            let deadline = ProcessInfo.processInfo.systemUptime + 15
            while !Task.isCancelled, ProcessInfo.processInfo.systemUptime < deadline {
                guard let self, !self.stopped, !self.popped.contains(id),
                      let card = self.cards.first(where: { $0.id == id }),
                      (self.stageSuspended && self.visible.contains(id)) ||
                      (self.exclusive && !self.visible.contains(id) && card.autoHideWhenInactive)
                else { break }
                if let app = self.application(for: card), !app.isHidden { self.updateHiding() }
                try? await Task.sleep(nanoseconds: 150_000_000)
            }
            if !Task.isCancelled { self?.settlingLaunches.removeValue(forKey: id) }
        }
    }

    private func updateHiding() {
        waitingToHide.removeAll(keepingCapacity: true)
        let trusted = AXIsProcessTrusted()
        if !trusted && !hidden {
            for app in hiddenByUs.values { unhide(app) }
            return
        }
        let pairs = cards.compactMap { card in application(for: card).map { (card, $0) } }
        let protected = Set(pairs.filter { popped.contains($0.0.id) || visible.contains($0.0.id) }.map { $0.1.processIdentifier })
        let detached = Set(pairs.filter { popped.contains($0.0.id) }.map { $0.1.processIdentifier })
        var hidePIDs = Set<pid_t>()
        for (card, app) in pairs where !detached.contains(app.processIdentifier) {
            let pid = app.processIdentifier
            if hidden {
                hidePIDs.insert(pid)
                hide(app)
            } else if stageSuspended && visible.contains(card.id) {
                hidePIDs.insert(pid)
                hide(app)
            } else if trusted && exclusive && card.autoHideWhenInactive && !protected.contains(pid) {
                hidePIDs.insert(pid)
                if !stageSuspended && app.isActive && ProcessInfo.processInfo.systemUptime < deferActiveHideUntil {
                    waitingToHide[pid] = app
                } else {
                    hide(app)
                }
            }
        }
        for (pid, app) in hiddenByUs where !hidePIDs.contains(pid) {
            unhide(app)
        }
        drainPendingHides()
    }

    // Once the old process has yielded focus, hide it immediately. The short
    // fallback samples just that PID if Workspace coalesces activation events.
    private func drainPendingHides() {
        guard !stopped, !waitingToHide.isEmpty else { return }
        let now = ProcessInfo.processInfo.systemUptime
        for (pid, app) in waitingToHide where !app.isActive || now >= deferActiveHideUntil {
            waitingToHide.removeValue(forKey: pid)
            hide(app)
        }
        guard !waitingToHide.isEmpty, deferredHide == nil else { return }
        deferredHide = Task { [weak self] in
            // 30ms fallback poll (didActivateApplicationNotification already drains hides instantaneously!)
            try? await Task.sleep(nanoseconds: 30_000_000)
            guard !Task.isCancelled, let self else { return }
            self.deferredHide = nil
            self.drainPendingHides()
        }
    }

    /// Pure decision rule for late `openApplication` arrivals after a user called `quit` during `.launching`.
    nonisolated static func shouldTerminateLateColdLaunch(
        cancelledGeneration: UInt64?,
        launchGeneration: UInt64,
        arrivedPID: pid_t,
        selfPID: pid_t,
        preExistingPIDs: Set<pid_t>
    ) -> Bool {
        guard let cancelledGeneration, cancelledGeneration == launchGeneration else { return false }
        guard arrivedPID != selfPID else { return false }
        return !preExistingPIDs.contains(arrivedPID)
    }

    func present(_ card: CardItem, rect: CGRect, focus: Bool, allowLaunch: Bool = true) {
        guard card.kind == .desktopApp, !stopped, !stageSuspended, visible.contains(card.id), !popped.contains(card.id) else { return }
        if focus { cancelFocusRequests() }
        let slot = slots[card.id] ?? Slot()
        slot.focusRepair?.cancel()
        slot.focusTicket.cancel()
        slot.focusTicket = DockTicket()
        slot.focusWasGranted = false
        slots[card.id] = slot
        slot.target = rect
        slot.focus = focus
        if slot.state == .launching && slot.ticket.isActive { return }
        guard AXIsProcessTrusted() else {
            fail(slot, "请先在系统设置中为 AI 卡包开启辅助功能权限。")
            return
        }
        if slot.state == .docked, let app = slot.app, !app.isTerminated, slot.window != nil {
            unhide(app)
            if focus { beginActivation(app, cardID: card.id) }
            schedulePlacement(slot, card: card)
            return
        }

        let existingApp = application(for: card)
        if existingApp == nil && !allowLaunch {
            slot.stop()
            slot.state = .idle
            slot.message = nil
            onChange?()
            return
        }

        slot.stop(keepingWindowWatch: slot.cachedWindow != nil)
        slot.focusTicket = DockTicket()
        slot.ticket = DockTicket()
        let ticket = slot.ticket
        slot.focus = focus
        slot.state = .launching
        slot.message = nil
        let deadline = ProcessInfo.processInfo.systemUptime + 15
        slot.timeout = Task { [weak self, weak slot] in
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            guard !Task.isCancelled, let self, let slot, ticket.isActive else { return }
            self.fail(slot, "等待主窗口超时。请在应用里打开一个标准窗口，然后点归位。")
        }
        if slot.cachedWindow == nil || existingApp == nil { onChange?() }
        if let app = existingApp {
            guard app.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
                fail(slot, "无法将卡包本身作为托管窗口。")
                return
            }
            if let cached = slot.cachedWindow, slot.app == app {
                unhide(app)
                if focus { beginActivation(app, cardID: card.id) }
                slot.window = cached
                schedulePlacement(slot, card: card, recoverCachedWindow: true)
            } else {
                waitForWindow(card, slot: slot, app: app, deadline: deadline, allowReopen: true)
            }
            return
        }
        guard let url = card.appURL, Bundle(url: url)?.bundleIdentifier != Bundle.main.bundleIdentifier || Bundle.main.bundleIdentifier == nil else {
            fail(slot, "未找到可托管的应用，请在卡片设置中重新选择。")
            return
        }
        let nextGen = (launchGeneration[card.id] ?? 0) &+ 1
        launchGeneration[card.id] = nextGen
        let preExistingPIDs = matchingRunningPIDs(for: card)
        cancelledColdLaunch.removeValue(forKey: card.id)
        activeColdLaunch[card.id] = (generation: nextGen, preExistingPIDs: preExistingPIDs)

        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.arguments = card.arguments
        NSWorkspace.shared.openApplication(at: url, configuration: config) { [weak self] app, error in
            Task { @MainActor in
                guard let self, !self.stopped else { return }
                if self.activeColdLaunch[card.id]?.generation == nextGen {
                    self.activeColdLaunch.removeValue(forKey: card.id)
                }
                if let app,
                   let cancelled = self.cancelledColdLaunch[card.id],
                   Self.shouldTerminateLateColdLaunch(
                       cancelledGeneration: cancelled.generation,
                       launchGeneration: nextGen,
                       arrivedPID: app.processIdentifier,
                       selfPID: ProcessInfo.processInfo.processIdentifier,
                       preExistingPIDs: cancelled.preExistingPIDs
                   ) {
                    self.cancelledColdLaunch.removeValue(forKey: card.id)
                    self.hiddenByUs.removeValue(forKey: app.processIdentifier)
                    self.waitingToHide.removeValue(forKey: app.processIdentifier)
                    app.terminate()
                    self.onChange?()
                    return
                }
                guard ticket.isActive, let slot = self.slots[card.id], slot.ticket === ticket else {
                    // A late cold launch must never claim keyboard focus or reveal an old slot.
                    self.updateHiding()
                    return
                }
                guard let app else {
                    self.fail(slot, error?.localizedDescription ?? "无法启动应用。")
                    return
                }
                self.waitForWindow(card, slot: slot, app: app, deadline: deadline, allowReopen: false)
            }
        }
    }

    private func waitForWindow(_ card: CardItem, slot: Slot, app: NSRunningApplication, deadline: TimeInterval, allowReopen: Bool) {
        let ticket = slot.ticket
        slot.app = app
        unhide(app)
        slot.task = Task { [weak self] in
            var reopen = allowReopen
            while ticket.isActive && !Task.isCancelled && ProcessInfo.processInfo.systemUptime < deadline {
                guard let self else { return }
                guard !app.isTerminated else { self.fail(slot, "应用在主窗口就绪前已退出。"); return }
                let peers = self.slots.values.filter { $0 !== slot && $0.app == app && $0.ticket.isActive }
                let excluded = peers.compactMap(\.window)
                let pid = app.processIdentifier
                let candidate = await slot.work {
                    ticket.isActive ? DesktopAX.select(pid: pid, excluding: excluded) : nil
                }
                guard ticket.isActive && !Task.isCancelled else { return }
                if let candidate, !peers.contains(where: { peer in peer.window.map { CFEqual($0, candidate) } ?? false }) {
                    slot.window = candidate
                    slot.task = nil
                    self.schedulePlacement(slot, card: card)
                    return
                }
                if reopen, let url = app.bundleURL {
                    reopen = false
                    let config = NSWorkspace.OpenConfiguration()
                    config.activates = false
                    NSWorkspace.shared.openApplication(at: url, configuration: config) { _, _ in }
                }
                try? await Task.sleep(nanoseconds: 150_000_000)
            }
        }
    }

    private func beginActivation(_ app: NSRunningApplication, cardID: UUID? = nil) {
        lastInternalActivation = ProcessInfo.processInfo.systemUptime
        if let cardID { onSwitchStage?(cardID, .focusIssued, lastInternalActivation) }
        guard !app.isActive else { return }
        if NSApp.isActive {
            NSApp.yieldActivation(to: app)
            if !app.activate(from: .current, options: []) { app.activate(options: []) }
        } else {
            app.activate(options: [])
        }
        drainPendingHides()
    }

    /// If the user switches to another managed AI app outside CardDeck (Cmd+Tab, Spotlight, notification),
    /// keep the sidebar's active card, droplet, and theme in sync automatically.
    private func syncActivatedManagedApp(_ front: NSRunningApplication) {
        guard !stageSuspended, !stopped, followsExternal else { return }
        guard ProcessInfo.processInfo.systemUptime - lastInternalActivation > 0.45 else { return }
        guard front.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        if let matched = cards.first(where: { card in
            guard card.kind == .desktopApp, !visible.contains(card.id), !popped.contains(card.id) else { return false }
            return appMatchesCard(front, card)
        }) {
            onExternalActivate?(matched.id)
        }
    }

    private func cancelFocusRequests() {
        for slot in slots.values {
            slot.focus = false
            slot.focusTicket.cancel()
            slot.focusRepair?.cancel()
            slot.focusRepair = nil
            slot.focusWasGranted = false
        }
    }

    private func respectForegroundChange(to front: NSRunningApplication) {
        for slot in slots.values where slot.focus || slot.focusRepair != nil {
            if slot.app == front {
                slot.focusWasGranted = true
            } else if slot.focusWasGranted {
                slot.focus = false
                slot.focusTicket.cancel()
                slot.focusRepair?.cancel()
                slot.focusRepair = nil
                slot.focusWasGranted = false
            }
        }
    }

    private func handoffFocus(_ app: NSRunningApplication, window: AXUIElement?, slot: Slot) {
        beginActivation(app)
        slot.focusWasGranted = slot.focusWasGranted || app.isActive
        let ticket = slot.focusTicket
        let issued = ProcessInfo.processInfo.systemUptime
        slot.focusRepair = Task { [weak self] in
            guard let self else { return }
            defer { if ticket.isActive { slot.focusRepair = nil } }
            let focusedWindow: AXUIElement? = await slot.work {
                guard ticket.isActive else { return nil }
                var candidate = window
                if candidate == nil {
                    let target = AXUIElementCreateApplication(app.processIdentifier)
                    AXUIElementSetMessagingTimeout(target, 0.1)
                    AXUIElementSetAttributeValue(target, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
                    if let current = DesktopAX.attribute(target, kAXFocusedWindowAttribute) ?? DesktopAX.attribute(target, kAXMainWindowAttribute),
                       CFGetTypeID(current) == AXUIElementGetTypeID() {
                        candidate = (current as! AXUIElement)
                    }
                }
                if ticket.isActive, let candidate {
                    AXUIElementPerformAction(candidate, kAXRaiseAction as CFString)
                    DesktopAX.raiseAuxiliaryWindows(pid: app.processIdentifier, parent: candidate)
                }
                return candidate
            }
            for delay: UInt64 in [40_000_000, 100_000_000] {
                try? await Task.sleep(nanoseconds: delay)
                let elapsed = ProcessInfo.processInfo.systemUptime - issued
                guard !Task.isCancelled, ticket.isActive, !app.isTerminated, !app.isActive,
                      CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDown) >= elapsed,
                      CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown) >= elapsed
                else { return }
                self.beginActivation(app)
                await slot.work {
                    guard ticket.isActive else { return }
                    let target = AXUIElementCreateApplication(app.processIdentifier)
                    AXUIElementSetMessagingTimeout(target, 0.1)
                    AXUIElementSetAttributeValue(target, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
                    if ticket.isActive, let focusedWindow {
                        AXUIElementPerformAction(focusedWindow, kAXRaiseAction as CFString)
                        DesktopAX.raiseAuxiliaryWindows(pid: app.processIdentifier, parent: focusedWindow)
                    }
                }
            }
        }
    }

    private func schedulePlacement(_ slot: Slot, card: CardItem, recoverCachedWindow: Bool = false) {
        guard slot.task == nil, let window = slot.window, let app = slot.app else { return }
        let ticket = slot.ticket
        slot.task = Task { [weak self] in
            guard let self else { return }
            repeat {
                let remaining = 1.0 / 60 - (ProcessInfo.processInfo.systemUptime - slot.lastSent)
                if remaining > 0 { try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000)) }
                guard ticket.isActive, !Task.isCancelled, let primary = NSScreen.screens.first else { return }
                let requested = slot.target
                let rect = DesktopCoordinates.flipped(requested, primaryHeight: primary.frame.height)
                slot.lastSent = ProcessInfo.processInfo.systemUptime
                slot.ignoreUntil = .infinity
                let result = await slot.work { () -> (DesktopAX.Placement?, CGWindowID?) in
                    guard ticket.isActive else { return (nil, nil) }
                    let placed = DesktopAX.place(window, in: rect, validateCached: recoverCachedWindow)
                    let wid = placed?.succeeded == true ? DesktopCG.findWindowID(pid: app.processIdentifier, matching: placed?.actual) : nil
                    return (placed, wid)
                }
                guard ticket.isActive, !Task.isCancelled else { return }
                guard let placed = result.0, placed.succeeded || !recoverCachedWindow else {
                    // The previous main window may have closed while its app was hidden.
                    slot.window = nil
                    slot.cachedWindow = nil
                    slot.cgWindowID = nil
                    slot.watch = nil
                    slot.task = nil
                    self.waitForWindow(card, slot: slot, app: app,
                                       deadline: ProcessInfo.processInfo.systemUptime + 15, allowReopen: true)
                    return
                }
                let wasDocked = slot.state == .docked
                let previousMessage = slot.message
                slot.ignoreUntil = ProcessInfo.processInfo.systemUptime + 0.15
                slot.lastActual = placed.actual
                if let wid = result.1 { slot.cgWindowID = wid }
                guard placed.succeeded else {
                    self.fail(slot, placed.message ?? "此窗口暂时无法贴合。")
                    return
                }
                slot.state = .docked
                slot.cachedWindow = window
                slot.message = placed.message
                slot.timeout?.cancel()
                slot.timeout = nil
                self.onSwitchStage?(card.id, .placed, ProcessInfo.processInfo.systemUptime)
                if let wid = slot.cgWindowID {
                    self.onWindowDocked?(card.id, wid)
                }
                if slot.focus {
                    slot.focus = false
                    self.handoffFocus(app, window: window, slot: slot)
                }
                if slot.reportSnapBack {
                    slot.reportSnapBack = false
                    self.onSnapBack?()
                }
                if !wasDocked { self.startGeometryClock() }
                if !wasDocked || previousMessage != slot.message { self.onChange?() }
                if slot.watch == nil {
                    // Perform all 6 synchronous AXObserver IPCs off-MainActor on `slot.queue` so waking Electron apps
                    // can NEVER block CardDeck's MainActor / 120Hz CADisplayLink!
                    let pid = app.processIdentifier
                    Task { @MainActor [weak self, weak slot] in
                        guard let self, let slot, ticket.isActive, slot.watch == nil else { return }
                        let created: AXWatch? = await slot.work {
                            guard ticket.isActive else { return nil }
                            return AXWatch(pid: pid, window: window)
                        }
                        guard ticket.isActive, let created, let selected = slot.window,
                              CFEqual(selected, window), slot.watch == nil else { return }
                        created.attach { [weak self, weak slot] event in
                            guard let self, let slot else { return }
                            self.observe(event, card: card, slot: slot)
                        }
                        slot.watch = created
                    }
                }
                if requested == slot.target { break }
            } while ticket.isActive
            if ticket.isActive { slot.task = nil }
        }
    }

    private func observe(_ event: String, card: CardItem, slot: Slot) {
        if event == kAXUIElementDestroyedNotification {
            slot.cachedWindow = nil
            slot.cgWindowID = nil
            slot.watch = nil
            if !stageSuspended, visible.contains(card.id), slot.window != nil {
                fail(slot, "主窗口已关闭。点归位可重新查找主窗口。")
            }
            return
        }
        if followsExternal, (NSEvent.pressedMouseButtons & 1) != 0 {
            beginActiveDragPoll(for: [card.id])
        }
        checkExternalGeometry(card: card, slot: slot, liveCG: (NSEvent.pressedMouseButtons & 1) != 0)
    }

    // WindowServer-proof, zero-idle-CPU drag & resize follower:
    // - macOS WindowServer often swallows global `.leftMouseDragged` & `.leftMouseUp` during native titlebar drags,
    //   and Electron stalls AX position queries while dragging.
    // - On `.leftMouseDown` inside a docked window's titlebar or border/corner resize zone, we spin up a
    //   temporary 60Hz compositor-live (`CGWindowListCopyWindowInfo`) poll ONLY while the left mouse button
    //   remains pressed, then immediately stop on release + run a short settle check (0.0% CPU at idle,
    //   0 overhead when typing or selecting text inside the app).
    private func startGeometryClock() {
        guard followsExternal, dragMonitor == nil else { return }
        dragMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
            MainActor.assumeIsolated {
                self?.handleGlobalMouse(event.type)
            }
        }
    }

    private func stopGeometryClock() {
        if let dragMonitor {
            NSEvent.removeMonitor(dragMonitor)
            self.dragMonitor = nil
        }
        stopActiveDragPoll()
        dragSettleTask?.cancel()
        dragSettleTask = nil
    }

    private func beginActiveDragPoll(for ids: Set<UUID>) {
        guard followsExternal, !stageSuspended, !stopped, !ids.isEmpty else { return }
        dragSettleTask?.cancel()
        dragSettleTask = nil
        activeDragCardIDs.formUnion(ids)
        guard dragPollTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, !self.stopped, !self.stageSuspended else {
                    timer.invalidate()
                    return
                }
                self.pollActiveDrag()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        dragPollTimer = timer
    }

    private func stopActiveDragPoll() {
        dragPollTimer?.invalidate()
        dragPollTimer = nil
        activeDragCardIDs.removeAll()
    }

    private func pollActiveDrag() {
        let buttonDown = (NSEvent.pressedMouseButtons & 1) != 0
        if buttonDown {
            let now = ProcessInfo.processInfo.systemUptime
            for id in activeDragCardIDs where visible.contains(id) {
                guard let card = cards.first(where: { $0.id == id }),
                      let slot = slots[id], slot.state == .docked,
                      now - slot.lastSent > 0.12 else { continue }
                checkExternalGeometry(card: card, slot: slot, liveCG: true)
            }
            return
        }
        // Left mouse button released (detected cleanly even if WindowServer swallowed `.leftMouseUp`).
        let releasedIDs = activeDragCardIDs
        stopActiveDragPoll()
        finishTrackedRelease(for: releasedIDs)
    }

    private func finishTrackedRelease(for ids: Set<UUID>) {
        guard !ids.isEmpty, followsExternal, !stageSuspended, !stopped else { return }
        let dropPoint = NSEvent.mouseLocation
        for id in ids where visible.contains(id) {
            guard let card = cards.first(where: { $0.id == id }),
                  let slot = slots[id], slot.state == .docked else { continue }
            if slot.followingDrag { slot.releasePoint = dropPoint }
            checkExternalGeometry(card: card, slot: slot, liveCG: false)
        }
        // Catch post-release double-click-to-zoom, macOS edge snapping, and Electron spring settle.
        dragSettleTask?.cancel()
        dragSettleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard !Task.isCancelled, let self, !self.stopped, !self.stageSuspended, self.followsExternal else { return }
            for id in ids where self.visible.contains(id) {
                guard let card = self.cards.first(where: { $0.id == id }),
                      let slot = self.slots[id], slot.state == .docked else { continue }
                self.checkExternalGeometry(card: card, slot: slot, liveCG: false)
            }
        }
    }

    private func handleGlobalMouse(_ type: NSEvent.EventType) {
        guard followsExternal, !stageSuspended, !stopped else { return }
        switch type {
        case .leftMouseDown:
            guard let primary = NSScreen.screens.first else { return }
            let pointer = NSEvent.mouseLocation
            var matched = Set<UUID>()
            for card in cards where visible.contains(card.id) {
                guard let slot = slots[card.id], slot.state == .docked, let actual = slot.lastActual else { continue }
                let appFrame = DesktopCoordinates.flipped(actual, primaryHeight: primary.frame.height)
                if DesktopCoordinates.isWindowManipulationPoint(pointer, for: appFrame) {
                    matched.insert(card.id)
                }
            }
            if !matched.isEmpty {
                beginActiveDragPoll(for: matched)
            }
        case .leftMouseUp:
            let tracked = activeDragCardIDs
            if !tracked.isEmpty {
                stopActiveDragPoll()
                finishTrackedRelease(for: tracked)
                return
            }
            let front = NSWorkspace.shared.frontmostApplication
            for card in cards where visible.contains(card.id) {
                guard let slot = slots[card.id], slot.state == .docked else { continue }
                let wasDragging = slot.followingDrag
                if wasDragging || slot.app == front {
                    if wasDragging { slot.releasePoint = NSEvent.mouseLocation }
                    checkExternalGeometry(card: card, slot: slot, liveCG: false)
                }
            }
        default:
            break
        }
    }

    private func checkExternalGeometry(card: CardItem, slot: Slot, liveCG: Bool = false) {
        guard !stageSuspended, visible.contains(card.id), slot.state == .docked, let window = slot.window else { return }
        slot.geometryDirty = true
        slot.geometryUseLiveCG = liveCG
        guard slot.follow == nil else { return }
        let ticket = slot.ticket
        slot.follow = Task { [weak self] in
            defer { if ticket.isActive { slot.follow = nil } }
            while !Task.isCancelled && ticket.isActive && slot.geometryDirty {
                // Only wait if we are still inside our programmatic-movement cooldown window.
                while ProcessInfo.processInfo.systemUptime < slot.ignoreUntil {
                    let delay = min(0.14, max(0.008, slot.ignoreUntil - ProcessInfo.processInfo.systemUptime))
                    try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    guard !Task.isCancelled, ticket.isActive else { return }
                }
                let useLiveCG = slot.geometryUseLiveCG
                let cachedWID = slot.cgWindowID
                let appPID = slot.app?.processIdentifier
                slot.geometryDirty = false
                slot.lastGeometryProbe = ProcessInfo.processInfo.systemUptime
                let probe = await slot.work { () -> (CGRect?, Bool, CGWindowID?) in
                    guard ticket.isActive else { return (nil, false, nil) }
                    if useLiveCG, let wid = cachedWID, let cgBounds = DesktopCG.bounds(for: wid) {
                        return (cgBounds, false, wid)
                    }
                    let axFrame = DesktopAX.frame(window)
                    let full = DesktopAX.isFullScreen(window)
                    var resolvedWID = cachedWID
                    if resolvedWID == nil, let appPID, let axFrame {
                        resolvedWID = DesktopCG.findWindowID(pid: appPID, matching: axFrame)
                    }
                    return (axFrame, full, resolvedWID)
                }
                guard let self, !Task.isCancelled, ticket.isActive, let measured = probe.0,
                      let primary = NSScreen.screens.first else { return }
                if let wid = probe.2 { slot.cgWindowID = wid }
                if probe.1 {
                    self.interceptFullScreen(card: card, slot: slot, window: window)
                    return
                }
                if ProcessInfo.processInfo.systemUptime < slot.ignoreUntil { slot.geometryDirty = true; continue }
                let down = (NSEvent.pressedMouseButtons & 1) != 0
                let finishingDrag = slot.followingDrag && !down
                if let prev = slot.lastActual,
                   abs(prev.minX - measured.minX) < 0.5 && abs(prev.minY - measured.minY) < 0.5 &&
                   abs(prev.width - measured.width) < 0.5 && abs(prev.height - measured.height) < 0.5 &&
                   !finishingDrag {
                    continue
                }
                let frame = DesktopCoordinates.flipped(measured, primaryHeight: primary.frame.height)
                if self.followsExternal || finishingDrag {
                    let pointer = slot.releasePoint ?? NSEvent.mouseLocation
                    let previous = slot.lastActual.map { DesktopCoordinates.flipped($0, primaryHeight: primary.frame.height) }
                    let sizeChanged = previous.map { abs($0.width - frame.width) > 2 || abs($0.height - frame.height) > 2 } ?? true
                    var gestureFrame = frame
                    if down {
                        if sizeChanged {
                            // A real native resize owns its dimensions, including on release.
                            slot.translationScreen = nil
                        } else if !slot.followingDrag, let previous {
                            let center = CGPoint(x: previous.midX, y: previous.midY)
                            slot.translationScreen = NSScreen.screens.first { $0.frame.contains(center) }?.frame
                        }
                        slot.lastDragPointer = pointer
                    } else if finishingDrag {
                        gestureFrame = DesktopCoordinates.releasedFrame(reported: frame, lastHeld: previous,
                            translationScreen: slot.translationScreen, lastPointer: slot.lastDragPointer, drop: pointer)
                    }
                    let phase: FollowPhase = finishingDrag ? .released(pointer) : down ? .dragging : .moved
                    slot.followingDrag = down
                    slot.releasePoint = nil
                    slot.lastActual = measured
                    slot.reportedExternalFrame = gestureFrame == frame ? frame : nil
                    self.onFollow?(card.id, gestureFrame, phase)
                    if gestureFrame != frame { self.schedulePlacement(slot, card: card) }
                } else if !down {
                    // In 2.0 decoupled mode (followExternal == false), respect native window movement
                    // without yanking the user's window back; record its latest position so clicking
                    // the card or Re-Dock aligns it back smoothly on demand.
                    slot.lastActual = measured
                    slot.followingDrag = false
                }
            }
        }
    }

    /// Called on macOS Space transitions (including entering/exiting native Full Screen)
    /// so any docked card that jumped into a Full Screen Space is seamlessly absorbed back into CardDeck's full-screen fill.
    func handleSpaceChange() {
        guard !stageSuspended, !stopped, AXIsProcessTrusted() else { return }
        for card in cards where visible.contains(card.id) && !popped.contains(card.id) {
            guard let slot = slots[card.id], slot.state == .docked, let window = slot.window, !slot.handlingFullScreen else { continue }
            let ticket = slot.ticket
            Task { [weak self, weak slot] in
                guard let self, let slot else { return }
                let full = await slot.work { ticket.isActive && DesktopAX.isFullScreen(window) }
                guard ticket.isActive, full else { return }
                self.interceptFullScreen(card: card, slot: slot, window: window)
            }
        }
    }

    private func interceptFullScreen(card: CardItem, slot: Slot, window: AXUIElement) {
        guard !slot.handlingFullScreen, !popped.contains(card.id), visible.contains(card.id) else { return }
        slot.handlingFullScreen = true
        let ticket = slot.ticket
        Task { [weak self, weak slot] in
            // Allow macOS's native green-button enter animation to finish before exiting Full Screen cleanly.
            try? await Task.sleep(nanoseconds: 550_000_000)
            guard let self, let slot, !self.stopped, ticket.isActive, !self.popped.contains(card.id) else {
                slot?.handlingFullScreen = false
                return
            }
            let exited = await slot.work {
                guard ticket.isActive else { return false }
                return DesktopAX.exitFullScreen(window)
            }
            slot.handlingFullScreen = false
            guard !self.stopped, ticket.isActive, !self.popped.contains(card.id), self.visible.contains(card.id) else { return }
            if exited {
                self.onFullScreenIntercept?(card.id)
            }
        }
    }

    func move(_ card: CardItem, rect: CGRect) {
        guard !stageSuspended, visible.contains(card.id), !popped.contains(card.id), let slot = slots[card.id],
              slot.target != rect else { return }
        slot.target = rect
        // Layout rounding in the other split pane must not write AX geometry
        // back into the window the user is physically dragging.
        if slot.followingDrag || rect == slot.reportedExternalFrame {
            slot.reportedExternalFrame = nil
            return
        }
        if slot.window != nil { schedulePlacement(slot, card: card) }
    }

    func realign(_ card: CardItem, rect: CGRect) {
        guard !stageSuspended, visible.contains(card.id), !popped.contains(card.id),
              let slot = slots[card.id], slot.state == .docked, slot.window != nil,
              !slot.followingDrag else { return }
        slot.reportedExternalFrame = nil
        slot.target = rect
        schedulePlacement(slot, card: card)
    }

    func popOut(_ card: CardItem) {
        guard card.kind == .desktopApp, !stopped else { return }
        slots[card.id]?.stop()
        slots[card.id]?.state = .idle
        slots[card.id]?.message = nil
        popped.insert(card.id)
        focusPoppedOut(card)
    }

    /// Only an explicit selection brings a detached app forward. It remains outside
    /// stage placement, workspace hiding, and utility-page suspension.
    func focusPoppedOut(_ card: CardItem) {
        guard !stopped, card.kind == .desktopApp, popped.contains(card.id) else { return }
        cancelFocusRequests()
        if let app = application(for: card) {
            waitingToHide.removeValue(forKey: app.processIdentifier)
            unhide(app)
            if AXIsProcessTrusted() {
                let slot = slots[card.id] ?? Slot()
                slots[card.id] = slot
                slot.app = app
                slot.focusTicket = DockTicket()
                handoffFocus(app, window: nil, slot: slot)
            } else {
                beginActivation(app)
            }
        } else if let url = card.appURL {
            let config = NSWorkspace.OpenConfiguration()
            config.arguments = card.arguments
            NSWorkspace.shared.openApplication(at: url, configuration: config) { [weak self] app, error in
                Task { @MainActor in
                    guard let self, !self.stopped, self.popped.contains(card.id), app == nil else { return }
                    self.popped.remove(card.id)
                    let slot = self.slots[card.id] ?? Slot()
                    self.slots[card.id] = slot
                    self.fail(slot, error?.localizedDescription ?? "无法独立打开应用。")
                }
            }
        } else {
            popped.remove(card.id)
            let slot = slots[card.id] ?? Slot()
            slots[card.id] = slot
            fail(slot, "找不到此应用，请编辑卡片重新选择。")
        }
        onChange?()
    }

    func reclaim(_ card: CardItem) {
        popped.remove(card.id)
        onChange?()
    }

    func runningManagedApps(for cards: [CardItem]) -> [(card: CardItem, app: NSRunningApplication)] {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        var seen = Set<pid_t>()
        var result: [(card: CardItem, app: NSRunningApplication)] = []
        for card in cards where card.kind == .desktopApp {
            guard let app = application(for: card), !app.isTerminated,
                  app.processIdentifier != selfPID,
                  seen.insert(app.processIdentifier).inserted else { continue }
            result.append((card, app))
        }
        return result
    }

    /// Gracefully terminates all running managed desktop apps without flashing hidden windows on screen.
    func quitAllManaged(cards: [CardItem]) -> [NSRunningApplication] {
        let running = runningManagedApps(for: cards)
        for (card, app) in running {
            hiddenByUs.removeValue(forKey: app.processIdentifier)
            waitingToHide.removeValue(forKey: app.processIdentifier)
            slots[card.id]?.stop()
            slots[card.id]?.state = .idle
            slots[card.id]?.message = nil
            popped.remove(card.id)
            app.terminate()
        }
        onChange?()
        return running.map(\.app)
    }

    func quit(_ card: CardItem) {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        if let pending = activeColdLaunch[card.id] {
            cancelledColdLaunch[card.id] = pending
        }
        settlingLaunches.removeValue(forKey: card.id)?.cancel()
        let running = application(for: card)
        if let app = running, app.processIdentifier != selfPID {
            hiddenByUs.removeValue(forKey: app.processIdentifier)
            waitingToHide.removeValue(forKey: app.processIdentifier)
        }
        slots[card.id]?.stop()
        slots[card.id]?.state = .idle
        slots[card.id]?.message = nil
        popped.remove(card.id)
        if let app = running, app.processIdentifier != selfPID {
            app.terminate()
        }
        onChange?()
    }

    private func suspendStage() {
        stopGeometryClock()
        for id in visible {
            guard let slot = slots[id] else { continue }
            if slot.state == .launching { monitorLateLaunch(id) }
            slot.stop(keepingWindowWatch: slot.cachedWindow != nil)
            slot.state = .idle
        }
    }

    func setUtilityVisible(_ visible: Bool) {
        guard !stopped, visible != utilityVisible else { return }
        utilityVisible = visible
        if visible { suspendStage() }
        updateHiding()
        onChange?()
    }

    func setWorkspaceHidden(_ hidden: Bool, cards: [CardItem]) {
        guard hidden != self.hidden else { return }
        self.hidden = hidden
        if hidden { suspendStage() }
        reconcile(cards: cards, visible: visible, exclusive: exclusive)
        onChange?()
    }

    func shutdown() {
        stopped = true
        stopGeometryClock()
        let center = NSWorkspace.shared.notificationCenter
        for observer in observers { center.removeObserver(observer) }
        observers.removeAll()
        for slot in slots.values { slot.stop() }
        deferredHide?.cancel()
        for app in hiddenByUs.values where !app.isTerminated { app.unhide() }
        hiddenByUs.removeAll()
        for task in settlingLaunches.values { task.cancel() }
        settlingLaunches.removeAll()
        slots.removeAll()
    }
}
