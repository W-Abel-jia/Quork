import Foundation

@MainActor
final class StatsViewModel: ObservableObject {
    @Published private(set) var stats = ClipboardStats()
    @Published private(set) var isLoading = false

    private let store: ClipboardStore
    private var lastLoadedVersion = -1
    private var requestGeneration = 0

    init(store: ClipboardStore) {
        self.store = store
    }

    func loadIfNeeded() {
        guard store.dataVersion != lastLoadedVersion || stats.dailyCounts.isEmpty else { return }
        reload()
    }

    func reload() {
        let store = self.store
        let versionNow = store.dataVersion
        requestGeneration += 1
        let gen = requestGeneration
        isLoading = true
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                let result = try store.loadStats()
                await MainActor.run {
                    guard self.requestGeneration == gen else { return }
                    self.stats = result
                    self.lastLoadedVersion = versionNow
                    self.isLoading = false
                }
            } catch {
                AppLog.ui.error("加载统计失败: \(error.localizedDescription)")
                await MainActor.run {
                    guard self.requestGeneration == gen else { return }
                    self.isLoading = false
                }
            }
        }
    }
}
