import Foundation
import Testing
@testable import CardDeck

@MainActor
struct DockManagerTests {
    private func tile(bundleID: String, path: String, label: String) -> [String: Any] {
        [
            "tile-type": "file-tile",
            "tile-data": [
                "bundle-identifier": bundleID,
                "file-label": label,
                "file-data": [
                    "_CFURLString": URL(fileURLWithPath: path).absoluteString + "/",
                    "_CFURLStringType": 15
                ]
            ]
        ]
    }

    @Test func prunesOnlyManagedAppsKeepsCardDeckAndRestoresLosslessly() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("CardDeckDock-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let backupURL = dir.appendingPathComponent("dock-backup.plist")

        var dockTiles: [[String: Any]] = [
            tile(bundleID: "com.apple.Safari", path: "/Applications/Safari.app", label: "Safari"),
            tile(bundleID: "com.anthropic.claudefordesktop", path: "/Applications/Claude.app", label: "Claude"),
            tile(bundleID: "com.google.antigravity", path: "/Applications/Antigravity.app", label: "Antigravity"),
            tile(bundleID: "com.apple.Notes", path: "/System/Applications/Notes.app", label: "Notes")
        ]
        var restarts = 0

        let manager = DockManager(
            backupURL: backupURL,
            readPersistentApps: { dockTiles },
            writePersistentApps: { updated in dockTiles = updated; return true },
            restartDock: { restarts += 1 }
        )

        let cards = [
            CardItem(name: "Claude", kind: .desktopApp, group: "对话", bundleIdentifier: "com.anthropic.claudefordesktop", appPath: "/Applications/Claude.app"),
            CardItem(name: "Antigravity", kind: .desktopApp, group: "编程", bundleIdentifier: "com.google.antigravity", appPath: "/Applications/Antigravity.app"),
            CardItem(name: "Claude Code", kind: .terminal, group: "编程", command: "claude")
        ]

        #expect(manager.countManagedPinnedApps(cards: cards) == 2)
        let selfURL = URL(fileURLWithPath: "/Applications/CardDeck.app")
        let pruneRes = manager.pruneManagedApps(cards: cards, selfAppURL: selfURL, keepSelfInDock: true)
        #expect(pruneRes.changedCount == 2)
        #expect(restarts == 1)
        #expect(manager.backedUpCount == 2)
        #expect(manager.countManagedPinnedApps(cards: cards) == 0)

        let keptIDs = dockTiles.compactMap { ($0["tile-data"] as? [String: Any])?["bundle-identifier"] as? String }
        #expect(keptIDs == ["com.apple.Safari", "com.apple.Notes", "com.sansanye.carddeck"])

        let restoreRes = manager.restorePrunedApps()
        #expect(restoreRes.changedCount == 2)
        #expect(restarts == 2)
        #expect(manager.backedUpCount == 0)
        let restoredIDs = dockTiles.compactMap { ($0["tile-data"] as? [String: Any])?["bundle-identifier"] as? String }
        #expect(restoredIDs.contains("com.anthropic.claudefordesktop"))
        #expect(restoredIDs.contains("com.google.antigravity"))
        #expect(restoredIDs.first == "com.apple.Safari")
    }
}
