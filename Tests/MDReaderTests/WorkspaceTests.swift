import Foundation
import AppKit
import SwiftUI
import Testing
@testable import MDReader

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
    @MainActor @Test func tabOrderingSessionAndIndependentWindows() async throws {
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
        workspace.open(a); workspace.open(b); workspace.open(c); workspace.open(a)
        #expect(workspace.tabs.count == 3)
        #expect(other.tabs.isEmpty)
        workspace.close(a.path)
        #expect(workspace.activeID == b.path)
        workspace.close(b.path)
        #expect(workspace.activeID == c.path)
        workspace.open(a); workspace.open(b)
        workspace.activate(a.path)
        workspace.cycle(1); #expect(workspace.activeID == b.path)
        workspace.cycle(-1); #expect(workspace.activeID == a.path)
        workspace.saveSession()
        let restoredRecent = RecentStore(defaults: defaults)
        let restored = Workspace(recent: restoredRecent)
        defer { restored.shutdown() }
        restored.openFolder(root, restore: true)
        #expect(restored.tabs.map(\.id) == workspace.tabs.map(\.id))
        #expect(restored.activeID == a.path)
        workspace.openFolder(root.appendingPathComponent("b"))
        #expect(workspace.tabs.count == 3)
        for id in workspace.tabs.map(\.id) { workspace.close(id) }
        #expect(workspace.active == nil)
        #expect(workspace.folder != nil)
        // Give asynchronous readers time to complete, including same-named documents.
        for _ in 0..<100 where restored.active?.content == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(restored.active?.url == a)
        #expect(restored.active?.content?.headings.first?.title == "标题")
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
        workspace.open(a); workspace.open(b)
        for _ in 0..<200 where workspace.scanning || workspace.active?.content == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(workspace.nodes.map { $0.url.lastPathComponent } == ["new.md"])
        #expect(workspace.active?.content?.text == "# New")
        #expect(workspace.tabs.first?.content == nil)
        workspace.activate(a.path)
        workspace.close(a.path)
        #expect(workspace.activeID == b.path)
        try FileManager.default.removeItem(at: b)
        workspace.active?.refresh(force: true)
        for _ in 0..<100 where workspace.active?.loading == true { try await Task.sleep(for: .milliseconds(10)) }
        #expect(workspace.active?.content?.text == "# New")
        #expect(workspace.active?.error != nil)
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
    @MainActor @Test func nativeCloseButtonClosesActiveAndBackgroundTabs() throws {
        let root = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let a = try write(root, "a.md"), b = try write(root, "b.md"), c = try write(root, "c.md")
        let suite = "mdreader-tests-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let workspace = Workspace(recent: RecentStore(defaults: defaults))
        defer { workspace.shutdown() }
        workspace.open(a); workspace.open(b); workspace.open(c)
        _ = NSApplication.shared
        let button = CloseTabNativeButton()
        button.closeAction = { workspace.close(b.path) }
        #expect(button.hitTest(NSPoint(x: 2, y: 2)) === button)
        #expect(button.hitTest(NSPoint(x: 22, y: 22)) === button)
        button.performClick(nil)
        #expect(workspace.tabs.map(\.id) == [a.path, c.path])
        #expect(workspace.activeID == c.path)
        button.closeAction = { workspace.close(c.path) }
        button.performClick(nil)
        #expect(workspace.activeID == a.path)
        button.closeAction = { workspace.close(a.path) }
        button.performClick(nil)
        #expect(workspace.tabs.isEmpty)
        #expect(workspace.activeID == nil)
    }
    @MainActor @Test func hostedTabBarMouseHitTargetsCloseButton() async throws {
        _ = NSApplication.shared
        let root = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let a = try write(root, "README.md"), b = try write(root, "REPORT.md")
        let suite = "mdreader-tests-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let workspace = Workspace(recent: RecentStore(defaults: defaults))
        defer { workspace.shutdown() }
        workspace.open(a); workspace.open(b)
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 1000, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: WorkspaceView(workspace: workspace))
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(250))
        host.layoutSubtreeIfNeeded()
        func buttons(_ view: NSView) -> [CloseTabNativeButton] {
            if let button = view as? CloseTabNativeButton { return [button] }
            var found: [CloseTabNativeButton] = []
            for child in view.subviews { found.append(contentsOf: buttons(child)) }
            return found
        }
        #expect(buttons(host).count == 2)
        for index in 0..<2 {
            host.layoutSubtreeIfNeeded()
            let button = try #require(buttons(host).first)
            let center = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: host)
            let target = host.hitTest(host.convert(center, to: host.superview))
            #expect(target === button, "The complete window must route the click to the close button")
            guard target === button else { continue }
            let location = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
            let down = NSEvent.mouseEvent(with: .leftMouseDown, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: index * 2 + 1, clickCount: 1, pressure: 1)!
            let up = NSEvent.mouseEvent(with: .leftMouseUp, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime + 0.01, windowNumber: window.windowNumber, context: nil, eventNumber: index * 2 + 2, clickCount: 1, pressure: 0)!
            let count = workspace.tabs.count
            window.sendEvent(down)
            window.sendEvent(up)
            try await Task.sleep(for: .milliseconds(250))
            #expect(workspace.tabs.count == count - 1, "Actual window mouse events must close the tab")
        }
        #expect(workspace.tabs.isEmpty)

    }
    @MainActor @Test func folderOpenedAfterEmptyWindowUpdatesDocumentTabs() async throws {
        _ = NSApplication.shared
        let root = try fixture(); defer { try? FileManager.default.removeItem(at: root) }
        let a = try write(root, "README.md"), b = try write(root, "REPORT.md")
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
        #expect(workspace.tabs.isEmpty)
        workspace.openFolder(root)
        workspace.open(a)
        try await Task.sleep(for: .milliseconds(250))
        host.layoutSubtreeIfNeeded()
        func labels(_ view: NSView) -> [String] {
            var found: [String] = []
            if let button = view as? NSButton, !button.title.isEmpty { found.append(button.title) }
            for child in view.subviews { found.append(contentsOf: labels(child)) }
            return found
        }
        #expect(labels(host).contains("README.md"))
        workspace.open(b)
        try await Task.sleep(for: .milliseconds(250))
        host.layoutSubtreeIfNeeded()
        #expect(labels(host).contains("README.md"))
        #expect(labels(host).contains("REPORT.md"))
        #expect(workspace.activeID == b.path)
        workspace.activate(a.path)
        try await Task.sleep(for: .milliseconds(200))
        #expect(workspace.active?.url == a)
        let anotherFolder = root.appendingPathComponent("another")
        let c = try write(root, "another/third.md")
        workspace.openFolder(anotherFolder)
        workspace.open(c)
        try await Task.sleep(for: .milliseconds(250))
        host.layoutSubtreeIfNeeded()
        #expect(labels(host).contains("third.md"))
        #expect(workspace.tabs.count == 3)
        #expect(window.tabGroup?.isTabBarVisible != true)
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
