import Foundation
import GRDB

struct BackupImportSummary: Equatable {
    let importedItems: Int
    let importedSnippets: Int
    let skippedItems: Int
}

extension ClipboardStore {
    /// 按 ID 集合加载完整记录（含 rtf_data），按时间升序返回，供多选合并/导出使用。
    func loadFullItems(ids: Set<String>) throws -> [ClipboardItem] {
        guard !ids.isEmpty else { return [] }
        return try db.read { db in
            try ClipboardItem
                .filter(keys: Array(ids))
                .order(Column("timestamp").asc, Column("id").asc)
                .fetchAll(db)
        }
    }

    /// 全量导出读取（含 rtf_data，最新在前）。
    func loadAllFullItems() throws -> [ClipboardItem] {
        try db.read { db in
            try ClipboardItem
                .order(Column("timestamp").desc, Column("id").asc)
                .fetchAll(db)
        }
    }

    /// 批量删除并返回被删除的完整记录（供撤销与延迟清理图片文件）。
    @discardableResult
    func deleteItems(ids: Set<String>) throws -> [ClipboardItem] {
        guard !ids.isEmpty else { return [] }
        let removed = try db.write { db -> [ClipboardItem] in
            let items = try ClipboardItem.filter(keys: Array(ids)).fetchAll(db)
            guard !items.isEmpty else { return [] }
            _ = try ClipboardItem.filter(keys: items.map(\.id)).deleteAll(db)
            return items
        }
        if !removed.isEmpty { bumpVersion() }
        return removed
    }

    /// 批量设置收藏状态。
    @discardableResult
    func setFavorite(ids: Set<String>, isFavorite: Bool) throws -> Int {
        guard !ids.isEmpty else { return 0 }
        let changes = try db.write { db in
            try ClipboardItem
                .filter(keys: Array(ids))
                .updateAll(db, Column("is_favorite").set(to: isFavorite))
        }
        if changes > 0 { bumpVersion() }
        return changes
    }

    /// 原地更新一条已存在的完整记录；若该 id 已不存在则返回 false（调用方可改为新建）。
    @discardableResult
    func updateFullItem(_ item: ClipboardItem) throws -> Bool {
        let updated = try db.write { db -> Bool in
            guard try ClipboardItem.fetchOne(db, key: item.id) != nil else { return false }
            var copy = item
            try copy.update(db)
            return true
        }
        if updated { bumpVersion() }
        return updated
    }

    /// 合并去重导入：与现有记录按 id 或 (hash, type, ±1s timestamp) 去重，
    /// 单个事务写入，不触发 maxItems 淘汰以免刚导入的历史被立即清理。
    /// 返回导入摘要与未落库的跳过记录（调用方据此清理为导入暂存的图片文件）。
    func importMerge(items: [ClipboardItem], snippets: [ClipSnippet]) throws -> (summary: BackupImportSummary, skipped: [ClipboardItem]) {
        let result = try db.write { db -> (summary: BackupImportSummary, skipped: [ClipboardItem]) in
            let existingRows = try Row.fetchAll(db, sql: "SELECT id, hash, type, timestamp FROM items")
            var existingIDs = Set(existingRows.map { $0["id"] as String })
            var timestampsByKey: [String: [Date]] = [:]
            for row in existingRows {
                let key = "\(row["hash"] as String)|\(row["type"] as String)"
                timestampsByKey[key, default: []].append(row["timestamp"])
            }

            var insertedCount = 0
            var skippedItems: [ClipboardItem] = []
            for item in items {
                let key = "\(item.contentHash)|\(item.type.rawValue)"
                let duplicateTime = timestampsByKey[key]?.contains {
                    abs($0.timeIntervalSince(item.timestamp)) <= 1.0
                } ?? false
                guard !existingIDs.contains(item.id), !duplicateTime else {
                    skippedItems.append(item)
                    continue
                }
                var copy = item
                try copy.insert(db)
                existingIDs.insert(item.id)
                timestampsByKey[key, default: []].append(item.timestamp)
                insertedCount += 1
            }

            let existingSnippetIDs = try Set(String.fetchAll(db, sql: "SELECT id FROM snippets"))
            var knownSnippetIDs = existingSnippetIDs
            var knownSnippetPairs = try Set(
                Row.fetchAll(db, sql: "SELECT title, content FROM snippets")
                    .map { "\($0["title"] as String)\u{1F}\($0["content"] as String)" }
            )
            var importedSnippets = 0
            for snippet in snippets {
                let pair = "\(snippet.title)\u{1F}\(snippet.content)"
                guard !knownSnippetIDs.contains(snippet.id), !knownSnippetPairs.contains(pair) else { continue }
                var copy = snippet
                try copy.insert(db)
                knownSnippetIDs.insert(snippet.id)
                knownSnippetPairs.insert(pair)
                importedSnippets += 1
            }

            return (BackupImportSummary(
                importedItems: insertedCount,
                importedSnippets: importedSnippets,
                skippedItems: skippedItems.count
            ), skippedItems)
        }
        if result.summary.importedItems > 0 || result.summary.importedSnippets > 0 {
            bumpVersion()
        }
        return result
    }
}
