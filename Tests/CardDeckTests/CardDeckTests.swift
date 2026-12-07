import AppKit
import Carbon
import Testing
@testable import CardDeck

struct CardDeckTests {
    @MainActor
    private func withStore(_ body: (ConfigStore, URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("CardDeckTests-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("config.json")
        try JSONEncoder().encode(DeckConfig()).write(to: url)
        try body(ConfigStore(configurationURL: url), url)
    }

    @Test @MainActor func cardCRUDUpdatesFilteredListAndRestoresOrder() throws {
        try withStore { store, url in
            var first = CardItem(name: "一", kind: .terminal, group: "开发", command: "pwd")
            let other = CardItem(name: "二", kind: .terminal, group: "其他", command: "ls")
            let last = CardItem(name: "三", kind: .webApp, group: "开发", urlString: "https://example.org")
            [first, other, last].forEach(store.upsert)
            store.config.selectedGroup = "开发"
            #expect(store.visibleCards.map(\.id) == [first.id, last.id])
            store.move(last.id, onto: first.id)
            #expect(store.visibleCards.map(\.id) == [last.id, first.id])
            #expect(store.config.cards.map(\.id) == [last.id, first.id, other.id])
            store.move(last.id, onto: first.id)
            #expect(store.visibleCards.map(\.id) == [first.id, last.id])
            first.name = "更新名称"
            first.group = "其他"
            store.upsert(first)
            #expect(store.visibleCards.map(\.id) == [last.id])
            store.config.selectedGroup = "其他"
            #expect(store.visibleCards.map(\.name) == ["更新名称", "二"])
            store.remove(first.id)
            #expect(store.visibleCards.map(\.id) == [other.id])
            #expect(ConfigStore(configurationURL: url).config == store.config)
        }
    }

    @Test @MainActor func groupChangesPropagateWithoutRemovingCards() throws {
        try withStore { store, _ in
            let item = CardItem(name: "卡", kind: .terminal, group: "工具", command: "pwd")
            store.upsert(item)
            store.config.selectedGroup = "工具"
            #expect(store.renameGroup("工具", to: "日常工具"))
            #expect(store.config.selectedGroup == "日常工具")
            #expect(store.visibleCards.first?.id == item.id)
            #expect(store.renameGroup(nil, to: "日常工具") == false)
            store.removeGroup("日常工具")
            #expect(store.config.selectedGroup == nil)
            #expect(store.config.cards.first?.group == DeckConfig.ungrouped)
            #expect(store.config.cards.first?.id == item.id)
        }
    }

    @Test @MainActor func olderConfigurationUsesCurrentDefaults() throws {
        try withStore { _, url in
            let older = ##"{"cards":[{"name":"Claude Code","kind":"terminal","command":"claude","accentHex":"#2AA084"}],"ratio":2,"modifierFlags":0}"##
            try Data(older.utf8).write(to: url)
            let restored = ConfigStore(configurationURL: url).config
            #expect(restored.cards.count == 1)
            #expect(restored.cards.first?.arguments == [])
            #expect(restored.cards.first?.autoHideWhenInactive == true)
            #expect(restored.cards.first?.group == DeckConfig.ungrouped)
            #expect(restored.cards.first?.accentHex == "#D97757")
            #expect(restored.cards.first?.iconSymbol == "sparkle")
            #expect(restored.ratio == 0.7)
            #expect(restored.modifierFlags == UInt32(controlKey | optionKey))
        }
    }

    @Test @MainActor func damagedFileIsRetainedForRecovery() throws {
        try withStore { _, url in
            let damaged = Data("truncated json".utf8)
            try damaged.write(to: url)
            let restored = ConfigStore(configurationURL: url)
            #expect(restored.errorMessage != nil)
            let files = try FileManager.default.contentsOfDirectory(at: url.deletingLastPathComponent(), includingPropertiesForKeys: nil)
            let backup = try #require(files.first { $0.lastPathComponent.hasPrefix("config-recovery-") })
            let retained = try Data(contentsOf: backup)
            #expect(retained == damaged)
            #expect(try JSONDecoder().decode(DeckConfig.self, from: Data(contentsOf: url)) == restored.config)
        }
    }

    @Test func floatingPillRailCentersVerticallyBesideStage() {
        let workspace = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let leftPill = StageLayout(workspace: workspace, position: .left, narrow: true, split: false, ratio: 0.5, railPreferredHeight: 520)
        #expect(leftPill.bar.width == StageLayout.compactRailWidth)
        #expect(leftPill.bar.height == 520)
        #expect(leftPill.bar.midY == workspace.midY)
        #expect(leftPill.stage.minX == leftPill.bar.maxX + StageLayout.railGap)
        #expect(leftPill.stage.height == workspace.height)

        let cappedPill = StageLayout(workspace: workspace, position: .right, narrow: true, split: false, ratio: 0.5, railPreferredHeight: 1600)
        #expect(cappedPill.bar.height == workspace.height)
        #expect(cappedPill.bar.maxX == workspace.maxX)
        #expect(cappedPill.stage.maxX + StageLayout.railGap == cappedPill.bar.minX)
    }

    @Test func floatingRailSupportsLeftRightAndTopDocking() {
        let workspace = CGRect(x: -1800, y: -280, width: 1600, height: 880)
        for narrow in [false, true] {
            let leftLayout = StageLayout(workspace: workspace, position: .left, narrow: narrow, split: false, ratio: 0.5)
            #expect(leftLayout.bar.width == (narrow ? StageLayout.compactRailWidth : StageLayout.expandedRailWidth))
            #expect(leftLayout.left.minX == leftLayout.bar.maxX + StageLayout.railGap)
            #expect(leftLayout.left.maxX == workspace.maxX)

            let rightLayout = StageLayout(workspace: workspace, position: .right, narrow: narrow, split: false, ratio: 0.5)
            #expect(rightLayout.bar.width == (narrow ? StageLayout.compactRailWidth : StageLayout.expandedRailWidth))
            #expect(rightLayout.bar.maxX == workspace.maxX)
            #expect(rightLayout.stage.minX == workspace.minX)
            #expect(rightLayout.stage.maxX + StageLayout.railGap == rightLayout.bar.minX)
            #expect(rightLayout.left == rightLayout.stage)

            let topLayout = StageLayout(workspace: workspace, position: .top, narrow: narrow, split: false, ratio: 0.5)
            #expect(topLayout.bar.maxY == workspace.maxY)
            #expect(topLayout.stage.maxY + StageLayout.railGap == topLayout.bar.minY)
        }
    }

    @Test func floatingRailLeavesBreathingGapBesideStage() {
        let workspace = CGRect(x: -1800, y: -280, width: 1600, height: 880)
        for narrow in [false, true] {
            let layout = StageLayout(workspace: workspace, top: false, narrow: narrow, split: false, ratio: 0.5)
            #expect(layout.bar.width == (narrow ? StageLayout.compactRailWidth : StageLayout.expandedRailWidth))
            #expect(layout.left.minX == layout.bar.maxX + StageLayout.railGap)
            #expect(layout.left.maxX == workspace.maxX)
            #expect(layout.left.minY == workspace.minY)
            #expect(layout.left.height == workspace.height)
            #expect(layout.right == nil && layout.divider == nil)
        }
    }

    @Test func splitClampsDividerAndFillsNegativeScreen() throws {
        let workspace = CGRect(x: -1420, y: -950, width: 1310, height: 820)
        for top in [false, true] {
            for ratio in [0.1, 0.45, 0.9] {
                let layout = StageLayout(workspace: workspace, top: top, narrow: false, split: true, ratio: ratio)
                let right = try #require(layout.right)
                let divider = try #require(layout.divider)
                let total = workspace.width - (top ? 0 : layout.bar.width + StageLayout.railGap) - StageLayout.splitGap
                #expect(layout.left.width == floor(total * min(0.7, max(0.3, ratio))))
                #expect(layout.left.maxX == divider.minX && right.minX == divider.maxX)
                #expect(divider.width == StageLayout.splitGap && right.maxX == workspace.maxX)
                #expect(right.minY == workspace.minY && right.height == layout.left.height)
                if top {
                    #expect(layout.left.maxY == layout.bar.minY - StageLayout.railGap)
                    #expect(layout.left.minX == workspace.minX)
                } else {
                    #expect(layout.left.minX == layout.bar.maxX + StageLayout.railGap)
                }
            }
        }
    }

    @Test func followingEitherSideKeepsSharedEdgesAndWidth() throws {
        let workspace = CGRect(x: -1300, y: 50, width: 1377, height: 710)
        for top in [false, true] {
            for narrow in [false, true] {
                for split in [false, true] {
                    let base = StageLayout(workspace: workspace, top: top, narrow: narrow, split: split, ratio: 0.43)
                    let sides = [(false, base.left)] + (base.right.map { [(true, $0)] } ?? [])
                    for (isRight, slot) in sides {
                        let moved = slot.offsetBy(dx: 87, dy: -29)
                        #expect(base.following(moved, rightHand: isRight, ratio: 0.43) == workspace.offsetBy(dx: 87, dy: -29))
                        let resized = moved.insetBy(dx: -25, dy: -17)
                        let frame = base.following(resized, rightHand: isRight, ratio: 0.43)
                        let updated = StageLayout(workspace: frame, top: top, narrow: narrow, split: split, ratio: 0.43)
                        let final = isRight ? try #require(updated.right) : updated.left
                        #expect(abs(final.width - resized.width) <= 1)
                        #expect(abs(final.minX - resized.minX) <= 1)
                        #expect(final.minY == resized.minY && final.height == resized.height)
                    }
                }
            }
        }
    }

    @Test func sharedCanvasGrowsToVerifiedMinimumAndKeepsBothSidesOnScreen() {
        let screen = CGRect(x: -1600, y: 0, width: 1600, height: 1000)
        let layout = StageLayout(workspace: CGRect(x: -1450, y: 50, width: 960, height: 640), top: false, narrow: false, split: true, ratio: 0.5)
        let (bounds, ratio) = layout.accommodating(leftMinimum: CGSize(width: 750, height: 610), rightMinimum: CGSize(width: 350, height: 400), ratio: 0.5, screen: screen)
        let next = StageLayout(workspace: bounds, top: false, narrow: false, split: true, ratio: ratio)
        #expect(screen.contains(bounds))
        #expect(next.left.width >= 750 && (next.right?.width ?? 0) >= 350)
        #expect(next.stage.height >= 610)
    }

    @Test func fittingConvertsOffscreenWorkspaceIntoVisibleBounds() {
        let screen = CGRect(x: -1440, y: 220, width: 1440, height: 850)
        let clipped = StageLayout.fit(CGRect(x: 5000, y: -1000, width: 400, height: 200), in: screen)
        #expect(clipped == CGRect(x: -560, y: 220, width: 560, height: 380))
        #expect(StageLayout.fit(CGRect(x: -3000, y: 5000, width: 4000, height: 2000), in: screen) == screen)
    }

    @Test func switcherRanksInitialsFuzzyMatchesAndChineseGroups() throws {
        let cs = try #require(CardSearch.rank("cs", name: "Cherry Studio", group: "对话"))
        let ag = try #require(CardSearch.rank("ag", name: "Antigravity", group: "编程"))
        let cc = try #require(CardSearch.rank("CC", name: "Claude Code", group: "编程"))
        #expect(cs == cc)
        #expect(cs < ag)
        #expect(CardSearch.rank("aG", name: "Antigravity", group: "编程") == ag)
        #expect(CardSearch.rank("编程", name: "Antigravity", group: "编程") != nil)
        #expect(CardSearch.rank("zzz", name: "Antigravity", group: "编程") == nil)
    }
}
