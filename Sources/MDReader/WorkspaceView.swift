import SwiftUI
import AppKit
import MarkdownUI

private struct WorkspaceKey: FocusedValueKey { typealias Value = Workspace }
extension FocusedValues {
    var workspace: Workspace? { get { self[WorkspaceKey.self] } set { self[WorkspaceKey.self] = newValue } }
}
@main struct MDReaderApp: App {
    @NSApplicationDelegateAdaptor(ReaderAppDelegate.self) private var delegate
    var body: some Scene {
        WindowGroup(id: "reader") { WorkspaceView().frame(minWidth: 640, minHeight: 440) }
            .defaultSize(width: 1000, height: 760)
            .commands { ReaderCommands() }
        Settings { ImageCacheSettings() }
    }
}
struct ReaderCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    @FocusedValue(\.workspace) private var workspace
    @ObservedObject private var recent = RecentStore.shared
    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("新建阅读窗口") { openWindow(id: "reader") }.keyboardShortcut("n")
            Button("打开 Markdown…") { workspace?.choose() }.keyboardShortcut("o")
            Button("打开文件夹…") { workspace?.choose(folder: true) }.keyboardShortcut("o", modifiers: [.command, .shift])
            Menu("最近打开") {
                ForEach(recent.files, id: \.self) { path in Button(path) { workspace?.open(URL(fileURLWithPath: path)) } }
                Divider()
                ForEach(recent.folders, id: \.self) { path in Button(path) { workspace?.openFolder(URL(fileURLWithPath: path), restore: true) } }
            }
        }
        CommandGroup(replacing: .saveItem) {
            Button("关闭标签页或窗口") {
                if let workspace, let id = workspace.activeID { workspace.close(id) }
                else { NSApp.keyWindow?.performClose(nil) }
            }.keyboardShortcut("w")
        }
        CommandMenu("阅读") {
            Button("下一个标签") { workspace?.cycle(1) }.keyboardShortcut(.tab, modifiers: .control)
            Button("上一个标签") { workspace?.cycle(-1) }.keyboardShortcut(.tab, modifiers: [.control, .shift])
            Button("刷新文件夹") { workspace?.rescan() }.disabled(workspace?.folder == nil)
        }
    }
}
struct WorkspaceView: View {
    @StateObject private var workspace: Workspace
    init(workspace: Workspace = Workspace()) { _workspace = StateObject(wrappedValue: workspace) }
    @State private var showSidebar = true
    @AppStorage("sidebarWidth") private var width = 260.0
    @State private var startWidth: Double?
    private let timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()
    var body: some View {
        Group {
            if workspace.tabs.isEmpty && workspace.folder == nil { WelcomeView(workspace: workspace) }
            else {
                GeometryReader { geometry in
                    let maximum = min(300.0, max(150, geometry.size.width - 420))
                    HStack(spacing: 0) {
                        if showSidebar {
                            WorkspaceSidebar(workspace: workspace)
                                .frame(width: min(max(width, 150), maximum))
                            Rectangle().fill(Color(nsColor: .separatorColor))
                                .frame(width: 1).frame(width: 9).contentShape(Rectangle())
                                .onHover { if $0 { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
                                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global).onChanged { value in
                                    if startWidth == nil { startWidth = min(max(width, 150), maximum) }
                                    width = min(max((startWidth ?? 260) + value.translation.width, 150), maximum)
                                }.onEnded { _ in startWidth = nil })
                                .accessibilityLabel("调整侧栏宽度")
                                .accessibilityAdjustableAction { width = min(max(width + ($0 == .increment ? 20 : -20), 150), maximum) }
                        }
                        VStack(spacing: 0) {
                            if !workspace.tabs.isEmpty { TabBar(workspace: workspace); Divider() }
                            ZStack {
                                ForEach(workspace.tabs) { tab in
                                    DocumentPage(tab: tab, workspace: workspace, active: tab.id == workspace.activeID)
                                        .opacity(tab.id == workspace.activeID ? 1 : 0)
                                        .allowsHitTesting(tab.id == workspace.activeID)
                                        .accessibilityHidden(tab.id != workspace.activeID)
                                }
                                if workspace.tabs.isEmpty { ContentUnavailableView("选择文档", systemImage: "doc.text", description: Text("从左侧文件列表选择 Markdown 文档")) }
                            }
                        }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .navigationTitle(workspace.active?.url.lastPathComponent ?? workspace.folder?.lastPathComponent ?? "MD Reader")
        .focusedSceneValue(\.workspace, workspace)
        .background(WindowShortcuts(workspace: workspace))
        .toolbar {
            Button { workspace.choose() } label: { Label("打开文档", systemImage: "doc.badge.plus") }
            Button { workspace.choose(folder: true) } label: { Label("打开文件夹", systemImage: "folder") }
            Button { showSidebar.toggle() } label: { Label("侧栏", systemImage: "sidebar.left") }
        }
        .onChange(of: workspace.folder) { showSidebar = true }
        .onOpenURL { workspace.receive($0) }
        .dropDestination(for: URL.self) { urls, _ in
            var handled = false
            for url in urls { handled = workspace.receive(url) || handled }
            return handled
        }
        .onReceive(timer) { _ in workspace.active?.refresh() }
        .onDisappear { workspace.shutdown() }
    }
}
private struct WelcomeView: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var recent = RecentStore.shared
    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                Image(systemName: "doc.richtext").font(.system(size: 48)).foregroundStyle(.secondary)
                Text("MD Reader").font(.largeTitle.bold())
                Text("安静阅读你的 Markdown 文档").foregroundStyle(.secondary)
                HStack {
                    Button("打开文档…") { workspace.choose() }.buttonStyle(.borderedProminent)
                    Button("打开文件夹…") { workspace.choose(folder: true) }
                }
                Text("支持拖入文件或文件夹").font(.caption).foregroundStyle(.secondary)
                history("最近文件", paths: recent.files, folder: false)
                history("最近文件夹", paths: recent.folders, folder: true)
            }.padding(30).frame(maxWidth: .infinity)
        }.defaultScrollAnchor(.center)
    }
    @ViewBuilder private func history(_ title: String, paths: [String], folder: Bool) -> some View {
        if !paths.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(title).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if paths.count > 3 {
                        Menu("查看全部") { ForEach(paths, id: \.self) { path in Button(path) { open(path, folder: folder) } } }.fixedSize()
                    }
                }
                ForEach(Array(paths.prefix(3)), id: \.self) { path in
                    Button { open(path, folder: folder) } label: {
                        HStack {
                            Image(systemName: folder ? "folder" : "doc.text").foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(URL(fileURLWithPath: path).lastPathComponent).font(.callout)
                                Text(path).font(.caption).foregroundStyle(.secondary)
                            }.lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                        }.padding(10).background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                    }.buttonStyle(.plain).help(path)
                }
            }.frame(maxWidth: 400)
        }
    }
    private func open(_ path: String, folder: Bool) {
        let url = URL(fileURLWithPath: path)
        if folder { workspace.openFolder(url, restore: true) } else { workspace.open(url) }
    }
}
struct TabBar: View {
    @ObservedObject var workspace: Workspace
    var body: some View {
        NativeTabStrip(workspace: workspace).frame(height: 48)
    }
}
private struct NativeTabStrip: NSViewRepresentable {
    @ObservedObject var workspace: Workspace
    func makeNSView(context: Context) -> NativeTabStripView { NativeTabStripView() }
    func updateNSView(_ view: NativeTabStripView, context: Context) { view.update(workspace) }
}
final class NativeTabStripView: NSView {
    private let scroll = NSScrollView()
    private let strip = NSView()
    private var signature = ""
    private weak var workspace: Workspace?
    override init(frame: NSRect) {
        super.init(frame: frame)
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.borderType = .noBorder
        scroll.documentView = strip
        addSubview(scroll)
    }
    convenience init() { self.init(frame: NSRect(x: 0, y: 0, width: 600, height: 48)) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func layout() {
        super.layout()
        scroll.frame = bounds
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        signature = ""
        if let workspace { update(workspace) }
    }
    func update(_ workspace: Workspace) {
        self.workspace = workspace
        let next = workspace.tabs.map(\.id).joined(separator: "\n") + "|" + (workspace.activeID ?? "")
        guard signature != next else { return }
        signature = next
        strip.subviews.forEach { $0.removeFromSuperview() }
        strip.frame = NSRect(x: 0, y: 0, width: max(1, workspace.tabs.count * 194 + 8), height: 48)
        for (index, tab) in workspace.tabs.enumerated() {
            let item = NSView(frame: NSRect(x: index * 194 + 6, y: 6, width: 190, height: 36))
            item.wantsLayer = true
            item.layer?.cornerRadius = 6
            let selected = tab.id == workspace.activeID
            item.layer?.backgroundColor = (selected ? NSColor.controlAccentColor.withAlphaComponent(0.14) : NSColor.secondaryLabelColor.withAlphaComponent(0.04)).cgColor
            let select = TabSelectNativeButton(frame: NSRect(x: 8, y: 0, width: 146, height: 36))
            select.title = tab.url.lastPathComponent
            select.font = .systemFont(ofSize: 12)
            select.alignment = .left
            select.lineBreakMode = .byTruncatingMiddle
            select.isBordered = false
            select.toolTip = tab.url.path
            select.selectAction = { [weak workspace, weak self] in
                guard let workspace else { return }
                workspace.activate(tab.id)
                self?.update(workspace)
            }
            item.addSubview(select)
            let close = CloseTabNativeButton()
            close.frame = NSRect(x: 158, y: 6, width: 24, height: 24)
            close.toolTip = "关闭 " + tab.url.lastPathComponent
            close.setAccessibilityLabel(close.toolTip)
            close.closeAction = { [weak workspace, weak self] in
                guard let workspace else { return }
                workspace.close(tab.id)
                self?.update(workspace)
            }
            item.addSubview(close)
            strip.addSubview(item)
            if selected {
                DispatchQueue.main.async { [weak self, weak item] in
                    guard let self, let item, item.superview === self.strip else { return }
                    self.strip.scrollToVisible(item.frame)
                }
            }
        }
    }
}
private final class TabSelectNativeButton: NSButton {
    var selectAction: (() -> Void)?
    override init(frame: NSRect) {
        super.init(frame: frame)
        target = self; action = #selector(selectTab)
        setButtonType(.momentaryPushIn)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    @objc private func selectTab() { selectAction?() }
}
private struct WorkspaceSidebar: View {
    @ObservedObject var workspace: Workspace
    var body: some View {
        VStack(spacing: 8) {
            Picker("侧栏", selection: $workspace.sidebarMode) {
                Text("文件").tag(0); Text("目录").tag(1)
            }.pickerStyle(.segmented).labelsHidden().padding([.horizontal, .top], 10)
            if workspace.sidebarMode == 0 {
                if let folder = workspace.folder {
                    HStack {
                        Text(folder.lastPathComponent).font(.caption.bold()).lineLimit(1).help(folder.path)
                        Spacer()
                        Button { workspace.rescan() } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.plain).help("刷新文件夹")
                    }.padding(.horizontal, 12)
                    TextField("筛选文件名", text: $workspace.query).textFieldStyle(.roundedBorder).padding(.horizontal, 10)
                    if workspace.scanning { ProgressView().controlSize(.small) }
                    if let error = workspace.folderError { Text(error).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 10) }
                    let nodes = workspace.nodes.compactMap { $0.filtered(workspace.query) }
                    if nodes.isEmpty && !workspace.scanning {
                        Text(workspace.query.isEmpty ? "没有 Markdown 文档" : "没有匹配的文档").font(.callout).foregroundStyle(.secondary).padding()
                        Spacer()
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 2) {
                                ForEach(nodes) { node in FileTreeRow(node: node, workspace: workspace) }
                            }.padding(.horizontal, 8)
                        }
                    }
                } else {
                    Button("打开文件夹…") { workspace.choose(folder: true) }.padding()
                    Spacer()
                }
            } else {
                if let tab = workspace.active { TabOutline(tab: tab) }
                else { Text("尚未选择文档").foregroundStyle(.secondary).font(.callout).padding(); Spacer() }
            }
        }.frame(maxHeight: .infinity).background(Color(nsColor: .controlBackgroundColor))
    }
}
private struct FileTreeRow: View {
    let node: FileNode
    @ObservedObject var workspace: Workspace
    @State private var expanded = false
    var body: some View {
        if let children = node.children {
            DisclosureGroup(isExpanded: Binding(get: { expanded || !workspace.query.isEmpty }, set: { expanded = $0 })) {
                ForEach(children) { child in FileTreeRow(node: child, workspace: workspace) }
            } label: {
                Label(node.url.lastPathComponent, systemImage: "folder").lineLimit(1).font(.system(size: 12)).help(node.url.path)
            }.padding(.vertical, 3)
        } else {
            Button { workspace.open(node.url) } label: {
                Label(node.url.lastPathComponent, systemImage: "doc.text")
                    .font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 7).padding(.horizontal, 5)
                    .background(workspace.activeID == node.id ? Color.accentColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).help(node.url.path)
        }
    }
}
private struct TabOutline: View {
    @ObservedObject var tab: DocumentTab
    var body: some View {
        OutlineSidebar(headings: tab.content?.headings ?? []) { title in
            tab.targetHeading = title.components(separatedBy: CharacterSet.alphanumerics.inverted).map { $0.lowercased() }.joined(separator: "-")
        }.id(tab.id)
    }
}
private struct DocumentPage: View {
    @ObservedObject var tab: DocumentTab
    @ObservedObject var workspace: Workspace
    let active: Bool
    @AppStorage("fontSize") private var fontSize = 17.0
    var body: some View {
        VStack(spacing: 0) {
            if let error = tab.error {
                HStack {
                    Label(error, systemImage: "exclamationmark.triangle").font(.caption)
                    Spacer()
                    Button("重试") { tab.refresh(force: true) }
                }.padding(10).background(Color.orange.opacity(0.1))
            }
            if let content = tab.content {
                ScrollViewReader { proxy in
                    ScrollView {
                        Markdown(content.text, baseURL: tab.url.deletingLastPathComponent())
                            .markdownTheme(.reader)
                            .markdownImageProvider(ReaderImageProvider())
                            .markdownInlineImageProvider(ReaderInlineImageProvider())
                            .markdownBlockStyle(\.image) { configuration in
                                VStack(alignment: .leading, spacing: 6) {
                                    configuration.label
                                    let caption = configuration.content.renderPlainText().trimmingCharacters(in: .whitespacesAndNewlines)
                                    if !caption.isEmpty { Text(caption).font(.caption).foregroundStyle(.secondary) }
                                }
                            }
                            .markdownBlockStyle(\.codeBlock) { configuration in
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack {
                                        Text(configuration.language ?? "代码").font(.caption).foregroundStyle(.secondary)
                                        Spacer()
                                        Button("复制") {
                                            NSPasteboard.general.clearContents()
                                            NSPasteboard.general.setString(configuration.content, forType: .string)
                                        }.buttonStyle(.borderless)
                                    }
                                    ScrollView(.horizontal) { configuration.label.markdownTextStyle { FontFamilyVariant(.monospaced) } }
                                }.padding(12).background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                            }
                            .textSelection(.enabled)
                            .markdownTextStyle { FontSize(fontSize) }
                            .frame(maxWidth: 820, alignment: .leading).padding(40).frame(maxWidth: .infinity)
                            .background(ScrollPositionBridge(tab: tab, active: active))
                    }
                    .task {
                        if let anchor = tab.targetHeading {
                            try? await Task.sleep(for: .milliseconds(150))
                            proxy.scrollTo(anchor, anchor: .top)
                            tab.targetHeading = nil
                        }
                    }
                    .onChange(of: tab.targetHeading) { _, anchor in
                        if let anchor { withAnimation { proxy.scrollTo(anchor, anchor: .top) }; tab.targetHeading = nil }
                    }
                    .environment(\.openURL, OpenURLAction { url in
                        if let fragment = url.fragment, url.isFileURL, (url.path == tab.url.path || url.path == tab.url.deletingLastPathComponent().path) {
                            withAnimation { proxy.scrollTo(fragment, anchor: .top) }; return .handled
                        }
                        if url.isFileURL, isMarkdown(url) {
                            workspace.open(URL(fileURLWithPath: url.path))
                            if let fragment = url.fragment { workspace.active?.targetHeading = fragment }
                            return .handled
                        }
                        return .systemAction
                    })
                }
            } else if tab.loading { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            else { ContentUnavailableView("无法读取文档", systemImage: "doc.badge.ellipsis") }
        }
    }
}

// Keep each tab's native scroll position while hidden tabs stay mounted.
private struct ScrollPositionBridge: NSViewRepresentable {
    let tab: DocumentTab
    let active: Bool
    func makeNSView(context: Context) -> PositionView { PositionView() }
    func updateNSView(_ view: PositionView, context: Context) {
        view.tab = tab
        let becameActive = active && !view.active
        view.active = active
        if becameActive { DispatchQueue.main.async { view.restore() } }
    }
    final class PositionView: NSView {
        weak var tab: DocumentTab?
        var active = false
        nonisolated(unsafe) private var observer: NSObjectProtocol?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let observer { NotificationCenter.default.removeObserver(observer); self.observer = nil }
            guard window != nil else { return }
            DispatchQueue.main.async { [weak self] in self?.attach() }
        }
        private func attach() {
            guard let clip = enclosingScrollView?.contentView else { return }
            clip.postsBoundsChangedNotifications = true
            observer = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.active else { return }
                    self.tab?.scrollY = clip.bounds.origin.y
                }
            }
            restore()
        }
        func restore() {
            guard active, let tab, let scroll = enclosingScrollView else { return }
            scroll.contentView.scroll(to: NSPoint(x: 0, y: tab.scrollY))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }
    }
}

// Intercept these keys before the system's Close Window menu command.
struct WindowShortcuts: NSViewRepresentable {
    let workspace: Workspace
    func makeNSView(context: Context) -> ShortcutView { ShortcutView(workspace: workspace) }
    func updateNSView(_ view: ShortcutView, context: Context) { view.workspace = workspace }
    static func dismantleNSView(_ view: ShortcutView, coordinator: ()) { view.removeMonitor() }
    final class ShortcutView: NSView {
        var workspace: Workspace
        nonisolated(unsafe) private var monitor: Any?
        init(workspace: Workspace) {
            self.workspace = workspace
            super.init(frame: .zero)
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let handled = MainActor.assumeIsolated {
                    guard let self, let window = self.window, window == NSApp.keyWindow else { return false }
                    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
                    if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "w", let id = self.workspace.activeID {
                        self.workspace.close(id); return true
                    }
                    if event.keyCode == 48, flags == .control || flags == [.control, .shift] {
                        self.workspace.cycle(flags.contains(.shift) ? -1 : 1); return true
                    }
                    return false
                }
                return handled ? nil : event
            }
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { ReaderWindowPolicy.configure(window) }
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        func removeMonitor() { if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil } }
        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}

final class CloseTabNativeButton: NSButton {
    var closeAction: (() -> Void)?
    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 24, height: 24))
        image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "关闭标签")
        imagePosition = .imageOnly
        imageScaling = .scaleProportionallyDown
        bezelStyle = .inline
        isBordered = false
        setButtonType(.momentaryPushIn)
        target = self
        action = #selector(closeTab)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        // Close on press: do not enter NSButton's modal tracking loop inside a scroll view.
        let action = closeAction
        DispatchQueue.main.async { action?() }
    }
    override func mouseUp(with event: NSEvent) { }
    @objc private func closeTab() { closeAction?() }
}
