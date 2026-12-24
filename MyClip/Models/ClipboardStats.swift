import Foundation

struct ClipboardStats: Equatable {
    struct DayCount: Equatable, Identifiable {
        let date: Date
        let count: Int
        var id: Date { date }
    }

    struct TypeCount: Equatable, Identifiable {
        let type: ClipboardItemType
        let count: Int
        var id: String { type.rawValue }
    }

    struct SourceCount: Equatable, Identifiable {
        let source: String
        let count: Int
        var id: String { source }
    }

    var todayCount = 0
    var weekCount = 0
    var totalCount = 0
    var favoriteCount = 0
    var dailyCounts: [DayCount] = []
    var typeCounts: [TypeCount] = []
    var topSources: [SourceCount] = []
}
