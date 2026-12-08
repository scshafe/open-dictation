import Foundation

// MARK: - Recording overlay: what it shows for a session (pure, tested)
//
// The app draws a small overlay while an external dictation runs. Which state
// it shows, for how long, and when Escape is captured are decided here, so the
// rules are covered by the test suites and the app only draws them.

/// Why a finished transcript was kept instead of inserted.
public enum OverlayKeptReason: Equatable, Sendable {
    /// Review mode, or automatic insertion was switched off for this session.
    case review
    case destinationChanged
    case unsupported
    case insertionFailed
    case uncertain
    case permissionMissing
}

public enum OverlayState: Equatable, Sendable {
    case hidden
    case preparing
    case recording
    case transcribing
    case inserting
    case inserted
    /// The transcript was not inserted and waits in the review window.
    case kept(OverlayKeptReason)
    case failed(message: String, retryable: Bool)
    case canceled
    /// A message that belongs to no session (for example an invalid endpoint).
    case notice(String)
}

public enum OverlayPresentation {
    /// The overlay state for the active session. Only external sessions (the
    /// shortcut or the menu) use the overlay; the app's own window shows the
    /// state of a recording started there.
    public static func state(for session: DictationSession?, insertionMode: InsertionMode) -> OverlayState {
        guard let session, session.isExternal else { return .hidden }
        switch session.phase {
        case .idle:
            return .hidden
        case .preparing:
            return .preparing
        case .recording:
            return .recording
        case .transcribing:
            return .transcribing
        case .inserting:
            return .inserting
        case .resultReady:
            guard let outcome = session.insertionOutcome else {
                // The coordinator publishes resultReady a moment before it
                // starts the automatic insertion: that is not "kept" yet.
                let insertionPending = insertionMode == .automaticWhenSafe
                    && !session.autoInsertInvalidated
                    && !session.insertionAttempted
                return insertionPending ? .transcribing : .kept(.review)
            }
            return keptOrInserted(outcome)
        case .completed:
            if case .inserted = session.insertionOutcome { return .inserted }
            return .hidden
        case .canceled:
            return .canceled
        case .failed:
            return .failed(message: session.errorMessage ?? "Something went wrong.", retryable: session.retryable)
        }
    }

    private static func keptOrInserted(_ outcome: InsertionOutcome) -> OverlayState {
        switch outcome {
        case .inserted: return .inserted
        case .skippedStale: return .kept(.destinationChanged)
        case .unsupported: return .kept(.unsupported)
        case .failed: return .kept(.insertionFailed)
        case .uncertain: return .kept(.uncertain)
        case .permissionMissing: return .kept(.permissionMissing)
        case .deferredToReview: return .kept(.review)
        }
    }

    /// Short text for the overlay. It also names the state for VoiceOver, so
    /// no state is shown by color or icon alone.
    public static func title(_ state: OverlayState) -> String {
        switch state {
        case .hidden: return ""
        case .preparing: return "Preparing…"
        case .recording: return "Recording"
        case .transcribing: return "Transcribing…"
        case .inserting: return "Inserting…"
        case .inserted: return "Inserted"
        case .canceled: return "Canceled"
        case .failed: return "Dictation failed"
        case .notice(let text): return text
        case .kept(let reason):
            switch reason {
            case .review: return "Transcript kept for review"
            case .destinationChanged: return "Not inserted: kept for review"
            case .unsupported: return "Cannot insert here: kept for review"
            case .insertionFailed: return "Insertion failed: kept for review"
            case .uncertain: return "Check the text: kept for review"
            case .permissionMissing: return "No Accessibility access: kept for review"
            }
        }
    }

    /// How long a state stays before the overlay fades out by itself.
    /// `nil` means it stays until the state changes.
    public static func lingerSeconds(_ state: OverlayState) -> TimeInterval? {
        switch state {
        case .hidden, .preparing, .recording, .transcribing, .inserting: return nil
        case .inserted: return 1.2
        case .canceled: return 0.9
        case .notice: return 6
        case .kept, .failed: return 10
        }
    }

    /// Escape is captured system-wide only while this is true: while audio is
    /// being recorded, and at no other time.
    public static func capturesEscape(_ state: OverlayState) -> Bool {
        state == .recording
    }

    /// States with a button. In every other state the overlay lets clicks
    /// through to whatever is under it.
    public static func hasControls(_ state: OverlayState) -> Bool {
        switch state {
        case .transcribing, .kept, .failed, .notice: return true
        case .hidden, .preparing, .recording, .inserting, .inserted, .canceled: return false
        }
    }
}
