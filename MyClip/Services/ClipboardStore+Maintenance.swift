import Foundation
import GRDB

extension ClipboardStore {
    func startPeriodicMaintenance() {
        scheduleMaintenanceCycle(after: Self.maintenanceInterval)
    }

    private func scheduleMaintenanceCycle(after interval: TimeInterval) {
        maintenanceQueue.asyncAfter(deadline: .now() + interval) { [weak self] in
            guard let self else { return }
            self.enqueueMaintenance(reason: "定时")
            self.scheduleMaintenanceCycle(after: Self.maintenanceInterval)
        }
    }

    func enqueueMaintenance(reason: String) {
        maintenanceStateLock.lock()
        guard !maintenanceEnqueued else {
            maintenanceStateLock.unlock()
            return
        }
        maintenanceEnqueued = true
        maintenanceStateLock.unlock()

        maintenanceQueue.async { [weak self] in
            guard let self else { return }
            self.runMaintenanceCycle(reason: reason)
            self.maintenanceStateLock.lock()
            self.maintenanceEnqueued = false
            self.maintenanceStateLock.unlock()
        }
    }

    private func runMaintenanceCycle(reason: String) {
        let days = UserDefaults.standard.integer(forKey: "autoCleanupDays")
        if days > 0 {
            try? cleanupOlderThan(days: days)
        }
        cleanupOrphanedImageFiles()
        vacuumIfBloated()
        try? db.writeWithoutTransaction { db in
            _ = try Row.fetchOne(db, sql: "PRAGMA wal_checkpoint(TRUNCATE)")
        }
        AppLog.store.debug("运行期维护完成（\(reason)）")
    }

    private func cleanupOrphanedImageFiles() {
        let dataDir = dataDirectory.appendingPathComponent(AppConstants.dataFolderName, isDirectory: true)
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dataDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return }

        let referenced = (try? db.read { db in
            try String.fetchAll(
                db,
                sql: "SELECT data_path FROM items WHERE type = ? AND data_path IS NOT NULL",
                arguments: [ClipboardItemType.image.rawValue]
            )
        }) ?? []
        let referencedPaths = Set(referenced.map { URL(fileURLWithPath: $0).standardizedFileURL.path })

        for file in files where !referencedPaths.contains(file.standardizedFileURL.path) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// 空间回收：达到上限后每次插入都要淘汰一条最旧记录，删掉的页进 freelist
    /// 而不归还文件（默认 auto_vacuum=NONE），久了库文件全是空页——实测用户库
    /// 19MB 里 97% 是空闲页，VACUUM 后 444KB。空页越多，未命中索引的扫描和
    /// 页缓存效率越差，所以定期回收。VACUUM 会重建整库，只在明显膨胀时做。
    private func vacuumIfBloated() {
        do {
            let stats = try db.read { db -> (pages: Int, free: Int) in
                let pages = try Int.fetchOne(db, sql: "PRAGMA page_count") ?? 0
                let free = try Int.fetchOne(db, sql: "PRAGMA freelist_count") ?? 0
                return (pages, free)
            }
            guard stats.pages > 2000, stats.free * 2 > stats.pages else { return }
            try db.writeWithoutTransaction { db in
                try db.execute(sql: "VACUUM")
                try db.execute(sql: "PRAGMA incremental_vacuum")
                _ = try Row.fetchOne(db, sql: "PRAGMA wal_checkpoint(TRUNCATE)")
            }
            let after = try db.read { db in try Int.fetchOne(db, sql: "PRAGMA page_count") ?? 0 }
            AppLog.store.info("已回收数据库空间: \(stats.pages) 页 → \(after) 页")
        } catch {
            AppLog.store.error("数据库空间回收失败: \(error.localizedDescription)")
        }
    }
}
