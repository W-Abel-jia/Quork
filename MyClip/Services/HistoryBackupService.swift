import Foundation

enum HistoryBackupError: LocalizedError, Equatable {
    case invalidJSON
    case unsupportedFormat
    case unsupportedVersion(Int)
    case corruptedItem(String)

    var errorDescription: String? {
        switch self {
        case .invalidJSON:
            return "文件不是有效的 Quork JSON 备份"
        case .unsupportedFormat:
            return "文件不是 Quork 备份格式"
        case .unsupportedVersion(let version):
            return "不支持的备份版本（\(version)），请升级 Quork"
        case .corruptedItem(let id):
            return "备份中的条目数据损坏（\(id)）"
        }
    }
}

/// JSON 备份导入/导出：负责编码解码与图片文件落盘，去重入库交给 ClipboardStore。
final class HistoryBackupService: @unchecked Sendable {
    private let store: ClipboardStore

    init(store: ClipboardStore) {
        self.store = store
    }

    func exportData(itemIDs: Set<String>? = nil, now: Date = Date()) throws -> Data {
        let items = try itemIDs.map { try store.loadFullItems(ids: $0) } ?? store.loadAllFullItems()
        let snippets = itemIDs == nil ? try store.loadSnippets() : nil
        let backupItems = items.map { item -> ClipboardBackupItem in
            var imageBase64: String?
            if item.type == .image,
               let path = item.dataPath ?? Optional(item.content),
               let fileData = try? Data(contentsOf: URL(fileURLWithPath: path)),
               fileData.count <= AppConstants.maxImageBytes {
                imageBase64 = fileData.base64EncodedString()
            }
            return ClipboardBackupItem(
                id: item.id,
                content: item.content,
                type: item.type,
                timestamp: item.timestamp,
                preview: item.preview,
                isFavorite: item.isFavorite,
                contentHash: item.contentHash,
                appSource: item.appSource,
                rtfDataBase64: item.rtfData?.base64EncodedString(),
                imageDataBase64: imageBase64
            )
        }
        let payload = ClipboardBackupFile(
            format: ClipboardBackupFile.formatIdentifier,
            version: ClipboardBackupFile.currentVersion,
            exportedAt: now,
            items: backupItems,
            snippets: snippets
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(payload)
    }

    func writeBackup(to url: URL, itemIDs: Set<String>? = nil) throws {
        let data = try exportData(itemIDs: itemIDs)
        try data.write(to: url, options: .atomic)
    }

    func importBackup(from url: URL) throws -> BackupImportSummary {
        let data = try Data(contentsOf: url)
        return try importBackup(data: data)
    }

    func importBackup(data: Data) throws -> BackupImportSummary {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let file = try? decoder.decode(ClipboardBackupFile.self, from: data) else {
            throw HistoryBackupError.invalidJSON
        }
        guard file.format == ClipboardBackupFile.formatIdentifier else {
            throw HistoryBackupError.unsupportedFormat
        }
        guard file.version == ClipboardBackupFile.currentVersion else {
            throw HistoryBackupError.unsupportedVersion(file.version)
        }

        var createdFiles: [String: URL] = [:]
        do {
            let items = try file.items.map { dto -> ClipboardItem in
                let rtfData: Data?
                if let rtfBase64 = dto.rtfDataBase64 {
                    guard let decoded = Data(base64Encoded: rtfBase64) else {
                        throw HistoryBackupError.corruptedItem(dto.id)
                    }
                    rtfData = decoded
                } else {
                    rtfData = nil
                }

                var item: ClipboardItem
                if dto.type == .image, let imageBase64 = dto.imageDataBase64 {
                    guard let imageData = Data(base64Encoded: imageBase64) else {
                        throw HistoryBackupError.corruptedItem(dto.id)
                    }
                    let fileURL = try writeImageFile(imageData)
                    createdFiles[dto.id] = fileURL
                    item = ClipboardItem(
                        imageDataPath: fileURL.path,
                        preview: dto.preview,
                        timestamp: dto.timestamp,
                        appSource: dto.appSource
                    )
                    item.id = dto.id
                    item.isFavorite = dto.isFavorite
                    item.contentHash = dto.contentHash
                } else {
                    item = ClipboardItem(
                        id: dto.id,
                        content: dto.content,
                        type: dto.type,
                        timestamp: dto.timestamp,
                        dataPath: dto.type == .file || dto.type == .image ? dto.content : nil,
                        preview: dto.preview,
                        isFavorite: dto.isFavorite,
                        contentHash: dto.contentHash,
                        appSource: dto.appSource,
                        rtfData: rtfData
                    )
                }
                return item
            }

            let result = try store.importMerge(items: items, snippets: file.snippets ?? [])
            let skippedIDs = Set(result.skipped.map(\.id))
            for (id, url) in createdFiles where skippedIDs.contains(id) {
                try? FileManager.default.removeItem(at: url)
            }
            return result.summary
        } catch {
            for url in createdFiles.values {
                try? FileManager.default.removeItem(at: url)
            }
            throw error
        }
    }

    private func writeImageFile(_ data: Data) throws -> URL {
        let dataDir = store.dataDirectory.appendingPathComponent(AppConstants.dataFolderName, isDirectory: true)
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        let fileURL = dataDir.appendingPathComponent("\(UUID().uuidString).png")
        try data.write(to: fileURL, options: .atomic)
        return fileURL
    }
}
