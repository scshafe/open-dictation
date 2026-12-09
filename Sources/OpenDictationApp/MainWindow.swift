import AppKit
import OpenDictationCore
import SwiftUI

// MARK: - The app's one window (review, settings, permissions)
//
// Menu bar only: nothing opens at launch and there is no Dock icon. The
// window is created the first time it is asked for (the menu bar menu, the
// overlay's Review button, or opening the app again in Finder) and is managed
// here in AppKit, because a SwiftUI Window scene opens by itself at launch.

enum MainTab: String {
    case dictate
    case settings
    case permissions
}

@MainActor
final class MainWindowRouter {
    static let shared = MainWindowRouter()
    /// The key MainView's tab selection is stored under (@AppStorage).
    static let tabDefaultsKey = "OpenDictation.mainTab"

    private var window: NSWindow?

    /// Show the window, on `tab` when given, and bring the app forward.
    /// Opening it is an intentional focus change: a pending automatic
    /// insertion is invalidated and the transcript is kept instead.
    func show(tab: MainTab?) {
        if let tab {
            UserDefaults.standard.set(tab.rawValue, forKey: Self.tabDefaultsKey)
        }
        AppContext.shared.coordinator.noteEditorOpened()
        let window = self.window ?? makeWindow()
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func makeWindow() -> NSWindow {
        let hosting = NSHostingController(rootView: MainView())
        // MainView names the live state in its navigation title.
        hosting.sceneBridgingOptions = [.title]
        let window = NSWindow(contentViewController: hosting)
        window.title = "Open Dictation"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 620, height: 560))
        window.center()
        window.setFrameAutosaveName("OpenDictation.mainWindow")
        return window
    }
}

// MARK: - Fallback main menu
//
// An accessory app shows no menu bar of its own, but the main menu still
// carries the key equivalents (Cmd-C, Cmd-V, Cmd-W, Cmd-Q) for its window.
// SwiftUI normally provides it; this fills the gap only if it did not.

@MainActor
enum FallbackMainMenu {
    static func installIfNeeded() {
        let hasPaste = NSApp.mainMenu?.items.contains { item in
            item.submenu?.items.contains { $0.action == #selector(NSText.paste(_:)) } ?? false
        } ?? false
        guard !hasPaste else { return }

        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit Open Dictation", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowItem.submenu = windowMenu
        main.addItem(windowItem)

        NSApp.mainMenu = main
    }
}
