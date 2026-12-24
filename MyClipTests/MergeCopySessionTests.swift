import XCTest
@testable import Quork

final class MergeCopySessionTests: XCTestCase {
    func testSessionLifecycleAndAppending() {
        var session = MergeCopySession()
        XCTAssertFalse(session.isActive)
        XCTAssertEqual(session.ingest(text: "A", separator: "\n"), .passThrough)

        session.start()
        XCTAssertTrue(session.isActive)
        XCTAssertEqual(session.ingest(text: "A", separator: "\n"), .insertFirst(text: "A"))
        session.bind(itemID: "id-1", text: "A", count: 1)
        XCTAssertEqual(session.snapshot.mergedCount, 1)

        XCTAssertEqual(
            session.ingest(text: "B", separator: " | "),
            .append(combinedText: "A | B", itemID: "id-1")
        )
        session.bind(itemID: "id-1", text: "A | B", count: 2)
        XCTAssertEqual(session.snapshot.mergedCount, 2)
        XCTAssertEqual(session.snapshot.mergedItemID, "id-1")

        session.stop()
        XCTAssertFalse(session.isActive)
        XCTAssertEqual(session.ingest(text: "C", separator: "\n"), .passThrough)
    }

    func testResetBufferKeepsModeActiveButStartsNewRecordNextTime() {
        var session = MergeCopySession()
        session.start()
        session.bind(itemID: "old-id", text: "old text", count: 3)
        session.resetBuffer()

        XCTAssertTrue(session.isActive)
        XCTAssertEqual(session.snapshot.mergedCount, 0)
        XCTAssertNil(session.snapshot.mergedItemID)
        XCTAssertEqual(session.ingest(text: "fresh", separator: "\n"), .insertFirst(text: "fresh"))
    }

    func testMaxLengthStartsNewMergedEntry() {
        var session = MergeCopySession()
        session.start()
        let huge = String(repeating: "a", count: MergeCopySession.maxMergedCharacters)
        session.bind(itemID: "big", text: huge, count: 1)
        XCTAssertEqual(session.ingest(text: "more", separator: "\n"), .insertFirst(text: "more"))
    }

    func testMakeMergedTextSortsChronologicallyAndSkipsNonText() {
        let base = Date(timeIntervalSince1970: 1_000)
        let later = ClipboardItem(text: "第二段", timestamp: base.addingTimeInterval(20))
        let earlier = ClipboardItem(text: "第一段", timestamp: base)
        let middleImage = ClipboardItem(imageDataPath: "/tmp/x.png", preview: "x.png", timestamp: base.addingTimeInterval(10))

        let merged = HistoryViewModel.makeMergedText(
            from: [later, middleImage, earlier],
            separator: "\n---\n"
        )
        XCTAssertEqual(merged?.text, "第一段\n---\n第二段")
        XCTAssertEqual(merged?.count, 2)
        XCTAssertNil(HistoryViewModel.makeMergedText(from: [middleImage], separator: "\n"))
    }
}
