import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import CardDeck

@MainActor
struct PreferenceTests {
    private func withConfig(_ data: Data, _ body: (ConfigStore, URL) async throws -> Void) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("CardDeckPrefs-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("config.json")
        try data.write(to: url)
        try await body(ConfigStore(configurationURL: url), url)
    }

    @Test func v2ConfigMigratesToV5LiquidGlassDefaultsAndRespectsExplicitChanges() async throws {
        let old = Data(#"{"version":2,"cards":[],"followExternal":false,"hoverExpand":true,"draft":"保留草稿"}"#.utf8)
        try await withConfig(old) { store, url in
            #expect(!store.config.pinned)
            #expect(store.config.followExternal)
            #expect(!store.config.hoverExpand)
            #expect(store.config.showInDock)
            #expect(store.config.showInMenuBar)
            #expect(store.config.railHeightMode == .fullHeight)
            #expect(!store.config.pruneManagedDockIcons)
            #expect(store.config.glassStyle == .liquidRegular)
            #expect(store.config.railPosition == .left)
            #expect(store.config.terminalFontSize == 13.5)
            #expect(store.config.draft == "保留草稿")
            #expect(store.config.snippets.contains { $0.content == "保留草稿" })
            let migrated = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            #expect(migrated["version"] as? Int == DeckConfig.currentVersion)
            #expect(migrated["followExternal"] as? Bool == true)
            #expect(migrated["hoverExpand"] as? Bool == false)
            #expect(!store.config.restoreLastSessionOnLaunch)
            #expect(store.config.quitAllWhitelist.contains("io.github.clash-verge-rev.clash-verge-rev"))
            store.config.followExternal = false
            store.config.showInDock = false
            store.config.glassStyle = .liquidClear
            store.config.railPosition = .right
            store.config.terminalFontSize = 15
            let reopened = ConfigStore(configurationURL: url)
            #expect(!reopened.config.followExternal)
            #expect(!reopened.config.showInDock)
            #expect(reopened.config.glassStyle == .liquidClear)
            #expect(reopened.config.railPosition == .right)
            #expect(reopened.config.terminalFontSize == 15)
        }
    }

    @Test func frequentEditsAreDeferredAndLatestValueAutosaves() async throws {
        var config = DeckConfig()
        let first = CardItem(name: "测试", kind: .webApp, group: DeckConfig.standardGroups[0], urlString: "https://example.org")
        config.cards = [first]
        let initialData = try JSONEncoder().encode(config)
        try await withConfig(initialData) { store, url in
            store.config.leftID = first.id
            store.config.selectedGroup = first.group
            for tick in 1...20 { store.config.ratio = 0.3 + Double(tick) / 100.0 }
            store.config.draft = "第一稿"
            store.config.draft = "最后一稿"
            #expect(try Data(contentsOf: url) == initialData)
            for _ in 0..<100 {
                if try Data(contentsOf: url) != initialData { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(try JSONDecoder().decode(DeckConfig.self, from: Data(contentsOf: url)) == store.config)
        }
    }

    @Test func structuralEditsAndExplicitFlushPersistLatestSnapshotImmediately() async throws {
        try await withConfig(JSONEncoder().encode(DeckConfig())) { store, url in
            store.config.ratio = 0.42
            store.config.draft = "进行中"
            store.upsert(CardItem(name: "开发", kind: .terminal, group: "工具", command: "pwd"))
            #expect(ConfigStore(configurationURL: url).config == store.config)
            store.config.draft = "退出前"
            store.flush()
            #expect(ConfigStore(configurationURL: url).config == store.config)
            let afterFlush = try Data(contentsOf: url)
            try await Task.sleep(for: .milliseconds(420))
            #expect(try Data(contentsOf: url) == afterFlush)
        }
    }

    @Test func launchDoesNotRestoreLastSessionByDefault() async throws {
        var config = DeckConfig()
        let appCard = CardItem(
            name: "Antigravity",
            kind: .desktopApp,
            group: DeckConfig.standardGroups[0],
            bundleIdentifier: "com.google.antigravity",
            appPath: "/Applications/Antigravity.app"
        )
        config.cards = [appCard]
        config.leftID = appCard.id
        try await withConfig(try JSONEncoder().encode(config)) { store, _ in
            #expect(!store.config.restoreLastSessionOnLaunch)
            let controller = DeckController(store: store, testing: true)
            controller.start()
            #expect(store.config.leftID == nil)
            #expect(store.config.rightID == nil)
            #expect(controller.shown.isEmpty)
            controller.stop()
        }
    }

    @Test func quitAllWhitelistProtectsClashByDefaultAndSupportsToggling() async throws {
        var config = DeckConfig()
        let clash = CardItem(
            name: "Clash Verge",
            kind: .desktopApp,
            group: DeckConfig.proxyGroup,
            bundleIdentifier: "io.github.clash-verge-rev.clash-verge-rev",
            appPath: "/Applications/Clash Verge.app"
        )
        let catbox = CardItem(
            name: "CatBox",
            kind: .desktopApp,
            group: DeckConfig.proxyGroup,
            bundleIdentifier: "com.cbox.app",
            appPath: "/Applications/CatBox.app"
        )
        config.cards = [clash, catbox]
        #expect(config.isQuitProtected(clash))
        #expect(!config.isQuitProtected(catbox))

        config.setQuitProtected(true, for: catbox)
        #expect(config.isQuitProtected(catbox))
        config.setQuitProtected(false, for: clash)
        #expect(!config.isQuitProtected(clash))
    }

    @Test func dominantSurfaceIgnoresTextAndShadowsToMatchExactBackground() throws {
        // Synthesize a 64x64 sRGB image: dark obsidian background (#1A1B1E) with bright white text bars & transparent border.
        let w = 64, h = 64
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = try #require(CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
        // Solid obsidian interior (#1A1B1E)
        ctx.setFillColor(red: 0x1A / 255.0, green: 0x1B / 255.0, blue: 0x1E / 255.0, alpha: 1.0)
        ctx.fill(CGRect(x: 6, y: 0, width: w - 6, height: h))
        // Bright orange accent pill + white text lines covering ~15% area
        ctx.setFillColor(red: 1.0, green: 0.55, blue: 0.1, alpha: 1.0)
        ctx.fill(CGRect(x: 12, y: 10, width: 30, height: 6))
        ctx.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
        ctx.fill(CGRect(x: 12, y: 26, width: 34, height: 4))

        let img = try #require(ctx.makeImage())
        let surface = try #require(AppThemeSampler.dominantSurface(from: img))
        #expect(surface.isDark)
        #expect(surface.hexString == "#1A1B1E")
    }

    @Test func applyVisibleOrderReordersFilteredSubsetWithoutDisruptingOtherGroups() async throws {
        var config = DeckConfig()
        let a = CardItem(name: "Antigravity", kind: .desktopApp, group: "编程 Agent", bundleIdentifier: "com.google.antigravity")
        let f = CardItem(name: "Flova", kind: .desktopApp, group: DeckConfig.creativeGroup, bundleIdentifier: "app.flova.desktop")
        let b = CardItem(name: "Codex", kind: .desktopApp, group: "编程 Agent", bundleIdentifier: "com.openai.codex")
        let c = CardItem(name: "MiniMax", kind: .desktopApp, group: "编程 Agent", bundleIdentifier: "com.minimax.agent.cn")
        config.cards = [a, f, b, c]
        config.selectedGroup = "编程 Agent"
        try await withConfig(try JSONEncoder().encode(config)) { store, _ in
            #expect(store.visibleCards.map(\.id) == [a.id, b.id, c.id])
            store.applyVisibleOrder([c.id, a.id, b.id])
            // Flova stays cleanly in slot 1 while the filtered group reorders around it.
            #expect(store.config.cards.map(\.id) == [c.id, f.id, a.id, b.id])
        }
    }
}
