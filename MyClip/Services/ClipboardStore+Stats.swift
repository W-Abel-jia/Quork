import Foundation
import GRDB

extension ClipboardStore {
    /// 聚合历史统计：概览计数、近 7 天趋势、类型分布、Top 8 来源。
    func loadStats(now: Date = Date(), calendar: Calendar = .current) throws -> ClipboardStats {
        let todayStart = calendar.startOfDay(for: now)
        let weekStart = calendar.date(byAdding: .day, value: -6, to: todayStart) ?? todayStart
        let tomorrowStart = calendar.date(byAdding: .day, value: 1, to: todayStart) ?? now

        return try db.read { db in
            var stats = ClipboardStats()
            stats.totalCount = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM items") ?? 0
            stats.favoriteCount = try Int.fetchOne(
                db, sql: "SELECT COUNT(*) FROM items WHERE is_favorite = 1"
            ) ?? 0

            let dayBuckets = (0..<7).compactMap { offset -> Date? in
                calendar.date(byAdding: .day, value: offset, to: weekStart)
            }
            var dayCounts = Array(repeating: 0, count: dayBuckets.count)
            var typeCounts = Dictionary(uniqueKeysWithValues: ClipboardItemType.allCases.map { ($0, 0) })
            var sourceCounts: [String: Int] = [:]

            let rows = try Row.fetchAll(
                db,
                sql: "SELECT timestamp, type, app_source FROM items WHERE timestamp >= ?",
                arguments: [weekStart]
            )
            for row in rows {
                let ts: Date = row["timestamp"]
                guard ts < tomorrowStart else { continue }
                if ts >= todayStart { stats.todayCount += 1 }
                stats.weekCount += 1

                let dayOffset = calendar.dateComponents([.day], from: weekStart, to: calendar.startOfDay(for: ts)).day ?? -1
                if dayCounts.indices.contains(dayOffset) {
                    dayCounts[dayOffset] += 1
                }
                if let typeStr: String = row["type"], let type = ClipboardItemType(rawValue: typeStr) {
                    typeCounts[type, default: 0] += 1
                }
                if let source: String = row["app_source"], !source.isEmpty {
                    sourceCounts[source, default: 0] += 1
                }
            }

            stats.dailyCounts = zip(dayBuckets, dayCounts).map { ClipboardStats.DayCount(date: $0, count: $1) }
            stats.typeCounts = ClipboardItemType.allCases.map {
                ClipboardStats.TypeCount(type: $0, count: typeCounts[$0] ?? 0)
            }
            stats.topSources = sourceCounts
                .sorted { lhs, rhs in
                    lhs.value != rhs.value ? lhs.value > rhs.value : lhs.key < rhs.key
                }
                .prefix(8)
                .map { ClipboardStats.SourceCount(source: $0.key, count: $0.value) }
            return stats
        }
    }
}
