import AppKit

@MainActor final class ReaderAppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        if let menu = NSApp.mainMenu { ReaderWindowPolicy.removeWindowTabCommands(from: menu) }
    }
}

@MainActor enum ReaderWindowPolicy {
    static func configure(_ window: NSWindow) {
        NSWindow.allowsAutomaticWindowTabbing = false
        window.tabbingMode = .disallowed
        // Draw our own toolbar row under the floating traffic lights.
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.styleMask.insert(.fullSizeContentView)
        // Startup shows the welcome page instead of restoring previous windows.
        window.isRestorable = false
        // Separate a restored system window group without closing any reading windows.
        if let group = window.tabGroup {
            group.isOverviewVisible = false
            if group.windows.count > 1 { group.removeWindow(window) }
        }
        if window.tabGroup?.isTabBarVisible == true { window.toggleTabBar(nil) }
        if let menu = NSApp.mainMenu { removeWindowTabCommands(from: menu) }
    }
    static func removeWindowTabCommands(from menu: NSMenu) {
        let windowTabActions: Set<String> = ["toggleTabBar:", "toggleTabOverview:", "mergeAllWindows:", "moveTabToNewWindow:", "newWindowForTab:", "selectNextTab:", "selectPreviousTab:"]
        for item in menu.items {
            if let action = item.action, windowTabActions.contains(NSStringFromSelector(action)) {
                menu.removeItem(item)
            } else if let submenu = item.submenu { removeWindowTabCommands(from: submenu) }
        }
    }
}
