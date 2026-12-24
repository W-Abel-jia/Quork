import Foundation

struct ClipboardItemQuery: Equatable {
    var keyword = ""
    var type: ClipboardItemType?
    var favoriteOnly = false

    var normalizedKeyword: String {
        keyword.trimmingCharacters(in: .whitespaces)
    }
}

struct ClipboardItemPage {
    let items: [ClipboardItem]
    let totalCount: Int
}
