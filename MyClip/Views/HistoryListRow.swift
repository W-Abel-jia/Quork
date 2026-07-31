import SwiftUI

/// 单条剪贴板记录行（紧凑布局）
struct HistoryListRow: View {
    let item: ClipboardItem
    let index: Int              // 序号（0-based），显示为 index+1，第10条显示 0
    let isSelected: Bool
    let onCopy: () -> Void
    let onPaste: () -> Void
    let onToggleFavorite: () -> Void
    let onDelete: () -> Void

    @State private var isHoveringRow = false

    var body: some View {
        HStack(spacing: 10) {
            // 序号
            Text("\(index == 9 ? 0 : index + 1)")
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(isSelected ? .primary : .tertiary)
                .frame(width: 16, height: 20)

            // 图标/缩略图（按类型区分）
            leadingIcon

            // 内容预览
            Text(displayPreview)
                .font(.system(size: 13))
                .lineLimit(1)
                .truncationMode(.tail)
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)

            // 收藏按钮
            Button(action: onToggleFavorite) {
                Image(systemName: item.isFavorite ? "star.fill" : "star")
                    .foregroundStyle(item.isFavorite ? .yellow : .secondary)
                    .font(.system(size: 12))
            }
            .buttonStyle(.plain)
            .opacity(item.isFavorite ? 1 : 0.4)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(rowBackground)
        .contentShape(Rectangle())
        .onHover { isHoveringRow = $0 }
        .help(tooltipText)
        .contextMenu {
            Button("复制") { onCopy() }
            Button(item.isFavorite ? "取消收藏" : "收藏") { onToggleFavorite() }
            Divider()
            Button("删除", role: .destructive) { onDelete() }
        }
        .onTapGesture(count: 2) { onPaste() }
    }

    /// 左侧图标/缩略图（统一容器 28×28，视觉对齐）
    @ViewBuilder
    private var leadingIcon: some View {
        ZStack {
            switch item.type {
            case .image:
                if let thumb = loadThumbnail() {
                    Image(nsImage: thumb)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 20, height: 20)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                } else {
                    Image(systemName: "photo")
                        .font(.system(size: 14))
                        .foregroundStyle(.tint)
                }
            case .file:
                if let path = item.dataPath,
                   let icon = NSWorkspace.shared.icon(forFile: path) as NSImage? {
                    // NSWorkspace 图标自带 padding，缩到 20×20 视觉才和 SF Symbol 对齐
                    Image(nsImage: icon)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 20, height: 20)
                } else {
                    Image(systemName: "doc")
                        .font(.system(size: 14))
                        .foregroundStyle(.tint)
                }
            default:
                Image(systemName: item.type.iconName)
                    .font(.system(size: 14))
                    .foregroundStyle(.tint)
            }
        }
        .frame(width: 28, height: 28)  // 统一容器尺寸
    }

    /// 显示用预览文本
    private var displayPreview: String {
        switch item.type {
        case .image, .file:
            return item.preview  // 文件名
        default:
            return item.preview.isEmpty ? "(空)" : item.preview
        }
    }

    /// 行背景色
    private var rowBackground: Color {
        if isSelected {
            return Color.accentColor.opacity(0.2)
        } else if isHoveringRow {
            return Color.primary.opacity(0.06)
        } else {
            return Color.clear
        }
    }

    /// tooltip
    private var tooltipText: String {
        switch item.type {
        case .image:
            return "图片 · \(item.preview)"
        case .file:
            return "文件 · \(item.preview)"
        default:
            return item.content.count > 500
                ? String(item.content.prefix(500)) + "…"
                : item.content
        }
    }

    /// 从 dataPath 加载缩略图
    private func loadThumbnail() -> NSImage? {
        guard let path = item.dataPath else { return nil }
        guard let image = NSImage(contentsOfFile: path) else { return nil }
        let size = image.size
        let scale: CGFloat = min(100 / size.width, 100 / size.height, 1)
        let newSize = CGSize(width: size.width * scale, height: size.height * scale)
        return NSImage(size: newSize, flipped: false) { rect in
            image.draw(in: rect, from: NSRect(origin: .zero, size: size),
                       operation: .copy, fraction: 1)
            return true
        }
    }
}