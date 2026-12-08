import XCTest
@testable import OpenDictationCore
import Foundation

final class OverlayPresentationTests: XCTestCase {
    private func session(
        _ phase: SessionPhase,
        external: Bool = true,
        outcome: InsertionOutcome? = nil,
        attempted: Bool = false,
        invalidated: Bool = false,
        error: String? = nil,
        retryable: Bool = false
    ) -> DictationSession {
        var session = DictationSession(phase: phase, origin: external ? .external(nil) : .inApp)
        session.insertionOutcome = outcome
        session.insertionAttempted = attempted
        session.autoInsertInvalidated = invalidated
        session.errorMessage = error
        session.retryable = retryable
        return session
    }

    private func state(_ session: DictationSession?, mode: InsertionMode = .automaticWhenSafe) -> OverlayState {
        OverlayPresentation.state(for: session, insertionMode: mode)
    }

    func testNoSessionAndInAppSessionsAreHidden() {
        XCTAssertEqual(state(nil), .hidden)
        for phase in [SessionPhase.preparing, .recording, .transcribing, .resultReady, .failed, .canceled] {
            XCTAssertEqual(state(session(phase, external: false)), .hidden, "\(phase)")
        }
    }

    func testLivePhases() {
        XCTAssertEqual(state(session(.preparing)), .preparing)
        XCTAssertEqual(state(session(.recording)), .recording)
        XCTAssertEqual(state(session(.transcribing)), .transcribing)
        XCTAssertEqual(state(session(.inserting, attempted: true)), .inserting)
        XCTAssertEqual(state(session(.canceled)), .canceled)
        XCTAssertEqual(state(session(.idle)), .hidden)
    }

    func testResultBeforeAutomaticInsertionIsNotShownAsKept() {
        XCTAssertEqual(state(session(.resultReady)), .transcribing)
        XCTAssertEqual(state(session(.resultReady), mode: .reviewOnly), .kept(.review))
        XCTAssertEqual(state(session(.resultReady, invalidated: true)), .kept(.review))
        XCTAssertEqual(state(session(.resultReady, attempted: true)), .kept(.review))
    }

    func testInsertionOutcomes() {
        XCTAssertEqual(state(session(.completed, outcome: .inserted(method: "accessibility"))), .inserted)
        XCTAssertEqual(state(session(.completed)), .hidden)
        XCTAssertEqual(state(session(.resultReady, outcome: .skippedStale(reason: "x"), attempted: true)), .kept(.destinationChanged))
        XCTAssertEqual(state(session(.resultReady, outcome: .unsupported(reason: "x"), attempted: true)), .kept(.unsupported))
        XCTAssertEqual(state(session(.resultReady, outcome: .failed(reason: "x"), attempted: true)), .kept(.insertionFailed))
        XCTAssertEqual(state(session(.resultReady, outcome: .uncertain(reason: "x"), attempted: true)), .kept(.uncertain))
        XCTAssertEqual(state(session(.resultReady, outcome: .permissionMissing, attempted: true)), .kept(.permissionMissing))
        XCTAssertEqual(state(session(.resultReady, outcome: .deferredToReview)), .kept(.review))
    }

    func testFailureCarriesMessageAndRetry() {
        XCTAssertEqual(
            state(session(.failed, error: "Timed out.", retryable: true)),
            .failed(message: "Timed out.", retryable: true)
        )
        XCTAssertEqual(state(session(.failed)), .failed(message: "Something went wrong.", retryable: false))
    }

    func testEscapeIsCapturedOnlyWhileRecording() {
        let states: [OverlayState] = [
            .hidden, .preparing, .transcribing, .inserting, .inserted, .kept(.review),
            .failed(message: "x", retryable: true), .canceled, .notice("x")
        ]
        XCTAssertTrue(OverlayPresentation.capturesEscape(.recording))
        for other in states {
            XCTAssertFalse(OverlayPresentation.capturesEscape(other), "\(other)")
        }
    }

    func testOnlySettledStatesFadeOutByThemselves() {
        for live in [OverlayState.preparing, .recording, .transcribing, .inserting] {
            XCTAssertNil(OverlayPresentation.lingerSeconds(live), "\(live)")
        }
        for settled in [OverlayState.inserted, .canceled, .kept(.review), .failed(message: "x", retryable: false), .notice("x")] {
            XCTAssertNotNil(OverlayPresentation.lingerSeconds(settled), "\(settled)")
        }
        XCTAssertLessThan(OverlayPresentation.lingerSeconds(.inserted)!, 2)
    }

    func testEveryVisibleStateHasATitle() {
        let visible: [OverlayState] = [
            .preparing, .recording, .transcribing, .inserting, .inserted, .canceled,
            .failed(message: "x", retryable: false), .notice("Endpoint is invalid."),
            .kept(.review), .kept(.destinationChanged), .kept(.unsupported),
            .kept(.insertionFailed), .kept(.uncertain), .kept(.permissionMissing)
        ]
        for state in visible {
            XCTAssertFalse(OverlayPresentation.title(state).isEmpty, "\(state)")
        }
        XCTAssertTrue(OverlayPresentation.title(.kept(.permissionMissing)).contains("kept for review"))
        XCTAssertEqual(OverlayPresentation.title(.notice("Endpoint is invalid.")), "Endpoint is invalid.")
    }

    func testControlsOnlyWhereThereIsAButton() {
        XCTAssertFalse(OverlayPresentation.hasControls(.recording))
        XCTAssertFalse(OverlayPresentation.hasControls(.inserted))
        XCTAssertTrue(OverlayPresentation.hasControls(.transcribing))
        XCTAssertTrue(OverlayPresentation.hasControls(.kept(.review)))
        XCTAssertTrue(OverlayPresentation.hasControls(.failed(message: "x", retryable: true)))
    }
}
