import XCTest
@testable import Quork

final class ClipboardChangeTrackerTests: XCTestCase {
    func testDuplicateAdvancesChangeCount() {
        var tracker = ClipboardChangeTracker(changeCount: 0)
        let now = Date()

        XCTAssertTrue(tracker.shouldInsert(
            hash: "same", changeCount: 1, generation: 0, now: now, dedupWindow: 0.5
        ))
        XCTAssertFalse(tracker.shouldInsert(
            hash: "same", changeCount: 2, generation: 0, now: now + 0.1, dedupWindow: 0.5
        ))

        XCTAssertEqual(tracker.lastChangeCount, 2)
        XCTAssertTrue(tracker.isStale(changeCount: 2, generation: 0))
    }

    func testHandledUnsupportedContentIsNotProcessedAgain() {
        var tracker = ClipboardChangeTracker(changeCount: 0)

        tracker.markHandled(changeCount: 1, generation: 0)

        XCTAssertTrue(tracker.isStale(changeCount: 1, generation: 0))
        XCTAssertFalse(tracker.isStale(changeCount: 2, generation: 0))
    }

    func testOldGenerationCannotMoveChangeCountBackward() {
        var tracker = ClipboardChangeTracker(changeCount: 0)
        tracker.absorb(changeCount: 10)
        tracker.advanceGeneration()

        tracker.markHandled(changeCount: 9, generation: 0)
        XCTAssertFalse(tracker.shouldInsert(
            hash: "old", changeCount: 9, generation: 0, now: Date(), dedupWindow: 0.5
        ))

        XCTAssertEqual(tracker.lastChangeCount, 10)
    }

    func testAlreadyAbsorbedChangeCannotBeInserted() {
        var tracker = ClipboardChangeTracker(changeCount: 0)
        tracker.absorb(changeCount: 1)

        XCTAssertFalse(tracker.shouldInsert(
            hash: "own-write", changeCount: 1, generation: 0, now: Date(), dedupWindow: 0.5
        ))
    }
}
