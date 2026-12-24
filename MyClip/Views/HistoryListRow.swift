import SwiftUI

/// 单条剪贴板记录行（紧凑布局）
struct HistoryListRow: View, Equatable {
    let item: ClipboardItem
    let index: Int              // 序号（0-based），显示为 index+1，第10条显示 0
    let isSelected: Bool
    var isSelectionMode: Bool = false
    var isChecked: Bool = false
    let onCopy: () -> Void
    let onPaste: () -> Void
    let onToggleFavorite: () -> Void
    let onDelete: () -> Void
    var onToggleSelection: () -> Void = {}
    var onEnterSelectionMode: () -> Void = {}
    var onExitSelectionMode: () -> Void = {}
    var onRowTap: (NSEvent.ModifierFlags) -> Void = { _ in }

    @State private var isHoveringRow = false
    @State private var thumbnail: NSImage?
    @State private var fileIcon: NSImage?
    @State private var sourceIcon: NSImage?

    static func == (lhs: HistoryListRow, rhs: HistoryListRow) -> Bool {
        lhs.index == rhs.index
            && lhs.item.id == rhs.item.id
            && lhs.item.contentHash == rhs.item.contentHash
            && lhs.item.timestamp == rhs.item.timestamp
            && lhs.item.preview == rhs.item.preview
            && lhs.item.isFavorite == rhs.item.isFavorite
            && lhs.item.type == rhs.item.type
            && lhs.item.dataPath == rhs.item.dataPath
            && lhs.item.appSource == rhs.item.appSource
            && lhs.isSelected == rhs.isSelected
            && lhs.isSelectionMode == rhs.isSelectionMode
            && lhs.isChecked == rhs.isChecked
    }

    var body: some View {
        HStack(spacing: 10) {
            if isSelectionMode {
                Button(action: onToggleSelection) {
                    Image(systemName: isChecked ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 14))
                        .foregroundStyle(isChecked ? Color.accentColor : Color.secondary)
                        .frame(width: 16, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                Text("\(index + 1)")
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(isSelected ? .primary : .tertiary)
                    .frame(width: 16, height: 20)
            }

            // 中间主体区域（不含任何按钮）：点击事件由 AppKit 直接分发，零延迟且无手势冲突
            HStack(spacing: 10) {
                leadingIcon

                Text(displayPreview)
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if let sourceIcon {
                    Image(nsImage: sourceIcon)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 14, height: 14)
                        .opacity(0.6)
                        .help(item.appSource ?? "")
                }
            }
            .overlay(
                RowClickOverlay(
                    onSingleClick: { modifiers in onRowTap(modifiers) },
                    onDoubleClick: {
                        if isSelectionMode {
                            // 第一次 mouseDown 已完成勾选切换，双击第二次不重复翻转
                        } else {
                            onPaste()
                        }
                    }
                )
            )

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
            if isSelectionMode {
                Button(isChecked ? "取消勾选" : "勾选") { onToggleSelection() }
                Button("退出多选") { onExitSelectionMode() }
                Divider()
            } else {
                Button("进入多选") { onEnterSelectionMode() }
            }
            // 文本类明示"纯文本"：Quork 入库时只存 .string，复制永不带格式
            switch item.type {
            case .text, .link, .code:
                Button("复制为纯文本") { onCopy() }
            default:
                Button("复制") { onCopy() }
            }
            Button(item.isFavorite ? "取消收藏" : "收藏") { onToggleFavorite() }
            Divider()
            Button("删除", role: .destructive) { onDelete() }
        }
        // 后台加载缩略图/文件图标；dataPath 变化（翻页/刷新复用 cell）时自动重载
        .task(id: item.dataPath) {
            if let path = item.dataPath {
                switch item.type {
                case .image:
                    thumbnail = await ThumbnailCache.shared.loadThumbnail(forPath: path)
                case .file:
                    fileIcon = await ThumbnailCache.shared.loadIcon(forPath: path)
                default:
                    break
                }
            }
            // 来源图标：只对 bundle id 格式（含 "."）反查，旧格式（App 名）跳过
            if sourceIcon == nil, let source = item.appSource, source.contains(".") {
                sourceIcon = await ThumbnailCache.shared.loadAppIcon(forBundleID: source)
            }
        }
    }

    /// 左侧图标/缩略图（统一容器 28×28，视觉对齐）
    @ViewBuilder
    private var leadingIcon: some View {
        ZStack {
            switch item.type {
            case .image:
                // body 只读内存缓存（.task 异步填充），绝不在这里同步读盘
                if let thumb = thumbnail {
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
                if let icon = fileIcon {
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
        if isSelectionMode && isChecked {
            return Color.accentColor.opacity(0.16)
        } else if isSelected {
            return Color.accentColor.opacity(0.2)
        } else if isHoveringRow {
            return Color.primary.opacity(0.06)
        } else {
            return Color.clear
        }
    }

    /// tooltip（直接用 preview 字段——它在入库时已截断到 200 字。
    /// 旧实现每次行渲染都对 content 做一次 500 字截断拷贝，翻页/选中都要为每行付一次）
    private var tooltipText: String {
        switch item.type {
        case .image:
            return "图片 · \(item.preview)"
        case .file:
            return "文件 · \(item.preview)"
        default:
            return item.preview.isEmpty ? "(空)" : item.preview
        }
    }

}
