import XCTest
@testable import MyClip

final class ClipboardItemTests: XCTestCase {

    func testTextItemCreation() {
        let item = ClipboardItem(text: "hello world")
        XCTAssertEqual(item.type, .text)
        XCTAssertEqual(item.preview, "hello world")
        XCTAssertFalse(item.isFavorite)
        XCTAssertNotNil(item.contentHash)
    }

    func testLinkDetection() {
        let item = ClipboardItem(text: "https://example.com")
        XCTAssertEqual(item.type, .link)
    }

    func testHashConsistency() {
        let hash1 = ClipboardItem.hash(of: "test")
        let hash2 = ClipboardItem.hash(of: "test")
        XCTAssertEqual(hash1, hash2)
    }

    func testHashDifference() {
        let hash1 = ClipboardItem.hash(of: "test1")
        let hash2 = ClipboardItem.hash(of: "test2")
        XCTAssertNotEqual(hash1, hash2)
    }

    func testLongTextPreviewTruncation() {
        let longText = String(repeating: "a", count: 500)
        let item = ClipboardItem(text: longText)
        XCTAssertEqual(item.preview.count, 200)
    }
}
