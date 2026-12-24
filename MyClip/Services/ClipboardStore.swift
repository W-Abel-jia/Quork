import Foundation
import GRDB

/// SQLite 持久化层，封装 GRDB。
/// @unchecked Sendable：所有读写都经 DatabaseWriter（GRDB 内部并发控制），
/// 数据版本和维护状态分别由锁保护，文件删除只触碰应用自己的数据目录。
final class ClipboardStore: @unchecked Sendable {
    /// DatabaseWriter 继承 DatabaseReader：DatabasePool（磁盘）与 DatabaseQueue（内存降级）都满足
    let db: any DatabaseWriter

    /// 数据目录（~/Library/Application Support/MyClip/）
    let dataDirectory: URL

    /// 降级模式：数据库文件打不开时退到内存库，本次会话功能可用但数据不持久
    let isDegraded: Bool

    convenience init() throws {
        let fm = FileManager.default
        let dataDirectory: URL
        if let override = ProcessInfo.processInfo.environment["QUORK_DATA_DIR"] {
            // 截图取景 / 测试用的数据目录覆盖，正式运行不会设这个变量
            dataDirectory = URL(fileURLWithPath: override, isDirectory: true)
        } else {
            let appSupport = try fm.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
            dataDirectory = appSupport.appendingPathComponent("MyClip", isDirectory: true)
        }
        try fm.createDirectory(at: dataDirectory, withIntermediateDirectories: true)

        let dbURL = dataDirectory.appendingPathComponent(AppConstants.dbFileName)
        AppLog.store.info("数据库路径: \(dbURL.path)")

        var config = Configuration()
        config.prepareDatabase { db in
            // 开启 WAL 模式，并发读写不阻塞
            try db.execute(sql: "PRAGMA journal_mode=WAL")
            try db.execute(sql: "PRAGMA synchronous=NORMAL")
            try db.execute(sql: "PRAGMA foreign_keys=ON")
            // 新建库启用增量回收：满 500 条后每次插入都要淘汰最旧一条，
            // 默认 auto_vacuum=NONE 会让删掉的页永久留在文件里（老库实测
            // 19MB 中 97% 是空闲页）。对已存在的库这行是 no-op，
            // 由 vacuumIfBloated() 兜底整库重建。
            try db.execute(sql: "PRAGMA auto_vacuum=INCREMENTAL")
        }
        let pool = try DatabasePool(path: dbURL.path, configuration: config)

        try self.init(db: pool, dataDirectory: dataDirectory, isDegraded: false)
        // 孤儿图片扫描移入 performStartupCleanup()（后台执行），
        // init 只做建库建表，保证 applicationDidFinishLaunching 不被磁盘 I/O 拖住。
    }

    private init(db: any DatabaseWriter, dataDirectory: URL, isDegraded: Bool) throws {
        self.db = db
        self.dataDirectory = dataDirectory
        self.isDegraded = isDegraded
        try migrate()
    }

    /// 数据库打不开时的降级实例：内存库，本次会话功能可用但重启后数据丢失。
    /// 内存 SQLite 打开只会败于内存耗尽（那时整机已不可用），故用 force try
    /// 换调用方（AppDelegate）不必处理二次失败——绝不再走 fatalError 老路。
    static func makeDegradedStore() -> ClipboardStore {
        let dataDirectory = (try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        ))?
            .appendingPathComponent("MyClip", isDirectory: true)
            ?? URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("MyClip", isDirectory: true)

        // swiftlint:disable:next force_try
        let queue = try! DatabaseQueue()
        // swiftlint:disable:next force_try
        return try! ClipboardStore(db: queue, dataDirectory: dataDirectory, isDegraded: true)
    }

    // MARK: - 建表迁移

    private func migrate() throws {
        try db.write { db in
            try db.create(table: ClipboardItem.databaseTableName, ifNotExists: true) { t in
                t.column("id", .text).primaryKey()
                t.column("content", .text).notNull()
                t.column("type", .text).notNull()
                t.column("timestamp", .datetime).notNull()
                t.column("data_path", .text)
                t.column("preview", .text).notNull().defaults(to: "")
                t.column("is_favorite", .boolean).notNull().defaults(to: false)
                t.column("hash", .text).notNull()
                t.column("app_source", .text)
            }
            try db.create(index: "idx_items_timestamp", on: ClipboardItem.databaseTableName, columns: ["timestamp"], ifNotExists: true)
            try db.create(index: "idx_items_type", on: ClipboardItem.databaseTableName, columns: ["type"], ifNotExists: true)
            try db.create(index: "idx_items_hash", on: ClipboardItem.databaseTableName, columns: ["hash"], ifNotExists: true)
            // 列表/分页的固定排序是 is_favorite DESC, timestamp DESC。
            // 只有 timestamp 单列索引时 SQLite 无法用索引满足该排序，会
            // "SCAN items + USE TEMP B-TREE FOR ORDER BY"——每次翻页都全表扫描
            // 并把 500 条记录（含 content 大文本和 rtf_data BLOB）全部物化排序。
            // 实测 500 条 / 13.8MB 库：单页 11.5ms → 0.14ms。
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_items_fav_time
                ON \(ClipboardItem.databaseTableName)(is_favorite DESC, timestamp DESC)
                """)
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS idx_items_type_fav_time
                ON \(ClipboardItem.databaseTableName)(type, is_favorite DESC, timestamp DESC)
                """)

            // snippets 表（快捷回复模板）
            try db.create(table: ClipSnippet.databaseTableName, ifNotExists: true) { t in
                t.column("id", .text).primaryKey()
                t.column("title", .text).notNull()
                t.column("content", .text).notNull()
                t.column("category", .text)
                t.column("sort_index", .integer).notNull().defaults(to: 0)
                t.column("created_at", .datetime).notNull()
            }

            // 既有库补列：rtf_data（富文本格式，可空 BLOB）
            let columnNames = try db.columns(in: ClipboardItem.databaseTableName).map(\.name)
            if !columnNames.contains("rtf_data") {
                try db.alter(table: ClipboardItem.databaseTableName) { t in
                    t.add(column: "rtf_data", .blob)
                }
                AppLog.store.info("迁移：items 表新增 rtf_data 列")
            }
        }
        AppLog.store.info("数据库迁移完成")
    }

    /// 数据版本：任何写操作 +1。HistoryViewModel 据此跳过"数据没变"的重复加载，
    /// 也用于判断 totalCount 缓存是否失效
    private let versionLock = NSLock()
    private var _dataVersion = 0

    var dataVersion: Int {
        versionLock.lock(); defer { versionLock.unlock() }
        return _dataVersion
    }

    func bumpVersion() {
        versionLock.lock(); _dataVersion &+= 1; versionLock.unlock()
    }

    /// 列表行查询选择的列：排除 rtf_data（BLOB 是富文本的最大体积头，列表/搜索
    /// 每次翻页都物化全部命中行，带上它白白搬运大量字节）。GRDB 对行中缺失的
    /// 可选列解码为 nil，ClipboardItem.rtfData 恰好是可选属性；
    /// 复制/预览需要富文本时用 loadFullItem(id:) 按需补查
    private static let listColumns: [Column] = [
        Column("id"), Column("content"), Column("type"), Column("timestamp"),
        Column("data_path"), Column("preview"), Column("is_favorite"),
        Column("hash"), Column("app_source")
    ]

    // MARK: - CRUD

    /// 插入一条记录（超过最大条数时自动删除最旧的非收藏记录）。
    /// 返回插入并淘汰后的总条数（满库时不变），供通知携带最新 count。
    @discardableResult
    func insert(_ item: ClipboardItem) throws -> Int {
        let (removedImagePaths, count) = try db.write { db -> ([String], Int) in
            var copy = item
            try copy.insert(db)

            // 超过最大记录数时删除最旧的非收藏记录
            let limit = currentMaxItems()
            let count = try ClipboardItem.fetchCount(db)
            guard count > limit else { return ([], count) }

            let excess = count - limit
            // 只取被淘汰行 id 与其中图片路径，绝不把 content/rtf_data 大字段 fetchAll 进内存
            let evictedIDs = try String.fetchAll(
                db,
                sql: "SELECT id FROM items WHERE is_favorite = 0 ORDER BY timestamp ASC LIMIT ?",
                arguments: [excess]
            )
            guard !evictedIDs.isEmpty else { return ([], count) }
            let imagePaths = try imagePaths(db, matchingIDs: evictedIDs)
            _ = try ClipboardItem.filter(keys: evictedIDs).deleteAll(db)
            return (imagePaths, count - evictedIDs.count)
        }
        deleteImageFiles(atPaths: removedImagePaths)
        bumpVersion()

        // 运行期维护触发（每 N 次插入，与 6h 定时先到为准）
        maintenanceStateLock.lock()
        insertsSinceMaintenance += 1
        let shouldMaintain = insertsSinceMaintenance >= Self.maintenanceInsertThreshold
        if shouldMaintain {
            insertsSinceMaintenance = 0
        }
        maintenanceStateLock.unlock()
        if shouldMaintain { enqueueMaintenance(reason: "插入计数") }
        return count
    }

    /// 从 UserDefaults 读取最大记录数
    private func currentMaxItems() -> Int {
        let v = UserDefaults.standard.integer(forKey: "maxItems")
        return v > 0 ? v : AppConstants.maxItems
    }

    /// 启动时执行一次自动清理（后台队列：过期记录清理 + 孤儿图片扫描 + 空间回收）。
    /// 历史图片多时是大量文件 I/O，绝不能跑在主线程阻塞启动。
    func performStartupCleanup() {
        maintenanceQueue.asyncAfter(deadline: .now() + 2) { [weak self] in
            self?.enqueueMaintenance(reason: "启动")
        }
    }

    // MARK: - 运行期维护

    /// 菜单栏应用常年不重启，而清理/VACUUM/checkpoint 只在启动跑一次的话，
    /// freelist 空页与 WAL 高水位会随时间缓慢劣化——表现为越用越慢、重启才恢复。
    /// 这里挂周期维护：每 6 小时一次，或每 1000 次插入触发，两者先到为准。
    static let maintenanceInterval: TimeInterval = 6 * 3600
    static let maintenanceInsertThreshold = 1000
    let maintenanceQueue = DispatchQueue(label: "com.quork.store-maintenance", qos: .utility)
    let maintenanceStateLock = NSLock()
    var insertsSinceMaintenance = 0
    var maintenanceEnqueued = false

    /// 检查 hash 是否已存在（去重）
    func exists(hash: String, within window: TimeInterval = AppConstants.dedupWindow) throws -> Bool {
        let cutoff = Date().addingTimeInterval(-window)
        return try db.read { db in
            try ClipboardItem
                .filter(Column("hash") == hash && Column("timestamp") > cutoff)
                .fetchCount(db) > 0
        }
    }

    /// 按时间倒序加载历史（不含 rtf_data，见 listColumns）
    func loadItems(limit: Int = AppConstants.maxItems, offset: Int = 0) throws -> [ClipboardItem] {
        try db.read { db in
            try ClipboardItem
                .select(Self.listColumns)
                .order(Column("is_favorite").desc, Column("timestamp").desc)
                .limit(limit, offset: offset)
                .fetchAll(db)
        }
    }

    func loadPage(
        matching query: ClipboardItemQuery,
        limit: Int,
        offset: Int
    ) throws -> ClipboardItemPage {
        try db.read { db in
            var request = ClipboardItem.all()
            let keyword = query.normalizedKeyword
            if !keyword.isEmpty {
                request = request.filter(Column("preview").like("%\(keyword)%"))
            }
            if let type = query.type {
                request = request.filter(Column("type") == type.rawValue)
            }
            if query.favoriteOnly {
                request = request.filter(Column("is_favorite") == true)
            }

            let totalCount = try request.fetchCount(db)
            let items = try request
                .select(Self.listColumns)
                .order(Column("is_favorite").desc, Column("timestamp").desc)
                .limit(limit, offset: offset)
                .fetchAll(db)
            return ClipboardItemPage(items: items, totalCount: totalCount)
        }
    }

    /// 搜索（preview 字段 LIKE；不含 rtf_data）
    func search(keyword: String, type: ClipboardItemType? = nil, favoriteOnly: Bool = false, limit: Int = AppConstants.maxItems, offset: Int = 0) throws -> [ClipboardItem] {
        let pattern = "%\(keyword)%"
        return try db.read { db in
            var request = ClipboardItem
                .select(Self.listColumns)
                .filter(Column("preview").like(pattern))
            if let type = type {
                request = request.filter(Column("type") == type.rawValue)
            }
            if favoriteOnly {
                request = request.filter(Column("is_favorite") == true)
            }
            return try request
                .order(Column("is_favorite").desc, Column("timestamp").desc)
                .limit(limit, offset: offset)
                .fetchAll(db)
        }
    }

    /// 按类型筛选（不含 rtf_data）
    func loadByType(_ type: ClipboardItemType, favoriteOnly: Bool = false, limit: Int = AppConstants.maxItems, offset: Int = 0) throws -> [ClipboardItem] {
        try db.read { db in
            var request = ClipboardItem
                .select(Self.listColumns)
                .filter(Column("type") == type.rawValue)
            if favoriteOnly {
                request = request.filter(Column("is_favorite") == true)
            }
            return try request
                .order(Column("is_favorite").desc, Column("timestamp").desc)
                .limit(limit, offset: offset)
                .fetchAll(db)
        }
    }

    /// 只看收藏（按时间倒序；不含 rtf_data）
    func loadFavorites(limit: Int = AppConstants.maxItems, offset: Int = 0) throws -> [ClipboardItem] {
        try db.read { db in
            try ClipboardItem
                .select(Self.listColumns)
                .filter(Column("is_favorite") == true)
                .order(Column("timestamp").desc)
                .limit(limit, offset: offset)
                .fetchAll(db)
        }
    }

    /// 取完整记录（含 rtf_data）：列表查询裁掉了 BLOB 列，
    /// 复制/预览需要富文本时按 id 按需补查（低频路径）
    func loadFullItem(id: String) throws -> ClipboardItem? {
        try db.read { db in
            try ClipboardItem.fetchOne(db, key: id)
        }
    }

    /// 删除单条。返回被删除的记录，图片文件由调用方在撤销窗口结束后清理。
    @discardableResult
    func delete(id: String) throws -> ClipboardItem? {
        let removed = try db.write { db -> ClipboardItem? in
            guard let item = try ClipboardItem.fetchOne(db, key: id) else { return nil }
            _ = try ClipboardItem.deleteOne(db, key: id)
            return item
        }
        if removed != nil { bumpVersion() }
        return removed
    }

    /// 清理一条已不再需要撤销的图片记录对应的文件。
    func removeImageFile(for item: ClipboardItem) {
        removeImageFiles(for: [item])
    }

    /// 只删除应用自己生成的图片文件，绝不触碰普通文件记录指向的用户文件。
    func removeImageFiles(for items: [ClipboardItem]) {
        deleteImageFiles(atPaths: items.compactMap { $0.type == .image ? $0.dataPath : nil })
    }

    /// 在事务内查出指定记录（或筛选条件）中图片记录的文件路径，只物化路径字符串
    private func imagePaths(_ db: Database, matchingIDs ids: [String]) throws -> [String] {
        guard !ids.isEmpty else { return [] }
        let placeholders = ids.map { _ in "?" }.joined(separator: ",")
        return try String.fetchAll(
            db,
            sql: "SELECT data_path FROM items WHERE type = ? AND data_path IS NOT NULL AND id IN (\(placeholders))",
            arguments: StatementArguments([ClipboardItemType.image.rawValue] + ids)
        )
    }

    private func deleteImageFiles(atPaths paths: [String]) {
        guard !paths.isEmpty else { return }
        let dataDirectory = dataDirectory
            .appendingPathComponent(AppConstants.dataFolderName, isDirectory: true)
            .standardizedFileURL
        let dataPath = dataDirectory.path

        for path in paths {
            let fileURL = URL(fileURLWithPath: path).standardizedFileURL
            guard fileURL.path.hasPrefix(dataPath + "/") else {
                AppLog.store.warning("拒绝删除数据目录外的图片: \(fileURL.path)")
                continue
            }
            do {
                try FileManager.default.removeItem(at: fileURL)
            } catch CocoaError.fileNoSuchFile {
                // 文件已不存在，无需处理。
            } catch {
                AppLog.store.error("图片文件清理失败: \(error.localizedDescription)")
            }
        }
    }

    /// 切换收藏状态
    func toggleFavorite(id: String) throws {
        let changed = try db.write { db in
            try db.execute(
                sql: "UPDATE items SET is_favorite = NOT is_favorite WHERE id = ?",
                arguments: [id]
            )
            return db.changesCount > 0
        }
        if changed { bumpVersion() }
    }

    /// 清空全部（保留收藏）
    func clearAll(keepingFavorites: Bool = true) throws {
        let removedImagePaths = try db.write { db -> [String] in
            let sql = keepingFavorites
                ? "SELECT data_path FROM items WHERE type = ? AND data_path IS NOT NULL AND is_favorite = 0"
                : "SELECT data_path FROM items WHERE type = ? AND data_path IS NOT NULL"
            let paths = try String.fetchAll(
                db, sql: sql, arguments: [ClipboardItemType.image.rawValue]
            )
            let request = keepingFavorites
                ? ClipboardItem.filter(Column("is_favorite") == false)
                : ClipboardItem.all()
            _ = try request.deleteAll(db)
            return paths
        }
        deleteImageFiles(atPaths: removedImagePaths)
        bumpVersion()
    }

    /// 清理超过天数的记录（保留收藏）
    func cleanupOlderThan(days: Int) throws {
        guard days > 0 else { return }
        let cutoff = Date().addingTimeInterval(TimeInterval(-days * 86400))
        let removedImagePaths = try db.write { db -> [String] in
            let paths = try String.fetchAll(
                db,
                sql: "SELECT data_path FROM items WHERE type = ? AND data_path IS NOT NULL AND timestamp < ? AND is_favorite = 0",
                arguments: [ClipboardItemType.image.rawValue, cutoff]
            )
            let request = ClipboardItem.filter(Column("timestamp") < cutoff && Column("is_favorite") == false)
            _ = try request.deleteAll(db)
            return paths
        }
        deleteImageFiles(atPaths: removedImagePaths)
        bumpVersion()
        AppLog.store.info("已清理 \(days) 天前的记录")
    }

    /// 记录总数
    func count() throws -> Int {
        try db.read { db in
            try ClipboardItem.fetchCount(db)
        }
    }

    // MARK: - Snippets CRUD

    func loadSnippets() throws -> [ClipSnippet] {
        try db.read { db in
            try ClipSnippet
                .order(Column("sort_index").asc, Column("created_at").desc)
                .fetchAll(db)
        }
    }

    func saveSnippet(_ snippet: ClipSnippet) throws {
        try db.write { db in
            var copy = snippet
            try copy.insert(db)
        }
        bumpVersion()
    }

    func deleteSnippet(id: String) throws {
        try db.write { db in
            _ = try ClipSnippet.deleteOne(db, key: id)
        }
        bumpVersion()
    }
}
