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
        restartDock: (() -> Void)? = nil
    ) {
        let parent = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let resolvedBackup = backupURL ?? parent.appendingPathComponent("CardDeck/dock-backup.plist")
        self.backupURL = resolvedBackup
        self.autoHideBackupURL = resolvedBackup.deletingLastPathComponent().appendingPathComponent("dock-autohide-backup.plist")
        let customIO = (readPersistentApps != nil || writePersistentApps != nil)
        self.readPersistentApps = readPersistentApps ?? {
            CFPreferencesAppSynchronize("com.apple.dock" as CFString)
            return CFPreferencesCopyAppValue("persistent-apps" as CFString, "com.apple.dock" as CFString) as? [[String: Any]]
        }
        self.writePersistentApps = writePersistentApps ?? { items in
            CFPreferencesSetAppValue("persistent-apps" as CFString, items as CFPropertyList, "com.apple.dock" as CFString)
            return CFPreferencesAppSynchronize("com.apple.dock" as CFString)
        }
        self.readRecentApps = customIO ? { nil } : {
            CFPreferencesAppSynchronize("com.apple.dock" as CFString)
            return CFPreferencesCopyAppValue("recent-apps" as CFString, "com.apple.dock" as CFString) as? [[String: Any]]
        }
        self.writeRecentApps = customIO ? { _ in true } : { items in
            CFPreferencesSetAppValue("recent-apps" as CFString, items as CFPropertyList, "com.apple.dock" as CFString)
            return CFPreferencesAppSynchronize("com.apple.dock" as CFString)
        }
        self.readAutoHide = customIO ? { false } : {
            CFPreferencesAppSynchronize("com.apple.dock" as CFString)
            return (CFPreferencesCopyAppValue("autohide" as CFString, "com.apple.dock" as CFString) as? Bool) ?? false
        }
        self.writeAutoHide = customIO ? { _ in true } : { hidden in
            CFPreferencesSetAppValue("autohide" as CFString, hidden as CFPropertyList, "com.apple.dock" as CFString)
            return CFPreferencesAppSynchronize("com.apple.dock" as CFString)
        }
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

    var backedUpCount: Int { loadBackup().count }

    func countManagedPinnedApps(cards: [CardItem]) -> Int {
        guard let current = readPersistentApps() else { return 0 }
        let matcher = ManagedMatcher(cards: cards)
        return current.filter { matcher.matches(tile: $0) }.count
    }

    /// Deduplicates and updates any existing CardDeck Dock pin so it always points to the running bundle
    /// (preventing duplicate Dock icons when moving from build/CardDeck.app to /Applications/CardDeck.app).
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
            let bid = data?["bundle-identifier"] as? String
            let rawURL = (data?["file-data"] as? [String: Any])?["_CFURLString"] as? String
            let tilePath = rawURL.flatMap(URL.init(string:))?.standardizedFileURL.path
            let isCardDeck = (bid == selfID) || (tilePath?.hasSuffix("/CardDeck.app") == true)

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
        if keepSelfInDock, let selfAppURL, selfAppURL.pathExtension.lowercased() == "app" {
            let selfID = Bundle(url: selfAppURL)?.bundleIdentifier ?? "com.sansanye.carddeck"
            let alreadyPinned = kept.contains { tileMatches(tile: $0, bundleID: selfID, path: selfAppURL.standardizedFileURL.path) }
            if !alreadyPinned, let selfTile = Self.makeDockTile(appURL: selfAppURL, bundleID: selfID) {
                kept.append(selfTile)
                addedSelf = true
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

        if !removed.isEmpty {
            var existing = loadBackup()
            for entry in removed {
                let key = tileIdentity(entry.tile)
                if !existing.contains(where: { tileIdentity($0.tile) == key }) {
                    existing.append(entry)
                }
            }
            guard saveBackup(existing) else {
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
        let backup = loadBackup()
        guard !backup.isEmpty else {
            return DockOperationResult(changedCount: 0, message: "没有需要恢复的程序坞图标备份。")
        }
        guard var current = readPersistentApps() else {
            return DockOperationResult(changedCount: 0, message: "未能读取系统程序坞配置。")
        }

        var restored = 0
        for entry in backup.sorted(by: { $0.index < $1.index }) {
            let key = tileIdentity(entry.tile)
            guard !current.contains(where: { tileIdentity($0) == key }) else { continue }
            let insertAt = min(max(0, entry.index), current.count)
            current.insert(entry.tile, at: insertAt)
            restored += 1
        }

        guard writePersistentApps(current) else {
            return DockOperationResult(changedCount: 0, message: "恢复系统程序坞失败。")
        }
        try? FileManager.default.removeItem(at: backupURL)
        restartDock()
        return DockOperationResult(changedCount: restored, message: "已将 \(restored) 个应用图标恢复到程序坞。")
    }

    /// Enables macOS Dock auto-hide while CardDeck is running, backing up the user's original state for lossless restore on exit.
    @discardableResult
    func applyAutoHideDock(_ enabled: Bool) -> DockOperationResult {
        if enabled {
            let current = readAutoHide()
            if !FileManager.default.fileExists(atPath: autoHideBackupURL.path) {
                let payload: [String: Any] = ["originalAutoHide": current]
                try? FileManager.default.createDirectory(at: autoHideBackupURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                if let data = try? PropertyListSerialization.data(fromPropertyList: payload, format: .binary, options: 0) {
                    try? data.write(to: autoHideBackupURL, options: .atomic)
                }
            }
            guard !current else {
                return DockOperationResult(changedCount: 0, message: "系统程序坞已处于自动隐藏状态。")
            }
            guard writeAutoHide(true) else {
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
        try? FileManager.default.removeItem(at: autoHideBackupURL)
        let current = readAutoHide()
        guard current != original else {
            return DockOperationResult(changedCount: 0, message: "已恢复原程序坞自动隐藏设置。")
        }
        guard writeAutoHide(original) else {
            return DockOperationResult(changedCount: 0, message: "恢复程序坞显示状态失败。")
        }
        restartDock()
        return DockOperationResult(changedCount: 1, message: original ? "已保持系统程序坞自动隐藏。" : "已恢复系统程序坞常显状态。")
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

    private func loadBackup() -> [BackupEntry] {
        guard let data = try? Data(contentsOf: backupURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [[String: Any]]
        else { return [] }
        return plist.compactMap { dict in
            guard let index = dict["index"] as? Int, let tile = dict["tile"] as? [String: Any] else { return nil }
            return BackupEntry(index: index, tile: tile)
        }
    }

    private func saveBackup(_ entries: [BackupEntry]) -> Bool {
        let payload: [[String: Any]] = entries.map { ["index": $0.index, "tile": $0.tile] }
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
