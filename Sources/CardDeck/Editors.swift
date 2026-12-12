import AppKit
import Carbon
import SwiftUI
import UniformTypeIdentifiers
import WebKit

private extension String {
    var deckTrimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

private func editorTint(_ hex: String?) -> Color {
    let value = hex?.trimmingCharacters(in: CharacterSet(charactersIn: "#")) ?? ""
    guard value.count == 6, let n = UInt32(value, radix: 16) else { return DeckChrome.accent }
    return Color(red: Double(n >> 16) / 255, green: Double((n >> 8) & 255) / 255, blue: Double(n & 255) / 255)
}

private enum FormMetrics {
    static let inset: CGFloat = 22
    static let labelWidth: CGFloat = 96
    static let readableWidth: CGFloat = 680
}

private struct CompactFormKey: EnvironmentKey {
    static let defaultValue = false
}

private extension EnvironmentValues {
    var compactDeckForm: Bool {
        get { self[CompactFormKey.self] }
        set { self[CompactFormKey.self] = newValue }
    }
}

private struct FormPage<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        GeometryReader { frame in
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18, content: content)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, FormMetrics.inset)
                    .padding(.vertical, 18)
                    .frame(maxWidth: FormMetrics.readableWidth)
                    .frame(maxWidth: .infinity)
                    .environment(\.compactDeckForm, frame.size.width < 430)
                    .background(ScrollbarHider())
            }
            .scrollIndicators(.never)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct FormBlock<Content: View>: View {
    var title: String?
    @ViewBuilder var content: () -> Content

    init(_ title: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 4)
            }
            VStack(alignment: .leading, spacing: 13, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(DeckChrome.cardSurface, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .strokeBorder(DeckChrome.hairline, lineWidth: 0.75)
                }
        }
    }
}

private struct FormField<Content: View>: View {
    @Environment(\.compactDeckForm) private var compact
    let label: String
    @ViewBuilder var content: () -> Content

    init(_ label: String, @ViewBuilder content: @escaping () -> Content) {
        self.label = label
        self.content = content
    }

    var body: some View {
        let row = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                          : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 14))
        row {
            Text(label)
                .font(.system(size: 13))
                .frame(width: compact ? nil : FormMetrics.labelWidth, alignment: .leading)
                .foregroundStyle(.secondary)
            content().frame(maxWidth: .infinity, alignment: .leading)
        }
        .textFieldStyle(.roundedBorder)
    }
}

private struct InstalledAppPicker: View {
    var select: (InstalledDeckApp) -> Void
    var cancel: () -> Void
    @State private var apps: [InstalledDeckApp] = []
    @State private var loading = true
    @State private var search = ""
    @State private var choice: URL?
    @FocusState private var searchFocused: Bool

    private var filtered: [InstalledDeckApp] {
        let term = search.deckTrimmed
        guard !term.isEmpty else { return apps }
        return apps.filter { $0.name.localizedCaseInsensitiveContains(term) || $0.bundleID?.localizedCaseInsensitiveContains(term) == true }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("选择桌面应用").font(.title3.weight(.semibold))
            TextField("搜索应用名称或 Bundle ID", text: $search)
                .textFieldStyle(.roundedBorder)
                .focused($searchFocused)
            Group {
                if loading { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
                else if filtered.isEmpty {
                    ContentUnavailableView("没有找到应用", systemImage: "magnifyingglass", description: Text("可在 Finder 中直接选择 .app。"))
                } else {
                    List(filtered, selection: $choice) { app in
                        HStack(spacing: 10) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: app.url.path))
                                .resizable().frame(width: 28, height: 28)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(app.name)
                                Text(app.url.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            }
                        }
                        .tag(app.url).onTapGesture(count: 2) { select(app) }
                    }
                    .scrollContentBackground(.hidden)
                    .background(DeckChrome.cardSurface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
            }
            Rectangle().fill(DeckChrome.hairline).frame(height: 0.75)
            HStack {
                Button("从 Finder 选择…") {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.applicationBundle]
                    panel.canChooseDirectories = false
                    panel.allowsMultipleSelection = false
                    panel.directoryURL = CardDiscovery.roots.first
                    if panel.runModal() == .OK, let url = panel.url, let app = InstalledDeckApp(url: url) { select(app) }
                }
                Spacer()
                Button("取消", action: cancel).keyboardShortcut(.cancelAction)
                Button("选择") {
                    if let found = filtered.first(where: { $0.url == choice }) { select(found) }
                }
                .buttonStyle(.borderedProminent)
                .tint(DeckChrome.accent)
                .disabled(!filtered.contains(where: { $0.url == choice }))
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(FormMetrics.inset)
        .frame(maxWidth: FormMetrics.readableWidth, maxHeight: .infinity)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            searchFocused = true
            let scan = Task.detached(priority: .userInitiated) { CardDiscovery.installedApps() }
            let found = await withTaskCancellationHandler { await scan.value } onCancel: { scan.cancel() }
            if !Task.isCancelled { apps = found; loading = false }
        }
    }
}

@MainActor
struct CardEditor: View {
    @ObservedObject var store: ConfigStore
    let original: CardItem?
    let onDone: () -> Void
    @State private var editing: CardItem
    @State private var argumentText: String
    @State private var showLibrary = false
    @State private var validation = ""
    @State private var advanced = false
    @State private var confirmDelete = false

    private static let swatches = ["#D97757", "#2F3542", "#4B6BFB", "#6C5CE7", "#1F9D7A", "#D9538F", "#D9922B", "#4A5568"]

    init(store: ConfigStore, card: CardItem?, onDone: @escaping () -> Void) {
        self.store = store
        self.original = card
        self.onDone = onDone
        let initial = card ?? CardItem(name: "", kind: .desktopApp, group: store.config.selectedGroup ?? store.config.groups.first ?? DeckConfig.ungrouped)
        _editing = State(initialValue: initial)
        _argumentText = State(initialValue: initial.arguments.joined(separator: "\n"))
    }

    private func text(_ key: WritableKeyPath<CardItem, String?>) -> Binding<String> {
        Binding(get: { editing[keyPath: key] ?? "" }, set: { editing[keyPath: key] = $0.isEmpty ? nil : $0 })
    }

    var body: some View {
        Group {
            if showLibrary {
                InstalledAppPicker(select: { app in
                    let previousName = editing.appPath.flatMap { InstalledDeckApp(url: URL(fileURLWithPath: $0))?.name }
                    if editing.name.deckTrimmed.isEmpty || editing.name == previousName { editing.name = app.name }
                    editing.appPath = app.url.path
                    editing.bundleIdentifier = app.bundleID
                    showLibrary = false
                }, cancel: { showLibrary = false })
            } else { editorForm }
        }
        .tint(DeckChrome.accent)
    }

    private var editorForm: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button(action: onDone) {
                    Image(systemName: "chevron.backward")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(ChromeButtonStyle(cornerRadius: 8))
                .help("返回工作台")

                CardGlyph(item: editing, size: 38)
                VStack(alignment: .leading, spacing: 2) {
                    Text(original == nil ? "添加卡片" : "编辑卡片").font(.title3.bold())
                    Text(editing.name.isEmpty ? editing.kind.title : editing.name).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, FormMetrics.inset)
            .padding(.vertical, 16)

            Rectangle().fill(DeckChrome.hairline).frame(height: 0.75)

            FormPage {
                FormBlock {
                    if original == nil {
                        FormField("卡片类型") {
                            Picker("卡片类型", selection: $editing.kind) {
                                ForEach(CardKind.allCases) { Text($0.title).tag($0) }
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                        }
                        Rectangle().fill(DeckChrome.hairline).frame(height: 0.75)
                    }
                    switch editing.kind {
                    case .desktopApp:
                        FormField("应用") {
                            HStack(spacing: 8) {
                                Text(editing.appPath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "尚未选择")
                                    .foregroundStyle(editing.appPath == nil ? .secondary : .primary)
                                    .lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 0)
                                Button(editing.appPath == nil ? "选择应用…" : "更换…") { showLibrary = true }
                            }
                        }
                    case .terminal:
                        FormField("启动命令") {
                            TextField("启动命令", text: text(\.command), prompt: Text("例如 claude"))
                                .font(.system(.body, design: .monospaced))
                        }
                        FormField("初始目录") {
                            HStack(spacing: 8) {
                                TextField("初始目录", text: text(\.workingDirectory), prompt: Text("用户主目录"))
                                Button(action: chooseDirectory) { Image(systemName: "folder") }
                                    .accessibilityLabel("选择终端工作目录").help("选择终端工作目录")
                            }
                        }
                    case .webApp:
                        FormField("网址") {
                            TextField("网址", text: text(\.urlString), prompt: Text("https://…"))
                        }
                    }
                    FormField("名称") {
                        TextField("名称", text: $editing.name, prompt: Text("卡片显示名称"))
                    }
                    FormField("卡组") {
                        HStack(spacing: 8) {
                            TextField("卡组", text: $editing.group, prompt: Text("选择或输入新卡组"))
                            Menu {
                                ForEach(store.config.groups, id: \.self) { group in Button(group) { editing.group = group } }
                            } label: { Image(systemName: "chevron.down") }
                                .menuIndicator(.hidden).fixedSize().accessibilityLabel("选择已有卡组")
                        }
                    }
                }

                Button {
                    advanced.toggle()
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: advanced ? "chevron.down" : "chevron.right").frame(width: 10)
                        Text("自定义外观与行为").font(.system(size: 13, weight: .semibold))
                    }
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if advanced {
                    FormBlock {
                        FormField("图标符号") {
                            TextField("图标", text: text(\.iconSymbol), prompt: Text("SF Symbols 名称，例如 sparkle"))
                        }
                        FormField("图标色板") {
                            HStack(spacing: 8) {
                                ForEach(Self.swatches, id: \.self) { hex in
                                    Button {
                                        editing.accentHex = hex
                                    } label: {
                                        Circle()
                                            .fill(editorTint(hex))
                                            .frame(width: 20, height: 20)
                                            .overlay {
                                                if editing.accentHex?.uppercased() == hex {
                                                    Circle().stroke(Color.white, lineWidth: 2).padding(2)
                                                }
                                            }
                                    }
                                    .buttonStyle(.plain)
                                }
                                ColorPicker("", selection: Binding(
                                    get: { editorTint(editing.accentHex) },
                                    set: { value in
                                        guard let color = NSColor(value).usingColorSpace(.sRGB) else { return }
                                        editing.accentHex = String(format: "#%02X%02X%02X", Int(round(color.redComponent * 255)),
                                                                   Int(round(color.greenComponent * 255)), Int(round(color.blueComponent * 255)))
                                    }
                                ), supportsOpacity: false)
                                .labelsHidden()
                            }
                        }
                        if editing.kind == .terminal {
                            FormField("退出行为") {
                                Toggle("命令退出后保持交互 Shell（不立即结束终端）", isOn: $editing.keepShellOpen)
                            }
                        }
                        if editing.kind == .desktopApp {
                            FormField("后台行为") {
                                Toggle("独占模式下自动隐藏此应用", isOn: $editing.autoHideWhenInactive)
                            }
                            FormField("冷启动参数") {
                                VStack(alignment: .leading, spacing: 4) {
                                    TextEditor(text: $argumentText).font(.system(.body, design: .monospaced))
                                        .scrollContentBackground(.hidden)
                                        .padding(6)
                                        .frame(height: 64)
                                        .background(DeckChrome.subtleFill, in: RoundedRectangle(cornerRadius: 8))
                                    Text("每行一个参数").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }

            Rectangle().fill(DeckChrome.hairline).frame(height: 0.75)

            HStack(spacing: 10) {
                if original != nil {
                    Button(role: .destructive) { confirmDelete = true } label: { Image(systemName: "trash") }
                        .help("移除这张卡片")
                }
                Text(validation).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button("取消", action: onDone).keyboardShortcut(.cancelAction)
                Button(original == nil ? "添加" : "保存", action: save)
                    .buttonStyle(.borderedProminent)
                    .tint(DeckChrome.accent)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, FormMetrics.inset)
            .padding(.vertical, 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .alert("移除「\(editing.name)」？", isPresented: $confirmDelete) {
            if editing.kind == .webApp {
                Button("移除并清除网站数据", role: .destructive) {
                    WKWebsiteDataStore.remove(forIdentifier: editing.id) { _ in }
                    store.remove(editing.id)
                    onDone()
                }
                Button("仅移除卡片") { store.remove(editing.id); onDone() }
                Button("取消", role: .cancel) {}
            } else {
                Button("移除", role: .destructive) { store.remove(editing.id); onDone() }
                Button("取消", role: .cancel) {}
            }
        } message: {
            Text(editing.kind == .webApp
                 ? "可选择同时清除该网页卡片独立的登录态与缓存数据，或仅从卡包移除。"
                 : "卡片将从卡包中移除，电脑上的应用会保留。")
        }
    }

    private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        if let path = editing.workingDirectory {
            panel.directoryURL = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        }
        if panel.runModal() == .OK { editing.workingDirectory = panel.url?.path }
    }

    private func save() {
        var result = editing
        result.name = result.name.deckTrimmed
        result.group = result.group.deckTrimmed
        if result.group.isEmpty { result.group = DeckConfig.ungrouped }
        if result.group == "全部" || result.group == "全部卡片" { validation = "请使用其他卡组名。"; return }
        guard !result.name.isEmpty else { validation = "请填写卡片名称。"; return }
        result.iconSymbol = result.iconSymbol?.deckTrimmed
        if let symbol = result.iconSymbol, !symbol.isEmpty, NSImage(systemSymbolName: symbol, accessibilityDescription: nil) == nil {
            validation = "未找到这个 SF Symbols 图标。"; return
        }
        switch result.kind {
        case .desktopApp:
            guard result.appURL != nil else { validation = "请先选择已安装的应用。"; return }
            guard store.duplicateApp(for: result) == nil else { validation = "这个应用已经在卡包中。"; return }
            result.arguments = argumentText.components(separatedBy: .newlines).filter { !$0.isEmpty }
            result.workingDirectory = nil; result.command = nil; result.urlString = nil
        case .terminal:
            guard let cmd = result.command?.deckTrimmed, !cmd.isEmpty else { validation = "请填写终端启动命令。"; return }
            result.command = cmd
            if let directory = result.workingDirectory?.deckTrimmed, !directory.isEmpty {
                let expanded = (directory as NSString).expandingTildeInPath
                var isDirectory: ObjCBool = false
                guard expanded.hasPrefix("/"), FileManager.default.fileExists(atPath: expanded, isDirectory: &isDirectory),
                      isDirectory.boolValue else { validation = "请选择有效的工作目录。"; return }
                result.workingDirectory = directory
            } else { result.workingDirectory = "~" }
            result.appPath = nil; result.bundleIdentifier = nil; result.arguments = []; result.urlString = nil
        case .webApp:
            let entry = (result.urlString ?? "").deckTrimmed
            let addressed = entry.contains("://") ? entry : "https://" + entry
            guard !entry.isEmpty, let u = URLComponents(string: addressed), let host = u.host, !host.isEmpty,
                  !host.contains(where: \.isWhitespace), ["http","https"].contains(u.scheme?.lowercased() ?? ""),
                  let url = u.url else { validation = "请输入有效的 HTTP 或 HTTPS 网址。"; return }
            result.urlString = url.absoluteString
            result.appPath = nil; result.bundleIdentifier = nil; result.arguments = []; result.workingDirectory = nil; result.command = nil
        }
        store.upsert(result)
        onDone()
    }
}

@MainActor
struct DeckSettings: View {
    @ObservedObject var controller: DeckController
    @ObservedObject var store: ConfigStore
    var onDone: () -> Void
    @State private var tab = 0
    @State private var oldGroup: String?
    @State private var groupText = ""
    @State private var pendingRemoval: String?
    @State private var message = ""
    @State private var dockPinnedCount = 0
    @State private var dockBackupCount = 0

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Button(action: onDone) {
                        Image(systemName: "chevron.backward")
                            .font(.system(size: 13, weight: .semibold))
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(ChromeButtonStyle(cornerRadius: 8))
                    .help("返回工作台")
                    Text("偏好设置").font(.title3.bold())
                    Spacer()
                    Text(CardDeckApp.displayName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Picker("设置分类", selection: $tab) {
                    Text("工作台").tag(0)
                    Text("程序坞").tag(1)
                    Text("卡组").tag(2)
                    Text("快捷键").tag(3)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: 420)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, FormMetrics.inset)
            .padding(.vertical, 16)

            Rectangle().fill(DeckChrome.hairline).frame(height: 0.75)

            FormPage {
                switch tab {
                case 0: general
                case 1: dockSection
                case 2: groups
                default: shortcuts
                }
            }

            Rectangle().fill(DeckChrome.hairline).frame(height: 0.75)

            HStack {
                Text(message).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("完成", action: onDone)
                    .buttonStyle(.borderedProminent)
                    .tint(DeckChrome.accent)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, FormMetrics.inset)
            .padding(.vertical, 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .tint(DeckChrome.accent)
        .onAppear { refreshDockStats() }
        .onChange(of: tab) { _, _ in message = ""; refreshDockStats() }
        .alert("删除卡组？", isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } })) {
            Button("删除卡组", role: .destructive) {
                if let name = pendingRemoval {
                    store.removeGroup(name)
                    if oldGroup == name { oldGroup = nil; groupText = "" }
                }
                pendingRemoval = nil
            }
            Button("取消", role: .cancel) { pendingRemoval = nil }
        } message: { Text("「\(pendingRemoval ?? "")」中的卡片将移到「未分组」。") }
    }

    private func refreshDockStats() {
        dockPinnedCount = controller.dock.countManagedPinnedApps(cards: store.config.cards)
        dockBackupCount = controller.dock.backedUpCount
    }

    @ViewBuilder private var general: some View {
        FormBlock("液态玻璃外观") {
            FormField("材质风格") {
                VStack(alignment: .leading, spacing: 6) {
                    Picker("材质风格", selection: $store.config.glassStyle) {
                        ForEach(GlassStyle.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    Text(store.config.glassStyle.subtitle)
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            FormField("应用配色联动") {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("侧边栏颜色自动适配当前打开的应用风格", isOn: $store.config.adaptRailThemeToActiveApp)
                    Text("直接提取当前应用整个左侧栏（或对应停靠侧）的无阴影主导底色，自动过滤选中灰条、文字与图标，并柔化边缘描边让卡包与软件自然融为一体。")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if store.config.adaptRailThemeToActiveApp {
                        if CGPreflightScreenCaptureAccess() {
                            HStack(spacing: 8) {
                                Label("实时像素取色已就绪", systemImage: "checkmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(Color(red: 0.16, green: 0.72, blue: 0.44))
                                if let sampled = controller.activeSampledSurface, let target = controller.themeTargetCard {
                                    HStack(spacing: 5) {
                                        Circle()
                                            .fill(sampled.color)
                                            .frame(width: 11, height: 11)
                                            .overlay(Circle().strokeBorder(DeckChrome.hairline, lineWidth: 0.75))
                                        Text("\(target.name) · \(sampled.hexString) · \(sampled.isDark ? "深色" : "浅色")（\(sampled.sourceLabel)）")
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(DeckChrome.subtleFill, in: Capsule())
                                }
                                Spacer(minLength: 0)
                                if controller.themeTargetCard?.kind == .desktopApp {
                                    Button("重新取色") {
                                        controller.refreshActiveThemeSampleNow()
                                        message = "已重新采样当前窗口边缘底色。"
                                    }
                                    .controlSize(.small)
                                }
                            }
                        } else {
                            HStack(spacing: 8) {
                                Button("开启实时窗口取色（授权屏幕录制）") {
                                    CGRequestScreenCaptureAccess()
                                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                                        NSWorkspace.shared.open(url)
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                Text("授权后切换深色 Codex / 浅色 Antigravity 会 1:1 同步真实色彩")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        FormBlock("常驻卡槽栏") {
            FormField("停靠位置") {
                Picker("导航停靠位置", selection: $store.config.railPosition) {
                    ForEach(RailPosition.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            FormField("浮岛形态") {
                VStack(alignment: .leading, spacing: 5) {
                    Picker("浮岛形态", selection: $store.config.railHeightMode) {
                        ForEach(RailHeightMode.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    Text(store.config.railHeightMode.subtitle)
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            FormField("默认宽度") {
                Picker("默认宽度", selection: $store.config.collapsed) {
                    Text("精简图标栏（68pt）").tag(true)
                    Text("完整展开栏（224pt）").tag(false)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            FormField("全局强制置顶") {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("在非托管软件上方也始终强制置顶卡槽栏", isOn: $store.config.pinned)
                    Text("默认关闭：使用 AI 卡包及托管 AI 应用时侧边栏自动置顶贴合；切去浏览器、访达等其他软件时自动退让不遮挡。")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        FormBlock("右侧主舞台与终端") {
            FormField("主舞台占比") {
                Picker("工作区大小", selection: $store.config.preset) {
                    ForEach(StagePreset.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
            }
            FormField("终端字号") {
                Stepper("\(String(format: "%.1f", store.config.terminalFontSize)) pt（⌘+ / ⌘- 随时缩放）", value: $store.config.terminalFontSize, in: 10...24, step: 0.5)
            }
            FormField("终端剪贴板") {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("允许终端程序通过 OSC 52 写入系统剪贴板", isOn: $store.config.allowTerminalClipboardWrite)
                    Text("默认关闭：阻止终端内程序静默覆盖剪贴板，且始终禁止通过 OSC 52 读取剪贴板；手动 ⌘C / ⌘V 复制粘贴不受影响。")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            FormField("任务状态读取") {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("读取本机 AI 客户端状态日志以显示任务详情与标题", isOn: $store.config.readExternalTaskDetails)
                    Text("开启时仅在本机只读检查 MiniMax Code、Antigravity 与 Codex 的本地状态数据库/日志，用于在悬停卡片展示任务进度与标题；关闭后不访问外部软件数据，仅保留基础运行状态。")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            FormField("独占模式") {
                Toggle("切卡时自动隐藏其他受管应用", isOn: $store.config.exclusive)
            }
            FormField("拖动跟随") {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("拖动托管应用窗口时，侧边栏平滑联动跟随", isOn: $store.config.followExternal)
                    Text("默认开启：移动或缩放 Antigravity、Codex 等窗口时，侧边液态玻璃浮岛实时平滑跟随（拖动中绝不回写抢窗口，闲置 0 耗电）。")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        FormBlock("启动、后台与扫描") {
            FormField("启动行为") {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("重新打开时自动恢复上次关闭的应用", isOn: $store.config.restoreLastSessionOnLaunch)
                    Text("默认关闭：重新打开 AI 卡包时仅展示常驻侧边栏待命，不自动启动任何软件，也不恢复上次关闭的应用。")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            FormField("空闲提醒") {
                Toggle("提醒释放长期空闲的后台应用", isOn: Binding(get: { store.config.idleMinutes > 0 }, set: { store.config.idleMinutes = $0 ? 30 : 0 }))
            }
            if store.config.idleMinutes > 0 {
                FormField("提醒间隔") {
                    Stepper("\(store.config.idleMinutes) 分钟", value: $store.config.idleMinutes, in: 1...1440)
                }
            }
            FormField("本机工具") {
                Button("重新扫描已安装的 AI 与代理应用 / CLI") {
                    let count = store.addDiscoveredCards()
                    message = count > 0 ? "已新增 \(count) 张卡片（含已安装的 AI 与代理工具）。" : "本机识别到的 AI 与代理工具均已加入卡包。"
                }
            }
        }
        FormBlock("全部退出白名单") {
            let desktopCards = store.config.cards.filter { $0.kind == .desktopApp }
            VStack(alignment: .leading, spacing: 8) {
                Text("点击左下角电源键「全部退出」或清理后台时，以下已勾选的应用将保持后台运行、不会被退出（默认保护 Clash，防止意外断网）。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if desktopCards.isEmpty {
                    Text("当前卡包中还没有桌面应用。").font(.caption).foregroundStyle(.secondary)
                } else {
                    VStack(spacing: 6) {
                        ForEach(desktopCards) { card in
                            let protected = store.config.isQuitProtected(card)
                            HStack(spacing: 10) {
                                CardGlyph(item: card, size: 22)
                                Text(card.name)
                                    .font(.system(size: 13, weight: protected ? .medium : .regular))
                                    .lineLimit(1)
                                Text(card.group)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(DeckChrome.subtleFill, in: Capsule())
                                Spacer(minLength: 4)
                                Toggle("", isOn: Binding(
                                    get: { store.config.isQuitProtected(card) },
                                    set: { enabled in
                                        var next = store.config
                                        next.setQuitProtected(enabled, for: card)
                                        store.config = next
                                    }
                                ))
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.small)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var dockSection: some View {
        FormBlock("系统程序坞（Dock）精简") {
            FormField("精简图标") {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("仅在程序坞保留 AI 卡包（移出已接入应用的常驻固定图标）", isOn: Binding(
                        get: { store.config.pruneManagedDockIcons },
                        set: { enabled in
                            let res = controller.applyDockPruning(enabled)
                            message = res.message
                            refreshDockStats()
                        }
                    ))
                    Text("开启后会自动无损备份原程序坞布局，并将已接入卡包的桌面应用固定图标移出系统程序坞，仅留 AI 卡包这一个入口；随时关闭即可一键恢复。")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            FormField("专注隐藏底栏") {
                VStack(alignment: .leading, spacing: 5) {
                    Toggle("运行 AI 卡包时自动隐藏系统程序坞（退出自动恢复）", isOn: Binding(
                        get: { store.config.autoHideSystemDock },
                        set: { enabled in
                            let res = controller.applyAutoHideSystemDock(enabled)
                            message = res.message
                        }
                    ))
                    Text("开启后在 AI 卡包运行期间自动收起底部系统程序坞（彻底不露后台运行应用图标，视野更干净）；退出 AI 卡包或关闭此开关时自动无损恢复原状。")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            FormField("后台自动退出") {
                VStack(alignment: .leading, spacing: 5) {
                    Toggle("切卡时自动关闭其他后台桌面应用（极致精简程序坞）", isOn: $store.config.autoQuitInactiveDesktop)
                    Text("开启后切到新卡时会自动退出未展示且未独立的桌面应用，让系统程序坞始终保持「AI 卡包 + 当前这 1 个应用」，不堆积多个后台图标（下次点击卡片时按需重新打开）。")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            FormField("当前状态") {
                let bgRunning = controller.backgroundRunningDesktopCount
                VStack(alignment: .leading, spacing: 8) {
                    Text("程序坞待精简固定图标：\(dockPinnedCount) 个 · 已备份：\(dockBackupCount) 个 · 后台仍在运行的托管应用：\(bgRunning) 个")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        if bgRunning > 0 {
                            Button("立即关闭 \(bgRunning) 个后台应用（清出程序坞）") {
                                let closed = controller.sleepBackground()
                                message = closed > 0 ? "已关闭 \(closed) 个后台托管应用，程序坞图标已随之清出。" : "当前没有后台运行中的托管桌面应用。"
                                refreshDockStats()
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(DeckChrome.accent)
                        }
                        if store.config.pruneManagedDockIcons && dockPinnedCount > 0 {
                            Button("同步精简固定图标") {
                                let res = controller.applyDockPruning(true)
                                message = res.message
                                refreshDockStats()
                            }
                        }
                        if dockBackupCount > 0 {
                            Button("恢复原程序坞") {
                                let res = controller.applyDockPruning(false)
                                message = res.message
                                refreshDockStats()
                            }
                        }
                    }
                }
            }
            FormField("系统说明") {
                Text("说明：开启精简后已移出常驻固定图标与最近使用记录；若底部程序坞里仍能看到已接入应用，说明该应用进程仍在后台运行（macOS 系统不允许隐藏第三方正在运行进程的临时程序坞图标）。点击上方「立即关闭后台应用」或开启「切卡时自动关闭其他后台桌面应用」即可真正精简。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        FormBlock("AI 卡包自身图标与菜单栏") {
            FormField("程序坞图标") {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("在系统程序坞保留 AI 卡包图标", isOn: $store.config.showInDock)
                    Text("关闭后 AI 卡包不占用程序坞，仅保留顶部菜单栏与常驻液态玻璃浮岛。")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            FormField("顶部菜单栏") {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("在顶部菜单栏显示常驻托盘图标", isOn: $store.config.showInMenuBar)
                    Text("随时从屏幕右上角菜单栏快速显示/隐藏卡包、切卡、关闭分屏或清理后台。")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder private var groups: some View {
        FormBlock("卡组") {
            ForEach(store.config.groups, id: \.self) { group in
                HStack {
                    Image(systemName: "square.stack").foregroundStyle(.secondary)
                    Text(group)
                    Spacer()
                    Text("\(store.config.cards.filter { $0.group == group }.count)").monospacedDigit().foregroundStyle(.secondary)
                    Button { oldGroup = group; groupText = group; message = "" } label: { Image(systemName: "pencil") }
                        .buttonStyle(.borderless).help("重命名卡组")
                    Button { pendingRemoval = group } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless).help("删除卡组").disabled(group == DeckConfig.ungrouped)
                }
            }
        }
        FormBlock(oldGroup == nil ? "新建卡组" : "重命名卡组") {
            FormField("卡组名称") {
                HStack {
                    TextField("卡组名称", text: $groupText)
                    if oldGroup != nil { Button("取消") { oldGroup = nil; groupText = "" } }
                    Button(oldGroup == nil ? "添加" : "保存") {
                        guard store.renameGroup(oldGroup, to: groupText) else { message = "请填写有效且未使用的卡组名称。"; return }
                        oldGroup = nil; groupText = ""; message = ""
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(DeckChrome.accent)
                    .disabled(groupText.deckTrimmed.isEmpty)
                }
            }
        }
    }

    @ViewBuilder private var shortcuts: some View {
        FormBlock("全局快捷键") {
            FormField("修饰键") {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                    GridRow { modifier("⌃ Control", controlKey); modifier("⌥ Option", optionKey) }
                    GridRow { modifier("⇧ Shift", shiftKey); modifier("⌘ Command", cmdKey) }
                }
            }
            Rectangle().fill(DeckChrome.hairline).frame(height: 0.75)
            FormField("切换卡片") { Text(prefix + "1…9").monospaced() }
            FormField("切回上一张卡") { Text(prefix + "←").monospaced() }
            FormField("弹出或收回") { Text(prefix + "P").monospaced() }
            FormField("打开快切面板") { Text(prefix + "空格").monospaced() }
            FormField("显示或隐藏") { Text(prefix + "H").monospaced() }
            FormField("默认组合") {
                Button("恢复默认快捷键") { store.config.modifierFlags = UInt32(controlKey | optionKey) }
            }
        }
    }

    private var prefix: String {
        [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")].compactMap {
            store.config.modifierFlags & UInt32($0.0) != 0 ? $0.1 : nil
        }.joined()
    }

    private func modifier(_ label: String, _ flag: Int) -> some View {
        let mask = UInt32(flag)
        return Toggle(label, isOn: Binding(get: { store.config.modifierFlags & mask != 0 }, set: { enabled in
            let flags = enabled ? (store.config.modifierFlags | mask) : (store.config.modifierFlags & ~mask)
            if flags != 0 { store.config.modifierFlags = flags }
        }))
        .toggleStyle(.checkbox)
        .disabled(store.config.modifierFlags == mask)
    }
}
