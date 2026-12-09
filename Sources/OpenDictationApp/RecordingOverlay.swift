import AppKit
import Combine
import OpenDictationCore
import SwiftUI

// MARK: - Recording overlay
//
// A small pill at the bottom centre of the screen, in the manner of the
// system volume display: no title bar, not draggable, above full-screen apps
// and on every Space. It can never become the key window, so it cannot take
// keyboard focus from the app being typed in.
//
// What it shows and for how long is decided in OpenDictationCore
// (OverlayPresentation, tested there). This file only draws it.
//
// Style alone is not proof of focus behavior: the controller records a focus
// check (frontmost app before and after showing) on every presentation. See
// docs/VERIFICATION.md for the manual procedure.

final class OverlayPanel: NSPanel {
    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: RecordingOverlayController.pillHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovable = false
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        // Dark translucent pill with light text in both appearances, like the
        // system's own overlays: the contrast does not depend on the desktop.
        appearance = NSAppearance(named: .vibrantDark)
        title = "Open Dictation status"
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The app is rarely active when the overlay is clicked: the first click must
/// press the button, not be swallowed.
final class OverlayHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Recorded evidence for the no-focus-theft verification procedure.
struct PanelFocusCheck {
    var shownAt: Date
    var frontmostBefore: String?
    var frontmostAfterBundle: String?
    var appBecameActive: Bool
}

struct OverlayActions {
    var cancel: () -> Void
    var retry: () -> Void
    var insert: () -> Void
    var review: () -> Void
    var openWindow: () -> Void
}

@MainActor
final class RecordingOverlayController {
    static let pillHeight: CGFloat = 44
    /// Distance from the bottom of the screen's usable area (above the Dock).
    private static let bottomMargin: CGFloat = 64

    private let coordinator: SessionCoordinator
    private let shortcuts: ShortcutManager
    private let insertionMode: () -> InsertionMode
    private let showMainWindow: (MainTab?) -> Void

    private var panel: OverlayPanel?
    private var hosting: OverlayHostingView<OverlayPillView>?
    /// The state that follows the session, and the session it belongs to.
    private var sessionState: OverlayState = .hidden
    private var sessionID: UUID?
    /// What the pill shows now (a session state or a notice).
    private var displayed: OverlayState = .hidden
    private var escapeActive = false
    /// True from fade-in until the fade-out starts.
    private var pillShowing = false
    private var anchorScreen: NSScreen?
    private var dismissTask: Task<Void, Never>?
    private var fadeGeneration = 0
    private var cancellables = Set<AnyCancellable>()
    private(set) var lastFocusCheck: PanelFocusCheck?

    init(
        coordinator: SessionCoordinator,
        shortcuts: ShortcutManager,
        insertionMode: @escaping () -> InsertionMode,
        showMainWindow: @escaping (MainTab?) -> Void
    ) {
        self.coordinator = coordinator
        self.shortcuts = shortcuts
        self.insertionMode = insertionMode
        self.showMainWindow = showMainWindow

        shortcuts.onCancelKey = { [weak self] in
            Task { @MainActor in self?.escapePressed() }
        }
        coordinator.$activeSession
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.sessionChanged() }
            .store(in: &cancellables)
        coordinator.$noticeMessage
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.noticeChanged() }
            .store(in: &cancellables)
    }

    // MARK: State

    private func sessionChanged() {
        let session = coordinator.activeSession
        let state = OverlayPresentation.state(for: session, insertionMode: insertionMode())
        if state == sessionState, session?.id == sessionID { return }
        sessionState = state
        sessionID = session?.id
        present(state)
    }

    /// A message that belongs to no session (an invalid endpoint, a denied
    /// microphone). Shown only when nothing else would show it: no session
    /// state on screen, and the app's own window is not in front.
    private func noticeChanged() {
        guard let message = coordinator.noticeMessage, !message.isEmpty else { return }
        guard !NSApp.isActive else { return }
        if pillShowing {
            // A session state is on screen and says more than the notice.
            guard case .notice = displayed else { return }
        }
        present(.notice(message))
    }

    private func present(_ state: OverlayState) {
        dismissTask?.cancel()
        dismissTask = nil

        // Escape is captured only while audio is recorded, and released first
        // thing in every other state.
        if OverlayPresentation.capturesEscape(state) {
            escapeActive = shortcuts.registerCancelKey()
        } else {
            shortcuts.unregisterCancelKey()
            escapeActive = false
        }

        displayed = state
        guard state != .hidden else {
            fadeOut()
            return
        }
        render()
        fadeIn()
        announce(state)

        if let seconds = OverlayPresentation.lingerSeconds(state) {
            dismissTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                guard !Task.isCancelled else { return }
                self?.fadeOut()
            }
        }
    }

    private func escapePressed() {
        guard let session = coordinator.activeSession, session.isExternal, session.phase == .recording else {
            shortcuts.unregisterCancelKey()
            return
        }
        coordinator.cancelActive()
    }

    // MARK: Drawing

    private var detailText: String? {
        guard let session = coordinator.activeSession else { return nil }
        switch displayed {
        case .kept: return session.insertionOutcome?.userMessage
        case .failed: return session.errorMessage
        default: return nil
        }
    }

    private func render() {
        let actions = OverlayActions(
            cancel: { [weak self] in self?.coordinator.cancelActive() },
            retry: { [weak self] in
                guard let self, let id = self.coordinator.activeSession?.id else { return }
                self.coordinator.retry(sessionID: id)
            },
            insert: { [weak self] in
                guard let self, let id = self.coordinator.activeSession?.id else { return }
                self.coordinator.insertExplicitly(sessionID: id)
            },
            review: { [weak self] in self?.showMainWindow(.dictate) },
            openWindow: { [weak self] in self?.showMainWindow(nil) }
        )
        let view = OverlayPillView(
            state: displayed,
            detail: detailText,
            canInsert: coordinator.activeSession?.externalDestination != nil,
            escapeActive: escapeActive,
            coordinator: coordinator,
            actions: actions
        )

        if panel == nil {
            let panel = OverlayPanel()
            let effect = NSVisualEffectView()
            effect.material = .hudWindow
            effect.blendingMode = .behindWindow
            // The app is not active while the overlay shows: without this the
            // material would fall back to a flat, opaque look.
            effect.state = .active
            effect.maskImage = Self.pillMask(radius: Self.pillHeight / 2)
            let hosting = OverlayHostingView(rootView: view)
            hosting.sizingOptions = []
            hosting.frame = effect.bounds
            hosting.autoresizingMask = [.width, .height]
            effect.addSubview(hosting)
            panel.contentView = effect
            self.panel = panel
            self.hosting = hosting
        } else {
            hosting?.rootView = view
        }
        guard let panel, let hosting else { return }

        // Keep the screen chosen when the pill appeared: it must not jump to
        // another display in the middle of a dictation.
        if !panel.isVisible || anchorScreen == nil {
            anchorScreen = Self.targetScreen()
        }
        hosting.layoutSubtreeIfNeeded()
        let visible = (anchorScreen ?? NSScreen.screens.first)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let width = min(max(hosting.fittingSize.width, 120), visible.width - 32)
        let frame = NSRect(
            x: (visible.midX - width / 2).rounded(),
            y: visible.minY + Self.bottomMargin,
            width: width.rounded(),
            height: Self.pillHeight
        )
        panel.setFrame(frame, display: true)
        // Without a button there is nothing to click: let clicks through.
        panel.ignoresMouseEvents = !OverlayPresentation.hasControls(displayed)
        panel.invalidateShadow()
    }

    /// The screen being typed on: the one with the key window, else the one
    /// with the mouse.
    private static func targetScreen() -> NSScreen? {
        if let main = NSScreen.main { return main }
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.screens.first
    }

    private static func pillMask(radius: CGFloat) -> NSImage {
        let side = radius * 2 + 1
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }

    // MARK: Fading (no animation when the user asked for reduced motion)

    private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private func fadeIn() {
        guard let panel else { return }
        fadeGeneration += 1
        pillShowing = true
        let wasVisible = panel.isVisible
        if !wasVisible {
            let before = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            let wasActive = NSApp.isActive
            panel.alphaValue = reduceMotion ? 1 : 0
            panel.orderFrontRegardless()
            recordFocusCheck(before: before, wasActive: wasActive)
        }
        if reduceMotion {
            panel.alphaValue = 1
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                panel.animator().alphaValue = 1
            }
        }
    }

    private func fadeOut() {
        pillShowing = false
        guard let panel, panel.isVisible else { return }
        fadeGeneration += 1
        let generation = fadeGeneration
        if reduceMotion {
            panel.orderOut(nil)
            return
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.25
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            Task { @MainActor in self?.finishFadeOut(generation: generation) }
        })
    }

    private func finishFadeOut(generation: Int) {
        // A newer state faded the pill back in meanwhile: leave it.
        guard generation == fadeGeneration else { return }
        panel?.orderOut(nil)
    }

    // MARK: Focus evidence and VoiceOver

    /// Record (not assert) focus behavior for verification.
    private func recordFocusCheck(before: String?, wasActive: Bool) {
        let after = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let check = PanelFocusCheck(
            shownAt: Date(),
            frontmostBefore: before,
            frontmostAfterBundle: after,
            appBecameActive: NSApp.isActive && !wasActive
        )
        lastFocusCheck = check
        if check.appBecameActive || after != before {
            NSLog("OpenDictation: overlay show changed focus (before=%@ after=%@)", before ?? "nil", after ?? "nil")
        }
    }

    /// The pill never has keyboard focus, so VoiceOver would not read a new
    /// state by itself: announce each one.
    private func announce(_ state: OverlayState) {
        var text = OverlayPresentation.title(state)
        if case .failed(let message, _) = state { text += ". " + message }
        guard !text.isEmpty else { return }
        NSAccessibility.post(
            element: NSApp as Any,
            notification: .announcementRequested,
            userInfo: [
                .announcement: text,
                .priority: NSAccessibilityPriorityLevel.high.rawValue
            ]
        )
    }
}

// MARK: - Pill content (SwiftUI hosted in the panel)

struct OverlayPillView: View {
    let state: OverlayState
    /// The full reason behind a short title; shown as a tooltip and read by
    /// VoiceOver.
    let detail: String?
    /// The session has a destination, so the kept transcript can still be
    /// inserted from here: the pill takes no focus, the review window does.
    let canInsert: Bool
    let escapeActive: Bool
    let coordinator: SessionCoordinator
    let actions: OverlayActions

    private var title: String { OverlayPresentation.title(state) }

    var body: some View {
        HStack(spacing: 10) {
            content
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .frame(height: RecordingOverlayController.pillHeight)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Open Dictation")
    }

    @ViewBuilder
    private var content: some View {
        switch state {
        case .hidden:
            EmptyView()
        case .preparing:
            ProgressView().controlSize(.small).accessibilityHidden(true)
            label(title)
        case .recording:
            RecordingDot()
            OverlayLevelView(coordinator: coordinator)
            OverlayElapsedView(coordinator: coordinator)
            if escapeActive { EscapeHint() }
        case .transcribing:
            ProgressView().controlSize(.small).accessibilityHidden(true)
            label(title)
            Button(action: actions.cancel) {
                Image(systemName: "xmark.circle.fill")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.7))
            .help("Cancel")
            .accessibilityLabel("Cancel transcription")
        case .inserting:
            ProgressView().controlSize(.small).accessibilityHidden(true)
            label(title)
        case .inserted:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityHidden(true)
            label(title)
        case .canceled:
            Image(systemName: "xmark.circle").foregroundStyle(.white.opacity(0.7)).accessibilityHidden(true)
            label(title)
        case .kept:
            Image(systemName: "doc.text").accessibilityHidden(true)
            label(title, detail: detail)
            if canInsert {
                pillButton("Insert", hint: "Insert the transcript into the original field", action: actions.insert)
            }
            pillButton("Review", hint: "Open the review window", action: actions.review)
        case .failed(let message, let retryable):
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true)
            label("\(title): \(message)", detail: detail ?? message)
            if retryable {
                pillButton("Retry", hint: "Retry transcription with the kept audio", action: actions.retry)
            }
            pillButton("Review", hint: "Open the review window", action: actions.review)
        case .notice(let message):
            Image(systemName: "info.circle").accessibilityHidden(true)
            label(message, detail: message)
            pillButton("Open", hint: "Open the Open Dictation window", action: actions.openWindow)
        }
    }

    private func label(_ text: String, detail: String? = nil) -> some View {
        Text(text)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: 380, alignment: .leading)
            .fixedSize(horizontal: true, vertical: false)
            .help(detail ?? text)
            .accessibilityLabel(detail ?? text)
    }

    private func pillButton(_ text: String, hint: String, action: @escaping () -> Void) -> some View {
        Button(text, action: action)
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityLabel(hint)
    }
}

/// Red dot that marks a live microphone. It pulses unless the user asked for
/// reduced motion; the VoiceOver label carries the meaning either way.
private struct RecordingDot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dim = false

    var body: some View {
        Circle()
            .fill(Color.red)
            .frame(width: 10, height: 10)
            .opacity(dim ? 0.35 : 1)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.8).repeatForever(autoreverses: true), value: dim)
            .onAppear { dim = !reduceMotion }
            .accessibilityElement()
            .accessibilityLabel("Recording")
    }
}

/// Observes the coordinator by itself, so level ticks redraw only the meter.
private struct OverlayLevelView: View {
    @ObservedObject var coordinator: SessionCoordinator

    var body: some View {
        LevelMeterView(level: coordinator.micLevel)
            .frame(width: 72)
            .accessibilityLabel("Microphone level")
    }
}

private struct OverlayElapsedView: View {
    @ObservedObject var coordinator: SessionCoordinator

    var body: some View {
        let total = Int(coordinator.recordingDuration)
        let text = String(format: "%d:%02d", total / 60, total % 60)
        Text(text)
            .font(.system(size: 13, weight: .medium).monospacedDigit())
            .frame(minWidth: 36, alignment: .trailing)
            .accessibilityLabel("Elapsed recording time \(text)")
    }
}

private struct EscapeHint: View {
    var body: some View {
        HStack(spacing: 5) {
            Text("esc")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Color.white.opacity(0.18), in: RoundedRectangle(cornerRadius: 4))
            Text("cancel")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.7))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Press Escape to cancel")
    }
}

/// Simple level meter. No animation dependency: width follows the measured
/// level directly, so reduced-motion users get identical information.
struct LevelMeterView: View {
    var level: Float // 0...1 measured RMS

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color.secondary.opacity(0.25))
                RoundedRectangle(cornerRadius: 4)
                    .fill(levelColor)
                    .frame(width: geometry.size.width * CGFloat(min(1, max(0, level))))
            }
        }
        .frame(height: 10)
        .accessibilityValue("\(Int(level * 100)) percent")
    }

    private var levelColor: Color {
        level > 0.9 ? .red : (level > 0.6 ? .orange : .green)
    }
}
