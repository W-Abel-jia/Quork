import SwiftUI

/// 主窗口内容
struct MainWindow: View {
    @ObservedObject var viewModel: HistoryViewModel
    @ObservedObject var snippetVM: SnippetViewModel
    @ObservedObject var permissions: PermissionsManager

    var body: some View {
        VStack(spacing: 0) {
            // 权限缺失提示
            if !permissions.hasAccessibilityPermission {
                permissionBanner
            }

            // 数据库降级提示（启动弹窗关掉后仍需常驻提醒：本次不持久化）
            if viewModel.isStoreDegraded {
                degradedBanner
            }

            // 安全输入模式提示（密码框/API Key 输入框：系统禁止自动粘贴）
            if viewModel.isSecureInputActive {
                secureInputBanner
            }

            // 历史 / 快捷回复 分段切换
            Picker("", selection: $viewModel.activeTab) {
                Text("历史").tag(PanelTab.history)
                Text("快捷回复").tag(PanelTab.snippets)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 6)
            .labelsHidden()

            if viewModel.activeTab == .history {
                historyContent
            } else {
                SnippetListView(viewModel: snippetVM)
                    .frame(maxHeight: .infinity)
            }

            Divider()

            // 底部状态栏
            statusBar
        }
        .frame(minWidth: 420, minHeight: 360)
        .background(.regularMaterial)
        .overlay(alignment: .bottom) {
            if viewModel.showUndoToast {
                undoToast
                    .padding(.bottom, 40)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .animation(.easeInOut(duration: 0.25), value: viewModel.showUndoToast)
            }
        }
        // 预览面板：全面板覆盖层，不新开窗口、不抢 key window。
        // 动画只绑定"开/关"（nil 性），↑↓ 联动切换条目时不跑 150ms 淡入淡出
        .overlay {
            if let item = viewModel.previewItem {
                ItemPreviewView(item: item) {
                    viewModel.closePreview()
                }
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.15), value: viewModel.previewItem != nil)
    }

    // MARK: - 子视图

    /// 历史 Tab 内容（搜索 + 筛选 + 列表）
    private var historyContent: some View {
        Group {
            // 搜索栏 + 分页按钮（右侧紧凑）
            HStack(spacing: 6) {
                SearchBar(text: $viewModel.searchText)
                paginationControl
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)

            // 类型筛选
            typeFilter

            Divider()

            // 历史列表
            if viewModel.items.isEmpty {
                emptyState
            } else {
                listContent
            }
        }
    }

    private var secureInputBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "lock.fill")
                .foregroundStyle(.blue)
            VStack(alignment: .leading, spacing: 2) {
                Text("当前输入框启用了安全输入（密码 / API Key）")
                    .font(.system(size: 12))
                Text("系统禁止自动粘贴：选中条目后回到输入框手动按 ⌘V")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.blue.opacity(0.1))
    }

    private var degradedBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "externaldrive.fill.badge.exclamationmark")
                .foregroundStyle(.red)
            VStack(alignment: .leading, spacing: 2) {
                Text("历史数据库打开失败，已进入临时模式")
                    .font(.system(size: 12))
                Text("本次会话的记录不会保存，重启 App 后丢失")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.red.opacity(0.1))
    }

    private var permissionBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("自动粘贴与访达剪切需要辅助功能权限")
                    .font(.system(size: 12))
                Text("点「去授权」→ 系统设置 → 隐私与安全性 → 辅助功能 → 勾选 Quork")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Text("开关明明是开的却还提示？重装后签名变了，旧记录已失效，点「修复」")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            VStack(spacing: 4) {
                Button("去授权") {
                    // 打开系统设置时面板不自动隐藏，用户回来还能看到
                    (NSApp.delegate as? AppDelegate)?.suppressAutoHide = true
                    permissions.openSystemAccessibilitySettings()
                    // 用户从设置回来后自动刷新
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                        permissions.refresh()
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("修复") {
                    AppDelegate.shared?.repairAccessibilityPermission()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.orange.opacity(0.1))
    }

    /// 翻页控制：‹ 1/10 ›（紧凑版）
    private var paginationControl: some View {
        HStack(spacing: 2) {
            Button(action: viewModel.prevPage) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 10, weight: .medium))
                    .frame(width: 18, height: 22)
            }
            .buttonStyle(.plain)
            .disabled(!viewModel.canPrev)
            .opacity(viewModel.canPrev ? 1 : 0.3)

            Text("\(viewModel.currentPage + 1)/\(viewModel.totalPages)")
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 28)

            Button(action: viewModel.nextPage) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .medium))
                    .frame(width: 18, height: 22)
            }
            .buttonStyle(.plain)
            .disabled(!viewModel.canNext)
            .opacity(viewModel.canNext ? 1 : 0.3)
        }
        .padding(.horizontal, 4)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 6))
    }

    /// 删除撤销 toast
    private var undoToast: some View {
        HStack(spacing: 8) {
            Text("已删除")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Spacer()
            Button("撤销") {
                viewModel.undoDelete()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(width: 200)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .shadow(color: .black.opacity(0.15), radius: 8, y: 2)
    }

    private var typeFilter: some View {
        // 收藏与类型筛选是互斥的 Tab 关系（与搜索词可叠加）：
        // 选中态必须互斥展示，否则收藏开启时"全部"也亮着，看起来像两个都选中
        HStack(spacing: 6) {
            FilterChip(title: "收藏", systemImage: "star.fill",
                       isSelected: viewModel.showFavoritesOnly) {
                viewModel.showFavoritesOnly.toggle()
                if viewModel.showFavoritesOnly {
                    viewModel.selectedType = nil
                }
            }
            FilterChip(title: "全部",
                       isSelected: viewModel.selectedType == nil && !viewModel.showFavoritesOnly) {
                viewModel.selectedType = nil
                viewModel.showFavoritesOnly = false
            }
            ForEach(ClipboardItemType.allCases, id: \.self) { type in
                FilterChip(title: type.displayName,
                           isSelected: viewModel.selectedType == type && !viewModel.showFavoritesOnly) {
                    viewModel.selectedType = viewModel.selectedType == type ? nil : type
                    viewModel.showFavoritesOnly = false
                }
            }
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    private var listContent: some View {
        ScrollView {
            ScrollViewReader { proxy in
                LazyVStack(spacing: 0) {
                    ForEach(Array(viewModel.items.enumerated()), id: \.element.id) { index, item in
                        HistoryListRow(
                            item: item,
                            index: index,
                            isSelected: viewModel.selectedIndex == index,
                            onCopy: { viewModel.copyToClipboard(item) },
                            onPaste: { viewModel.copyAndPaste(item) },
                            onToggleFavorite: { viewModel.toggleFavorite(item) },
                            onDelete: { viewModel.delete(item) }
                        )
                        .id(item.id)
                        Divider().padding(.leading, 48)
                    }
                }
                .onChange(of: viewModel.selectedIndex) { idx in
                    if let idx = idx, idx < viewModel.items.count {
                        // 不加 withAnimation：翻页时 reload 会把选中重置到第 0 条，
                        // 每次翻页都跑一遍 0.15s 滚动动画（连按 ←→ 时动画排队），
                        // 是"翻页发黏"的直接来源；瞬时滚动反而更跟手
                        proxy.scrollTo(viewModel.items[idx].id, anchor: .center)
                    }
                }
            }
        }
    }

    private var emptyStateTitle: String {
        if viewModel.showFavoritesOnly { return "还没有收藏" }
        return viewModel.searchText.isEmpty ? "还没有剪贴板记录" : "没有匹配的结果"
    }

    private var emptyStateHint: String {
        if viewModel.showFavoritesOnly { return "右键或行星标收藏常用内容" }
        return viewModel.searchText.isEmpty ? "复制点东西试试" : "换个关键词"
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "clipboard")
                .font(.system(size: 36))
                .foregroundStyle(.tertiary)
            Text(emptyStateTitle)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            Text(emptyStateHint)
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.vertical, 40)
    }

    private var statusBar: some View {
        HStack(spacing: 8) {
            Text(viewModel.activeTab == .history
                 ? "\(viewModel.items.count) 条记录"
                 : "\(snippetVM.snippets.count) 条模板")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer()
            // 设置按钮
            Button {
                AppLog.ui.info("齿轮按钮被点击")
                AppDelegate.shared?.openSettings()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)  // 扩大点击区域
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if viewModel.activeTab == .history {
                Button("清空") {
                    viewModel.clearAll()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(viewModel.items.isEmpty)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
}

/// 筛选小芯片
private struct FilterChip: View {
    let title: String
    var systemImage: String? = nil
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 9))
                }
                Text(title)
            }
            .font(.system(size: 11))
            // 面板变窄时 SwiftUI 会压缩 chip 让文字换行（"收藏"变竖排、图标顶到上方），
            // lineLimit(1) + fixedSize 强制单行自适应，宁可溢出也不变形
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(isSelected ? Color.accentColor.opacity(0.2) : Color.clear,
                        in: Capsule())
            .foregroundStyle(isSelected ? .primary : .secondary)
        }
        .buttonStyle(.plain)
    }
}
