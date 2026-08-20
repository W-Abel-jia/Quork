import SwiftUI
import AppKit

/// 条目预览面板（QuickLook 风格）
///
/// 以全面板覆盖层形式呈现（MainWindow .overlay），不新开窗口、不抢 key window，
/// 因此不会触发失焦自动隐藏。空格开关，Esc 关闭，↑↓ 联动切换条目。
struct ItemPreviewView: View {
    let item: ClipboardItem
    let onClose: () -> Void

    @State private var fullImage: NSImage?
    @State private var fileIcon: NSImage?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
            Divider()
            footer
        }
        .background(.regularMaterial)
        .task(id: item.id) {
            // 预览大图/文件图标走缓存 + 后台加载，不在 body 里同步读盘
            switch item.type {
            case .image:
                if let path = item.dataPath {
                    fullImage = await ThumbnailCache.shared.loadImage(forPath: path)
                }
            case .file:
                if let path = item.dataPath {
                    fileIcon = await ThumbnailCache.shared.loadIcon(forPath: path)
                }
            default:
                break
            }
        }
    }

    // MARK: - 头部

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: item.type.iconName)
                .font(.system(size: 12))
                .foregroundStyle(.tint)
            Text(item.type.displayName)
                .font(.system(size: 12, weight: .medium))
            Spacer()
            Text("空格关闭 · ↑↓ 切换")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
            Button(action: onClose) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    // MARK: - 内容

    @ViewBuilder
    private var content: some View {
        switch item.type {
        case .text, .link, .code:
            textContent
        case .image:
            imageContent
        case .file:
            fileContent
        }
    }

    private var textContent: some View {
        ScrollView {
            // 记录含 RTF 时按富文本渲染（还原字体/颜色），否则纯文本
            if let rtf = item.rtfData,
               let attr = NSAttributedString(rtf: rtf, documentAttributes: nil) {
                Text(AttributedString(attr))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            } else {
                Text(item.content)
                    .font(item.type == .code
                          ? .system(size: 12, design: .monospaced)
                          : .system(size: 13))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var imageContent: some View {
        Group {
            if let fullImage {
                Image(nsImage: fullImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .padding(12)
            } else {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var fileContent: some View {
        VStack(spacing: 12) {
            if let fileIcon {
                Image(nsImage: fileIcon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 64, height: 64)
            } else {
                Image(systemName: "doc")
                    .font(.system(size: 48))
                    .foregroundStyle(.tint)
            }
            Text(item.preview)
                .font(.system(size: 13, weight: .medium))
            Text(item.content)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
            Button("在 Finder 中显示") {
                NSWorkspace.shared.activateFileViewerSelecting(
                    [URL(fileURLWithPath: item.content)]
                )
            }
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.vertical, 24)
    }

    // MARK: - 底部元信息

    private var footer: some View {
        HStack(spacing: 8) {
            Text(Self.dateFormatter.string(from: item.timestamp))
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            if let source = item.appSource {
                Text("·")
                    .foregroundStyle(.tertiary)
                Text(source)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if item.type == .text || item.type == .link || item.type == .code {
                Text("\(item.content.count) 字")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()
}
