import Foundation
import XCTest
@testable import Quork

final class HistoryBackupServiceTests: XCTestCase {
    private var sourceDir: String!
    private var restoreDir: String!

    override func setUp() {
        super.setUp()
        sourceDir = NSTemporaryDirectory() + "quork-backup-src-\(UUID().uuidString)"
        restoreDir = NSTemporaryDirectory() + "quork-backup-dst-\(UUID().uuidString)"
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: sourceDir)
        try? FileManager.default.removeItem(atPath: restoreDir)
        super.tearDown()
    }

    func testFullBackupRoundTripAndDedup() throws {
        setenv("QUORK_DATA_DIR", sourceDir, 1)
        let sourceStore = try ClipboardStore()
        let dataDir = sourceStore.dataDirectory.appendingPathComponent(AppConstants.dataFolderName)
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        let pngBytes = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
        let imageURL = dataDir.appendingPathComponent("source-image.png")
        try pngBytes.write(to: imageURL)

        let rtf = Data("{\\rtf1 hello}".utf8)
        let textItem = ClipboardItem(text: "hello backup", rtfData: rtf, appSource: "com.example.app")
        var favItem = ClipboardItem(text: "https://example.com", timestamp: Date(timeIntervalSince1970: 1_800_000_000))
        favItem.isFavorite = true
        let imageItem = ClipboardItem(imageDataPath: imageURL.path, preview: "test.png", appSource: "com.example.app")
        for item in [textItem, favItem, imageItem] { try sourceStore.insert(item) }
        try sourceStore.saveSnippet(ClipSnippet(title: "问候", content: "你好，这里是模板"))

        let service = HistoryBackupService(store: sourceStore)
        let backupData = try service.exportData()

        setenv("QUORK_DATA_DIR", restoreDir, 1)
        let restoreStore = try ClipboardStore()
        let restoreService = HistoryBackupService(store: restoreStore)

        let first = try restoreService.importBackup(data: backupData)
        XCTAssertEqual(first.importedItems, 3)
        XCTAssertEqual(first.importedSnippets, 1)
        XCTAssertEqual(first.skippedItems, 0)

        let restoredText = try restoreStore.loadFullItem(id: textItem.id)
        XCTAssertEqual(restoredText?.content, "hello backup")
        XCTAssertEqual(restoredText?.rtfData, rtf)
        XCTAssertEqual(try restoreStore.loadFullItem(id: favItem.id)?.isFavorite, true)
        XCTAssertEqual(try restoreStore.loadFullItem(id: imageItem.id)?.isFavorite, false)

        let restoredImage = try XCTUnwrap(restoreStore.loadFullItem(id: imageItem.id))
        XCTAssertNotEqual(restoredImage.dataPath, imageURL.path, "恢复的图片应落到目标数据目录而非旧路径")
        let restoredImagePath = try XCTUnwrap(restoredImage.dataPath)
        XCTAssertTrue(restoredImagePath.hasPrefix(restoreStore.dataDirectory.path))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: restoredImagePath)), pngBytes)
        XCTAssertEqual(try restoreStore.loadSnippets().count, 1)

        let second = try restoreService.importBackup(data: backupData)
        XCTAssertEqual(second.importedItems, 0)
        XCTAssertEqual(second.importedSnippets, 0)
        XCTAssertEqual(second.skippedItems, 3)

        let sourceDataFiles = try FileManager.default.contentsOfDirectory(
            at: dataDir,
            includingPropertiesForKeys: nil
        )
        XCTAssertEqual(sourceDataFiles.count, 1, "源目录不应被导入流程写入额外文件")
        let restoreDataFiles = try FileManager.default.contentsOfDirectory(
            at: restoreStore.dataDirectory.appendingPathComponent(AppConstants.dataFolderName),
            includingPropertiesForKeys: nil
        )
        XCTAssertEqual(restoreDataFiles.count, 1, "重复导入不应遗留孤儿图片文件")
    }

    func testSelectedExportOmitsSnippetsAndDeduplicatesByContentAndTime() throws {
        setenv("QUORK_DATA_DIR", sourceDir, 1)
        let store = try ClipboardStore()
        let ts = Date(timeIntervalSince1970: 1_800_000_000)
        let a = ClipboardItem(text: "same content", timestamp: ts)
        let b = ClipboardItem(text: "second", timestamp: ts.addingTimeInterval(10))
        try store.insert(a)
        try store.insert(b)
        try store.saveSnippet(ClipSnippet(title: "t", content: "c"))

        let service = HistoryBackupService(store: store)
        let partialData = try service.exportData(itemIDs: [a.id, b.id])
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(ClipboardBackupFile.self, from: partialData)
        XCTAssertNil(decoded.snippets, "多选导出不应包含快捷回复模板")

        // 同内容同时间但不同 id：也应被内容指纹去重
        var duplicateID = a
        duplicateID.id = UUID().uuidString
        let fresh = ClipboardItem(text: "brand new", timestamp: ts.addingTimeInterval(20))
        let summary = try store.importMerge(items: [duplicateID, fresh], snippets: []).summary
        XCTAssertEqual(summary.importedItems, 1)
        XCTAssertEqual(summary.skippedItems, 1)
        XCTAssertEqual(try store.count(), 3)
    }

    func testImportRejectsInvalidPayloads() throws {
        setenv("QUORK_DATA_DIR", sourceDir, 1)
        let store = try ClipboardStore()
        let service = HistoryBackupService(store: store)

        XCTAssertThrowsError(try service.importBackup(data: Data("not json".utf8))) { error in
            XCTAssertEqual(error as? HistoryBackupError, .invalidJSON)
        }

        let wrongFormat = Data("{\"format\":\"other.app\",\"version\":1,\"exportedAt\":\"2026-01-01T00:00:00Z\",\"items\":[]}".utf8)
        XCTAssertThrowsError(try service.importBackup(data: wrongFormat)) { error in
            XCTAssertEqual(error as? HistoryBackupError, .unsupportedFormat)
        }

        let wrongVersion = Data("{\"format\":\"com.quork.backup\",\"version\":99,\"exportedAt\":\"2026-01-01T00:00:00Z\",\"items\":[]}".utf8)
        XCTAssertThrowsError(try service.importBackup(data: wrongVersion)) { error in
            XCTAssertEqual(error as? HistoryBackupError, .unsupportedVersion(99))
        }

        let corruptItem = Data("""
        {"format":"com.quork.backup","version":1,"exportedAt":"2026-01-01T00:00:00Z",
         "items":[{"id":"bad-1","content":"x","type":"image","timestamp":"2026-01-01T00:00:00Z",
                   "preview":"p","isFavorite":false,"contentHash":"h","imageDataBase64":"!!!not-base64!!!"}]}
        """.utf8)
        XCTAssertThrowsError(try service.importBackup(data: corruptItem)) { error in
            XCTAssertEqual(error as? HistoryBackupError, .corruptedItem("bad-1"))
        }
    }
}
