import AppKit
import Foundation

struct DockOperationResult: Equatable {
    var changedCount: Int
    var message: String
}

/// Manages optional macOS Dock decluttering: removes persistent Dock pins for apps
/// already managed in CardDeck while keeping a full lossless backup for one-click restore.
@MainActor
final class DockManager {
    struct BackupEntry {
        let index: Int
        let tile: [String: Any]
    }

    private struct BackupSnapshot {
        var entries: [BackupEntry]
        var originalOrder: [String]
        var addedSelfTile: Bool
        var selfTileKey: String?
    }

    let backupURL: URL
    let autoHideBackupURL: URL
    private let readPersistentApps: () -> [[String: Any]]?
    private let writePersistentApps: ([[String: Any]]) -> Bool
    private let readRecentApps: () -> [[String: Any]]?
    private let writeRecentApps: ([[String: Any]]) -> Bool
    private let readAutoHide: () -> Bool
    private let writeAutoHide: (Bool) -> Bool
    private let restartDock: () -> Void

    init(
        backupURL: URL? = nil,
        readPersistentApps: (() -> [[String: Any]]?)? = nil,
        writePersistentApps: (([[String: Any]]) -> Bool)? = nil,
        readRecentApps: (() -> [[String: Any]]?)? = nil,
        writeRecentApps: (([[String: Any]]) -> Bool)? = nil,
        readAutoHide: (() -> Bool)? = nil,
        writeAutoHide: ((Bool) -> Bool)? = nil,
        restartDock: (() -> Void)? = nil
    ) {
        let parent = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let resolvedBackup = backupURL ?? parent.appendingPathComponent("CardDeck/dock-backup.plist")
        self.backupURL = resolvedBackup
        self.autoHideBackupURL = resolvedBackup.deletingLastPathComponent().appendingPathComponent("dock-autohide-backup.plist")
        let customIO = (readPersistentApps != nil || writePersistentApps != nil || readAutoHide != nil || writeAutoHide != nil)
        self.readPersistentApps = readPersistentApps ?? {
            CFPreferencesAppSynchronize("com.apple.dock" as CFString)
            return CFPreferencesCopyAppValue("persistent-apps" as CFString, "com.apple.dock" as CFString) as? [[String: Any]]
        }
        self.writePersistentApps = writePersistentApps ?? { items in
            CFPreferencesSetAppValue("persistent-apps" as CFString, items as CFPropertyList, "com.apple.dock" as CFString)
            return CFPreferencesAppSynchronize("com.apple.dock" as CFString)
        }
        self.readRecentApps = readRecentApps ?? (customIO ? { nil } : {
            CFPreferencesAppSynchronize("com.apple.dock" as CFString)
            return CFPreferencesCopyAppValue("recent-apps" as CFString, "com.apple.dock" as CFString) as? [[String: Any]]
        })
        self.writeRecentApps = writeRecentApps ?? (customIO ? { _ in true } : { items in
            CFPreferencesSetAppValue("recent-apps" as CFString, items as CFPropertyList, "com.apple.dock" as CFString)
            return CFPreferencesAppSynchronize("com.apple.dock" as CFString)
        })
        self.readAutoHide = readAutoHide ?? (customIO ? { false } : {
            CFPreferencesAppSynchronize("com.apple.dock" as CFString)
            return (CFPreferencesCopyAppValue("autohide" as CFString, "com.apple.dock" as CFString) as? Bool) ?? false
        })
        self.writeAutoHide = writeAutoHide ?? (customIO ? { _ in true } : { hidden in
            CFPreferencesSetAppValue("autohide" as CFString, hidden as CFPropertyList, "com.apple.dock" as CFString)
            return CFPreferencesAppSynchronize("com.apple.dock" as CFString)
        })
        self.restartDock = restartDock ?? {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
            task.arguments = ["Dock"]
            try? task.run()
        }
    }

    static func applyActivationPolicy(showInDock: Bool) {
        let desired: NSApplication.ActivationPolicy = showInDock ? .regular : .accessory
        if NSApp.activationPolicy() != desired {
            NSApp.setActivationPolicy(desired)
        }
    }

    var backedUpCount: Int { loadSnapshot().entries.count }

    func countManagedPinnedApps(cards: [CardItem]) -> Int {
        guard let current = readPersistentApps() else { return 0 }
        let matcher = ManagedMatcher(cards: cards)
        return current.filter { matcher.matches(tile: $0) }.count
    }

    /// Deduplicates and updates any existing CardDeck Dock pin strictly matching our own bundle identifier
    /// (never touching another developer's app that merely shares the `CardDeck.app` filename).
    func syncSelfDockPin(to selfAppURL: URL = Bundle.main.bundleURL) {
        guard selfAppURL.pathExtension.lowercased() == "app",
              let current = readPersistentApps() else { return }
        let selfID = Bundle(url: selfAppURL)?.bundleIdentifier ?? "com.sansanye.carddeck"
        let desiredPath = selfAppURL.standardizedFileURL.path
        var updated: [[String: Any]] = []
        var foundSelf = false
        var changed = false

        for tile in current {
            let data = tile["tile-data"] as? [String: Any]
            let bid = (data?["bundle-identifier"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawURL = (data?["file-data"] as? [String: Any])?["_CFURLString"] as? String
            let tileURL = rawURL.flatMap(URL.init(string:))?.standardizedFileURL
            let tilePath = tileURL?.path

            let isCardDeck: Bool
            if let bid, !bid.isEmpty {
                isCardDeck = (bid == selfID)
            } else if let tileURL {
                let resolvedBID = Bundle(url: tileURL)?.bundleIdentifier
                isCardDeck = (resolvedBID == selfID) || (resolvedBID == nil && tilePath == desiredPath)
            } else {
                isCardDeck = false
            }

            if isCardDeck {
                if !foundSelf {
                    foundSelf = true
                    if tilePath != desiredPath, let replacement = Self.makeDockTile(appURL: selfAppURL, bundleID: selfID) {
                        updated.append(replacement)
                        changed = true
                    } else {
                        updated.append(tile)
                    }
                } else {
                    // Remove duplicate CardDeck pin!
                    changed = true
                }
            } else {
                updated.append(tile)
            }
        }

        if changed && writePersistentApps(updated) {
            restartDock()
        }
    }

    func pruneManagedApps(cards: [CardItem], selfAppURL: URL? = Bundle.main.bundleURL, keepSelfInDock: Bool = true) -> DockOperationResult {
        guard let current = readPersistentApps() else {
            return DockOperationResult(changedCount: 0, message: "未能读取系统程序坞配置。")
        }
        let matcher = ManagedMatcher(cards: cards)
        var kept: [[String: Any]] = []
        var removed: [BackupEntry] = []

        for (index, tile) in current.enumerated() {
            if matcher.matches(tile: tile) {
                removed.append(BackupEntry(index: index, tile: tile))
            } else {
                kept.append(tile)
            }
        }

        // Optionally ensure CardDeck itself has a pin so the Dock keeps exactly one entry.
        var addedSelf = false
        var addedSelfKey: String?
        if keepSelfInDock, let selfAppURL, selfAppURL.pathExtension.lowercased() == "app" {
            let selfID = Bundle(url: selfAppURL)?.bundleIdentifier ?? "com.sansanye.carddeck"
            let alreadyPinned = kept.contains { tileMatches(tile: $0, bundleID: selfID, path: selfAppURL.standardizedFileURL.path) }
            if !alreadyPinned, let selfTile = Self.makeDockTile(appURL: selfAppURL, bundleID: selfID) {
                kept.append(selfTile)
                addedSelf = true
                addedSelfKey = tileIdentity(selfTile)
            }
        }

        // Also prune matching managed apps from Dock recent-apps so closed apps don't linger in Dock.
        var prunedRecent = false
        if let recent = readRecentApps() {
            let keptRecent = recent.filter { !matcher.matches(tile: $0) }
            if keptRecent.count != recent.count {
                prunedRecent = writeRecentApps(keptRecent)
            }
        }

        guard !removed.isEmpty || addedSelf || prunedRecent else {
            return DockOperationResult(changedCount: 0, message: "程序坞已精简，没有多余的已接入应用固定图标。")
        }

        if !removed.isEmpty || addedSelf {
            var snapshot = loadSnapshot()
            if snapshot.originalOrder.isEmpty {
                snapshot.originalOrder = current.map(tileIdentity).filter { !$0.isEmpty }
            }
            for entry in removed {
                let key = tileIdentity(entry.tile)
                if !snapshot.entries.contains(where: { tileIdentity($0.tile) == key }) {
                    snapshot.entries.append(entry)
                }
                if !key.isEmpty && !snapshot.originalOrder.contains(key) {
                    // A newly pinned app added between prune rounds: anchor it beside its current neighbor.
                    if entry.index > 0,
                       let prevPos = snapshot.originalOrder.firstIndex(of: tileIdentity(current[entry.index - 1])) {
                        snapshot.originalOrder.insert(key, at: prevPos + 1)
                    } else if entry.index + 1 < current.count,
                              let nextPos = snapshot.originalOrder.firstIndex(of: tileIdentity(current[entry.index + 1])) {
                        snapshot.originalOrder.insert(key, at: nextPos)
                    } else {
                        snapshot.originalOrder.append(key)
                    }
                }
            }
            if addedSelf {
                snapshot.addedSelfTile = true
                snapshot.selfTileKey = addedSelfKey
            }
            guard saveSnapshot(snapshot) else {
                return DockOperationResult(changedCount: 0, message: "无法写入程序坞备份，已取消修改以保护原配置。")
            }
        }

        if !removed.isEmpty || addedSelf {
            guard writePersistentApps(kept) else {
                return DockOperationResult(changedCount: 0, message: "写入系统程序坞失败。")
            }
        }
        restartDock()
        if removed.isEmpty {
            return DockOperationResult(changedCount: 0, message: addedSelf ? "已在程序坞固定 AI 卡包。" : "已清理程序坞中的最近使用残留图标。")
        }
        return DockOperationResult(changedCount: removed.count, message: "已从程序坞移出 \(removed.count) 个已接入应用的固定图标并保留备份。")
    }

    func restorePrunedApps() -> DockOperationResult {
        let snapshot = loadSnapshot()
        guard !snapshot.entries.isEmpty || snapshot.addedSelfTile else {
            return DockOperationResult(changedCount: 0, message: "没有需要恢复的程序坞图标备份。")
        }
        guard var current = readPersistentApps() else {
            return DockOperationResult(changedCount: 0, message: "未能读取系统程序坞配置。")
        }

        // Remove the self pin if CardDeck was NOT pinned prior to pruning.
        var removedSelf = false
        if snapshot.addedSelfTile, let selfKey = snapshot.selfTileKey, !selfKey.isEmpty {
            let before = current.count
            current.removeAll { tileIdentity($0) == selfKey }
            removedSelf = current.count != before
        }

        // Restore all pruned tiles in their exact original relative order using `originalOrder`.
        let orderIndex: [String: Int] = Dictionary(
            snapshot.originalOrder.enumerated().map { ($0.element, $0.offset) },
            uniquingKeysWith: { first, _ in first }
        )
        let sortedEntries = snapshot.entries.sorted { a, b in
            let ka = tileIdentity(a.tile)
            let kb = tileIdentity(b.tile)
            let oa = orderIndex[ka] ?? Int.max
            let ob = orderIndex[kb] ?? Int.max
            if oa != ob { return oa < ob }
            return a.index < b.index
        }

        var restored = 0
        for entry in sortedEntries {
            let key = tileIdentity(entry.tile)
            guard !current.contains(where: { tileIdentity($0) == key }) else { continue }
            let insertAt: Int
            if let myRank = orderIndex[key] {
                // Find the latest original tile ranked BEFORE `myRank` that already exists in `current`.
                var afterPos: Int?
                var bestPrevRank = -1
                for (curIdx, tile) in current.enumerated() {
                    if let r = orderIndex[tileIdentity(tile)], r < myRank, r > bestPrevRank {
                        bestPrevRank = r
                        afterPos = curIdx + 1
                    }
                }
                if let afterPos {
                    insertAt = afterPos
                } else {
                    // Otherwise insert right before the earliest original tile ranked AFTER `myRank`.
                    var beforePos: Int?
                    var bestNextRank = Int.max
                    for (curIdx, tile) in current.enumerated() {
                        if let r = orderIndex[tileIdentity(tile)], r > myRank, r < bestNextRank {
                            bestNextRank = r
                            beforePos = curIdx
                        }
                    }
                    insertAt = beforePos ?? min(max(0, entry.index), current.count)
                }
            } else {
                insertAt = min(max(0, entry.index), current.count)
            }
            current.insert(entry.tile, at: min(max(0, insertAt), current.count))
            restored += 1
        }

        guard writePersistentApps(current) else {
            return DockOperationResult(changedCount: 0, message: "恢复系统程序坞失败。")
        }
        try? FileManager.default.removeItem(at: backupURL)
        restartDock()
        if restored == 0 && removedSelf {
            return DockOperationResult(changedCount: 1, message: "已恢复原程序坞状态并移出精简期间添加的卡包图标。")
        }
        return DockOperationResult(changedCount: restored, message: "已将 \(restored) 个应用图标恢复到程序坞。")
    }

    /// Enables macOS Dock auto-hide while CardDeck is running, transactionally verifying backup creation
    /// BEFORE altering Dock settings and verifying system restore BEFORE deleting the backup.
    @discardableResult
    func applyAutoHideDock(_ enabled: Bool) -> DockOperationResult {
        if enabled {
            let current = readAutoHide()
            let hadBackup = FileManager.default.fileExists(atPath: autoHideBackupURL.path)
            if !hadBackup {
                let payload: [String: Any] = ["originalAutoHide": current]
                do {
                    try FileManager.default.createDirectory(at: autoHideBackupURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    let data = try PropertyListSerialization.data(fromPropertyList: payload, format: .binary, options: 0)
                    try data.write(to: autoHideBackupURL, options: .atomic)
                } catch {
                    return DockOperationResult(changedCount: 0, message: "无法写入程序坞自动隐藏备份，已取消修改以保护原配置。")
                }
            }
            guard !current else {
                return DockOperationResult(changedCount: 0, message: "系统程序坞已处于自动隐藏状态。")
            }
            guard writeAutoHide(true) else {
                if !hadBackup { try? FileManager.default.removeItem(at: autoHideBackupURL) }
                return DockOperationResult(changedCount: 0, message: "设置程序坞自动隐藏失败。")
            }
            restartDock()
            return DockOperationResult(changedCount: 1, message: "已开启程序坞自动隐藏，退出 AI 卡包时将自动恢复原状。")
        } else {
            return restoreAutoHideDockIfNeeded()
        }
    }

    @discardableResult
    func restoreAutoHideDockIfNeeded() -> DockOperationResult {
        guard let data = try? Data(contentsOf: autoHideBackupURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let original = plist["originalAutoHide"] as? Bool else {
            return DockOperationResult(changedCount: 0, message: "系统程序坞状态无需恢复。")
        }
        let current = readAutoHide()
        if current != original {
            guard writeAutoHide(original) else {
                // Keep backup intact so the user or next shutdown can retry cleanly!
                return DockOperationResult(changedCount: 0, message: "恢复程序坞显示状态失败，已保留原备份供重试。")
            }
            guard readAutoHide() == original else {
                return DockOperationResult(changedCount: 0, message: "程序坞状态回读校验未通过，已保留原备份供重试。")
            }
            try? FileManager.default.removeItem(at: autoHideBackupURL)
            restartDock()
            return DockOperationResult(changedCount: 1, message: original ? "已保持系统程序坞自动隐藏。" : "已恢复系统程序坞常显状态。")
        }
        try? FileManager.default.removeItem(at: autoHideBackupURL)
        return DockOperationResult(changedCount: 0, message: "已恢复原程序坞自动隐藏设置。")
    }

    // MARK: - Helpers

    private struct ManagedMatcher {
        let bundleIDs: Set<String>
        let paths: Set<String>

        init(cards: [CardItem]) {
            var ids = Set<String>()
            var urls = Set<String>()
            for card in cards where card.kind == .desktopApp {
                if let bid = card.bundleIdentifier, !bid.isEmpty, bid != "com.sansanye.carddeck" {
                    ids.insert(bid)
                }
                if let url = card.appURL {
                    urls.insert(url.standardizedFileURL.path)
                } else if let path = card.appPath {
                    urls.insert(URL(fileURLWithPath: path).standardizedFileURL.path)
                }
            }
            bundleIDs = ids
            paths = urls
        }

        func matches(tile: [String: Any]) -> Bool {
            guard let data = tile["tile-data"] as? [String: Any] else { return false }
            if let bid = data["bundle-identifier"] as? String {
                if bid == "com.sansanye.carddeck" { return false }
                if bundleIDs.contains(bid) { return true }
            }
            if let fileData = data["file-data"] as? [String: Any],
               let raw = fileData["_CFURLString"] as? String,
               let url = URL(string: raw) {
                let path = url.standardizedFileURL.path
                if paths.contains(path) { return true }
            }
            return false
        }
    }

    private func tileMatches(tile: [String: Any], bundleID: String, path: String) -> Bool {
        guard let data = tile["tile-data"] as? [String: Any] else { return false }
        if let bid = data["bundle-identifier"] as? String, bid == bundleID { return true }
        if let fileData = data["file-data"] as? [String: Any],
           let raw = fileData["_CFURLString"] as? String,
           let url = URL(string: raw),
           url.standardizedFileURL.path == path {
            return true
        }
        return false
    }

    private func tileIdentity(_ tile: [String: Any]) -> String {
        guard let data = tile["tile-data"] as? [String: Any] else { return "" }
        if let bid = data["bundle-identifier"] as? String, !bid.isEmpty { return "bid:" + bid }
        if let fileData = data["file-data"] as? [String: Any],
           let raw = fileData["_CFURLString"] as? String,
           let url = URL(string: raw) {
            return "path:" + url.standardizedFileURL.path
        }
        return ""
    }

    private static func makeDockTile(appURL: URL, bundleID: String) -> [String: Any]? {
        let normalized = appURL.standardizedFileURL
        var urlString = normalized.absoluteString
        if !urlString.hasSuffix("/") { urlString += "/" }
        let label = FileManager.default.displayName(atPath: normalized.path)
            .replacingOccurrences(of: "\\.app$", with: "", options: [.regularExpression, .caseInsensitive])
        return [
            "tile-type": "file-tile",
            "tile-data": [
                "bundle-identifier": bundleID,
                "file-label": label,
                "file-type": 41,
                "file-data": [
                    "_CFURLString": urlString,
                    "_CFURLStringType": 15
                ]
            ]
        ]
    }

    private func loadSnapshot() -> BackupSnapshot {
        guard let data = try? Data(contentsOf: backupURL),
              let raw = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        else {
            return BackupSnapshot(entries: [], originalOrder: [], addedSelfTile: false, selfTileKey: nil)
        }
        if let dict = raw as? [String: Any] {
            let rawEntries = dict["entries"] as? [[String: Any]] ?? []
            let entries: [BackupEntry] = rawEntries.compactMap { item in
                guard let index = item["index"] as? Int, let tile = item["tile"] as? [String: Any] else { return nil }
                return BackupEntry(index: index, tile: tile)
            }
            let originalOrder = dict["originalOrder"] as? [String] ?? []
            let addedSelf = dict["addedSelfTile"] as? Bool ?? false
            let selfKey = dict["selfTileKey"] as? String
            return BackupSnapshot(entries: entries, originalOrder: originalOrder, addedSelfTile: addedSelf, selfTileKey: selfKey)
        }
        // Backwards compatibility with v2.x array-only backup files.
        if let legacy = raw as? [[String: Any]] {
            let entries: [BackupEntry] = legacy.compactMap { item in
                guard let index = item["index"] as? Int, let tile = item["tile"] as? [String: Any] else { return nil }
                return BackupEntry(index: index, tile: tile)
            }
            return BackupSnapshot(entries: entries, originalOrder: [], addedSelfTile: false, selfTileKey: nil)
        }
        return BackupSnapshot(entries: [], originalOrder: [], addedSelfTile: false, selfTileKey: nil)
    }

    private func saveSnapshot(_ snapshot: BackupSnapshot) -> Bool {
        var payload: [String: Any] = [
            "entries": snapshot.entries.map { ["index": $0.index, "tile": $0.tile] },
            "originalOrder": snapshot.originalOrder,
            "addedSelfTile": snapshot.addedSelfTile
        ]
        if let selfKey = snapshot.selfTileKey {
            payload["selfTileKey"] = selfKey
        }
        do {
            try FileManager.default.createDirectory(at: backupURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try PropertyListSerialization.data(fromPropertyList: payload, format: .binary, options: 0)
            try data.write(to: backupURL, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}
