import XCTest
@testable import Quork

/// ClipboardStore 行为测试：裁列查询、按需补查、数据版本号。
/// 每个用例用独立的 QUORK_DATA_DIR 临时目录，互不污染。
final class ClipboardStoreTests: XCTestCase {

    private var tempDir: String!

    override func setUp() {
        super.setUp()
        tempDir = NSTemporaryDirectory() + "quork-store-test-\(UUID().uuidString)"
        setenv("QUORK_DATA_DIR", tempDir, 1)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: tempDir)
        super.tearDown()
    }

    /// 列表查询裁掉 rtf_data 列后：其余字段完整、rtfData 解码为 nil，
    /// loadFullItem 能按需取回 BLOB——这是"列表不搬 BLOB"优化的行为锚点
    func testListQueryTrimsRTFButKeepsOtherFields() throws {
        let store = try ClipboardStore()
        let rtf = Data([0x7b, 0x5c, 0x72, 0x74, 0x66]) // 伪 RTF 头
        let item = ClipboardItem(text: "hello quork", rtfData: rtf, appSource: "com.example.app")
        try store.insert(item)

        let items = try store.loadItems()
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].id, item.id)
        XCTAssertEqual(items[0].content, "hello quork")
        XCTAssertEqual(items[0].appSource, "com.example.app")
        XCTAssertNil(items[0].rtfData, "列表查询不应物化 rtf_data 列")

        let full = try store.loadFullItem(id: item.id)
        XCTAssertEqual(full?.rtfData, rtf, "按需补查必须能取回 BLOB")
    }

    /// 数据版本号：任何写操作 +1，ViewModel 据此跳过"数据没变"的重复加载
    func testDataVersionBumpsOnWrites() throws {
        let store = try ClipboardStore()
        let v0 = store.dataVersion

        try store.insert(ClipboardItem(text: "a"))
        XCTAssertGreaterThan(store.dataVersion, v0)

        let v1 = store.dataVersion
        let item = try store.loadItems().first!
        try store.toggleFavorite(id: item.id)
        XCTAssertGreaterThan(store.dataVersion, v1)

        let v2 = store.dataVersion
        try store.delete(id: item.id)
        XCTAssertGreaterThan(store.dataVersion, v2)
    }

    func testToggleFavoritePreservesLargeRichTextPayload() throws {
        let store = try ClipboardStore()
        let rtf = Data(repeating: 0x41, count: 1024 * 1024)
        let item = ClipboardItem(text: "formatted", rtfData: rtf)
        try store.insert(item)

        try store.toggleFavorite(id: item.id)

        let updated = try store.loadFullItem(id: item.id)
        XCTAssertEqual(updated?.isFavorite, true)
        XCTAssertEqual(updated?.content, item.content)
        XCTAssertEqual(updated?.rtfData, rtf)
    }

    /// insert 返回插入并淘汰后的总条数（满库淘汰时 count 不变）
    func testInsertReturnsPostEvictionCount() throws {
        let store = try ClipboardStore()
        let first = try store.insert(ClipboardItem(text: "one"))
        XCTAssertEqual(first, 1)

        let second = try store.insert(ClipboardItem(text: "two"))
        XCTAssertEqual(second, 2)
    }

    func testFilteredPageReturnsFilteredCountAndRequestedWindow() throws {
        let store = try ClipboardStore()
        for index in 0..<20 {
            let text = index < 12 ? "needle \(index)" : "other \(index)"
            let item = ClipboardItem(
                text: text,
                timestamp: Date(timeIntervalSince1970: TimeInterval(index))
            )
            try store.insert(item)
        }

        let searchPage = try store.loadPage(
            matching: ClipboardItemQuery(keyword: "needle"),
            limit: 5,
            offset: 10
        )
        XCTAssertEqual(searchPage.totalCount, 12)
        XCTAssertEqual(searchPage.items.count, 2)
        XCTAssertTrue(searchPage.items.allSatisfy { $0.preview.contains("needle") })

        let typePage = try store.loadPage(
            matching: ClipboardItemQuery(type: .text),
            limit: 10,
            offset: 0
        )
        XCTAssertEqual(typePage.totalCount, 20)
        XCTAssertEqual(typePage.items.count, 10)
    }
}
