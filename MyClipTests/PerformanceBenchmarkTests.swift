import Combine
import Foundation
import XCTest
@testable import Quork

@MainActor
final class PerformanceBenchmarkTests: XCTestCase {
    private var tempDir: String!
    private var savedMaxItems: Any?

    override func setUp() {
        super.setUp()
        tempDir = NSTemporaryDirectory() + "quork-perf-test-\(UUID().uuidString)"
        setenv("QUORK_DATA_DIR", tempDir, 1)
        savedMaxItems = UserDefaults.standard.object(forKey: "maxItems")
    }

    override func tearDown() {
        if let savedMaxItems {
            UserDefaults.standard.set(savedMaxItems, forKey: "maxItems")
        } else {
            UserDefaults.standard.removeObject(forKey: "maxItems")
        }
        try? FileManager.default.removeItem(atPath: tempDir)
        super.tearDown()
    }

    func testEvictionAndCleanupPerformance() throws {
        UserDefaults.standard.set(50, forKey: "maxItems")
        let store = try ClipboardStore()
        let rtf = Data(repeating: 0x5a, count: 256 * 1024)
        for i in 0..<50 {
            try store.insert(ClipboardItem(text: "seed \(i)", rtfData: rtf))
        }

        let evictStart = CFAbsoluteTimeGetCurrent()
        for i in 0..<50 {
            try store.insert(ClipboardItem(text: "evict \(i)", rtfData: rtf))
        }
        let evictMs = (CFAbsoluteTimeGetCurrent() - evictStart) * 1000
        XCTAssertEqual(try store.count(), 50)
        print(String(format: "[BENCH] store_evict_50_rows_256KB_rtf_ms=%.2f", evictMs))

        let cleanupStart = CFAbsoluteTimeGetCurrent()
        try store.clearAll(keepingFavorites: false)
        let cleanupMs = (CFAbsoluteTimeGetCurrent() - cleanupStart) * 1000
        print(String(format: "[BENCH] store_clear_50_rows_256KB_rtf_ms=%.2f", cleanupMs))
    }

    func testSelectionMutationPerformance() async throws {
        let store = try ClipboardStore()
        for i in 0..<20 {
            try store.insert(ClipboardItem(text: "item \(i)"))
        }
        let vm = HistoryViewModel(store: store)
        let loaded = expectation(description: "loaded page")
        var cancellable: AnyCancellable?
        cancellable = vm.$items.sink { items in
            if items.count == 10 {
                cancellable?.cancel()
                loaded.fulfill()
            }
        }
        vm.loadAll()
        await fulfillment(of: [loaded], timeout: 2)

        let toggleStart = CFAbsoluteTimeGetCurrent()
        for _ in 0..<5_000 {
            if let item = vm.items.first {
                vm.toggleSelection(item)
            }
        }
        let toggleMs = (CFAbsoluteTimeGetCurrent() - toggleStart) * 1000
        print(String(format: "[BENCH] vm_toggle_selection_5000_ms=%.2f", toggleMs))
    }
}
