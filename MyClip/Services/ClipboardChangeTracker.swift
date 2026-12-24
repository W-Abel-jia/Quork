import Foundation

struct ClipboardChangeTracker {
    private(set) var lastChangeCount: Int
    private(set) var generation = 0
    private var lastHash = ""
    private var lastHashTime: Date = .distantPast

    init(changeCount: Int) {
        lastChangeCount = changeCount
    }

    mutating func advanceGeneration() {
        generation &+= 1
    }

    func isStale(changeCount: Int, generation: Int) -> Bool {
        generation != self.generation || changeCount <= lastChangeCount
    }

    mutating func absorb(changeCount: Int) {
        lastChangeCount = max(lastChangeCount, changeCount)
    }

    mutating func markHandled(changeCount: Int, generation: Int) {
        guard generation == self.generation else { return }
        absorb(changeCount: changeCount)
    }

    mutating func shouldInsert(
        hash: String,
        changeCount: Int,
        generation: Int,
        now: Date,
        dedupWindow: TimeInterval
    ) -> Bool {
        guard generation == self.generation, changeCount > lastChangeCount else { return false }
        absorb(changeCount: changeCount)
        if hash == lastHash && now.timeIntervalSince(lastHashTime) < dedupWindow {
            return false
        }
        lastHash = hash
        lastHashTime = now
        return true
    }
}
