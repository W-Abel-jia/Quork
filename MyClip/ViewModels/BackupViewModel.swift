import AppKit
import Foundation
import UniformTypeIdentifiers

/// 历史备份/恢复 ViewModel：负责文件面板交互与状态展示，实际读写交给 HistoryBackupService。
@MainActor
final class BackupViewModel: ObservableObject {
    typealias SaveURLHandler = @MainActor (_ defaultName: String, _ anchorWindow: NSWindow?) async -> URL?
    typealias OpenURLHandler = @MainActor (_ anchorWindow: NSWindow?) async -> URL?

    @Published private(set) var isWorking = false
    @Published var statusMessage: String?
    @Published var errorMessage: String?

    var chooseSaveURL: SaveURLHandler
    var chooseOpenURL: OpenURLHandler
    var onHistoryImported: (() -> Void)?

    private let service: HistoryBackupService

    init(
        store: ClipboardStore,
        chooseSaveURL: @escaping SaveURLHandler = BackupViewModel.defaultSavePanel,
        chooseOpenURL: @escaping OpenURLHandler = BackupViewModel.defaultOpenPanel
    ) {
        self.service = HistoryBackupService(store: store)
        self.chooseSaveURL = chooseSaveURL
        self.chooseOpenURL = chooseOpenURL
    }

    func exportFullBackup(anchorWindow: NSWindow? = nil) {
        runExport(defaultName: defaultBackupFileName(), anchorWindow: anchorWindow, itemIDs: nil)
    }

    func exportItems(ids: Set<String>, anchorWindow: NSWindow? = nil, onNotice: ((String) -> Void)? = nil) {
        guard !ids.isEmpty else { return }
        runExport(
            defaultName: defaultBackupFileName(),
            anchorWindow: anchorWindow,
            itemIDs: ids,
            extraNotice: onNotice
        )
    }

    func importBackup(anchorWindow: NSWindow? = nil) {
        guard !isWorking else { return }
        isWorking = true
        statusMessage = nil
        errorMessage = nil
        let service = self.service
        Task {
            defer { isWorking = false }
            guard let url = await chooseOpenURL(anchorWindow) else { return }
            do {
                let summary = try await Task.detached(priority: .userInitiated) {
                    try service.importBackup(from: url)
                }.value
                var parts = ["新增 \(summary.importedItems) 条记录"]
                if summary.importedSnippets > 0 {
                    parts.append("\(summary.importedSnippets) 条模板")
                }
                let detail = summary.skippedItems > 0 ? "，跳过 \(summary.skippedItems) 条重复记录" : ""
                statusMessage = "导入完成：" + parts.joined(separator: "、") + detail
                onHistoryImported?()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func runExport(
        defaultName: String,
        anchorWindow: NSWindow?,
        itemIDs: Set<String>?,
        extraNotice: ((String) -> Void)? = nil
    ) {
        guard !isWorking else { return }
        isWorking = true
        statusMessage = nil
        errorMessage = nil
        let service = self.service
        Task {
            defer { isWorking = false }
            guard let url = await chooseSaveURL(defaultName, anchorWindow) else { return }
            do {
                try await Task.detached(priority: .userInitiated) {
                    try service.writeBackup(to: url, itemIDs: itemIDs)
                }.value
                let message = itemIDs != nil
                    ? "已导出 \(itemIDs?.count ?? 0) 条记录到 \(url.lastPathComponent)"
                    : "已导出完整备份到 \(url.lastPathComponent)"
                statusMessage = message
                extraNotice?(message)
            } catch {
                let message = "导出失败：\(error.localizedDescription)"
                errorMessage = message
                extraNotice?(message)
            }
        }
    }

    private func defaultBackupFileName() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "Quork-Backup-\(formatter.string(from: Date())).json"
    }

    private static func runSavePanel(_ panel: NSSavePanel, anchorWindow: NSWindow?) async -> URL? {
        NSApp.activate(ignoringOtherApps: true)
        let targetWindow = anchorWindow ?? NSApp.keyWindow
        if let window = targetWindow, window.isVisible {
            let response = await panel.beginSheetModal(for: window)
            return response == .OK ? panel.url : nil
        }
        panel.level = .modalPanel
        return panel.runModal() == .OK ? panel.url : nil
    }

    private static func defaultSavePanel(defaultName: String, anchorWindow: NSWindow?) async -> URL? {
        let panel = NSSavePanel()
        panel.title = "导出历史备份"
        panel.nameFieldStringValue = defaultName
        panel.allowedContentTypes = [UTType.json]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        return await runSavePanel(panel, anchorWindow: anchorWindow)
    }

    private static func defaultOpenPanel(anchorWindow: NSWindow?) async -> URL? {
        let panel = NSOpenPanel()
        panel.title = "导入历史备份"
        panel.allowedContentTypes = [UTType.json]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        NSApp.activate(ignoringOtherApps: true)
        let targetWindow = anchorWindow ?? NSApp.keyWindow
        if let window = targetWindow, window.isVisible {
            let response = await panel.beginSheetModal(for: window)
            return response == .OK ? panel.url : nil
        }
        panel.level = .modalPanel
        return panel.runModal() == .OK ? panel.url : nil
    }
}
