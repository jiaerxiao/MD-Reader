import SwiftUI
import AppKit
import CoreServices
import UniformTypeIdentifiers

struct OutlineHeading: Identifiable, Sendable {
    let id: Int
    let title: String
    let level: Int
}

struct FileNode: Identifiable, Sendable {
    let url: URL
    let children: [FileNode]?
    var id: String { url.path }
    func filtered(_ query: String) -> FileNode? {
        guard !query.isEmpty else { return self }
        if let children {
            let matches = children.compactMap { $0.filtered(query) }
            return matches.isEmpty ? nil : FileNode(url: url, children: matches)
        }
        return url.lastPathComponent.localizedCaseInsensitiveContains(query) ? self : nil
    }
}
struct FolderSnapshot: Sendable { let nodes: [FileNode]; let warnings: [String] }
enum FolderScanner {
    static func scan(_ root: URL) throws -> FolderSnapshot {
        var warnings: [String] = []
        func walk(_ directory: URL, root: Bool = false) throws -> [FileNode] {
            try Task.checkCancellation()
            let urls: [URL]
            do { urls = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey], options: [.skipsHiddenFiles]) }
            catch { if root { throw error }; warnings.append(directory.path); return [] }
            var nodes: [FileNode] = []
            for url in urls {
                try Task.checkCancellation()
                guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]), values.isSymbolicLink != true else { continue }
                if values.isDirectory == true {
                    guard values.isPackage != true else { continue }
                    let children = try walk(url)
                    if !children.isEmpty { nodes.append(FileNode(url: url, children: children)) }
                } else if isMarkdown(url) { nodes.append(FileNode(url: url, children: nil)) }
            }
            return nodes.sorted {
                if ($0.children != nil) != ($1.children != nil) { return $0.children != nil }
                return $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending
            }
        }
        let nodes = try walk(root, root: true)
        return FolderSnapshot(nodes: nodes, warnings: warnings)
    }
}
func isMarkdown(_ url: URL) -> Bool { ["md", "markdown"].contains(url.pathExtension.lowercased()) }

struct DocumentContent: Sendable {
    let text: String
    let headings: [OutlineHeading]
    let modified: Date?
    static func read(_ url: URL) throws -> Self {
        try Task.checkCancellation()
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= 20_000_000 else { throw CocoaError(.fileReadTooLarge) }
        let data = try Data(contentsOf: url)
        guard data.count <= 20_000_000 else { throw CocoaError(.fileReadTooLarge) }
        guard let text = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
        let parsed = try AttributedString(markdown: text)
        var titles: [Int: String] = [:], levels: [Int: Int] = [:], order: [Int] = []
        for run in parsed.runs {
            for component in run.presentationIntent?.components ?? [] {
                if case .header(let level) = component.kind {
                    if titles[component.identity] == nil { order.append(component.identity) }
                    titles[component.identity, default: ""] += String(parsed[run.range].characters)
                    levels[component.identity] = level
                }
            }
        }
        try Task.checkCancellation()
        return Self(text: text, headings: order.map { OutlineHeading(id: $0, title: titles[$0] ?? "", level: levels[$0] ?? 1) }, modified: try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
    }
}
@MainActor final class OpenDocument: ObservableObject, Identifiable {
    let url: URL
    nonisolated var id: String { url.path }
    @Published var content: DocumentContent?
    @Published var error: String?
    @Published var loading = false
    var scrollY: CGFloat = 0
    @Published var targetHeading: String?
    private var task: Task<Void, Never>?
    private var generation = 0
    init(url: URL) { self.url = url }
    func refresh(force: Bool = false) {
        guard !loading || force else { return }
        if !force, let content, let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, date == content.modified { error = nil; return }
        generation += 1
        let token = generation
        task?.cancel()
        loading = true
        let url = url
        task = Task {
            let worker = Task.detached(priority: .userInitiated) { try DocumentContent.read(url) }
            do {
                let result = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                guard !Task.isCancelled, generation == token else { return }
                content = result; error = nil; loading = false
            } catch {
                guard !Task.isCancelled, generation == token else { return }
                self.error = error.localizedDescription; loading = false
            }
        }
    }
    func cancel() { generation += 1; task?.cancel(); loading = false }
}

struct FolderSession: Codable {
    var active: String?
}
@MainActor final class RecentStore: ObservableObject {
    static let shared = RecentStore()
    @Published var files: [String]
    @Published var folders: [String]
    private var sessions: [String: FolderSession]
    private let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        files = defaults.stringArray(forKey: "recent") ?? []
        folders = defaults.stringArray(forKey: "recentFolders") ?? []
        sessions = defaults.data(forKey: "folderSessions").flatMap { try? JSONDecoder().decode([String: FolderSession].self, from: $0) } ?? [:]
    }
    func recordFile(_ url: URL) {
        let path = url.path
        // Keep the visible top-3 stable while the user switches among those entries;
        // only a new entry moves to the front and evicts the oldest one.
        if files.prefix(3).contains(path) { return }
        files.removeAll { $0 == path }
        files.insert(path, at: 0)
        files = Array(files.prefix(10))
        defaults.set(files, forKey: "recent")
    }
    func recordFolder(_ url: URL) {
        folders.removeAll { $0 == url.path }; folders.insert(url.path, at: 0); folders = Array(folders.prefix(10))
        sessions = sessions.filter { folders.contains($0.key) }
        defaults.set(folders, forKey: "recentFolders"); persist()
    }
    func session(_ url: URL) -> FolderSession? { sessions[url.path] }
    func save(_ url: URL, active: String?) { sessions[url.path] = FolderSession(active: active); persist() }
    private func persist() { defaults.set(try? JSONEncoder().encode(sessions), forKey: "folderSessions") }
}

@MainActor final class FolderWatcher {
    private var stream: FSEventStreamRef?
    private var pending: Task<Void, Never>?
    let changed: @MainActor () -> Void
    init(url: URL, changed: @escaping @MainActor () -> Void) {
        self.changed = changed
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        stream = FSEventStreamCreate(nil, { _, info, _, _, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
            MainActor.assumeIsolated { watcher.schedule() }
        }, &context, [url.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.4, FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot))
        if let stream { FSEventStreamSetDispatchQueue(stream, .main); FSEventStreamStart(stream) }
    }
    private func schedule() {
        pending?.cancel()
        pending = Task { try? await Task.sleep(for: .milliseconds(350)); if !Task.isCancelled { changed() } }
    }
    func stop() {
        pending?.cancel()
        if let stream { FSEventStreamStop(stream); FSEventStreamInvalidate(stream); FSEventStreamRelease(stream); self.stream = nil }
    }
}

@MainActor final class Workspace: ObservableObject {
    @Published var document: OpenDocument?
    @Published var folder: URL?
    @Published var nodes: [FileNode] = []
    @Published var scanning = false
    @Published var folderError: String?
    @Published var sidebarMode = 0
    @Published var query = ""
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    let recent: RecentStore
    // Documents stay cached within the run so reading position survives navigation.
    var cache: [String: OpenDocument] = [:]
    private var backStack: [String] = []
    private var forwardStack: [String] = []
    private var watcher: FolderWatcher?
    private var scanTask: Task<Void, Never>?
    private var scanGeneration = 0
    init(recent: RecentStore = .shared) { self.recent = recent }
    func choose(folder: Bool = false) {
        let panel = NSOpenPanel(); panel.canChooseDirectories = folder; panel.canChooseFiles = !folder
        panel.allowsMultipleSelection = !folder
        if !folder { panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText, UTType(filenameExtension: "markdown") ?? .plainText] }
        if panel.runModal() == .OK { for url in panel.urls { receive(url) } }
    }
    @discardableResult func receive(_ url: URL) -> Bool {
        let url = url.standardizedFileURL
        if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { openFolder(url); return true }
        guard isMarkdown(url) else { return false }
        open(url); return true
    }
    func open(_ url: URL) {
        let url = url.standardizedFileURL
        show(url, pushHistory: true)
        recent.recordFile(url)
        if folder == nil { sidebarMode = 1 }
    }
    func goBack() {
        guard let previous = backStack.popLast() else { return }
        if let current = document { forwardStack.append(current.id) }
        show(URL(fileURLWithPath: previous), pushHistory: false)
    }
    func goForward() {
        guard let next = forwardStack.popLast() else { return }
        if let current = document { backStack.append(current.id) }
        show(URL(fileURLWithPath: next), pushHistory: false)
    }
    private func show(_ url: URL, pushHistory: Bool) {
        let path = url.path
        if document?.id == path { document?.refresh(); return }
        if pushHistory, let current = document {
            backStack.append(current.id)
            forwardStack = []
        }
        document?.cancel()
        let doc = cache[path] ?? OpenDocument(url: url)
        cache[path] = doc
        document = doc
        doc.refresh()
        canGoBack = !backStack.isEmpty
        canGoForward = !forwardStack.isEmpty
        saveSession()
    }
    func openFolder(_ url: URL, restore: Bool = false) {
        saveSession(); watcher?.stop()
        folder = url.standardizedFileURL; query = ""; sidebarMode = 0; nodes = []
        if restore, let path = recent.session(url)?.active, isMarkdown(URL(fileURLWithPath: path)) {
            show(URL(fileURLWithPath: path), pushHistory: false)
        }
        recent.recordFolder(url); rescan()
        watcher = FolderWatcher(url: url) { [weak self] in self?.rescan() }
        saveSession()
    }
    func rescan() {
        guard let folder else { return }
        scanGeneration += 1; let token = scanGeneration
        scanTask?.cancel(); scanning = true; folderError = nil
        scanTask = Task {
            let worker = Task.detached(priority: .utility) { try FolderScanner.scan(folder) }
            do {
                let snapshot = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                guard !Task.isCancelled, scanGeneration == token else { return }
                nodes = snapshot.nodes; scanning = false
                folderError = snapshot.warnings.isEmpty ? nil : "部分目录无法读取：" + snapshot.warnings.joined(separator: "、")
            } catch {
                guard !Task.isCancelled, scanGeneration == token else { return }
                nodes = []; scanning = false; folderError = error.localizedDescription
            }
        }
    }
    func saveSession() { if let folder { recent.save(folder, active: document?.id) } }
    func shutdown() { saveSession(); watcher?.stop(); watcher = nil; scanTask?.cancel(); cache.values.forEach { $0.cancel() } }
}
