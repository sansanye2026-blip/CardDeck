import CoreGraphics
import Testing
@testable import CardDeck

struct FollowGeometryTests {
    let portrait = CGRect(x: -1440, y: -1120, width: 1440, height: 2560)
    let held = CGRect(x: -544, y: 513, width: 656, height: 396)
    let releaseSample = CGRect(x: -133, y: 757, width: 170, height: 152)
    let pointer = CGPoint(x: 38, y: 902)

    @Test func nativeLaunchSizeAtCrossScreenDropPreservesLastTranslation() {
        let corrected = DesktopCoordinates.releasedFrame(reported: releaseSample, lastHeld: held,
            translationScreen: portrait, lastPointer: pointer, drop: CGPoint(x: 42, y: 899))
        #expect(corrected == held.offsetBy(dx: 4, dy: -3))
    }

    @Test func nativeEdgeResizeAndSameScreenDropKeepReportedSize() {
        let resized = DesktopCoordinates.releasedFrame(reported: releaseSample, lastHeld: held,
            translationScreen: nil, lastPointer: pointer, drop: pointer)
        #expect(resized == releaseSample)
        let sameScreen = DesktopCoordinates.releasedFrame(reported: releaseSample, lastHeld: held,
            translationScreen: portrait, lastPointer: pointer, drop: CGPoint(x: -8, y: 902))
        #expect(sameScreen == releaseSample)
    }

    @Test func unalteredDropUsesActualNativeOrigin() {
        let nativeEnd = held.offsetBy(dx: 9, dy: 0)
        #expect(DesktopCoordinates.releasedFrame(reported: nativeEnd, lastHeld: held,
            translationScreen: portrait, lastPointer: pointer, drop: pointer) == nativeEnd)
    }

    @Test func windowManipulationHitTestDistinguishesTitlebarEdgesFromBody() {
        let win = CGRect(x: 400, y: 200, width: 1000, height: 700)
        // Top titlebar drag zone
        #expect(DesktopCoordinates.isWindowManipulationPoint(CGPoint(x: 800, y: 880), for: win))
        // Left, right, bottom resize edges
        #expect(DesktopCoordinates.isWindowManipulationPoint(CGPoint(x: 402, y: 500), for: win))
        #expect(DesktopCoordinates.isWindowManipulationPoint(CGPoint(x: 1398, y: 500), for: win))
        #expect(DesktopCoordinates.isWindowManipulationPoint(CGPoint(x: 800, y: 204), for: win))
        // Inner body (typing / text selection should NOT spin up drag poll)
        #expect(!DesktopCoordinates.isWindowManipulationPoint(CGPoint(x: 800, y: 500), for: win))
        // Far outside window
        #expect(!DesktopCoordinates.isWindowManipulationPoint(CGPoint(x: 100, y: 500), for: win))
    }

    @Test func appRailThemeProvidesDistinctBrandPalettes() {
        let antigravity = AppRailTheme.resolve(for: CardItem(name: "Antigravity", kind: .desktopApp, group: "编程 Agent", bundleIdentifier: "com.google.antigravity"))
        let claude = AppRailTheme.resolve(for: CardItem(name: "Claude", kind: .desktopApp, group: "对话与综合", bundleIdentifier: "com.anthropic.claudefordesktop"))
        let codex = AppRailTheme.resolve(for: CardItem(name: "Codex", kind: .desktopApp, group: "编程 Agent", bundleIdentifier: "com.openai.codex"))
        let minimax = AppRailTheme.resolve(for: CardItem(name: "MiniMax Code", kind: .desktopApp, group: "编程 Agent", bundleIdentifier: "com.minimax.agent.cn"))
        let cherry = AppRailTheme.resolve(for: CardItem(name: "Cherry Studio", kind: .desktopApp, group: "对话与综合", bundleIdentifier: "com.kangfenmao.CherryStudio"))
        #expect(antigravity != claude)
        #expect(antigravity != codex)
        #expect(claude != minimax)
        #expect(codex != cherry)
        let sampledDark = SampledAppSurface(red: 0.09, green: 0.09, blue: 0.11, isDark: true)
        let overridden = AppRailTheme.resolve(for: CardItem(name: "Antigravity", kind: .desktopApp, group: "编程 Agent", bundleIdentifier: "com.google.antigravity"), sampled: sampledDark)
        #expect(overridden.forcedDark == true)
    }

    @Test func activityMonitorIgnoresFocusClickSpikesAndDetectsRealTasks() {
        var high = 0, worker = 0, low = 0
        // Clicking an Electron app causes a brief 45% UI repaint spike during interaction grace -> MUST NOT glow!
        var busy = ActivityMonitor.evaluateBusyTransition(
            currentlyBusy: false, cpuPercent: 45.0, hasActiveWorker: false, inInteractionGrace: true,
            highStreak: &high, workerStreak: &worker, lowStreak: &low
        )
        #expect(!busy)
        // A single 35% spike outside grace -> still NOT busy (requires sustained compute or real worker subprocess)
        busy = ActivityMonitor.evaluateBusyTransition(
            currentlyBusy: false, cpuPercent: 35.0, hasActiveWorker: false, inInteractionGrace: false,
            highStreak: &high, workerStreak: &worker, lowStreak: &low
        )
        #expect(!busy)
        // Real active worker subprocess (e.g. codex/node/swiftc) across 2 consecutive samples -> BUSY!
        busy = ActivityMonitor.evaluateBusyTransition(
            currentlyBusy: false, cpuPercent: 10.0, hasActiveWorker: true, inInteractionGrace: false,
            highStreak: &high, workerStreak: &worker, lowStreak: &low
        )
        #expect(!busy)
        busy = ActivityMonitor.evaluateBusyTransition(
            currentlyBusy: false, cpuPercent: 10.0, hasActiveWorker: true, inInteractionGrace: false,
            highStreak: &high, workerStreak: &worker, lowStreak: &low
        )
        #expect(busy)
        // Stays busy for 1 quiet sample, clears cleanly on 2nd quiet sample
        busy = ActivityMonitor.evaluateBusyTransition(
            currentlyBusy: true, cpuPercent: 2.0, hasActiveWorker: false, inInteractionGrace: false,
            highStreak: &high, workerStreak: &worker, lowStreak: &low
        )
        #expect(busy)
        busy = ActivityMonitor.evaluateBusyTransition(
            currentlyBusy: true, cpuPercent: 2.0, hasActiveWorker: false, inInteractionGrace: false,
            highStreak: &high, workerStreak: &worker, lowStreak: &low
        )
        #expect(!busy)
    }

    @Test func authoritativeTranscriptAndRolloutParsersDistinguishIdleChatFromActiveTasks() {
        // Antigravity: final PLANNER_RESPONSE with status DONE & no tool_calls = IDLE chat!
        let agIdle = #"{"step_index":10,"type":"PLANNER_RESPONSE","status":"DONE","content":"Hello"}"#
        #expect(!ActivityMonitor.parseAntigravityTranscriptBusy(tail: agIdle, fileAgeSeconds: 2.0))

        // Antigravity: PLANNER_RESPONSE with tool_calls = actively executing tools!
        let agTool = #"{"step_index":11,"type":"PLANNER_RESPONSE","status":"DONE","tool_calls":[{"name":"run_command"}]}"#
        #expect(ActivityMonitor.parseAntigravityTranscriptBusy(tail: agTool, fileAgeSeconds: 3.0))

        // Antigravity: USER_INPUT just sent = model is thinking!
        let agThinking = #"{"step_index":12,"type":"USER_INPUT","status":"DONE","content":"Fix bug"}"#
        #expect(ActivityMonitor.parseAntigravityTranscriptBusy(tail: agThinking, fileAgeSeconds: 4.0))

        // Codex: task_complete = IDLE!
        let codexDone = #"{"type":"event_msg","payload":{"type":"task_complete"}}"#
        #expect(!ActivityMonitor.parseCodexRolloutBusy(tail: codexDone, fileAgeSeconds: 2.0))

        // Codex: task_started = BUSY!
        let codexBusy = #"{"type":"event_msg","payload":{"type":"task_started"}}"#
        #expect(ActivityMonitor.parseCodexRolloutBusy(tail: codexBusy, fileAgeSeconds: 5.0))
    }
}
