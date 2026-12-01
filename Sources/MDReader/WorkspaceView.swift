import SwiftUI
import AppKit
import MarkdownUI

private struct WorkspaceKey: FocusedValueKey { typealias Value = Workspace }
extension FocusedValues {
    var workspace: Workspace? { get { self[WorkspaceKey.self] } set { self[WorkspaceKey.self] = newValue } }
}
func headingAnchor(_ title: String) -> String {
    title.components(separatedBy: CharacterSet.alphanumerics.inverted).map { $0.lowercased() }.joined(separator: "-")
}

@main struct MDReaderApp: App {
    @NSApplicationDelegateAdaptor(ReaderAppDelegate.self) private var delegate
    var body: some Scene {
        WindowGroup(id: "reader") { WorkspaceView().frame(minWidth: 640, minHeight: 440) }
            .defaultSize(width: 1000, height: 760)
            .windowStyle(.hiddenTitleBar)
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
            Button("关闭窗口") { NSApp.keyWindow?.performClose(nil) }.keyboardShortcut("w")
        }
        CommandMenu("阅读") {
            Button("后退") { workspace?.goBack() }.keyboardShortcut("[", modifiers: .command).disabled(workspace?.canGoBack != true)
            Button("前进") { workspace?.goForward() }.keyboardShortcut("]", modifiers: .command).disabled(workspace?.canGoForward != true)
            Button("刷新文档") { workspace?.document?.refresh(force: true) }.keyboardShortcut("r", modifiers: .command).disabled(workspace?.document == nil)
            Button("刷新文件夹") { workspace?.rescan() }.disabled(workspace?.folder == nil)
        }
    }
}
struct WorkspaceView: View {
    @StateObject private var workspace: Workspace
    init(workspace: Workspace = Workspace()) { _workspace = StateObject(wrappedValue: workspace) }
    @State private var showSidebar = true
    @State private var showFilter = false
    @AppStorage("appearanceMode") private var appearanceMode = 0
    @AppStorage("sidebarWidth") private var width = 280.0
    @StateObject private var scrollActivity = ScrollActivity()
    @State private var startWidth: Double?
    private let timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()
    var body: some View {
        Group {
            if workspace.document == nil && workspace.folder == nil { WelcomeView(workspace: workspace) }
            else {
                GeometryReader { geometry in
                    let maximum = min(340.0, max(150, geometry.size.width - 420))
                    let sidebarWidth = min(max(width, 150), maximum)
                    VStack(spacing: 0) {
                        ReaderTopBar(workspace: workspace, showSidebar: $showSidebar, showFilter: $showFilter, sidebarWidth: showSidebar ? sidebarWidth : 0)
                        HStack(spacing: 0) {
                            if showSidebar {
                                WorkspaceSidebar(workspace: workspace, showFilter: $showFilter)
                                    .frame(width: sidebarWidth)
                                Rectangle().fill(Color(nsColor: .separatorColor))
                                    .frame(width: 1).frame(width: 9).contentShape(Rectangle())
                                    .onHover { if $0 { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
                                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global).onChanged { value in
                                        if startWidth == nil { startWidth = min(max(width, 150), maximum) }
                                        width = min(max((startWidth ?? 280) + value.translation.width, 150), maximum)
                                    }.onEnded { _ in startWidth = nil })
                                    .accessibilityLabel("调整侧栏宽度")
                                    .accessibilityAdjustableAction { width = min(max(width + ($0 == .increment ? 20 : -20), 150), maximum) }
                            }
                            contentPane
                        }
                        Divider()
                        bottomBar(sidebarWidth: sidebarWidth)
                    }
                }
            }
        }
        .ignoresSafeArea(edges: .top)
        .background(Color(nsColor: .textBackgroundColor))
        .preferredColorScheme(appearanceMode == 1 ? .light : appearanceMode == 2 ? .dark : nil)
        .navigationTitle(workspace.document?.url.lastPathComponent ?? workspace.folder?.lastPathComponent ?? "MD Reader")
        .focusedSceneValue(\.workspace, workspace)
        .background(WindowPolicyApplier())
        .onChange(of: workspace.folder) { showSidebar = true }
        .onOpenURL { workspace.receive($0) }
        .dropDestination(for: URL.self) { urls, _ in
            var handled = false
            for url in urls { handled = workspace.receive(url) || handled }
            return handled
        }
        .onReceive(timer) { _ in workspace.document?.refresh() }
        .onDisappear { workspace.shutdown() }
    }
    private var contentPane: some View {
        ZStack(alignment: .topTrailing) {
            if let document = workspace.document {
                DocumentPage(document: document, workspace: workspace, activity: scrollActivity)
                    .id(document.id)
                OutlineScrubberPanel(document: document, activity: scrollActivity)
            } else {
                ContentUnavailableView("选择文档", systemImage: "doc.text", description: Text("从左侧文件列表选择 Markdown 文档"))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
    }
    private func bottomBar(sidebarWidth: CGFloat) -> some View {
        HStack(spacing: 0) {
            if showSidebar {
                SidebarFooter(workspace: workspace)
                    .frame(width: sidebarWidth)
                Color.clear.frame(width: 9)
            }
            if let document = workspace.document {
                DocumentStatusBar(document: document)
            } else {
                Spacer()
            }
        }
        .frame(height: 26)
        .background {
            ZStack(alignment: .leading) {
                Color(nsColor: .textBackgroundColor)
                if showSidebar {
                    Color(nsColor: .controlBackgroundColor)
                        .frame(width: sidebarWidth)
                        .frame(maxHeight: .infinity)
                }
            }
        }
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
            }.padding(30).padding(.top, 24).frame(maxWidth: .infinity)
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

// MARK: - 顶栏（前进/后退 + 面包屑 + 操作）

private struct ReaderTopBar: View {
    @ObservedObject var workspace: Workspace
    @Binding var showSidebar: Bool
    @Binding var showFilter: Bool
    let sidebarWidth: CGFloat
    @AppStorage("fontSize") private var fontSize = 17.0
    @AppStorage("appearanceMode") private var appearanceMode = 0
    var body: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: 78)
            if sidebarWidth > 0 {
                HStack(spacing: 2) {
                    Spacer(minLength: 0)
                    BarIconButton(systemName: "magnifyingglass", help: showFilter ? "隐藏筛选" : "筛选文件名") {
                        withAnimation(.easeInOut(duration: 0.15)) { showFilter.toggle() }
                    }
                    BarIconButton(systemName: showSidebar ? "sidebar.left" : "sidebar.right", help: "切换侧栏") { showSidebar.toggle() }
                }
                .frame(width: max(0, sidebarWidth - 78))
            } else {
                BarIconButton(systemName: "sidebar.right", help: "切换侧栏") { showSidebar.toggle() }
                    .padding(.leading, 6)
            }
            navControls
            Spacer(minLength: 12)
            actionControls.padding(.trailing, 12)
        }
        .frame(height: 34)
        .background {
            ZStack(alignment: .topLeading) {
                Color(nsColor: .textBackgroundColor)
                if sidebarWidth > 0 {
                    Color(nsColor: .controlBackgroundColor)
                        .frame(width: sidebarWidth)
                        .frame(maxHeight: .infinity)
                }
            }
        }
        .background(WindowDragArea())
    }
    private var navControls: some View {
        HStack(spacing: 8) {
            HStack(spacing: 0) {
                BarIconButton(systemName: "chevron.left", help: "后退", enabled: workspace.canGoBack) { workspace.goBack() }
                BarIconButton(systemName: "chevron.right", help: "前进", enabled: workspace.canGoForward) { workspace.goForward() }
            }
            breadcrumb
        }
        .padding(.leading, 12)
    }
    private var breadcrumb: some View {
        HStack(spacing: 5) {
            Menu {
                ForEach(recentFolders, id: \.self) { path in
                    Button(URL(fileURLWithPath: path).lastPathComponent) { workspace.openFolder(URL(fileURLWithPath: path), restore: true) }
                }
                Divider()
                Button("打开文件夹…") { workspace.choose(folder: true) }
                if let folder = workspace.folder {
                    Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
                }
            } label: {
                HStack(spacing: 3) {
                    Text(folderName).font(.system(size: 13))
                    Image(systemName: "chevron.down").font(.system(size: 8)).foregroundStyle(.tertiary)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 5).padding(.vertical, 3)
                .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(workspace.folder?.path ?? folderName)
            Image(systemName: "chevron.right").font(.system(size: 9)).foregroundStyle(.tertiary)
            if let document = workspace.document {
                Text(document.url.lastPathComponent)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1).truncationMode(.middle)
            }
        }
    }
    private var folderName: String {
        workspace.folder?.lastPathComponent ?? workspace.document?.url.deletingLastPathComponent().lastPathComponent ?? "MD Reader"
    }
    private var recentFolders: [String] { RecentStore.shared.folders }
    private var actionControls: some View {
        HStack(spacing: 2) {
            Menu {
                Picker("外观", selection: $appearanceMode) {
                    Text("跟随系统").tag(0)
                    Text("浅色").tag(1)
                    Text("深色").tag(2)
                }
            } label: {
                Image(systemName: "paintpalette")
                    .font(.system(size: 12))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("外观")
            Menu {
                Menu("字号") {
                    ForEach([12, 14, 15, 16, 17, 18, 20, 22, 24], id: \.self) { size in
                        Button("\(size) pt") { fontSize = Double(size) }
                    }
                }
                Button("刷新文档") { workspace.document?.refresh(force: true) }.disabled(workspace.document == nil)
                Divider()
                Button("打开 Markdown…") { workspace.choose() }
                Button("打开文件夹…") { workspace.choose(folder: true) }
                if let document = workspace.document {
                    Divider()
                    Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([document.url]) }
                    Button("复制文件路径") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(document.url.path, forType: .string)
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("更多")
        }
    }
}
private struct BarIconButton: View {
    let systemName: String
    let help: String
    var enabled: Bool = true
    let action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(enabled ? Color.primary : Color.secondary.opacity(0.4))
                .frame(width: 24, height: 24)
                .background(hovering && enabled ? Color.secondary.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(help)
        .onHover { hovering = $0 }
    }
}

// MARK: - 侧栏（最近 / 文件树 / 文档目录）

private struct WorkspaceSidebar: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var recent = RecentStore.shared
    @Binding var showFilter: Bool
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                HStack(spacing: 2) {
                    toggleSegment("doc.text", mode: 0, help: "文件")
                    toggleSegment("list.bullet.indent", mode: 1, help: "目录")
                }
                .padding(2)
                .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                Spacer()
                Button { workspace.choose(folder: true) } label: {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.white)
                        .frame(width: 30, height: 24)
                        .background(Color.accentPurple, in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .help("打开文件夹")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            if showFilter, workspace.folder != nil {
                TextField("筛选文件名", text: $workspace.query)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
                    .padding(.horizontal, 10)
                    .padding(.bottom, 6)
            }
            if workspace.sidebarMode == 0 {
                fileTree
            } else if let document = workspace.document {
                DocumentOutlinePanel(document: document)
            } else {
                Text("尚未选择文档").foregroundStyle(.secondary).font(.callout).padding()
                Spacer()
            }
        }
        .frame(maxHeight: .infinity)
        .background(Color(nsColor: .controlBackgroundColor))
    }
    private func toggleSegment(_ systemName: String, mode: Int, help: String) -> some View {
        let selected = workspace.sidebarMode == mode
        return Button {
            withAnimation(.easeInOut(duration: 0.12)) { workspace.sidebarMode = mode }
        } label: {
            Image(systemName: systemName)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(selected ? Color.white : Color.secondary)
                .frame(width: 30, height: 24)
                .background(selected ? Color.accentPurple : .clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }
    private var recentDocuments: [(url: URL, modified: Date?)] {
        recent.files.prefix(3).map { path in
            let url = URL(fileURLWithPath: path)
            return (url, try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        }
    }
    @ViewBuilder private var fileTree: some View {
        if workspace.folder != nil {
            if workspace.scanning { ProgressView().controlSize(.small).padding(8) }
            if let error = workspace.folderError {
                Text(error).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12).padding(.top, 6)
            }
            let nodes = workspace.nodes.compactMap { $0.filtered(workspace.query) }
            if nodes.isEmpty && !workspace.scanning {
                Text(workspace.query.isEmpty ? "没有 Markdown 文档" : "没有匹配的文档")
                    .font(.callout).foregroundStyle(.secondary).padding()
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        let recents = recentDocuments
                        if !recents.isEmpty && workspace.query.isEmpty {
                            sectionHeader("最近")
                            ForEach(recents, id: \.url.path) { item in
                                recentRow(item.url, modified: item.modified)
                            }
                        }
                        sectionHeader(workspace.folder?.lastPathComponent ?? "文件")
                        ForEach(nodes) { node in FileTreeRow(node: node, workspace: workspace) }
                    }.padding(.horizontal, 8).padding(.vertical, 6)
                }
            }
        } else {
            Button("打开文件夹…") { workspace.choose(folder: true) }.padding()
            Spacer()
        }
    }
    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.leading, 6)
            .padding(.top, 4)
            .padding(.bottom, 2)
    }
    private func recentRow(_ url: URL, modified: Date?) -> some View {
        Button { workspace.open(url) } label: {
            HStack(spacing: 5) {
                Image(systemName: "doc.text")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.secondary)
                Text(url.lastPathComponent)
                    .font(.system(size: 12.5))
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 6)
                if let modified {
                    Text(ReaderFormat.relativeTime(modified))
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4).padding(.horizontal, 6)
            .background(workspace.document?.id == url.path ? Color.accentPurple.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(url.path)
    }
}
// Belt-and-braces for `.scrollIndicators(.hidden)`: kill the AppKit scrollers outright.
private struct ScrollerDisabler: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            guard let scroll = nsView.enclosingScrollView else { return }
            scroll.hasVerticalScroller = false
            scroll.hasHorizontalScroller = false
        }
    }
}

// Bottom-left strip of the full-width status bar: workspace folder switcher.
private struct SidebarFooter: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var recent = RecentStore.shared
    var body: some View {
        HStack(spacing: 4) {
            Menu {
                ForEach(recent.folders, id: \.self) { path in
                    Button(URL(fileURLWithPath: path).lastPathComponent) { workspace.openFolder(URL(fileURLWithPath: path), restore: true) }
                }
                Divider()
                Button("打开文件夹…") { workspace.choose(folder: true) }
                if let folder = workspace.folder {
                    Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(workspace.folder?.lastPathComponent ?? workspace.document?.url.deletingLastPathComponent().lastPathComponent ?? "未打开文件夹")
                        .font(.system(size: 11))
                        .lineLimit(1).truncationMode(.middle)
                    Image(systemName: "chevrons.up.down").font(.system(size: 8)).foregroundStyle(.secondary)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 5).padding(.vertical, 3)
                .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            Spacer()
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                HStack(spacing: 5) {
                    Image(systemName: "folder")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.secondary)
                    Text(node.url.lastPathComponent)
                        .font(.system(size: 12.5))
                        .lineLimit(1)
                }.help(node.url.path)
            }
            .padding(.vertical, 2)
        } else {
            Button { workspace.open(node.url) } label: {
                HStack(spacing: 5) {
                    Image(systemName: "doc.text")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.secondary)
                    Text(node.url.lastPathComponent)
                        .font(.system(size: 12.5))
                        .lineLimit(1).truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4).padding(.horizontal, 6)
                .background(workspace.document?.id == node.id ? Color.accentPurple.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(node.url.path)
        }
    }
}

// MARK: - 文档正文

private struct DocumentPage: View {
    @ObservedObject var document: OpenDocument
    @ObservedObject var workspace: Workspace
    let activity: ScrollActivity
    @AppStorage("fontSize") private var fontSize = 17.0
    var body: some View {
        VStack(spacing: 0) {
            if let error = document.error {
                HStack {
                    Label(error, systemImage: "exclamationmark.triangle").font(.caption)
                    Spacer()
                    Button("重试") { document.refresh(force: true) }
                }.padding(10).background(Color.orange.opacity(0.1))
            }
            if let content = document.content {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            DocumentHeader(content: content)
                            Markdown(content.text, baseURL: document.url.deletingLastPathComponent())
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
                        }
                        .frame(maxWidth: 700, alignment: .leading)
                        .padding(.horizontal, 44)
                        .padding(.bottom, 48)
                        .frame(maxWidth: .infinity)
                        .background(ScrollPositionBridge(document: document, activity: activity))
                    }
                    .scrollIndicators(.hidden)
                    .task {
                        if let anchor = document.targetHeading {
                            try? await Task.sleep(for: .milliseconds(150))
                            proxy.scrollTo(anchor, anchor: .top)
                            document.targetHeading = nil
                        }
                    }
                    .onChange(of: document.targetHeading) { _, anchor in
                        if let anchor { withAnimation { proxy.scrollTo(anchor, anchor: .top) }; document.targetHeading = nil }
                    }
                    .environment(\.openURL, OpenURLAction { url in
                        if let fragment = url.fragment, url.isFileURL, (url.path == document.url.path || url.path == document.url.deletingLastPathComponent().path) {
                            withAnimation { proxy.scrollTo(fragment, anchor: .top) }; return .handled
                        }
                        if url.isFileURL, isMarkdown(url) {
                            workspace.open(URL(fileURLWithPath: url.path))
                            if let fragment = url.fragment { workspace.document?.targetHeading = fragment }
                            return .handled
                        }
                        return .systemAction
                    })
                }
            } else if document.loading { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            else { ContentUnavailableView("无法读取文档", systemImage: "doc.badge.ellipsis") }
        }
    }
}
private struct DocumentHeader: View {
    let content: DocumentContent
    var body: some View {
        if let modified = content.modified {
            Text(ReaderFormat.date(modified))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.top, 18)
                .padding(.bottom, 4)
        }
    }
}

// Bottom status strip echoing the reference's "字 2051" bar.
private struct DocumentStatusBar: View {
    @ObservedObject var document: OpenDocument
    @State private var showInfo = false
    var body: some View {
        HStack(spacing: 12) {
            Spacer()
            if let content = document.content {
                Text(verbatim: "字 \(ReaderFormat.wordCount(content.text))")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Image(systemName: "calendar")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .help(document.content?.modified.map(ReaderFormat.date) ?? "修改时间未知")
            Button { showInfo.toggle() } label: {
                Image(systemName: "info.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("文件信息")
            .popover(isPresented: $showInfo, arrowEdge: .top) { infoPanel }
        }
        .padding(.horizontal, 14)
        .frame(height: 26)
    }
    private var infoPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("文件信息").font(.system(size: 12, weight: .semibold))
            infoRow("路径", document.url.path)
            infoRow("大小", ReaderFormat.fileSize(document.url))
            infoRow("修改", document.content?.modified.map(ReaderFormat.date) ?? "—")
            infoRow("字数", document.content.map { String(ReaderFormat.wordCount($0.text)) } ?? "—")
        }
        .padding(14)
        .frame(maxWidth: 420, alignment: .leading)
    }
    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label).font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 32, alignment: .leading)
            Text(value).font(.system(size: 11)).textSelection(.enabled)
        }
    }
}

enum ReaderFormat {
    static func date(_ date: Date) -> String { dateFormatter.string(from: date) }
    static func fileSize(_ url: URL) -> String {
        let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }
    static func relativeTime(_ date: Date) -> String {
        let seconds = max(0, Date().timeIntervalSince(date))
        if seconds < 60 { return "now" }
        if seconds < 3600 { return "\(Int(seconds / 60))m" }
        if seconds < 86_400 { return "\(Int(seconds / 3600))h" }
        return "\(Int(seconds / 86_400))d"
    }
    static func wordCount(_ text: String) -> Int {
        text.filter { !$0.isWhitespace && !$0.isNewline }.count
    }
    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy年M月d日 HH:mm"
        return formatter
    }()
}

// Subscribes to the document so the outline refreshes when content finishes loading.
private struct DocumentOutlinePanel: View {
    @ObservedObject var document: OpenDocument
    var body: some View {
        OutlineSidebar(headings: document.content?.headings ?? []) { title in
            document.targetHeading = headingAnchor(title)
        }.id(document.id)
    }
}

// Fades the outline scrubber in while the reader scrolls, and back out at rest.
@MainActor final class ScrollActivity: ObservableObject {
    @Published var isScrolling = false
    private var generation = 0
    func pulse() {
        if !isScrolling { isScrolling = true }
        generation += 1
        let token = generation
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1_100))
            if token == generation { isScrolling = false }
        }
    }
}

private struct OutlineScrubberPanel: View {
    @ObservedObject var document: OpenDocument
    @ObservedObject var activity: ScrollActivity
    @State private var hovering = false
    var body: some View {
        let visible = hovering || activity.isScrolling
        ZStack(alignment: .topTrailing) {
            Color.clear
                .frame(width: 32)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
            if visible, let headings = document.content?.headings, !headings.isEmpty {
                OutlineScrubber(headings: headings) { title in
                    document.targetHeading = headingAnchor(title)
                }
                .padding(.top, 16)
                .padding(.trailing, 6)
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: visible)
    }
}

// MARK: - 右缘大纲刻度

private struct OutlineScrubber: View {
    let headings: [OutlineHeading]
    let navigate: (String) -> Void
    @State private var collapsed = false
    @State private var hovered: Int?
    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            Button { withAnimation(.easeInOut(duration: 0.15)) { collapsed.toggle() } } label: {
                Image(systemName: collapsed ? "plus" : "minus")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
                    .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 4))
            }
            .buttonStyle(.plain)
            .help(collapsed ? "展开大纲" : "收起大纲")
            if !collapsed {
                ScrollView {
                    VStack(alignment: .trailing, spacing: 3) {
                        ForEach(headings) { heading in
                            Button { navigate(heading.title) } label: {
                                Capsule()
                                    .fill(hovered == heading.id ? Color.accentPurple : Color.secondary.opacity(0.4))
                                    .frame(width: dashWidth(heading), height: 3)
                                    .frame(minHeight: 12)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(heading.title)
                            .onHover { hovered = $0 ? heading.id : nil }
                        }
                    }.padding(.vertical, 2)
                }
                .scrollIndicators(.hidden)
                .background(ScrollerDisabler())
                .frame(maxHeight: 420)
            }
        }
        .padding(6)
    }
    private func dashWidth(_ heading: OutlineHeading) -> CGFloat {
        min(34, 11 + CGFloat(min(heading.title.count, 24)))
    }
}

// Keep each document's native scroll position across navigation.
private struct ScrollPositionBridge: NSViewRepresentable {
    let document: OpenDocument
    let activity: ScrollActivity
    func makeNSView(context: Context) -> PositionView { PositionView() }
    func updateNSView(_ view: PositionView, context: Context) {
        view.document = document
        view.activity = activity
    }
    final class PositionView: NSView {
        weak var document: OpenDocument?
        weak var activity: ScrollActivity?
        nonisolated(unsafe) private var observer: NSObjectProtocol?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let observer { NotificationCenter.default.removeObserver(observer); self.observer = nil }
            guard window != nil else { return }
            DispatchQueue.main.async { [weak self] in self?.attach() }
        }
        private func attach() {
            guard let clip = enclosingScrollView?.contentView else { return }
            // The outline scrubber replaces the system scrollbar; never show it.
            enclosingScrollView?.hasVerticalScroller = false
            clip.postsBoundsChangedNotifications = true
            observer = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.document?.scrollY = clip.bounds.origin.y
                    self.activity?.pulse()
                }
            }
            restore()
        }
        private func restore() {
            guard let document, let scroll = enclosingScrollView else { return }
            scroll.contentView.scroll(to: NSPoint(x: 0, y: document.scrollY))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
        deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }
    }
}

struct WindowPolicyApplier: NSViewRepresentable {
    func makeNSView(context: Context) -> PolicyView { PolicyView() }
    func updateNSView(_ view: PolicyView, context: Context) {}
    final class PolicyView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { ReaderWindowPolicy.configure(window) }
        }
    }
}
struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> DraggableView { DraggableView() }
    func updateNSView(_ nsView: DraggableView, context: Context) {}
    final class DraggableView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
    }
}
