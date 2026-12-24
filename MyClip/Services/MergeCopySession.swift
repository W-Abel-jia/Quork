import Foundation

enum MergeIngestAction: Equatable {
    /// 合并未开启，走普通入库
    case passThrough
    /// 开启合并后的第一段文本：先正常新建记录，再绑定到会话
    case insertFirst(text: String)
    /// 后续文本：拼接进当前合并记录并更新其正文
    case append(combinedText: String, itemID: String)
}

struct MergeCopySnapshot: Equatable {
    var isActive = false
    var mergedCount = 0
    var mergedItemID: String?
}

/// 实时连续复制合并的纯状态机（不含 I/O，便于单元测试）。
/// 非文本条目由调用方直接跳过（不调用 ingest），因此不会打断文本合并缓冲。
struct MergeCopySession {
    static let maxMergedCharacters = 200_000

    private(set) var snapshot = MergeCopySnapshot()
    private(set) var bufferText = ""

    var isActive: Bool { snapshot.isActive }

    mutating func start() {
        snapshot = MergeCopySnapshot(isActive: true, mergedCount: 0, mergedItemID: nil)
        bufferText = ""
    }

    mutating func stop() {
        snapshot = MergeCopySnapshot()
        bufferText = ""
    }

    mutating func resetBuffer() {
        let active = snapshot.isActive
        snapshot = MergeCopySnapshot(isActive: active, mergedCount: 0, mergedItemID: nil)
        bufferText = ""
    }

    mutating func ingest(text: String, separator: String) -> MergeIngestAction {
        guard snapshot.isActive else { return .passThrough }
        guard let itemID = snapshot.mergedItemID, !bufferText.isEmpty else {
            return .insertFirst(text: text)
        }
        let combined = bufferText + separator + text
        // 超过长度上限时另起一条新合并记录，避免无限膨胀
        guard combined.count <= Self.maxMergedCharacters else {
            return .insertFirst(text: text)
        }
        return .append(combinedText: combined, itemID: itemID)
    }

    /// 入库（或拼接落库）成功后回写绑定信息
    mutating func bind(itemID: String, text: String, count: Int) {
        guard snapshot.isActive else { return }
        snapshot.mergedItemID = itemID
        snapshot.mergedCount = count
        bufferText = text
    }
}
