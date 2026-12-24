import SwiftUI

/// 主窗口内容
struct MainWindow: View {
    @ObservedObject var viewModel: HistoryViewModel
    @ObservedObject var snippetVM: SnippetViewModel
    @ObservedObject var statsVM: StatsViewModel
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

            // 历史 / 快捷回复 / 统计 分段切换
            Picker("", selection: $viewModel.activeTab) {
                Text("历史").tag(PanelTab.history)
                Text("快捷回复").tag(PanelTab.snippets)
                Text("统计").tag(PanelTab.stats)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 6)
            .labelsHidden()

            if viewModel.activeTab == .history && viewModel.mergeSnapshot.isActive {
                mergeModeBanner
            }

            switch viewModel.activeTab {
            case .history:
                historyContent
            case .snippets:
                SnippetListView(viewModel: snippetVM)
                    .frame(maxHeight: .infinity)
            case .stats:
                StatsView(viewModel: statsVM)
            }

            if viewModel.activeTab == .history && viewModel.isSelectionMode {
                MultiSelectToolbar(viewModel: viewModel)
            }

            Divider()

            // 底部状态栏
            statusBar
        }
        .frame(minWidth: 420, minHeight: 360)
        .background(.regularMaterial)
        .overlay(alignment: .bottom) {
            VStack(spacing: 8) {
                if viewModel.showUndoToast {
                    undoToast
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if let message = viewModel.noticeMessage {
                    noticeToast(message)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .padding(.bottom, 40)
            .animation(.easeInOut(duration: 0.2), value: viewModel.showUndoToast)
            .animation(.easeInOut(duration: 0.2), value: viewModel.noticeMessage)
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

    private var mergeModeBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "text.badge.plus")
                .foregroundStyle(.blue)
            VStack(alignment: .leading, spacing: 2) {
                Text("连续复制合并中 · 已拼接 \(viewModel.mergeSnapshot.mergedCount) 段文本")
                    .font(.system(size: 11, weight: .medium))
                Text("继续按 ⌘C 会把文本追加到同一条记录")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("清空缓冲") { viewModel.resetMergeBuffer() }
                .buttonStyle(.borderless)
                .font(.system(size: 11))
            Button("完成") { viewModel.toggleMergeMode() }
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.blue.opacity(0.1))
    }

    /// 历史 Tab 内容（搜索 + 筛选 + 列表）
    private var historyContent: some View {
        Group {
            // 搜索栏 + 分页按钮（右侧紧凑）
            HStack(spacing: 6) {
                SearchBar(text: $viewModel.searchText)
                paginationControl
                Button {
                    viewModel.isSelectionMode ? viewModel.exitSelectionMode() : viewModel.enterSelectionMode()
                } label: {
                    Image(systemName: viewModel.isSelectionMode ? "checkmark.circle.fill" : "checkmark.circle")
                        .font(.system(size: 14))
                        .foregroundStyle(viewModel.isSelectionMode ? Color.accentColor : Color.secondary)
                        .frame(width: 24, height: 26)
                        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .help(viewModel.isSelectionMode ? "退出多选" : "多选批量操作")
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
                Text("点「去授权」→ 在系统提示里点「打开系统设置」→ 勾选 Quork")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("去授权") {
                // 面板不自动隐藏，用户回来还能看到状态变化；
                // 只弹唯一一次系统授权框（会直接把 Quork 加进辅助功能列表）
                (NSApp.delegate as? AppDelegate)?.suppressAutoHide = true
                permissions.requestAccessibility()
                permissions.startMonitoring()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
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
            Text(viewModel.undoMessage)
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

    private func noticeToast(_ message: String) -> some View {
        Text(message)
            .font(.system(size: 11))
            .lineLimit(2)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
            .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
            .padding(.horizontal, 20)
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
                            isSelectionMode: viewModel.isSelectionMode,
                            isChecked: viewModel.selectedIDs.contains(item.id),
                            onCopy: { viewModel.copyToClipboard(item) },
                            onPaste: { viewModel.copyAndPaste(item) },
                            onToggleFavorite: { viewModel.toggleFavorite(item) },
                            onDelete: { viewModel.delete(item) },
                            onToggleSelection: { viewModel.toggleSelection(item) },
                            onEnterSelectionMode: { viewModel.enterSelectionMode(anchoring: item) },
                            onExitSelectionMode: { viewModel.exitSelectionMode() },
                            onRowTap: { mods in viewModel.handleRowTap(item, index: index, modifiers: mods) }
                        )
                        .equatable()
                        .id(item.id)
                        Divider().padding(.leading, 48)
                    }
                }
                .onChange(of: viewModel.scrollRequest) { request in
                    if let request {
                        // 仅键盘导航触发滚动；anchor=nil 只在条目不可见时最小滚动，翻页到顶
                        proxy.scrollTo(request.targetID, anchor: request.toTop ? .top : nil)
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
            Text(statusBarText)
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

    private var statusBarText: String {
        switch viewModel.activeTab {
        case .history:
            return viewModel.isSelectionMode
                ? "已选 \(viewModel.selectedIDs.count) / 本页 \(viewModel.items.count) 条"
                : "\(viewModel.items.count) 条记录"
        case .snippets:
            return "\(snippetVM.snippets.count) 条模板"
        case .stats:
            return "今日复制 \(statsVM.stats.todayCount) 次"
        }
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
