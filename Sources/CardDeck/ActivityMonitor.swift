import AppKit
import Darwin
import Foundation
import SQLite3

/// Rich live task & resource telemetry for a single CardDeck card.
struct CardTelemetry: Equatable {
    var isBusy: Bool = false
    var justCompleted: Bool = false
    var taskTitle: String? = nil
    var startedAt: Date? = nil
    var lastDuration: TimeInterval? = nil
    var cpuPercent: Double = 0
    var memoryMB: Int = 0
    var processCount: Int = 0
    var activeWorkers: [String] = []
}

/// Explicit task lifecycle evidence state separated from stale/unknown silence.
enum AgentProbeState: Equatable, Sendable {
    case active
    case completed
    case idle
    case unknown
}

/// Authoritative ground-truth task probe result read directly from an AI client's local runtime store.
struct AgentProbeResult: Equatable, Sendable {
    let state: AgentProbeState
    let taskTitle: String?
    let startedAt: Date?

    var isBusy: Bool { state == .active }
    var hasExplicitCompletion: Bool { state == .completed }

    init(state: AgentProbeState, taskTitle: String?, startedAt: Date?) {
        self.state = state
        self.taskTitle = taskTitle
        self.startedAt = startedAt
    }

    init(isBusy: Bool, taskTitle: String?, startedAt: Date?) {
        self.state = isBusy ? .active : .idle
        self.taskTitle = taskTitle
        self.startedAt = startedAt
    }
}

/// Accurate hybrid AI task detector:
/// 1. Ground-truth runtime state readers for MiniMax Code (SQLite turn locks/sessions), Antigravity (brain transcript
///    JSONL tail), and Codex (state_5.sqlite + rollout JSONL lifecycle events) — gated by `readExternalTaskDetails`.
/// 2. Zero-focus-false-positive Darwin process-tree worker + sustained compute detector for all other desktop AI apps.
@MainActor
final class ActivityMonitor {
    /// Fires ONLY when busy/completed state or task title actually changes (drives sidebar icon & badge updates).
    var onStatusChange: (() -> Void)?
    /// Fires when resource telemetry (CPU % / RAM MB) updates (drives HoverTaskHUD ONLY while visible).
    var onTelemetryChange: (() -> Void)?
    /// When false, CardDeck NEVER opens external AI apps' local SQLite databases or JSONL logs.
    var readExternalTaskDetails: Bool = true {
        didSet {
            guard !readExternalTaskDetails, oldValue != readExternalTaskDetails else { return }
            var changed = false
            for (id, var tel) in telemetryByCard where tel.taskTitle != nil {
                tel.taskTitle = nil
                telemetryByCard[id] = tel
                changed = true
            }
            if changed {
                onStatusChange?()
                onTelemetryChange?()
            }
        }
    }
    private(set) var telemetryByCard: [UUID: CardTelemetry] = [:]
    private(set) var busyCardIDs = Set<UUID>()
    private(set) var completedCardIDs = Set<UUID>()

    private struct SampleState {
        var lastTotalNanos: UInt64
        var lastWallTime: TimeInterval
        var lastChildNanos: [pid_t: UInt64] = [:]
        var highStreak = 0
        var workerStreak = 0
        var lowStreak = 0
        var isBusy = false
        var startedAt: Date? = nil
        var justCompleted = false
        var completedAt: TimeInterval? = nil
        var lastDuration: TimeInterval? = nil
    }

    private var timer: Timer?
    private var pollTickCount = 0
    private var samples: [UUID: SampleState] = [:]
    private var interactionGraceUntil: [UUID: TimeInterval] = [:]
    private let worker = DispatchQueue(label: "com.sansanye.carddeck.activityMonitor", qos: .utility)
    private var probing = false
    private var targetsProvider: (() -> [(id: UUID, pid: pid_t, bundlePrefix: String?, isFrontActive: Bool)])?

    private static let timebaseRatio: Double = {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        guard tb.denom > 0 else { return 1.0 }
        return Double(tb.numer) / Double(tb.denom)
    }()

    /// Processes representing genuine background agent / build / code-execution workers (never Electron UI repaints).
    private nonisolated static let workerProcessNames: Set<String> = [
        "node", "python", "python3", "swift", "swiftc", "swift-frontend", "clang", "ld",
        "cargo", "rustc", "go", "git", "ffmpeg", "ffprobe", "bash", "zsh", "sh",
        "npm", "pnpm", "yarn", "bun", "deno", "uv", "pip", "pip3", "rg", "ripgrep",
        "codex", "claude", "gemini", "opencode", "docker", "curl", "wget", "make", "cmake", "ninja", "esbuild", "tsx", "tsc"
    ]

    func start(provider: @escaping () -> [(id: UUID, pid: pid_t, bundlePrefix: String?, isFrontActive: Bool)]) {
        targetsProvider = provider
        guard timer == nil else { return }
        let t = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        t.tolerance = 0.4
        RunLoop.main.add(t, forMode: .common)
        timer = t
        poll()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        pollTickCount = 0
        samples.removeAll()
        interactionGraceUntil.removeAll()
        telemetryByCard.removeAll()
        if !busyCardIDs.isEmpty || !completedCardIDs.isEmpty {
            busyCardIDs.removeAll()
            completedCardIDs.removeAll()
            onStatusChange?()
        }
    }

    /// Suppresses false-positive UI-repaint CPU spikes for 4.2s whenever the user clicks or switches to a card.
    func noteInteraction(_ id: UUID) {
        interactionGraceUntil[id] = ProcessInfo.processInfo.systemUptime + 4.2
        acknowledgeCompletion(id)
    }

    /// Clears the green "completed" highlight once the user opens/inspects that card.
    func acknowledgeCompletion(_ id: UUID) {
        var changed = false
        if var s = samples[id], s.justCompleted {
            s.justCompleted = false
            s.completedAt = nil
            samples[id] = s
            changed = true
        }
        if var t = telemetryByCard[id], t.justCompleted {
            t.justCompleted = false
            telemetryByCard[id] = t
            changed = true
        }
        if completedCardIDs.remove(id) != nil {
            changed = true
        }
        if changed { onStatusChange?() }
    }

    func telemetry(for id: UUID) -> CardTelemetry {
        telemetryByCard[id] ?? CardTelemetry()
    }

    /// Pure decision helper (unit-tested) for fallback CPU/worker detection on apps without a local runtime store.
    nonisolated static func evaluateBusyTransition(
        currentlyBusy: Bool,
        cpuPercent: Double,
        hasActiveWorker: Bool,
        inInteractionGrace: Bool,
        highStreak: inout Int,
        workerStreak: inout Int,
        lowStreak: inout Int
    ) -> Bool {
        if hasActiveWorker {
            workerStreak += 1
            lowStreak = 0
        } else {
            workerStreak = 0
        }

        if !inInteractionGrace && cpuPercent >= 22.0 {
            highStreak += 1
            lowStreak = 0
        } else if cpuPercent < 9.0 && !hasActiveWorker {
            lowStreak += 1
            highStreak = 0
        } else {
            highStreak = 0
            lowStreak = 0
        }

        if !currentlyBusy {
            if workerStreak >= 2 || highStreak >= 3 { return true }
            return false
        } else {
            if lowStreak >= 2 { return false }
            return true
        }
    }

    // MARK: - Ground-Truth AI Runtime Probes (MiniMax Code, Antigravity, Codex)

    nonisolated static func probeAuthoritativeState(bundleID: String?, enabled: Bool = true) -> AgentProbeResult? {
        guard enabled, let bid = bundleID?.lowercased(), !bid.isEmpty else { return nil }
        if bid.contains("minimax") {
            return probeMiniMaxRuntime()
        }
        if bid.contains("antigravity") {
            return probeAntigravityTranscript()
        }
        if bid.contains("codex") || bid.contains("openai") {
            return probeCodexRuntime()
        }
        return nil
    }

    /// Reads `~/.minimax/v2/sqlite/runtime-state.sqlite` read-only for active turn leases / running sessions.
    private nonisolated static func probeMiniMaxRuntime() -> AgentProbeResult? {
        let path = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".minimax/v2/sqlite/runtime-state.sqlite").path
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return nil
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 20)

        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)

        // 1. Active turn lease lock (most authoritative signal while MiniMax M4/M2 is actively executing a turn)
        let lockSQL = """
            SELECT s.title, l.acquired_at_ms
            FROM local_runtime_session_locks l
            LEFT JOIN local_runtime_sessions s ON s.session_id = l.session_id
            WHERE l.owner_kind = 'turn' AND l.expires_at_ms > ?1
            ORDER BY l.acquired_at_ms DESC LIMIT 1
            """
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, lockSQL, -1, &stmt, nil) == SQLITE_OK, let stmt {
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, nowMs)
            if sqlite3_step(stmt) == SQLITE_ROW {
                let title = sqlite3_column_text(stmt, 0).map { String(cString: $0) }
                let acquiredMs = sqlite3_column_int64(stmt, 1)
                let started = acquiredMs > 0 ? Date(timeIntervalSince1970: Double(acquiredMs) / 1000.0) : nil
                return AgentProbeResult(isBusy: true, taskTitle: title?.isEmpty == false ? title : nil, startedAt: started)
            }
        }

        // 2. Active visible session marked `started`
        let sessionSQL = """
            SELECT title, updated_at_ms
            FROM local_runtime_sessions
            WHERE status = 'started' AND visibility = 'visible'
            ORDER BY updated_at_ms DESC LIMIT 1
            """
        var sStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sessionSQL, -1, &sStmt, nil) == SQLITE_OK, let sStmt {
            defer { sqlite3_finalize(sStmt) }
            if sqlite3_step(sStmt) == SQLITE_ROW {
                let title = sqlite3_column_text(sStmt, 0).map { String(cString: $0) }
                let updatedMs = sqlite3_column_int64(sStmt, 1)
                let started = updatedMs > 0 ? Date(timeIntervalSince1970: Double(updatedMs) / 1000.0) : nil
                return AgentProbeResult(isBusy: true, taskTitle: title?.isEmpty == false ? title : nil, startedAt: started)
            }
        }

        // 3. Running background bash/agent tasks
        let bgSQL = "SELECT kind, created_at_ms FROM local_runtime_background_tasks WHERE status = 'running' AND is_deleted = 0 ORDER BY created_at_ms DESC LIMIT 1"
        var bStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, bgSQL, -1, &bStmt, nil) == SQLITE_OK, let bStmt {
            defer { sqlite3_finalize(bStmt) }
            if sqlite3_step(bStmt) == SQLITE_ROW {
                let kind = sqlite3_column_text(bStmt, 0).map { String(cString: $0) }
                let createdMs = sqlite3_column_int64(bStmt, 1)
                let started = createdMs > 0 ? Date(timeIntervalSince1970: Double(createdMs) / 1000.0) : nil
                return AgentProbeResult(isBusy: true, taskTitle: kind.map { "后台任务 (\($0))" }, startedAt: started)
            }
        }

        return AgentProbeResult(state: .completed, taskTitle: nil, startedAt: nil)
    }

    /// Reads the tail of Antigravity's newest `transcript.jsonl` so idle chat NEVER false-triggers
    /// even when Electron Renderer/GPU uses CPU, while active thinking/tool turns light up accurately.
    private nonisolated static func probeAntigravityTranscript() -> AgentProbeResult? {
        let brainRoot = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/antigravity/brain")
        guard let dirs = try? FileManager.default.contentsOfDirectory(
            at: brainRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }

        var newestFile: URL?
        var newestMtime: Date = .distantPast
        for dir in dirs {
            let log = dir.appendingPathComponent(".system_generated/logs/transcript.jsonl")
            if let attrs = try? log.resourceValues(forKeys: [.contentModificationDateKey]),
               let mtime = attrs.contentModificationDate, mtime > newestMtime {
                newestMtime = mtime
                newestFile = log
            }
        }
        guard let newestFile else { return AgentProbeResult(state: .idle, taskTitle: nil, startedAt: nil) }
        let age = Date().timeIntervalSince(newestMtime)
        guard age <= 600.0 else {
            return AgentProbeResult(state: .idle, taskTitle: nil, startedAt: nil)
        }
        guard let tail = readTailString(url: newestFile, maxBytes: 14_336) else {
            return AgentProbeResult(state: .unknown, taskTitle: nil, startedAt: nil)
        }
        let state = parseAntigravityTranscriptState(tail: tail, fileAgeSeconds: age)
        return AgentProbeResult(state: state, taskTitle: nil, startedAt: nil)
    }

    /// Pure parser (unit-tested) for Antigravity's `transcript.jsonl` tail.
    /// Separates active execution, explicit completion, idle, and stale/unknown silence, and skips unknown diagnostic records.
    nonisolated static func parseAntigravityTranscriptState(tail: String, fileAgeSeconds: TimeInterval) -> AgentProbeState {
        let lines = tail.split(whereSeparator: \.isNewline)
        for rawLine in lines.reversed() {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.first == "{", let data = trimmed.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            let type = (obj["type"] as? String) ?? ""
            let status = (obj["status"] as? String) ?? ""
            if status == "RUNNING" || status == "PENDING" || status == "IN_PROGRESS" {
                return fileAgeSeconds <= 300.0 ? .active : .unknown
            }
            if type == "PLANNER_RESPONSE" {
                let toolCalls = obj["tool_calls"] as? [[String: Any]]
                let hasToolCalls = (toolCalls?.isEmpty == false)
                // Final assistant reply without tool calls = explicit completion!
                if status == "DONE" && !hasToolCalls {
                    return .completed
                }
                if hasToolCalls {
                    return fileAgeSeconds <= 300.0 ? .active : .unknown
                }
                return .idle
            }
            if type == "USER_INPUT" || type == "GENERIC" {
                // Waiting for model response or tool output just returned to model
                return fileAgeSeconds <= 90.0 ? .active : .unknown
            }
            // Unknown or diagnostic record types: keep scanning backwards for the latest real lifecycle event.
            continue
        }
        return .idle
    }

    nonisolated static func parseAntigravityTranscriptBusy(tail: String, fileAgeSeconds: TimeInterval) -> Bool {
        parseAntigravityTranscriptState(tail: tail, fileAgeSeconds: fileAgeSeconds) == .active
    }

    /// Reads Codex's newest active rollout JSONL via `~/.codex/state_5.sqlite` for exact `task_started` vs `task_complete`.
    private nonisolated static func probeCodexRuntime() -> AgentProbeResult? {
        let dbPath = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/state_5.sqlite").path
        guard FileManager.default.fileExists(atPath: dbPath) else { return nil }
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return nil
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 20)

        let sql = """
            SELECT title, rollout_path
            FROM threads
            WHERE archived = 0 AND rollout_path IS NOT NULL
            ORDER BY updated_at_ms DESC LIMIT 4
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }

        var sawExplicitCompletion = false
        var sawUnknown = false
        while sqlite3_step(stmt) == SQLITE_ROW {
            let title = sqlite3_column_text(stmt, 0).map { String(cString: $0) }
            guard let rolloutPath = sqlite3_column_text(stmt, 1).map({ String(cString: $0) }),
                  !rolloutPath.isEmpty else { continue }
            let url = URL(fileURLWithPath: rolloutPath)
            guard let attrs = try? url.resourceValues(forKeys: [.contentModificationDateKey]),
                  let mtime = attrs.contentModificationDate else { continue }
            let age = Date().timeIntervalSince(mtime)
            guard age <= 600.0 else { continue }
            if let tail = readTailString(url: url, maxBytes: 16_384) {
                let st = parseCodexRolloutState(tail: tail, fileAgeSeconds: age)
                switch st {
                case .active:
                    return AgentProbeResult(state: .active, taskTitle: title?.isEmpty == false ? title : nil, startedAt: nil)
                case .completed:
                    sawExplicitCompletion = true
                case .unknown:
                    sawUnknown = true
                case .idle:
                    break
                }
            }
        }
        if sawUnknown && !sawExplicitCompletion {
            return AgentProbeResult(state: .unknown, taskTitle: nil, startedAt: nil)
        }
        return AgentProbeResult(state: sawExplicitCompletion ? .completed : .idle, taskTitle: nil, startedAt: nil)
    }

    /// Pure parser (unit-tested) for Codex rollout JSONL lifecycle events (`task_started` vs `task_complete` / `turn_aborted`).
    /// Metadata-only rollouts (`session_meta`) NEVER trigger `.active`; long quiet runs keep `.active` up to 5 minutes
    /// and downgrade to `.unknown` (never false `.completed`) if stale without a terminal completion marker.
    nonisolated static func parseCodexRolloutState(tail: String, fileAgeSeconds: TimeInterval) -> AgentProbeState {
        let lines = tail.split(whereSeparator: \.isNewline)
        for rawLine in lines.reversed() {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.first == "{", let data = trimmed.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            let type = (obj["type"] as? String) ?? ""
            if type == "event_msg", let payload = obj["payload"] as? [String: Any],
               let pType = payload["type"] as? String {
                if pType == "task_complete" || pType == "turn_aborted" || pType == "turn_complete" {
                    return .completed
                }
                if pType == "task_started" || pType == "turn_started" || pType == "agent_reasoning" || pType == "exec_command_begin" || pType == "function_call" {
                    return fileAgeSeconds <= 300.0 ? .active : .unknown
                }
            }
        }
        return .idle
    }

    nonisolated static func parseCodexRolloutBusy(tail: String, fileAgeSeconds: TimeInterval) -> Bool {
        parseCodexRolloutState(tail: tail, fileAgeSeconds: fileAgeSeconds) == .active
    }

    private nonisolated static func readTailString(url: URL, maxBytes: Int) -> String? {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? fh.close() }
        let fileSize = (try? fh.seekToEnd()) ?? 0
        guard fileSize > 0 else { return nil }
        let offset = fileSize > UInt64(maxBytes) ? fileSize - UInt64(maxBytes) : 0
        try? fh.seek(toOffset: offset)
        guard let data = try? fh.readToEnd() else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - Polling Loop

    private func poll() {
        guard !probing, let provider = targetsProvider else { return }
        let targets = provider()
        let activeIDs = Set(targets.map(\.id))
        var pruned = false
        for key in Array(samples.keys) where !activeIDs.contains(key) {
            samples.removeValue(forKey: key)
            telemetryByCard.removeValue(forKey: key)
            pruned = true
        }
        guard !targets.isEmpty else {
            if pruned || !busyCardIDs.isEmpty || !completedCardIDs.isEmpty {
                busyCardIDs.removeAll()
                completedCardIDs.removeAll()
                onStatusChange?()
            }
            return
        }

        pollTickCount &+= 1
        let readExternalDetails = self.readExternalTaskDetails
        // Run full-system `proc_listallpids` process-tree scan every 2nd tick (4.0s) unless a target lacks
        // an authoritative runtime probe (or external detail reads are disabled).
        let needsFullTreeScan = (pollTickCount % 2 == 1) || !readExternalDetails || targets.contains(where: { t in
            let bid = t.bundlePrefix?.lowercased() ?? ""
            return !bid.contains("minimax") && !bid.contains("antigravity") && !bid.contains("codex") && !bid.contains("openai")
        })

        let runningApps: [(pid: pid_t, bundleID: String)] = needsFullTreeScan
            ? NSWorkspace.shared.runningApplications.compactMap { app in
                guard !app.isTerminated, let bid = app.bundleIdentifier else { return nil }
                return (app.processIdentifier, bid)
            }
            : []
        let prevChildMap: [UUID: [pid_t: UInt64]] = samples.mapValues(\.lastChildNanos)

        probing = true
        let ratio = Self.timebaseRatio
        worker.async { [weak self] in
            let now = ProcessInfo.processInfo.systemUptime
            let (childMap, nameMap) = needsFullTreeScan ? Self.buildProcessMaps() : ([:], [:])

            struct Reading {
                let id: UUID
                let isFrontActive: Bool
                let hasResourceSample: Bool
                let totalNanos: UInt64
                let totalRSSBytes: UInt64
                let processCount: Int
                let childNanos: [pid_t: UInt64]
                let activeWorkers: [String]
                let authoritative: AgentProbeResult?
            }

            var readings: [Reading] = []
            for target in targets {
                var totalNanos: UInt64 = 0
                var totalRSS: UInt64 = 0
                var childNanos: [pid_t: UInt64] = [:]
                var activeWorkerNames: [String] = []
                var procCount = 0

                if needsFullTreeScan {
                    var pids = Set<pid_t>([target.pid])
                    Self.collectDescendants(of: target.pid, map: childMap, into: &pids)
                    if let prefix = target.bundlePrefix, !prefix.isEmpty {
                        let dotPrefix = prefix + "."
                        for app in runningApps where app.bundleID == prefix || app.bundleID.hasPrefix(dotPrefix) {
                            pids.insert(app.pid)
                            Self.collectDescendants(of: app.pid, map: childMap, into: &pids)
                        }
                    }
                    procCount = pids.count
                    let prevChildren = prevChildMap[target.id] ?? [:]
                    for pid in pids {
                        let (nanos, rss) = Self.taskStats(for: pid, ratio: ratio)
                        totalNanos &+= nanos
                        totalRSS &+= rss
                        if pid != target.pid, let rawName = nameMap[pid] {
                            let lower = rawName.lowercased()
                            if Self.workerProcessNames.contains(lower) {
                                childNanos[pid] = nanos
                                if let prev = prevChildren[pid], nanos > prev {
                                    if nanos - prev >= 35_000_000 && !activeWorkerNames.contains(rawName) {
                                        activeWorkerNames.append(rawName)
                                    }
                                }
                            }
                        }
                    }
                }

                let probe = Self.probeAuthoritativeState(bundleID: target.bundlePrefix, enabled: readExternalDetails)
                readings.append(Reading(
                    id: target.id,
                    isFrontActive: target.isFrontActive,
                    hasResourceSample: needsFullTreeScan,
                    totalNanos: totalNanos,
                    totalRSSBytes: totalRSS,
                    processCount: procCount,
                    childNanos: childNanos,
                    activeWorkers: Array(activeWorkerNames.prefix(3)),
                    authoritative: probe
                ))
            }

            Task { @MainActor [weak self] in
                guard let self else { return }
                self.probing = false
                var nextBusy = Set<UUID>()
                var nextCompleted = Set<UUID>()
                var telemetryChanged = pruned
                var titleChanged = false

                for r in readings {
                    let inGrace = (self.interactionGraceUntil[r.id] ?? 0) > now
                    let prevTel = self.telemetryByCard[r.id]
                    let memMB = r.hasResourceSample ? Int(r.totalRSSBytes / (1024 * 1024)) : (prevTel?.memoryMB ?? 0)
                    let procCount = r.hasResourceSample ? r.processCount : (prevTel?.processCount ?? 0)
                    let workers = r.hasResourceSample ? r.activeWorkers : (prevTel?.activeWorkers ?? [])
                    var cpuPercent = prevTel?.cpuPercent ?? 0.0

                    if var state = self.samples[r.id] {
                        let dt = now - state.lastWallTime
                        if r.hasResourceSample && dt > 0.25 && r.totalNanos >= state.lastTotalNanos {
                            let deltaNanos = Double(r.totalNanos - state.lastTotalNanos)
                            cpuPercent = (deltaNanos / (dt * 1_000_000_000.0)) * 100.0
                        }

                        let wasBusy = state.isBusy
                        let nowBusy: Bool
                        if let auth = r.authoritative {
                            nowBusy = auth.isBusy
                            state.highStreak = 0
                            state.workerStreak = 0
                            state.lowStreak = 0
                        } else if r.hasResourceSample && dt > 0.25 {
                            nowBusy = Self.evaluateBusyTransition(
                                currentlyBusy: wasBusy,
                                cpuPercent: cpuPercent,
                                hasActiveWorker: !workers.isEmpty,
                                inInteractionGrace: inGrace,
                                highStreak: &state.highStreak,
                                workerStreak: &state.workerStreak,
                                lowStreak: &state.lowStreak
                            )
                        } else {
                            nowBusy = wasBusy
                        }

                        state.isBusy = nowBusy
                        if !wasBusy && nowBusy {
                            state.startedAt = r.authoritative?.startedAt ?? Date()
                            state.justCompleted = false
                            state.completedAt = nil
                        } else if nowBusy, let authStart = r.authoritative?.startedAt, state.startedAt == nil {
                            state.startedAt = authStart
                        } else if wasBusy && !nowBusy {
                            // Only emit the green "已完成" completion signal when we have explicit completion evidence
                            // (or CPU/worker fallback drop); stale/unknown silence downgrades without false completion!
                            let canMarkCompleted = r.authoritative?.hasExplicitCompletion ?? true
                            if canMarkCompleted, let started = state.startedAt {
                                let dur = Date().timeIntervalSince(started)
                                if dur >= 2.5 {
                                    state.lastDuration = dur
                                    if !r.isFrontActive {
                                        state.justCompleted = true
                                        state.completedAt = now
                                    }
                                }
                            }
                            state.startedAt = nil
                        }

                        if state.justCompleted, let doneAt = state.completedAt, now - doneAt > 25.0 {
                            state.justCompleted = false
                            state.completedAt = nil
                        }
                        if r.hasResourceSample {
                            state.lastTotalNanos = r.totalNanos
                            state.lastWallTime = now
                            state.lastChildNanos = r.childNanos
                        }
                        self.samples[r.id] = state

                        if state.isBusy { nextBusy.insert(r.id) }
                        if state.justCompleted { nextCompleted.insert(r.id) }

                        let tel = CardTelemetry(
                            isBusy: state.isBusy,
                            justCompleted: state.justCompleted,
                            taskTitle: r.authoritative?.taskTitle,
                            startedAt: state.startedAt,
                            lastDuration: state.lastDuration,
                            cpuPercent: (cpuPercent * 10).rounded() / 10,
                            memoryMB: memMB,
                            processCount: procCount,
                            activeWorkers: workers
                        )
                        if prevTel?.taskTitle != tel.taskTitle { titleChanged = true }
                        if prevTel != tel {
                            self.telemetryByCard[r.id] = tel
                            telemetryChanged = true
                        }
                    } else {
                        let initialBusy = r.authoritative?.isBusy ?? false
                        let initialStarted = initialBusy ? (r.authoritative?.startedAt ?? Date()) : nil
                        self.samples[r.id] = SampleState(
                            lastTotalNanos: r.totalNanos,
                            lastWallTime: now,
                            lastChildNanos: r.childNanos,
                            isBusy: initialBusy,
                            startedAt: initialStarted
                        )
                        if initialBusy { nextBusy.insert(r.id) }
                        let tel = CardTelemetry(
                            isBusy: initialBusy,
                            taskTitle: r.authoritative?.taskTitle,
                            startedAt: initialStarted,
                            memoryMB: memMB,
                            processCount: procCount,
                            activeWorkers: workers
                        )
                        self.telemetryByCard[r.id] = tel
                        telemetryChanged = true
                    }
                }

                let statusChanged = (nextBusy != self.busyCardIDs) || (nextCompleted != self.completedCardIDs) || titleChanged
                self.busyCardIDs = nextBusy
                self.completedCardIDs = nextCompleted
                if statusChanged {
                    self.onStatusChange?()
                }
                if telemetryChanged {
                    self.onTelemetryChange?()
                }
            }
        }
    }

    private nonisolated static func taskStats(for pid: pid_t, ratio: Double) -> (UInt64, UInt64) {
        var info = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size) == size else { return (0, 0) }
        let ticks = info.pti_total_user &+ info.pti_total_system
        return (UInt64(Double(ticks) * ratio), info.pti_resident_size)
    }

    /// Returns all active system PIDs via Darwin `proc_listallpids`.
    /// Note: on macOS, `proc_listallpids(&buf, byteSize)` returns the **number of PIDs** filled (NOT bytes!).
    nonisolated static func allSystemPIDs() -> [pid_t] {
        let estimated = proc_listallpids(nil, 0)
        guard estimated > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(estimated) + 128)
        let returnedCount = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        let actual = min(Int(returnedCount), pids.count)
        guard actual > 0 else { return [] }
        return Array(pids[0..<actual])
    }

    nonisolated static func buildProcessMaps() -> ([pid_t: [pid_t]], [pid_t: String]) {
        let pids = allSystemPIDs()
        guard !pids.isEmpty else { return ([:], [:]) }
        var map: [pid_t: [pid_t]] = [:]
        var names: [pid_t: String] = [:]
        let bsdSize = Int32(MemoryLayout<proc_bsdshortinfo>.size)
        for pid in pids {
            guard pid > 1 else { continue }
            var bsd = proc_bsdshortinfo()
            if proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &bsd, bsdSize) == bsdSize {
                let ppid = pid_t(bsd.pbsi_ppid)
                if ppid > 1 {
                    map[ppid, default: []].append(pid)
                }
                let comm = withUnsafeBytes(of: &bsd.pbsi_comm) { raw -> String in
                    let ptr = raw.bindMemory(to: CChar.self)
                    return String(cString: ptr.baseAddress!)
                }
                if !comm.isEmpty { names[pid] = comm }
            }
        }
        return (map, names)
    }

    private nonisolated static func collectDescendants(of root: pid_t, map: [pid_t: [pid_t]], into set: inout Set<pid_t>) {
        var stack = map[root] ?? []
        while let current = stack.popLast() {
            if set.insert(current).inserted, let children = map[current] {
                stack.append(contentsOf: children)
            }
        }
    }
}
