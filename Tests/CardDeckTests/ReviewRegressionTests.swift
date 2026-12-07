import AppKit
import Darwin
import Foundation
import Testing
@testable import CardDeck

@Suite("ReviewRegressionTests")
struct ReviewRegressionTests {

    private func tempDir(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CardDeck-Review-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - Group 01: Closed desktop card never relaunches & self-PID guard

    @Test @MainActor
    func closedDesktopCardIsClearedAndNeverRelaunchedOnResumeOrCloseUtility() throws {
        let dir = try tempDir("g01")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ConfigStore(configurationURL: dir.appendingPathComponent("config.json"))
        let appA = CardItem(name: "FakeAppA", kind: .desktopApp, group: "AI", bundleIdentifier: "com.example.fake.a")
        let appB = CardItem(name: "FakeAppB", kind: .desktopApp, group: "AI", bundleIdentifier: "com.example.fake.b")
        var cfg = DeckConfig()
        cfg.cards = [appA, appB]
        cfg.leftID = appA.id
        cfg.rightID = appB.id
        cfg.restoreLastSessionOnLaunch = false
        store.config = cfg

        let controller = DeckController(store: store, testing: true)
        controller.start()
        defer { controller.stop() }

        // Startup without restoreLastSessionOnLaunch clears both slots.
        #expect(controller.left == nil)
        #expect(controller.right == nil)

        // Simulate user having selected A and B (split), then quitting A.
        controller.store.config.leftID = appA.id
        controller.store.config.rightID = appB.id
        controller.quitCard(appA)
        // Right pane B is promoted to left; A is cleared.
        #expect(controller.left?.id == appB.id)
        #expect(controller.right == nil)

        // Now quit B as well -> clean standby.
        controller.quitCard(appB)
        #expect(controller.left == nil)
        #expect(controller.right == nil)

        // Re-activating via Dock click (show), boss key (toggleVisibility), settings close (closeUtility), redock
        // must NEVER resurrect A or B!
        controller.show()
        #expect(controller.left == nil)
        controller.toggleVisibility()
        controller.toggleVisibility()
        #expect(controller.left == nil)
        controller.settings()
        controller.closeUtility()
        #expect(controller.left == nil)
        controller.redock()
        #expect(controller.left == nil)
    }

    // MARK: - Group 02: Hover HUD zero sidebar overlap & race-free state machine

    @Test @MainActor
    func hoverHUDPanelNeverOverlapsSidebarAndStateMachineHandlesAllRaces() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 940)

        // Left rail: panel must stay strictly to the right of barFrame (0pt overlap).
        let leftBar = CGRect(x: 10, y: 10, width: 68, height: 920)
        let leftAnchor = HoverTaskHUD.anchorScreenRect(
            barFrame: leftBar, railPosition: .left, pointer: CGPoint(x: 70, y: 500), itemExtent: 46
        )
        let leftPanel = HoverTaskHUD.panelFrame(
            anchorRect: leftAnchor, railPosition: .left, cardHeight: 200, screenVisibleBounds: screen
        )
        #expect(!leftPanel.intersects(leftBar))
        #expect(leftPanel.minX >= leftBar.maxX)

        // Right rail: panel must stay strictly to the left of barFrame.
        let rightBar = CGRect(x: 1434, y: 10, width: 68, height: 920)
        let rightAnchor = HoverTaskHUD.anchorScreenRect(
            barFrame: rightBar, railPosition: .right, pointer: CGPoint(x: 1440, y: 500), itemExtent: 46
        )
        let rightPanel = HoverTaskHUD.panelFrame(
            anchorRect: rightAnchor, railPosition: .right, cardHeight: 200, screenVisibleBounds: screen
        )
        #expect(!rightPanel.intersects(rightBar))
        #expect(rightPanel.maxX <= rightBar.minX)

        // Top rail: panel must stay strictly below barFrame.
        let topBar = CGRect(x: 10, y: 862, width: 1492, height: 68)
        let topAnchor = HoverTaskHUD.anchorScreenRect(
            barFrame: topBar, railPosition: .top, pointer: CGPoint(x: 240, y: 896), itemExtent: 46
        )
        let topPanel = HoverTaskHUD.panelFrame(
            anchorRect: topAnchor, railPosition: .top, cardHeight: 200, screenVisibleBounds: screen
        )
        #expect(!topPanel.intersects(topBar))
        #expect(topPanel.maxY <= topBar.minY)

        // Race 1: A-enter -> show -> B-enter -> stale A-exit MUST keep B open!
        var sm = HoverHUDStateMachine()
        let a = UUID(), b = UUID()
        guard case .scheduleShow(_, let gen1) = sm.rowEntered(a) else {
            Issue.record("Expected scheduleShow for A")
            return
        }
        let committedShow = sm.commitScheduledShow(cardID: a, expectedGeneration: gen1)
        #expect(committedShow)
        #expect(sm.isVisible && sm.isPanelOrdered && sm.activeCardID == a)

        let switchAction = sm.rowEntered(b)
        if case .switchCard(let id, _) = switchAction {
            #expect(id == b)
        } else {
            Issue.record("Expected switchCard for B")
        }
        let staleExitA = sm.rowExited(a)
        #expect(staleExitA == .none)
        #expect(sm.isVisible && sm.isPanelOrdered && sm.activeCardID == b)

        // Race 2: Fade-out re-entry MUST restore visibility and ignore stale orderOut!
        guard case .scheduleHide(let hideGen) = sm.rowExited(b) else {
            Issue.record("Expected scheduleHide")
            return
        }
        guard case .beginFadeOut(let fadeGen) = sm.commitScheduledHide(expectedGeneration: hideGen) else {
            Issue.record("Expected beginFadeOut")
            return
        }
        #expect(!sm.isVisible && sm.isPanelOrdered)
        // Pointer re-enters HUD during fade-out
        guard case .showImmediately(let restoredID, _) = sm.hudEntered() else {
            Issue.record("Expected showImmediately on fade-out re-entry")
            return
        }
        #expect(restoredID == b && sm.isVisible && sm.isPanelOrdered)
        // Stale fade-out completion timer fires -> MUST NOT order out!
        let staleFadeComplete = sm.commitFadeOutComplete(expectedGeneration: fadeGen)
        #expect(staleFadeComplete == .none)
        #expect(sm.isVisible && sm.isPanelOrdered)

        // Race 3: Row enter arrives BEFORE HUD exit -> HUD exit must NOT schedule hide!
        _ = sm.rowEntered(a)
        let hudExitAfterRowEnter = sm.hudExited()
        #expect(hudExitAfterRowEnter == .none)
        #expect(sm.isVisible && sm.activeCardID == a)

        // Clean hideImmediately resets everything.
        sm.hideImmediately()
        #expect(!sm.isVisible && !sm.isPanelOrdered && sm.hoveredRowID == nil && !sm.pointerInHUD)
    }

    // MARK: - Group 03: Quit during launching cancels late cold-launch arrival

    @Test
    func quitDuringLaunchingTerminatesLateSpawnWithoutHarmingPreExisting() {
        let selfPID: pid_t = 100
        let preExisting: Set<pid_t> = [200]
        // Same launch generation + newly spawned PID -> terminate!
        #expect(DesktopEngine.shouldTerminateLateColdLaunch(
            cancelledGeneration: 5, launchGeneration: 5, arrivedPID: 300, selfPID: selfPID, preExistingPIDs: preExisting
        ))
        // Pre-existing PID -> never terminate!
        #expect(!DesktopEngine.shouldTerminateLateColdLaunch(
            cancelledGeneration: 5, launchGeneration: 5, arrivedPID: 200, selfPID: selfPID, preExistingPIDs: preExisting
        ))
        // Self PID -> never terminate!
        #expect(!DesktopEngine.shouldTerminateLateColdLaunch(
            cancelledGeneration: 5, launchGeneration: 5, arrivedPID: 100, selfPID: selfPID, preExistingPIDs: preExisting
        ))
        // User explicitly re-selected (generation advanced to 6) -> do not terminate!
        #expect(!DesktopEngine.shouldTerminateLateColdLaunch(
            cancelledGeneration: 5, launchGeneration: 6, arrivedPID: 300, selfPID: selfPID, preExistingPIDs: preExisting
        ))
    }

    // MARK: - Group 04 & Group 05: Immediate tap release, outside-track cancel, filtered active card

    @Test
    func dropletReleaseResolvesTapAndCancelsDragOutsideTrack() {
        let id1 = UUID(), id2 = UUID(), id3 = UUID()
        let slots = [
            LiquidLensSlot(id: id1, frame: CGRect(x: 6, y: 10, width: 48, height: 46)),
            LiquidLensSlot(id: id2, frame: CGRect(x: 6, y: 62, width: 48, height: 46)),
            LiquidLensSlot(id: id3, frame: CGRect(x: 6, y: 114, width: 48, height: 46))
        ]

        // Tap on slot 2 selects slot 2 immediately.
        let tapped = MetalLiquidLensNSView.resolvedReleaseSlot(
            at: CGPoint(x: 30, y: 85), slots: slots, horizontal: false, wasTap: true, pressedSlotID: id2
        )
        #expect(tapped?.id == id2)

        // Scrubbing inside track onto slot 3 selects slot 3.
        let scrubbed = MetalLiquidLensNSView.resolvedReleaseSlot(
            at: CGPoint(x: 30, y: 140), slots: slots, horizontal: false, wasTap: false, pressedSlotID: id1
        )
        #expect(scrubbed?.id == id3)

        // Dragging 348pt outside the card track cancels selection instead of triggering last card!
        let cancelledFar = MetalLiquidLensNSView.resolvedReleaseSlot(
            at: CGPoint(x: 378, y: 300), slots: slots, horizontal: false, wasTap: false, pressedSlotID: id1
        )
        #expect(cancelledFar == nil)

        // Dragging 80pt below track bottom also cancels.
        let cancelledBelow = MetalLiquidLensNSView.resolvedReleaseSlot(
            at: CGPoint(x: 30, y: 240), slots: slots, horizontal: false, wasTap: false, pressedSlotID: id1
        )
        #expect(cancelledBelow == nil)
    }

    // MARK: - Group 06: Exact appPath matching & stable window choice identity

    @Test @MainActor
    func exactAppPathTakesPrecedenceOverBundleIDAndWindowChoiceUsesStableIdentity() throws {
        let dir = try tempDir("g06")
        defer { try? FileManager.default.removeItem(at: dir) }

        let copyA = dir.appendingPathComponent("Stable/Shared.app", isDirectory: true)
        let copyB = dir.appendingPathComponent("Beta/Shared.app", isDirectory: true)
        try FileManager.default.createDirectory(at: copyA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: copyB, withIntermediateDirectories: true)

        let cardA = CardItem(name: "Stable", kind: .desktopApp, group: "AI", bundleIdentifier: "com.example.shared", appPath: copyA.path)
        let cardB = CardItem(name: "Beta", kind: .desktopApp, group: "AI", bundleIdentifier: "com.example.shared", appPath: copyB.path)

        #expect(cardA.appURL?.standardizedFileURL == copyA.standardizedFileURL)
        #expect(cardB.appURL?.standardizedFileURL == copyB.standardizedFileURL)

        // Running process at copyA must NOT match cardB even though bundleIdentifier is identical!
        #expect(DesktopEngine.matchesApplication(
            appBundleURL: copyA, appBundleIdentifier: "com.example.shared",
            cardAppPath: cardA.appPath, cardBundleIdentifier: cardA.bundleIdentifier, cardAppPathExists: true
        ))
        #expect(!DesktopEngine.matchesApplication(
            appBundleURL: copyA, appBundleIdentifier: "com.example.shared",
            cardAppPath: cardB.appPath, cardBundleIdentifier: cardB.bundleIdentifier, cardAppPathExists: true
        ))

        // ConfigStore allows adding both copies with distinct appPaths.
        let store = ConfigStore(configurationURL: dir.appendingPathComponent("config.json"))
        store.config.cards = [cardA]
        #expect(store.duplicateApp(for: cardB) == nil)

        // Multi-window identity: closing Gamma ("w3") shifts indices, but selecting Beta ("w2") still targets Beta!
        let liveAfterGammaClosed = ["w2", "w1"]
        #expect(DesktopEngine.resolveWindowChoiceIndex(targetID: "w2", liveIDs: liveAfterGammaClosed) == 0)
        #expect(DesktopEngine.resolveWindowChoiceIndex(targetID: "w1", liveIDs: liveAfterGammaClosed) == 1)
        #expect(DesktopEngine.resolveWindowChoiceIndex(targetID: "w3", liveIDs: liveAfterGammaClosed) == nil)
    }

    // MARK: - Group 07: Split drag keeps peer native window geometry welded (same screen & cross-display)

    @Test
    func splitFollowGeometryKeepsBothNativePanesSynchronized() {
        let initialWorkspace = CGRect(x: 100, y: 100, width: 1200, height: 760)
        let resting = StageLayout(workspace: initialWorkspace, position: .left, narrow: true, split: true, ratio: 0.5)
        let originalLeft = resting.left
        let originalRight = resting.right!

        // Dragging the left window +120px right, -40px down -> workspace & right peer shift by exact same delta!
        let draggedLeft = originalLeft.offsetBy(dx: 120, dy: -40)
        let nextWorkspace = resting.following(draggedLeft, rightHand: false, ratio: 0.5)
        let followed = StageLayout(workspace: nextWorkspace, position: .left, narrow: true, split: true, ratio: 0.5)
        #expect(abs(followed.left.minX - draggedLeft.minX) <= 1)
        #expect(abs(followed.left.minY - draggedLeft.minY) <= 1)
        #expect(abs(followed.right!.minX - (originalRight.minX + 120)) <= 1)
        #expect(abs(followed.right!.minY - (originalRight.minY - 40)) <= 1)

        // Cross-display drop onto secondary screen (x = 1800): both left and right move together onto x >= 1800.
        let crossLeft = CGRect(x: 1900, y: 120, width: originalLeft.width, height: originalLeft.height)
        let crossWorkspace = resting.following(crossLeft, rightHand: false, ratio: 0.5)
        let crossLayout = StageLayout(workspace: crossWorkspace, position: .left, narrow: true, split: true, ratio: 0.5)
        #expect(crossLayout.right!.minX > crossLayout.left.maxX)
        #expect(abs(crossLayout.right!.minY - crossLayout.left.minY) <= 1)
    }

    // MARK: - Group 08: Top-bar per-icon HUD anchor, theme occlusion guard, rail-only pin, width preservation

    @Test @MainActor
    func topBarHUDAnchorsPerIconAndThemeOcclusionGuardAndRailOnlyPin() throws {
        let topBar = CGRect(x: 10, y: 862, width: 1492, height: 68)
        let leftIconAnchor = HoverTaskHUD.anchorScreenRect(
            barFrame: topBar, railPosition: .top, pointer: CGPoint(x: 160, y: 896), itemExtent: 46
        )
        let rightIconAnchor = HoverTaskHUD.anchorScreenRect(
            barFrame: topBar, railPosition: .top, pointer: CGPoint(x: 1280, y: 896), itemExtent: 46
        )
        #expect(abs(leftIconAnchor.midX - 160) <= 1)
        #expect(abs(rightIconAnchor.midX - 1280) <= 1)
        #expect(leftIconAnchor.width == 46)

        // Occlusion guard: foreign window in front overlapping >15% of strip returns true.
        let strip = CGRect(x: 100, y: 100, width: 180, height: 600)
        let occludedWindows: [(windowID: CGWindowID, ownerPID: pid_t, layer: Int, bounds: CGRect)] = [
            (windowID: 99, ownerPID: 999, layer: 0, bounds: CGRect(x: 80, y: 120, width: 200, height: 300)),
            (windowID: 42, ownerPID: 500, layer: 0, bounds: CGRect(x: 88, y: 50, width: 1000, height: 800))
        ]
        #expect(AppThemeSampler.isSamplingStripOccluded(
            targetWindowID: 42, targetPID: 500, selfPID: 10, stripGlobal: strip, frontToBackWindows: occludedWindows
        ))
        // Foreign window behind target window (after targetWindowID in front-to-back order) does NOT occlude.
        let clearWindows: [(windowID: CGWindowID, ownerPID: pid_t, layer: Int, bounds: CGRect)] = [
            (windowID: 11, ownerPID: 10, layer: 0, bounds: CGRect(x: 0, y: 0, width: 200, height: 900)), // selfPID ignored
            (windowID: 42, ownerPID: 500, layer: 0, bounds: CGRect(x: 88, y: 50, width: 1000, height: 800)),
            (windowID: 99, ownerPID: 999, layer: 0, bounds: CGRect(x: 80, y: 120, width: 200, height: 300))
        ]
        #expect(!AppThemeSampler.isSamplingStripOccluded(
            targetWindowID: 42, targetPID: 500, selfPID: 10, stripGlobal: strip, frontToBackWindows: clearWindows
        ))

        // Pinning pins ONLY the rail, never embedded content windows!
        let dir = try tempDir("g08")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ConfigStore(configurationURL: dir.appendingPathComponent("config.json"))
        let web = CardItem(name: "Docs", kind: .webApp, group: "Web", urlString: "https://example.com")
        store.config.cards = [web]
        store.config.pinned = true
        let controller = DeckController(store: store, testing: true)
        controller.start()
        defer { controller.stop() }
        controller.select(web)
        #expect(controller.windows.bar.level == .floating)
        #expect(controller.windows.left.level == .normal)
        #expect(controller.windows.right.level == .normal)
    }

    // MARK: - Group 09, 10, 11: DockManager self-pin isolation, autohide transactions, lossless repeated prune

    private func mockTile(bundleID: String, path: String) -> [String: Any] {
        [
            "tile-type": "file-tile",
            "tile-data": [
                "bundle-identifier": bundleID,
                "file-label": URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent,
                "file-type": 41,
                "file-data": [
                    "_CFURLString": URL(fileURLWithPath: path).absoluteString + "/",
                    "_CFURLStringType": 15
                ]
            ]
        ]
    }

    private func tileBID(_ tile: [String: Any]) -> String? {
        (tile["tile-data"] as? [String: Any])?["bundle-identifier"] as? String
    }

    @Test @MainActor
    func syncSelfDockPinNeverModifiesThirdPartyAppEndingInCardDeckApp() throws {
        let dir = try tempDir("g09")
        defer { try? FileManager.default.removeItem(at: dir) }
        var dockItems: [[String: Any]] = [
            mockTile(bundleID: "com.other.vendor.carddeck", path: "/Applications/ThirdParty/CardDeck.app"),
            mockTile(bundleID: "com.sansanye.carddeck", path: "/tmp/old/CardDeck.app"),
            mockTile(bundleID: "com.sansanye.carddeck", path: "/tmp/dup/CardDeck.app")
        ]
        let manager = DockManager(
            backupURL: dir.appendingPathComponent("dock-backup.plist"),
            readPersistentApps: { dockItems },
            writePersistentApps: { dockItems = $0; return true },
            restartDock: {}
        )
        manager.syncSelfDockPin(to: URL(fileURLWithPath: "/Applications/CardDeck.app"))
        #expect(dockItems.count == 2)
        // Third-party app untouched!
        #expect(tileBID(dockItems[0]) == "com.other.vendor.carddeck")
        let otherURL = ((dockItems[0]["tile-data"] as? [String: Any])?["file-data"] as? [String: Any])?["_CFURLString"] as? String
        #expect(otherURL?.contains("/Applications/ThirdParty/CardDeck.app") == true)
        // Our own duplicate collapsed & updated to /Applications/CardDeck.app
        #expect(tileBID(dockItems[1]) == "com.sansanye.carddeck")
        let ownURL = ((dockItems[1]["tile-data"] as? [String: Any])?["file-data"] as? [String: Any])?["_CFURLString"] as? String
        #expect(ownURL?.contains("/Applications/CardDeck.app") == true)
    }

    @Test @MainActor
    func autoHideDockTransactionsAbortOnBackupFailureAndKeepBackupOnRestoreFailure() throws {
        let dir = try tempDir("g10")
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Simulate unwritable backup path (directory path collides with an existing regular file).
        let blockerFile = dir.appendingPathComponent("blocker")
        try Data("x".utf8).write(to: blockerFile)
        var autoHideState = false
        var writeCount = 0
        let failingBackupManager = DockManager(
            backupURL: blockerFile.appendingPathComponent("dock-backup.plist"),
            readAutoHide: { autoHideState },
            writeAutoHide: { autoHideState = $0; writeCount += 1; return true },
            restartDock: {}
        )
        let enableRes = failingBackupManager.applyAutoHideDock(true)
        #expect(enableRes.changedCount == 0)
        #expect(writeCount == 0)
        #expect(autoHideState == false)

        // 2. Restore failure must KEEP autoHideBackupURL intact so a subsequent retry succeeds!
        var allowWrite = true
        var systemAutoHide = false
        let manager = DockManager(
            backupURL: dir.appendingPathComponent("dock-backup.plist"),
            readAutoHide: { systemAutoHide },
            writeAutoHide: { next in
                guard allowWrite else { return false }
                systemAutoHide = next
                return true
            },
            restartDock: {}
        )
        #expect(manager.applyAutoHideDock(true).changedCount == 1)
        #expect(systemAutoHide == true)
        #expect(FileManager.default.fileExists(atPath: manager.autoHideBackupURL.path))

        // First restore fails -> backup MUST remain on disk!
        allowWrite = false
        #expect(manager.restoreAutoHideDockIfNeeded().changedCount == 0)
        #expect(systemAutoHide == true)
        #expect(FileManager.default.fileExists(atPath: manager.autoHideBackupURL.path))

        // Second restore succeeds -> system returns to false AND backup is cleaned up!
        allowWrite = true
        #expect(manager.restoreAutoHideDockIfNeeded().changedCount == 1)
        #expect(systemAutoHide == false)
        #expect(!FileManager.default.fileExists(atPath: manager.autoHideBackupURL.path))
    }

    @Test @MainActor
    func repeatedDockPruneAndRestorePreservesExactOrderAndRemovesAddedSelfPin() throws {
        let dir = try tempDir("g11")
        defer { try? FileManager.default.removeItem(at: dir) }

        var dockItems: [[String: Any]] = [
            mockTile(bundleID: "com.apple.Safari", path: "/Applications/Safari.app"),
            mockTile(bundleID: "com.openai.codex", path: "/Applications/Codex.app"),
            mockTile(bundleID: "com.anthropic.claudefordesktop", path: "/Applications/Claude.app"),
            mockTile(bundleID: "com.apple.Notes", path: "/System/Applications/Notes.app")
        ]
        let codex = CardItem(name: "Codex", kind: .desktopApp, group: "AI", bundleIdentifier: "com.openai.codex", appPath: "/Applications/Codex.app")
        let claude = CardItem(name: "Claude", kind: .desktopApp, group: "AI", bundleIdentifier: "com.anthropic.claudefordesktop", appPath: "/Applications/Claude.app")
        let selfURL = URL(fileURLWithPath: "/Applications/CardDeck.app")

        let manager = DockManager(
            backupURL: dir.appendingPathComponent("dock-backup.plist"),
            readPersistentApps: { dockItems },
            writePersistentApps: { dockItems = $0; return true },
            restartDock: {}
        )

        // Round 1: prune Codex (CardDeck was NOT pinned originally -> added)
        #expect(manager.pruneManagedApps(cards: [codex], selfAppURL: selfURL, keepSelfInDock: true).changedCount == 1)
        #expect(dockItems.compactMap(tileBID) == ["com.apple.Safari", "com.anthropic.claudefordesktop", "com.apple.Notes", "com.sansanye.carddeck"])

        // Round 2: prune Claude as well
        #expect(manager.pruneManagedApps(cards: [codex, claude], selfAppURL: selfURL, keepSelfInDock: true).changedCount == 1)
        #expect(dockItems.compactMap(tileBID) == ["com.apple.Safari", "com.apple.Notes", "com.sansanye.carddeck"])

        // Restore: exact A/B/C/D order restored AND unpinned CardDeck removed!
        let restored = manager.restorePrunedApps()
        #expect(restored.changedCount == 2)
        #expect(dockItems.compactMap(tileBID) == [
            "com.apple.Safari",
            "com.openai.codex",
            "com.anthropic.claudefordesktop",
            "com.apple.Notes"
        ])
    }

    // MARK: - Group 12: Terminal OSC 52 clipboard exfiltration & silent write blocked

    @Test @MainActor
    func terminalBlocksOSC52ClipboardReadAlwaysAndWriteByDefault() {
        let view = ActivityTerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 320))
        #expect(view.allowProtocolClipboardWrite == false)

        // Direct delegate check
        #expect(view.clipboardGuard.clipboardRead(source: view) == nil)
        #expect(view.clipboardGuard.blockedReadCount == 1)

        view.clipboardGuard.clipboardCopy(source: view, content: Data("injected".utf8))
        #expect(view.clipboardGuard.blockedWriteCount == 1)

        // Feed raw OSC 52 query & write escape sequences into SwiftTerm's parser (never touches real NSPasteboard).
        view.feed(text: "\u{001B}]52;c;?\u{0007}")
        #expect(view.clipboardGuard.blockedReadCount >= 2)

        view.feed(text: "\u{001B}]52;c;aW5qZWN0ZWQ=\u{0007}")
        #expect(view.clipboardGuard.blockedWriteCount >= 2)
    }

    // MARK: - Group 13: Future config version read-only compatibility mode

    @Test @MainActor
    func futureConfigVersionLoadsReadOnlyAndNeverOverwritesOriginalFile() throws {
        let dir = try tempDir("g13")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("config.json")
        let futureJSON = """
        {
          "version": 99,
          "futureFeatureFlag": true,
          "cards": [
            {
              "id": "\(UUID().uuidString)",
              "name": "FutureApp",
              "kind": "webApp",
              "group": "AI",
              "urlString": "https://example.com",
              "futureCardMeta": "must-not-be-dropped"
            }
          ]
        }
        """
        let originalData = Data(futureJSON.utf8)
        try originalData.write(to: fileURL)

        let store = ConfigStore(configurationURL: fileURL)
        #expect(store.isReadOnlyFutureVersion == true)
        #expect(store.errorMessage?.contains("v99") == true)
        #expect(store.config.cards.first?.name == "FutureApp")

        // Mutate in memory & flush -> original file MUST remain byte-for-byte untouched!
        store.config.pinned.toggle()
        store.flush()
        let onDisk = try Data(contentsOf: fileURL)
        #expect(onDisk == originalData)
    }

    // MARK: - Group 14: Live terminal restart reaps old PID & ANSI regex strips cleanly

    @Test @MainActor
    func ansiStrippingWorksAndLiveTerminalRestartReapsOldPID() async throws {
        let raw = "\u{001B}[38;5;208mCompiling\u{001B}[0m \u{001B}]0;WindowTitle\u{0007}Done!\r"
        #expect(EmbeddedSessions.stripANSI(raw) == "Compiling Done!\n")

        let dir = try tempDir("g14")
        defer { try? FileManager.default.removeItem(at: dir) }
        let embedded = EmbeddedSessions()
        defer { embedded.shutdown() }

        let card = CardItem(name: "SleepTerm", kind: .terminal, group: "CLI", command: "sleep 30", workingDirectory: dir.path)
        _ = embedded.view(for: card)
        let oldPID = try #require(embedded.terminalPID(card.id))
        #expect(oldPID > 1)

        // Restart while still running -> must kill old PID and start a new shell PID!
        embedded.restartSession(card.id)
        let newPID = try #require(embedded.terminalPID(card.id))
        #expect(newPID != oldPID)

        // Wait briefly for old child to be reaped (kill(oldPID, 0) fails with ESRCH).
        var exited = false
        for _ in 0..<25 {
            if kill(oldPID, 0) != 0 {
                exited = true
                break
            }
            try await Task.sleep(for: .milliseconds(40))
        }
        #expect(exited)
    }

    // MARK: - Group 15: proc_listallpids full PID scan

    @Test
    func procListAllPIDsIncludesSelfAndFreshChildProcess() throws {
        let myPID = ProcessInfo.processInfo.processIdentifier
        let allPIDs = ActivityMonitor.allSystemPIDs()
        #expect(allPIDs.contains(myPID))

        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["10"]
        try child.run()
        defer {
            child.terminate()
            child.waitUntilExit()
        }
        let childPID = child.processIdentifier
        let (childMap, _) = ActivityMonitor.buildProcessMaps()
        #expect(childMap[myPID]?.contains(childPID) == true)
    }

    // MARK: - Group 16: ActivityMonitor parsers & CPU streak reset

    @Test
    func activityMonitorFixesAllFourFalseBusyAndFalseIdleCases() {
        // 16a: Codex session_meta-only at 2s MUST be idle (NOT busy).
        let metaOnly = """
        {"type":"session_meta","payload":{"id":"abc","cwd":"/tmp"}}
        """
        #expect(ActivityMonitor.parseCodexRolloutState(tail: metaOnly, fileAgeSeconds: 2.0) == .idle)
        #expect(ActivityMonitor.parseCodexRolloutBusy(tail: metaOnly, fileAgeSeconds: 2.0) == false)

        // 16b: Codex task_started silent for 46s stays active; silent for 400s degrades to unknown (NOT completed!).
        let startedOnly = """
        {"type":"event_msg","payload":{"type":"task_started"}}
        """
        #expect(ActivityMonitor.parseCodexRolloutState(tail: startedOnly, fileAgeSeconds: 46.0) == .active)
        let staleState = ActivityMonitor.parseCodexRolloutState(tail: startedOnly, fileAgeSeconds: 400.0)
        #expect(staleState == .unknown)
        #expect(AgentProbeResult(state: staleState, taskTitle: nil, startedAt: nil).hasExplicitCompletion == false)

        // Explicit completion IS .completed
        let completed = """
        {"type":"event_msg","payload":{"type":"task_started"}}
        {"type":"event_msg","payload":{"type":"task_complete"}}
        """
        #expect(ActivityMonitor.parseCodexRolloutState(tail: completed, fileAgeSeconds: 10.0) == .completed)

        // 16c: Antigravity RUNNING followed by unknown DIAGNOSTIC record MUST stay active!
        let diagTail = """
        {"type":"PLANNER_RESPONSE","status":"RUNNING"}
        {"type":"DIAGNOSTIC_HEARTBEAT","status":"DONE"}
        """
        #expect(ActivityMonitor.parseAntigravityTranscriptState(tail: diagTail, fileAgeSeconds: 12.0) == .active)
        #expect(ActivityMonitor.parseAntigravityTranscriptBusy(tail: diagTail, fileAgeSeconds: 12.0) == true)

        // 16d: CPU 3% -> 15% -> 3% while busy MUST reset lowStreak on 15% and remain busy!
        var high = 0, worker = 0, low = 0
        #expect(ActivityMonitor.evaluateBusyTransition(
            currentlyBusy: true, cpuPercent: 3.0, hasActiveWorker: false, inInteractionGrace: false,
            highStreak: &high, workerStreak: &worker, lowStreak: &low
        ) == true)
        #expect(low == 1)
        #expect(ActivityMonitor.evaluateBusyTransition(
            currentlyBusy: true, cpuPercent: 15.0, hasActiveWorker: false, inInteractionGrace: false,
            highStreak: &high, workerStreak: &worker, lowStreak: &low
        ) == true)
        #expect(low == 0)
        #expect(ActivityMonitor.evaluateBusyTransition(
            currentlyBusy: true, cpuPercent: 3.0, hasActiveWorker: false, inInteractionGrace: false,
            highStreak: &high, workerStreak: &worker, lowStreak: &low
        ) == true)
        #expect(low == 1)
    }

    // MARK: - Group 17: Privacy opt-out disables external runtime DB/log probes

    @Test
    func disablingReadExternalTaskDetailsReturnsNilForAllAuthoritativeProbes() {
        #expect(ActivityMonitor.probeAuthoritativeState(bundleID: "com.openai.codex", enabled: false) == nil)
        #expect(ActivityMonitor.probeAuthoritativeState(bundleID: "com.google.antigravity", enabled: false) == nil)
        #expect(ActivityMonitor.probeAuthoritativeState(bundleID: "com.minimax.agent.cn", enabled: false) == nil)
    }

    // MARK: - Group 18: Number shortcuts match displayedCards when showRunningOnly is enabled

    @Test @MainActor
    func numberShortcutsSelectDisplayedCardsUnderShowRunningOnlyFilter() throws {
        let dir = try tempDir("g18")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ConfigStore(configurationURL: dir.appendingPathComponent("config.json"))
        let idleWeb = CardItem(name: "IdleWeb", kind: .webApp, group: "AI", urlString: "https://example.com/1")
        let runningWeb = CardItem(name: "RunningWeb", kind: .webApp, group: "AI", urlString: "https://example.com/2")
        let idleTerm = CardItem(name: "IdleTerm", kind: .terminal, group: "AI", command: "echo hi", workingDirectory: dir.path)
        store.config.cards = [idleWeb, runningWeb, idleTerm]

        let controller = DeckController(store: store, testing: true)
        controller.start()
        defer { controller.stop() }

        // Start only `runningWeb` so it is non-idle.
        controller.select(runningWeb)
        #expect(controller.status(runningWeb) != .idle)
        #expect(controller.status(idleWeb) == .idle)

        // Enable "showRunningOnly" filter: displayedCards must be [runningWeb], while store.visibleCards still has all 3.
        controller.showRunningOnly = true
        #expect(store.visibleCards.count == 3)
        #expect(controller.displayedCards.map(\.id) == [runningWeb.id])

        // Trigger hotkey index 1 -> MUST select runningWeb, NOT idleWeb!
        controller.keys.action?(1)
        #expect(controller.left?.id == runningWeb.id)
        #expect(controller.status(idleWeb) == .idle)
    }
}
