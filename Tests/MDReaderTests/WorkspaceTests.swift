import Foundation
import AppKit
import SwiftUI
import Testing
@testable import MDReader

@MainActor private func fieldValues(_ view: NSView) -> [String] {
    var found: [String] = []
    if let field = view as? NSTextField, !field.stringValue.isEmpty { found.append(field.stringValue) }
    if let button = view as? NSButton, !button.title.isEmpty { found.append(button.title) }
    for child in view.subviews { found.append(contentsOf: fieldValues(child)) }
    return found
}

struct WorkspaceTests {
    private func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
    private func write(_ root: URL, _ path: String, _ text: String = "# 标题\n正文") throws -> URL {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
    @Test func recursiveScanAndFilter() throws {
        let root = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        _ = try write(root, "notes/README.MD")
        _ = try write(root, "notes/nested/other.markdown")
        _ = try write(root, "empty/image.png")
        _ = try write(root, ".hidden/secret.md")
        _ = try write(root, "Example.app/inside.md")
        _ = try write(root, "file10.md"); _ = try write(root, "file2.md")
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("loop"), withDestinationURL: root)
        let tree = try FolderScanner.scan(root).nodes
        #expect(tree.map { $0.url.lastPathComponent } == ["notes", "file2.md", "file10.md"])
        let filtered = tree.compactMap { $0.filtered("readme") }
        #expect(filtered.count == 1)
        #expect(filtered[0].children?.map { $0.url.lastPathComponent } == ["README.MD"])
        #expect(tree.compactMap { $0.filtered("no-match") }.isEmpty)
    }
    @MainActor @Test func documentNavigationHistoryAndSession() async throws {
        let root = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let a = try write(root, "a/readme.md"), b = try write(root, "b/readme.md"), c = try write(root, "c.md")
        let suite = "mdreader-tests-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set([a.path], forKey: "recent")
        let recent = RecentStore(defaults: defaults)
        #expect(recent.files == [a.path])
        let workspace = Workspace(recent: recent)
        let other = Workspace(recent: recent)
        defer { workspace.shutdown(); other.shutdown() }
        workspace.openFolder(root)
        #expect(workspace.document == nil)
        workspace.open(a)
        #expect(workspace.document?.id == a.path)
        workspace.open(b); workspace.open(c)
        #expect(workspace.document?.id == c.path)
        #expect(workspace.canGoBack && !workspace.canGoForward)
        workspace.goBack()
        #expect(workspace.document?.id == b.path)
        workspace.goBack()
        #expect(workspace.document?.id == a.path)
        #expect(!workspace.canGoBack)
        workspace.goForward()
        #expect(workspace.document?.id == b.path)
        workspace.open(a)
        #expect(workspace.document?.id == a.path)
        #expect(!workspace.canGoForward)
        #expect(other.document == nil)
        workspace.saveSession()
        let restoredRecent = RecentStore(defaults: defaults)
        let restored = Workspace(recent: restoredRecent)
        defer { restored.shutdown() }
        restored.openFolder(root, restore: true)
        #expect(restored.document?.id == a.path)
        // Give asynchronous readers time to complete, including same-named documents.
        for _ in 0..<100 where restored.document?.content == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(restored.document?.url == a)
        #expect(restored.document?.content?.headings.first?.title == "标题")
        // Navigation history survives across folder switches within the run.
        workspace.openFolder(root.appendingPathComponent("b"))
        workspace.goBack()
        #expect(workspace.document?.id == b.path)
        workspace.goBack()
        #expect(workspace.document?.id == a.path)
    }
    @MainActor @Test func cancelledReadsAndLatestFolderWin() async throws {
        let root = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let a = try write(root, "old/old.md", String(repeating: "# Old\nparagraph\n", count: 10000))
        let b = try write(root, "new/new.md", "# New")
        let suite = "mdreader-tests-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let workspace = Workspace(recent: RecentStore(defaults: defaults)); defer { workspace.shutdown() }
        workspace.openFolder(a.deletingLastPathComponent())
        workspace.openFolder(b.deletingLastPathComponent())
        workspace.open(b)
        for _ in 0..<200 where workspace.scanning || workspace.document?.content == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(workspace.nodes.map { $0.url.lastPathComponent } == ["new.md"])
        #expect(workspace.document?.content?.text == "# New")
        // Replacing the open document cancels its in-flight read.
        workspace.open(a)
        workspace.open(b)
        for _ in 0..<50 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(workspace.cache[a.path]?.content == nil)
        #expect(workspace.document?.content?.text == "# New")
        // A deleted file keeps the loaded text and reports the error.
        try FileManager.default.removeItem(at: b)
        workspace.document?.refresh(force: true)
        for _ in 0..<100 where workspace.document?.loading == true { try await Task.sleep(for: .milliseconds(10)) }
        #expect(workspace.document?.content?.text == "# New")
        #expect(workspace.document?.error != nil)
    }
    @MainActor @Test func recursiveWatcherUpdatesTree() async throws {
        let root = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        _ = try write(root, "nested/first.md")
        let suite = "mdreader-tests-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let workspace = Workspace(recent: RecentStore(defaults: defaults))
        defer { workspace.shutdown() }
        workspace.openFolder(root)
        for _ in 0..<100 where workspace.scanning { try await Task.sleep(for: .milliseconds(20)) }
        let added = try write(root, "nested/new.md")
        for _ in 0..<150 {
            if workspace.nodes.first?.children?.count == 2 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(workspace.nodes.first?.children?.count == 2)
        try FileManager.default.removeItem(at: added)
        for _ in 0..<150 {
            if workspace.nodes.first?.children?.count == 1 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(workspace.nodes.first?.children?.count == 1)
    }
    @MainActor @Test func folderOpenedAfterEmptyWindowUpdatesDocument() async throws {
        _ = NSApplication.shared
        let root = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let a = try write(root, "README.md", "# DocA\nmarker-alpha")
        let b = try write(root, "REPORT.md", "# DocB\nmarker-beta")
        let suite = "mdreader-tests-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let workspace = Workspace(recent: RecentStore(defaults: defaults))
        defer { workspace.shutdown() }
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 1000, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: WorkspaceView(workspace: workspace))
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(200))
        #expect(window.tabbingMode == .disallowed)
        #expect(NSWindow.allowsAutomaticWindowTabbing == false)
        #expect(workspace.document == nil)
        workspace.openFolder(root)
        workspace.open(a)
        try await Task.sleep(for: .milliseconds(300))
        host.layoutSubtreeIfNeeded()
        #expect(fieldValues(host).contains("marker-alpha"))
        workspace.open(b)
        try await Task.sleep(for: .milliseconds(300))
        host.layoutSubtreeIfNeeded()
        #expect(fieldValues(host).contains("marker-beta"))
        // Single document pane: the replaced document is unmounted instead of stacking tabs.
        #expect(!fieldValues(host).contains("marker-alpha"))
        #expect(workspace.document?.id == b.path)
        #expect(workspace.canGoBack)
        workspace.goBack()
        try await Task.sleep(for: .milliseconds(250))
        host.layoutSubtreeIfNeeded()
        #expect(workspace.document?.id == a.path)
        #expect(fieldValues(host).contains("marker-alpha"))
        #expect(!fieldValues(host).contains("marker-beta"))
        let anotherFolder = root.appendingPathComponent("another")
        let c = try write(root, "another/third.md", "# DocC\nmarker-gamma")
        workspace.openFolder(anotherFolder)
        workspace.open(c)
        try await Task.sleep(for: .milliseconds(300))
        host.layoutSubtreeIfNeeded()
        #expect(fieldValues(host).contains("marker-gamma"))
        #expect(workspace.document?.id == c.path)
        // No tab bar: the window keeps a single document and disallows system window tabs.
        #expect(window.tabGroup?.isTabBarVisible != true)
    }
    @MainActor @Test func recentTopThreeStayStableWhenRevisiting() {
        let suite = "mdreader-tests-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let recent = RecentStore(defaults: defaults)
        let a = URL(fileURLWithPath: "/tmp/a.md"), b = URL(fileURLWithPath: "/tmp/b.md")
        let c = URL(fileURLWithPath: "/tmp/c.md"), d = URL(fileURLWithPath: "/tmp/d.md")
        recent.recordFile(a); recent.recordFile(b); recent.recordFile(c)
        #expect(recent.files == [c.path, b.path, a.path])
        // Switching among the visible three keeps their order.
        recent.recordFile(a); recent.recordFile(c); recent.recordFile(b)
        #expect(recent.files == [c.path, b.path, a.path])
        // A new entry joins at the front and the oldest leaves the top three.
        recent.recordFile(d)
        #expect(Array(recent.files.prefix(3)) == [d.path, c.path, b.path])
    }
    @MainActor @Test func windowTabMenusRemovedWithoutRemovingDocumentCommands() {
        let menu = NSMenu(title: "View")
        menu.addItem(withTitle: "Show All Tabs", action: #selector(NSWindow.toggleTabOverview(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Show Tab Bar", action: #selector(NSWindow.toggleTabBar(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "")
        ReaderWindowPolicy.removeWindowTabCommands(from: menu)
        #expect(menu.items.map(\.title) == ["Enter Full Screen"])
    }
    @Test func largeTreeDoesNotReadDocumentBodies() throws {
        let root = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        for i in 0..<1500 { _ = try write(root, "group\(i % 20)/file\(i).md", "") }
        // Invalid UTF-8 remains indexable: scan must not parse content.
        let bad = root.appendingPathComponent("broken.md")
        try Data([0xff, 0xfe]).write(to: bad)
        let tree = try FolderScanner.scan(root).nodes
        func count(_ nodes: [FileNode]) -> Int { nodes.reduce(0) { $0 + ($1.children.map(count) ?? 1) } }
        #expect(count(tree) == 1501)
        #expect(throws: (any Error).self) { try DocumentContent.read(bad) }
    }
}
