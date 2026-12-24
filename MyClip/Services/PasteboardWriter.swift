import AppKit

final class PasteboardWriter: @unchecked Sendable {
    private enum Payload {
        case text(String, richText: Data?)
        case image(Data)
        case file(URL)
    }

    private let store: ClipboardStore
    private weak var monitor: ClipboardMonitor?
    private let pasteboard: NSPasteboard

    init(
        store: ClipboardStore,
        monitor: ClipboardMonitor?,
        pasteboard: NSPasteboard = .general
    ) {
        self.store = store
        self.monitor = monitor
        self.pasteboard = pasteboard
    }

    func write(
        _ item: ClipboardItem,
        completion: @escaping @MainActor (Bool) -> Void
    ) {
        let store = self.store
        Task.detached(priority: .userInitiated) {
            let payload = Self.preparePayload(for: item, store: store)
            await MainActor.run {
                guard let payload else {
                    completion(false)
                    return
                }
                self.commit(payload)
                self.monitor?.absorbChangeCount()
                completion(true)
            }
        }
    }

    /// 写入纯文本（用于多选合并复制/粘贴），不携带富文本格式。
    func writePlainText(
        _ text: String,
        completion: @escaping @MainActor (Bool) -> Void
    ) {
        Task.detached(priority: .userInitiated) {
            let finalText = UserDefaults.standard.bool(forKey: "trimWhitespaceOnCopy")
                ? text.trimmingCharacters(in: .whitespacesAndNewlines)
                : text
            await MainActor.run {
                self.pasteboard.clearContents()
                self.pasteboard.setString(finalText, forType: .string)
                self.monitor?.absorbChangeCount()
                completion(true)
            }
        }
    }

    private static func preparePayload(
        for item: ClipboardItem,
        store: ClipboardStore
    ) -> Payload? {
        switch item.type {
        case .text, .link, .code:
            var text = item.content
            if UserDefaults.standard.bool(forKey: "trimWhitespaceOnCopy") {
                text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            var richText = item.rtfData
            if UserDefaults.standard.bool(forKey: "preserveRichText"), richText == nil {
                richText = try? store.loadFullItem(id: item.id)?.rtfData
            }
            return .text(text, richText: richText)
        case .image:
            guard let path = item.dataPath else { return nil }
            do {
                return .image(try Data(contentsOf: URL(fileURLWithPath: path)))
            } catch {
                AppLog.ui.warning("图片文件已缺失，取消复制（保留当前剪贴板）: \(item.preview)")
                return nil
            }
        case .file:
            let url = URL(fileURLWithPath: item.content)
            guard FileManager.default.fileExists(atPath: url.path) else {
                AppLog.ui.warning("文件已不存在，取消复制（保留当前剪贴板）: \(item.preview)")
                return nil
            }
            return .file(url)
        }
    }

    @MainActor
    private func commit(_ payload: Payload) {
        pasteboard.clearContents()
        switch payload {
        case .text(let text, let richText):
            pasteboard.setString(text, forType: .string)
            if let richText {
                pasteboard.setData(richText, forType: .rtf)
            }
        case .image(let data):
            pasteboard.setData(data, forType: .png)
        case .file(let url):
            pasteboard.writeObjects([url as NSURL])
        }
    }
}
