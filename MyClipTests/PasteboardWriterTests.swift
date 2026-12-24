import AppKit
import XCTest
@testable import Quork

@MainActor
final class PasteboardWriterTests: XCTestCase {
    private var tempDir: String!

    override func setUp() {
        super.setUp()
        tempDir = NSTemporaryDirectory() + "quork-pasteboard-test-\(UUID().uuidString)"
        setenv("QUORK_DATA_DIR", tempDir, 1)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: tempDir)
        super.tearDown()
    }

    func testImageWritesStoredPNGWithoutTranscoding() throws {
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
        let imageURL = URL(fileURLWithPath: tempDir).appendingPathComponent("image.png")
        try FileManager.default.createDirectory(atPath: tempDir, withIntermediateDirectories: true)
        try png.write(to: imageURL)
        let store = try ClipboardStore()
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("QuorkTests.\(UUID().uuidString)"))
        let writer = PasteboardWriter(store: store, monitor: nil, pasteboard: pasteboard)
        let item = ClipboardItem(imageDataPath: imageURL.path, preview: "one-pixel")
        let written = expectation(description: "image written")

        writer.write(item) { success in
            XCTAssertTrue(success)
            written.fulfill()
        }

        wait(for: [written], timeout: 2)
        XCTAssertEqual(pasteboard.data(forType: .png), png)
    }

    func testMissingImageDoesNotClearExistingPasteboard() throws {
        let store = try ClipboardStore()
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("QuorkTests.\(UUID().uuidString)"))
        pasteboard.clearContents()
        pasteboard.setString("keep me", forType: .string)
        let writer = PasteboardWriter(store: store, monitor: nil, pasteboard: pasteboard)
        let item = ClipboardItem(imageDataPath: "/missing/quork.png", preview: "missing")
        let finished = expectation(description: "write rejected")

        writer.write(item) { success in
            XCTAssertFalse(success)
            finished.fulfill()
        }

        wait(for: [finished], timeout: 2)
        XCTAssertEqual(pasteboard.string(forType: .string), "keep me")
    }
}
