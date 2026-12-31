import AppKit
import Combine
import OpenDictationCore
import SwiftUI

// MARK: - App entry: menu bar only
//
// No Dock icon and nothing on screen at launch (LSUIElement in Info.plist,
// and the accessory activation policy for an unbundled run). The menu bar
// icon opens the review window and Settings; MainWindowRouter owns the window.

@main
struct OpenDictationApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @ObservedObject private var coordinator = AppContext.shared.coordinator

    var body: some Scene {
        MenuBarExtra("Open Dictation", systemImage: menuBarIcon) {
            MenuBarView()
        }
    }

    /// The icon also tells the state: recording, working, a transcript
    /// waiting for review, a failure.
    private var menuBarIcon: String {
        switch coordinator.activeSession?.phase {
        case .recording: return "mic.fill"
        case .preparing, .transcribing, .inserting: return "ellipsis.circle"
        case .resultReady: return "doc.text"
        case .failed: return "exclamationmark.triangle"
        default: return "mic"
        }
    }
}

// MARK: - Delegate: shortcut, panel, lifecycle

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let shortcuts = ShortcutManager()
    private var overlayController: RecordingOverlayController?
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let context = AppContext.shared
        // Menu bar only, also when run without the bundle's Info.plist.
        NSApp.setActivationPolicy(.accessory)
        Task { @MainActor in FallbackMainMenu.installIfNeeded() }
        // Clean up abandoned temp recordings from previous runs.
        let removed = TempAudioStore.shared.cleanupAbandoned()
        if removed > 0 {
            NSLog("OpenDictation: removed %d abandoned temp file(s)", removed)
        }

        // Global shortcut: start/stop toggle.
        shortcuts.onHotKey = { [weak self] in self?.toggleDictation() }
        registerShortcutFromSettings()
        context.$settings
            .map(\.shortcut)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in self?.registerShortcutFromSettings() }
            .store(in: &cancellables)

        // The overlay follows external-session state. It also owns the
        // temporary Escape key: registered while recording, released after.
        overlayController = RecordingOverlayController(
            coordinator: context.coordinator,
            shortcuts: shortcuts,
            insertionMode: { AppContext.shared.settings.insertionMode },
            showMainWindow: { tab in MainWindowRouter.shared.show(tab: tab) }
        )

        // Sleep: stop the mic, never insert. Wake: nothing automatic.
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(systemWillSleep),
            name: NSWorkspace.willSleepNotification,
            object: nil
        )
    }

    /// Opening the app again (Finder, Spotlight) while it runs shows the
    /// window: the way in when the menu bar icon is hidden.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainWindowRouter.shared.show(tab: nil)
        return false
    }

    /// Closing the window must NOT terminate background shortcut functionality.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppContext.shared.coordinator.handleTermination()
    }

    @objc private func systemWillSleep() {
        AppContext.shared.coordinator.handleSystemSleep()
    }

    // MARK: Shortcut

    private func registerShortcutFromSettings() {
        let context = AppContext.shared
        let shortcut = context.settings.shortcut
        do {
            try shortcuts.register(keyCode: shortcut.keyCode, carbonModifiers: shortcut.carbonModifiers)
        } catch let error as ShortcutManager.ShortcutError {
            context.coordinator.postNotice(error.localizedDescription)
        } catch {
            context.coordinator.postNotice("Could not register the shortcut.")
        }
    }

    /// Shortcut semantics: recording → stop & transcribe; transcribing →
    /// ignore (must not double-toggle); otherwise → start external session.
    private func toggleDictation() {
        let coordinator = AppContext.shared.coordinator
        switch coordinator.activeSession?.phase {
        case .recording:
            coordinator.stopAndTranscribe()
        case .preparing, .transcribing, .inserting:
            break // ignore repeats / mid-flight presses
        default:
            let result = coordinator.startExternalSession()
            switch result {
            case .started:
                if !AppContext.shared.destinations.accessibilityTrusted {
                    coordinator.postNotice("Accessibility is not granted: the transcript will be kept for Copy. See Permissions.")
                }
            case .busy(let message), .invalidEndpoint(let message):
                coordinator.postNotice(message)
            }
        }
    }
}
