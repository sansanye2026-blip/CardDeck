import AppKit
import Darwin
import SwiftTerm
import WebKit

/// Keeps the actual PTY and WebKit views alive even while neither stage pane displays them.
@MainActor
final class EmbeddedSessions {
    private var sessions: [UUID: EmbeddedSession] = [:]
    private let terminalEnvironment: [String: String]?
    private let webActions: WebCardActions
    var onChange: (() -> Void)?
    var onFontSizeChange: ((Double) -> Void)?
    var terminalFontSize: Double = 13.5 {
        didSet {
            for session in sessions.values {
                (session as? TerminalSession)?.applyFontSize(terminalFontSize)
            }
        }
    }
    /// Controls whether terminal programs may write to the system clipboard via OSC 52 (default false).
    /// Protocol clipboard READ (`OSC 52 ; c ; ?`) is ALWAYS blocked regardless of this setting.
    var allowProtocolClipboardWrite: Bool = false {
        didSet {
            for session in sessions.values {
                (session as? TerminalSession)?.applyProtocolClipboardWrite(allowProtocolClipboardWrite)
            }
        }
    }

    init(terminalEnvironment: [String: String]? = nil, webActions: WebCardActions = .system) {
        self.terminalEnvironment = terminalEnvironment
        self.webActions = webActions
    }

    func view(for card: CardItem) -> NSView {
        if let session = sessions[card.id] { return session }
        let session: EmbeddedSession
        switch card.kind {
        case .terminal:
            let term = TerminalSession(
                card: card,
                environment: terminalEnvironment,
                fontSize: terminalFontSize,
                allowProtocolClipboardWrite: allowProtocolClipboardWrite
            )
            term.onFontStep = { [weak self] delta in
                guard let self else { return }
                let updated = delta == 0 ? 13.5 : min(24, max(10, self.terminalFontSize + delta))
                self.terminalFontSize = updated
                self.onFontSizeChange?(updated)
            }
            session = term
        case .webApp: session = BrowserSession(card: card, actions: webActions)
        case .desktopApp: preconditionFailure("Desktop windows are hosted by the AX engine")
        }
        sessions[card.id] = session
        session.changed = { [weak self] in
            DispatchQueue.main.async { [weak self] in self?.onChange?() }
        }
        session.start()
        return session
    }

    func focus(_ card: CardItem) {
        guard let session = sessions[card.id], let window = session.window else { return }
        window.makeFirstResponder(session.inputView)
    }

    func status(_ id: UUID) -> CardStatus { sessions[id]?.status ?? .idle }

    func isBusy(_ id: UUID) -> Bool { sessions[id]?.isBusy ?? false }

    func hasActiveForegroundProcess(_ id: UUID) -> Bool {
        (sessions[id] as? TerminalSession)?.hasForegroundChildProcess ?? false
    }

    func terminalPID(_ id: UUID) -> pid_t? {
        (sessions[id] as? TerminalSession)?.currentShellPID
    }

    func restartSession(_ id: UUID) {
        (sessions[id] as? TerminalSession)?.restartProcessNow()
    }

    func latestLines(_ id: UUID) -> [String] {
        (sessions[id] as? TerminalSession)?.latestLines ?? []
    }

    func startedAt(_ id: UUID) -> Date? {
        sessions[id]?.busyStartedAt
    }

    func webProgress(_ id: UUID) -> Double? {
        (sessions[id] as? BrowserSession)?.activeProgress
    }

    func sessionTitle(_ id: UUID) -> String? {
        (sessions[id] as? BrowserSession)?.currentTitle
    }

    func setVisibleCards(_ ids: Set<UUID>) {
        for (id, session) in sessions {
            (session as? BrowserSession)?.setPopupsVisible(ids.contains(id))
        }
    }

    func close(_ id: UUID) {
        guard let session = sessions.removeValue(forKey: id) else { return }
        session.changed = nil
        session.stop()
        if let window = session.window, window.contentView === session {
            window.contentView = nil
        } else {
            session.removeFromSuperview()
        }
        onChange?()
    }

    /// Explicitly removes the isolated persistent `WKWebsiteDataStore` for a permanently deleted web card.
    func clearWebsiteData(for id: UUID, completion: (@Sendable (Error?) -> Void)? = nil) {
        WKWebsiteDataStore.remove(forIdentifier: id) { error in
            completion?(error)
        }
    }

    /// Exposes ANSI stripping for deterministic unit tests.
    nonisolated static func stripANSI(_ input: String) -> String {
        TerminalSession.stripANSI(input)
    }

    func shutdown() {
        onChange = nil
        for id in Array(sessions.keys) { close(id) }
    }
}

@MainActor
private class EmbeddedSession: NSView {
    var changed: (() -> Void)?
    var status: CardStatus = .idle {
        didSet { if status != oldValue { changed?() } }
    }
    var isBusy: Bool = false {
        didSet {
            if isBusy != oldValue {
                busyStartedAt = isBusy ? Date() : nil
                changed?()
            }
        }
    }
    var busyStartedAt: Date?
    var inputView: NSView { self }
    func start() {}
    func stop() {}
}

/// Intercepts SwiftTerm's `TerminalViewDelegate` so background or foreground terminal programs
/// CANNOT silently read the system clipboard via OSC 52 (`ESC ] 52 ; c ; ? BEL`) and cannot write
/// to the system clipboard via OSC 52 unless the user explicitly enables it in Settings.
/// User-initiated Cmd+C / Cmd+V uses `TerminalView.copy(_:)` / `paste(_:)` directly and stays unaffected.
final class ClipboardGuardedTerminalDelegate: TerminalViewDelegate {
    weak var owner: ActivityTerminalView?
    var allowProtocolWrite = false
    var blockedReadCount = 0
    var blockedWriteCount = 0

    init(owner: ActivityTerminalView) {
        self.owner = owner
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        owner?.sizeChanged(source: source, newCols: newCols, newRows: newRows)
    }

    func setTerminalTitle(source: TerminalView, title: String) {
        owner?.setTerminalTitle(source: source, title: title)
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        owner?.hostCurrentDirectoryUpdate(source: source, directory: directory)
    }

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        owner?.send(source: source, data: data)
    }

    func scrolled(source: TerminalView, position: Double) {
        owner?.scrolled(source: source, position: position)
    }

    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        owner?.requestOpenLink(source: source, link: link, params: params)
    }

    func bell(source: TerminalView) {
        owner?.bell(source: source)
    }

    func clipboardCopy(source: TerminalView, content: Data) {
        guard allowProtocolWrite else {
            blockedWriteCount += 1
            return
        }
        owner?.clipboardCopy(source: source, content: content)
    }

    func clipboardRead(source: TerminalView) -> Data? {
        blockedReadCount += 1
        return nil
    }

    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {
        owner?.iTermContent(source: source, content: content)
    }

    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {
        owner?.rangeChanged(source: source, startY: startY, endY: endY)
    }
}

final class ActivityTerminalView: LocalProcessTerminalView {
    var onOutput: ((String) -> Void)?
    private(set) var clipboardGuard: ClipboardGuardedTerminalDelegate!

    var allowProtocolClipboardWrite: Bool {
        get { clipboardGuard.allowProtocolWrite }
        set { clipboardGuard.allowProtocolWrite = newValue }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        installClipboardGuard()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        installClipboardGuard()
    }

    private func installClipboardGuard() {
        let proxy = ClipboardGuardedTerminalDelegate(owner: self)
        clipboardGuard = proxy
        terminalDelegate = proxy
    }

    override func dataReceived(slice: ArraySlice<UInt8>) {
        super.dataReceived(slice: slice)
        if !slice.isEmpty {
            let text = String(decoding: slice, as: UTF8.self)
            onOutput?(text)
        }
    }
}

@MainActor
private final class TerminalSession: EmbeddedSession, @preconcurrency LocalProcessTerminalViewDelegate {
    private let card: CardItem
    private let launchEnvironment: [String: String]?
    private let terminal = ActivityTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 550))
    private var idleCooldown: Task<Void, Never>?
    private var launchGraceUntil: TimeInterval = 0
    private var outputBurstCount = 0
    private var lastBurstWindow: TimeInterval = 0
    private var isRestarting = false
    private(set) var latestLines: [String] = []
    private let header = NSStackView()
    private let dirLabel = NSTextField(labelWithString: "")
    private let message = NSTextField(labelWithString: "")
    private let restart = NSButton(title: "重新启动", target: nil, action: nil)
    private let footer = NSStackView()
    private var resolvedDirectory: String = ""
    var onFontStep: ((Double) -> Void)?
    override var inputView: NSView { terminal }

    init(card: CardItem, environment: [String: String]?, fontSize: Double, allowProtocolClipboardWrite: Bool = false) {
        self.card = card
        launchEnvironment = environment
        super.init(frame: .zero)
        terminal.allowProtocolClipboardWrite = allowProtocolClipboardWrite

        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 6
        header.edgeInsets = NSEdgeInsets(top: 4, left: 12, bottom: 4, right: 10)
        let titleLabel = NSTextField(labelWithString: card.name)
        titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        titleLabel.setContentHuggingPriority(.required, for: .horizontal)
        dirLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        dirLabel.textColor = .secondaryLabelColor
        dirLabel.lineBreakMode = .byTruncatingHead
        dirLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        func makeBtn(_ symbol: String, hint: String, action: Selector) -> NSButton {
            let b = NSButton(title: "", target: self, action: action)
            if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: hint) {
                b.image = img
                b.imagePosition = .imageOnly
            }
            b.bezelStyle = .accessoryBarAction
            b.controlSize = .small
            b.toolTip = hint
            return b
        }

        header.addArrangedSubview(titleLabel)
        header.addArrangedSubview(dirLabel)
        header.addArrangedSubview(spacer)
        header.addArrangedSubview(makeBtn("folder", hint: "在 Finder 打开目录", action: #selector(revealDirectory)))
        header.addArrangedSubview(makeBtn("textformat.size.smaller", hint: "缩小字号（⌘-）", action: #selector(zoomOut)))
        header.addArrangedSubview(makeBtn("textformat.size.larger", hint: "放大字号（⌘+）", action: #selector(zoomIn)))
        header.addArrangedSubview(makeBtn("arrow.clockwise", hint: "重启终端会话", action: #selector(restartProcess)))

        restart.target = self
        restart.action = #selector(restartProcess)
        footer.orientation = .horizontal
        footer.spacing = 12
        footer.edgeInsets = NSEdgeInsets(top: 5, left: 14, bottom: 5, right: 14)
        footer.addArrangedSubview(message)
        footer.addArrangedSubview(restart)
        footer.isHidden = true

        let stack = NSStackView(views: [header, terminal, footer])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            header.widthAnchor.constraint(equalTo: stack.widthAnchor),
            header.heightAnchor.constraint(equalToConstant: 32),
            terminal.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        terminal.processDelegate = self
        terminal.onOutput = { [weak self] chunk in
            Task { @MainActor [weak self] in self?.handleOutput(chunk) }
        }
        wantsLayer = true
        applyFontSize(fontSize)
        applySystemColors()
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    func applyFontSize(_ size: Double) {
        let clamped = CGFloat(min(24, max(10, size)))
        terminal.font = NSFont.monospacedSystemFont(ofSize: clamped, weight: .regular)
    }

    func applyProtocolClipboardWrite(_ allowed: Bool) {
        terminal.allowProtocolClipboardWrite = allowed
    }

    @objc private func revealDirectory() {
        guard !resolvedDirectory.isEmpty else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: resolvedDirectory))
    }
    @objc private func zoomIn() { onFontStep?(1.5) }
    @objc private func zoomOut() { onFontStep?(-1.5) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applySystemColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applySystemColors()
    }

    private func applySystemColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let background = NSColor.textBackgroundColor.usingColorSpace(.sRGB) ?? .textBackgroundColor
            terminal.nativeBackgroundColor = background
            terminal.nativeForegroundColor = NSColor.textColor.usingColorSpace(.sRGB) ?? .textColor
            terminal.layer?.backgroundColor = background.cgColor
            layer?.backgroundColor = background.cgColor
            terminal.needsDisplay = true
        }
    }

    override func start() {
        footer.isHidden = true
        let files = FileManager.default
        let home = files.homeDirectoryForCurrentUser.path
        let input = card.command?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let chosenDirectory = card.workingDirectory?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let directory = chosenDirectory.isEmpty ? home : NSString(string: chosenDirectory).expandingTildeInPath
        var isDirectory: ObjCBool = false
        guard directory.hasPrefix("/"), files.fileExists(atPath: directory, isDirectory: &isDirectory),
              isDirectory.boolValue, files.isExecutableFile(atPath: directory) else {
            ended("找不到或无法进入工作目录：\(directory)", failed: true)
            return
        }

        var environment = launchEnvironment ?? ProcessInfo.processInfo.environment
        let accountShell = getpwuid(getuid())?.pointee.pw_shell.map { String(cString: $0) }
        let shell = [environment["SHELL"], accountShell, "/bin/zsh"]
            .compactMap { $0 }.first { $0.hasPrefix("/") && files.isExecutableFile(atPath: $0) } ?? "/bin/zsh"
        environment["SHELL"] = shell
        environment["TERM"] = "xterm-256color"
        environment["COLORTERM"] = "truecolor"
        environment["TERM_PROGRAM"] = "CardDeck"
        if environment["LANG"] == nil { environment["LANG"] = "en_US.UTF-8" }
        let defaultPaths = [home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        var paths = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        for path in defaultPaths where !paths.contains(path) { paths.append(path) }
        environment["PATH"] = paths.joined(separator: ":")
        // A pasted executable path may contain spaces. Free-form shell commands retain
        // their quoting, pipes and arguments exactly as typed by the card's owner.
        let expanded = NSString(string: input).expandingTildeInPath
        let command: String
        var isFolder: ObjCBool = false
        if expanded.hasPrefix("/"), files.fileExists(atPath: expanded, isDirectory: &isFolder),
           !isFolder.boolValue, files.isExecutableFile(atPath: expanded) {
            command = "'" + expanded.replacingOccurrences(of: "'", with: "'\\''") + "'"
        } else {
            command = input
        }
        resolvedDirectory = directory
        dirLabel.stringValue = directory.replacingOccurrences(of: home, with: "~")
        status = .launching
        let launchArgs: [String]
        if command.isEmpty {
            launchArgs = ["-l", "-i"]
        } else if card.keepShellOpen {
            launchArgs = ["-l", "-i", "-c", "\(command); exec \"\(shell)\" -l -i"]
        } else {
            launchArgs = ["-l", "-i", "-c", command]
        }
        terminal.startProcess(executable: shell,
                              args: launchArgs,
                              environment: environment.map { "\($0.key)=\($0.value)" },
                              currentDirectory: directory)
        if terminal.process.running {
            launchGraceUntil = ProcessInfo.processInfo.systemUptime + 1.8
            latestLines.removeAll()
            status = .running
        } else if status == .launching {
            ended("终端进程启动失败", failed: true)
        }
    }

    private func handleOutput(_ raw: String) {
        guard status == .running else { return }
        let cleaned = Self.stripANSI(raw)
        let lines = cleaned
            .components(separatedBy: CharacterSet.newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 2 }
        if !lines.isEmpty {
            latestLines.append(contentsOf: lines)
            if latestLines.count > 4 { latestLines = Array(latestLines.suffix(4)) }
        }
        let now = ProcessInfo.processInfo.systemUptime
        guard now >= launchGraceUntil else { return }
        if now - lastBurstWindow > 1.8 {
            outputBurstCount = 0
            lastBurstWindow = now
        }
        outputBurstCount += 1
        // Require either a running foreground command OR >= 2 output chunks (ignores single keystroke echo)
        guard hasForegroundChildProcess || outputBurstCount >= 3 || isBusy else { return }
        if !isBusy { isBusy = true }
        idleCooldown?.cancel()
        idleCooldown = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_800_000_000)
            guard !Task.isCancelled, let self else { return }
            self.isBusy = false
            self.outputBurstCount = 0
        }
    }

    nonisolated static func stripANSI(_ input: String) -> String {
        input.replacingOccurrences(of: "\u{001B}\\[[0-9;?]*[ -/]*[@-~]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\u{001B}\\][^\u{0007}\u{001B}]*(?:\u{0007}|\u{001B}\\\\)", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\r", with: "\n")
    }

    private func ended(_ text: String, failed: Bool) {
        idleCooldown?.cancel()
        idleCooldown = nil
        isBusy = false
        message.stringValue = text
        footer.isHidden = false
        status = failed ? .failed : .idle
    }

    var currentShellPID: pid_t? {
        guard terminal.process.running, terminal.process.shellPid > 1 else { return nil }
        return terminal.process.shellPid
    }

    func restartProcessNow() {
        restartProcess()
    }

    @objc private func restartProcess() {
        isRestarting = true
        terminateRunningProcess(preserveCallbacks: true)
        isRestarting = false
        start()
        window?.makeFirstResponder(terminal)
    }

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func processTerminated(source: TerminalView, exitCode: Int32?) {
        guard !isRestarting else { return }
        // SwiftTerm 1.21 passes waitpid's wait status on macOS.
        guard let waitStatus = exitCode else { ended("终端连接已结束", failed: true); return }
        let signal = waitStatus & 0x7f
        let code = (waitStatus >> 8) & 0xff
        let reason = signal == 0 ? "进程已结束 · 退出码 \(code)" : "进程已结束 · 信号 \(signal)"
        ended(reason, failed: code != 0 || signal != 0)
    }

    var hasForegroundChildProcess: Bool {
        guard terminal.process.running else { return false }
        let pid = terminal.process.shellPid
        let fd = terminal.process.childfd
        guard pid > 1, fd >= 0 else { return false }
        let fg = tcgetpgrp(fd)
        return fg > 1 && fg != pid
    }

    private func terminateRunningProcess(preserveCallbacks: Bool) {
        idleCooldown?.cancel()
        idleCooldown = nil
        isBusy = false
        if !preserveCallbacks {
            terminal.onOutput = nil
            terminal.processDelegate = nil
        }
        guard terminal.process.running else { return }
        let pid = terminal.process.shellPid
        let fd = terminal.process.childfd
        if pid > 1, fd >= 0 {
            let foreground = tcgetpgrp(fd)
            if foreground > 1, foreground != pid, getsid(foreground) == pid {
                kill(-foreground, SIGHUP)
            }
        }
        terminal.terminate()
        // SwiftTerm cancels its wait source on explicit termination. Reap our child.
        if pid > 1 {
            DispatchQueue.global(qos: .utility).async {
                var result: Int32 = 0
                while waitpid(pid, &result, 0) < 0 && errno == EINTR {}
            }
        }
    }

    override func stop() {
        terminateRunningProcess(preserveCallbacks: false)
    }
}

struct WebCardActions {
    var copy: @MainActor (URL) -> Void
    var open: @MainActor (URL) -> Void

    static let system = WebCardActions(copy: { url in
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(url.absoluteString, forType: .string)
        pasteboard.setString(url.absoluteString, forType: .URL)
    }, open: { url in NSWorkspace.shared.open(url) })
}

@MainActor
enum WebCardMenu {
    static func populate(_ menu: NSMenu) {
        for (title, action, key) in [
            ("后退", #selector(BrowserSession.cardDeckGoBack(_:)), "["),
            ("前进", #selector(BrowserSession.cardDeckGoForward(_:)), "]"),
            ("刷新网页", #selector(BrowserSession.cardDeckReload(_:)), "r"),
            ("复制当前网址", #selector(BrowserSession.cardDeckCopyURL(_:)), ""),
            ("在默认浏览器中打开", #selector(BrowserSession.cardDeckOpenURL(_:)), "")
        ] {
            menu.addItem(withTitle: title, action: action, keyEquivalent: key)
        }
    }
}

@MainActor
private final class BrowserSession: EmbeddedSession, WKNavigationDelegate, WKUIDelegate, NSMenuItemValidation {
    private let card: CardItem
    private let actions: WebCardActions
    private let browser: WKWebView
    private let address = NSTextField(labelWithString: "")
    private let controls = NSStackView()
    private let separator = NSBox()
    private let progressBar = NSView()
    private var progressWidth: NSLayoutConstraint?
    private var buttons: [NSButton] = []
    private var historyObservations: [NSKeyValueObservation] = []
    private let errorText = NSTextField(wrappingLabelWithString: "")
    private let retry = NSButton(title: "重新载入", target: nil, action: nil)
    private let notice = NSStackView()
    private var popups: [WKWebView: NSWindow] = [:]
    private var popupsVisible = true
    override var inputView: NSView { browser }

    init(card: CardItem, actions: WebCardActions) {
        self.card = card
        self.actions = actions
        let config = WKWebViewConfiguration()
        config.websiteDataStore = WKWebsiteDataStore(forIdentifier: card.id)
        browser = WKWebView(frame: .zero, configuration: config)
        super.init(frame: .zero)
        browser.allowsBackForwardNavigationGestures = true
        browser.navigationDelegate = self
        browser.uiDelegate = self
        controls.orientation = .horizontal
        controls.alignment = .centerY
        controls.spacing = 3
        controls.edgeInsets = NSEdgeInsets(top: 3, left: 6, bottom: 3, right: 6)
        controls.setAccessibilityLabel("网页导航")
        addControl("chevron.backward", title: "后退", hint: "后退（⌘[）", action: #selector(cardDeckGoBack(_:)))
        addControl("chevron.forward", title: "前进", hint: "前进（⌘]）", action: #selector(cardDeckGoForward(_:)))
        addControl("arrow.clockwise", title: "刷新网页", hint: "刷新网页（⌘R）", action: #selector(cardDeckReload(_:)))
        addControl("house", title: "回到卡片主页", hint: "回到此卡片默认首页", action: #selector(cardDeckGoHome(_:)))
        address.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        address.textColor = .secondaryLabelColor
        address.lineBreakMode = .byTruncatingMiddle
        address.maximumNumberOfLines = 1
        address.alignment = .center
        address.setAccessibilityLabel("当前网址")
        address.setContentHuggingPriority(.defaultLow, for: .horizontal)
        address.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        controls.addArrangedSubview(address)
        addControl("doc.on.doc", title: "复制当前网址", hint: "复制当前网址", action: #selector(cardDeckCopyURL(_:)))
        addControl("safari", title: "在默认浏览器中打开", hint: "在默认浏览器中打开当前网址", action: #selector(cardDeckOpenURL(_:)))
        separator.boxType = .separator
        progressBar.wantsLayer = true
        progressBar.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        progressBar.isHidden = true
        retry.target = self
        retry.action = #selector(reloadPage)
        notice.orientation = .vertical
        notice.spacing = 12
        notice.addArrangedSubview(errorText)
        notice.addArrangedSubview(retry)
        notice.isHidden = true
        errorText.alignment = .center
        for child in [controls as NSView, separator, progressBar, browser, notice] {
            child.translatesAutoresizingMaskIntoConstraints = false
            addSubview(child)
        }
        let pWidth = progressBar.widthAnchor.constraint(equalToConstant: 0)
        progressWidth = pWidth
        NSLayoutConstraint.activate([
            controls.leadingAnchor.constraint(equalTo: leadingAnchor),
            controls.trailingAnchor.constraint(equalTo: trailingAnchor),
            controls.topAnchor.constraint(equalTo: topAnchor),
            controls.heightAnchor.constraint(equalToConstant: 32),
            separator.leadingAnchor.constraint(equalTo: leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            separator.topAnchor.constraint(equalTo: controls.bottomAnchor),
            progressBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            progressBar.topAnchor.constraint(equalTo: controls.bottomAnchor),
            progressBar.heightAnchor.constraint(equalToConstant: 2),
            pWidth,
            browser.leadingAnchor.constraint(equalTo: leadingAnchor),
            browser.trailingAnchor.constraint(equalTo: trailingAnchor),
            browser.topAnchor.constraint(equalTo: separator.bottomAnchor),
            browser.bottomAnchor.constraint(equalTo: bottomAnchor),
            notice.centerXAnchor.constraint(equalTo: centerXAnchor),
            notice.centerYAnchor.constraint(equalTo: centerYAnchor),
            notice.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -30)
        ])
        historyObservations = [
            browser.observe(\.url) { [weak self] _, _ in Task { @MainActor in self?.updateControls() } },
            browser.observe(\.canGoBack) { [weak self] _, _ in Task { @MainActor in self?.updateControls() } },
            browser.observe(\.canGoForward) { [weak self] _, _ in Task { @MainActor in self?.updateControls() } },
            browser.observe(\.estimatedProgress) { [weak self] view, _ in
                let progress = view.estimatedProgress
                Task { @MainActor in self?.updateProgress(progress) }
            }
        ]
        updateControls()
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    private func addControl(_ symbol: String, title: String, hint: String, action: Selector) {
        let button = NSButton(title: title, target: self, action: action)
        if let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
            button.image = icon
            button.imagePosition = .imageOnly
        }
        button.bezelStyle = .accessoryBarAction
        button.controlSize = .small
        button.toolTip = hint
        button.setAccessibilityLabel(title)
        button.widthAnchor.constraint(equalToConstant: 25).isActive = true
        controls.addArrangedSubview(button)
        buttons.append(button)
    }

    private var currentURL: URL? {
        let url = browser.url ?? card.urlString.flatMap(URL.init(string:))
        guard let url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else { return nil }
        return url
    }

    private func available(_ action: Selector?) -> Bool {
        switch action {
        case #selector(cardDeckGoBack(_:)): return browser.canGoBack
        case #selector(cardDeckGoForward(_:)): return browser.canGoForward
        case #selector(cardDeckCopyURL(_:)), #selector(cardDeckOpenURL(_:)): return currentURL != nil
        default: return true
        }
    }

    private func updateControls() {
        address.stringValue = currentURL?.absoluteString ?? ""
        address.toolTip = currentURL?.absoluteString
        for button in buttons { button.isEnabled = available(button.action) }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { available(menuItem.action) }
    @objc func cardDeckGoBack(_ sender: Any?) {
        if browser.canGoBack { browser.goBack(); window?.makeFirstResponder(browser) }
    }
    @objc func cardDeckGoForward(_ sender: Any?) {
        if browser.canGoForward { browser.goForward(); window?.makeFirstResponder(browser) }
    }
    private func updateProgress(_ progress: Double) {
        let active = progress > 0.02 && progress < 0.99
        activeProgress = active ? progress : nil
        isBusy = active
        progressBar.isHidden = !active
        progressWidth?.constant = active ? bounds.width * CGFloat(progress) : 0
    }

    var activeProgress: Double?
    var currentTitle: String? { browser.title?.trimmingCharacters(in: .whitespacesAndNewlines) }

    @objc func cardDeckReload(_ sender: Any?) { reloadPage() }
    @objc func cardDeckGoHome(_ sender: Any?) { start(); window?.makeFirstResponder(browser) }
    @objc func cardDeckCopyURL(_ sender: Any?) { if let url = currentURL { actions.copy(url) } }
    @objc func cardDeckOpenURL(_ sender: Any?) { if let url = currentURL { actions.open(url) } }

    override func start() {
        guard let url = card.urlString.flatMap(URL.init(string:)),
              ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              url.host != nil else {
            showError("网页地址无效，请在卡片设置中填写完整的网址。")
            return
        }
        status = .launching
        browser.load(URLRequest(url: url))
    }

    @objc private func reloadPage() {
        notice.isHidden = true
        browser.isHidden = false
        if browser.url != nil { browser.reload() } else { start() }
        window?.makeFirstResponder(browser)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard webView === browser else { return }
        notice.isHidden = true
        browser.isHidden = false
        status = .launching
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { status = .running }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { navigationFailed(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { navigationFailed(error) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { showError("网页进程已结束。") }

    private func navigationFailed(_ error: Error) {
        let error = error as NSError
        if error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled { return }
        if error.domain == WKError.errorDomain && error.code == WKError.navigationAppBoundDomain.rawValue { showError("此站点拒绝在内嵌网页中打开。"); return }
        showError(error.localizedDescription)
    }

    private func showError(_ text: String) {
        errorText.stringValue = text
        browser.isHidden = true
        notice.isHidden = false
        status = .failed
    }

    // Keep pop-ups tied to WebKit's original browsing context for window.opener/OAuth.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        let child = WKWebView(frame: .zero, configuration: configuration)
        child.uiDelegate = self
        let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 640),
                             styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.title = navigationAction.request.url?.host ?? card.name
        panel.contentView = child
        panel.center()
        popups[child] = panel
        NotificationCenter.default.addObserver(self, selector: #selector(popupClosed(_:)),
                                               name: NSWindow.willCloseNotification, object: panel)
        if popupsVisible { panel.makeKeyAndOrderFront(nil) }
        return child
    }

    func setPopupsVisible(_ visible: Bool) {
        guard visible != popupsVisible else { return }
        popupsVisible = visible
        for panel in popups.values {
            if visible { panel.orderFront(nil) } else { panel.orderOut(nil) }
        }
    }

    @objc private func popupClosed(_ note: Notification) {
        guard let panel = note.object as? NSWindow, let child = panel.contentView as? WKWebView else { return }
        NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: panel)
        popups.removeValue(forKey: child)
        child.stopLoading()
    }

    func webViewDidClose(_ webView: WKWebView) { popups[webView]?.close() }

    private func dialog(_ message: String, frame: WKFrameInfo) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = frame.securityOrigin.host.isEmpty ? card.name : frame.securityOrigin.host
        alert.informativeText = message
        alert.addButton(withTitle: "确定")
        return alert
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        guard let window = webView.window, window.isVisible else { completionHandler(); return }
        dialog(message, frame: frame).beginSheetModal(for: window) { _ in completionHandler() }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        guard let window = webView.window, window.isVisible else { completionHandler(false); return }
        let alert = dialog(message, frame: frame)
        alert.addButton(withTitle: "取消")
        alert.beginSheetModal(for: window) { completionHandler($0 == .alertFirstButtonReturn) }
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (String?) -> Void) {
        guard let window = webView.window, window.isVisible else { completionHandler(nil); return }
        let alert = dialog(prompt, frame: frame)
        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        input.stringValue = defaultText ?? ""
        alert.accessoryView = input
        alert.window.initialFirstResponder = input
        alert.addButton(withTitle: "取消")
        alert.beginSheetModal(for: window) { completionHandler($0 == .alertFirstButtonReturn ? input.stringValue : nil) }
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        guard let window = webView.window else { completionHandler(nil); return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.beginSheetModal(for: window) { result in completionHandler(result == .OK ? panel.urls : nil) }
    }

    override func stop() {
        historyObservations.removeAll()
        browser.stopLoading()
        browser.navigationDelegate = nil
        browser.uiDelegate = nil
        for window in Array(popups.values) { window.close() }
    }
}
