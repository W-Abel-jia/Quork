import XCTest
@testable import Quork

final class ClipboardStoreBatchTests: XCTestCase {
    private var tempDir: String!

    override func setUp() {
        super.setUp()
        tempDir = NSTemporaryDirectory() + "quork-batch-test-\(UUID().uuidString)"
        setenv("QUORK_DATA_DIR", tempDir, 1)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(atPath: tempDir)
        super.tearDown()
    }

    func testBatchDeleteAndSetFavorite() throws {
        let store = try ClipboardStore()
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        let items = (0..<4).map { index in
            ClipboardItem(text: "item \(index)", timestamp: base.addingTimeInterval(TimeInterval(index)))
        }
        for item in items { try store.insert(item) }

        let v0 = store.dataVersion
        let changed = try store.setFavorite(ids: [items[0].id, items[1].id], isFavorite: true)
        XCTAssertEqual(changed, 2)
        XCTAssertGreaterThan(store.dataVersion, v0)
        XCTAssertTrue(try store.loadFullItem(id: items[0].id)?.isFavorite == true)
        XCTAssertTrue(try store.loadFullItem(id: items[1].id)?.isFavorite == true)
        XCTAssertFalse(try store.loadFullItem(id: items[2].id)?.isFavorite == true)

        let v1 = store.dataVersion
        let removed = try store.deleteItems(ids: [items[0].id, items[2].id, "missing-id"])
        XCTAssertEqual(Set(removed.map(\.id)), Set([items[0].id, items[2].id]))
        XCTAssertGreaterThan(store.dataVersion, v1)
        XCTAssertEqual(try store.count(), 2)
        XCTAssertNil(try store.loadFullItem(id: items[0].id))

        let loaded = try store.loadFullItems(ids: Set([items[1].id, items[3].id, "nope"]))
        XCTAssertEqual(loaded.map(\.id), [items[1].id, items[3].id], "loadFullItems 按时间升序返回")
    }

    func testUpdateFullItemOnlyUpdatesExistingRow() throws {
        let store = try ClipboardStore()
        let item = ClipboardItem(text: "first")
        try store.insert(item)

        var merged = item
        merged.updateText("first\nsecond")
        XCTAssertTrue(try store.updateFullItem(merged))
        let stored = try store.loadFullItem(id: item.id)
        XCTAssertEqual(stored?.content, "first\nsecond")
        XCTAssertEqual(stored?.preview, "first second")
        XCTAssertEqual(stored?.contentHash, ClipboardItem.hash(of: "first\nsecond"))

        var ghost = ClipboardItem(text: "ghost")
        ghost.id = "non-existent"
        XCTAssertFalse(try store.updateFullItem(ghost))
        XCTAssertNil(try store.loadFullItem(id: "non-existent"))
    }

    func testLoadStatsAggregatesTodayWeekTypesAndTopSources() throws {
        let store = try ClipboardStore()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 12))!
        let todayStart = calendar.startOfDay(for: now)

        func makeItem(_ text: String, daysAgo: Int, hour: Int = 10, type: ClipboardItemType? = nil, source: String? = nil, fav: Bool = false) -> ClipboardItem {
            let dayDate = calendar.date(byAdding: .day, value: -daysAgo, to: todayStart)!
            let ts = calendar.date(byAdding: .hour, value: hour, to: dayDate)!
            var item = ClipboardItem(text: text, timestamp: ts, appSource: source)
            if let type { item.type = type }
            item.isFavorite = fav
            return item
        }

        let fixtures = [
            makeItem("t1", daysAgo: 0, source: "com.apple.Safari", fav: true),
            makeItem("t2", daysAgo: 0, source: "com.apple.Safari"),
            makeItem("l1", daysAgo: 0, type: .link, source: "com.tencent.xinWeChat"),
            makeItem("t3", daysAgo: 6, source: "com.apple.Safari"),
            makeItem("old", daysAgo: 8, source: "com.old.app")
        ]
        for item in fixtures { try store.insert(item) }

        let stats = try store.loadStats(now: now, calendar: calendar)
        XCTAssertEqual(stats.todayCount, 3)
        XCTAssertEqual(stats.weekCount, 4)
        XCTAssertEqual(stats.totalCount, 5)
        XCTAssertEqual(stats.favoriteCount, 1)
        XCTAssertEqual(stats.dailyCounts.count, 7)
        XCTAssertEqual(stats.dailyCounts.last?.count, 3, "最后一天桶应对应今天")
        XCTAssertEqual(stats.dailyCounts.first?.count, 1, "第一天桶应对应 6 天前")
        XCTAssertEqual(stats.typeCounts.first(where: { $0.type == .link })?.count, 1)
        XCTAssertEqual(stats.typeCounts.first(where: { $0.type == .text })?.count, 3, "类型分布统计近 7 天口径，不含 8 天前的 1 条文本")
        XCTAssertEqual(stats.typeCounts.reduce(0) { $0 + $1.count }, stats.weekCount)
        XCTAssertEqual(stats.topSources.first?.source, "com.apple.Safari")
        XCTAssertEqual(stats.topSources.first?.count, 3)
    }
}
