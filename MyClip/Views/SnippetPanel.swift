import SwiftUI

/// 快捷回复模板列表（嵌入主面板的 snippets Tab）
///
/// 独立 SnippetPanel 已并入主面板（⑥）：本视图自包含搜索栏、添加 sheet、
/// 列表与键盘选中态，由 MainWindow 按 activeTab 嵌入。
struct SnippetListView: View {
    @ObservedObject var viewModel: SnippetViewModel
    @State private var showAddSheet = false
    @State private var newTitle = ""
    @State private var newContent = ""

    var body: some View {
        VStack(spacing: 0) {
            // 搜索栏 + 添加按钮
            HStack(spacing: 6) {
                SearchBar(text: $viewModel.searchText)
                Button {
                    showAddSheet = true
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("添加模板")
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)

            Divider()

            // 模板列表
            if viewModel.snippets.isEmpty {
                emptyState
            } else {
                listContent
            }
        }
        .sheet(isPresented: $showAddSheet) {
            addSheet
        }
        .onAppear {
            // 面板 orderOut/orderFront 会重复触发 onAppear：数据没变就跳过，
            // 真正的加载收口在 AppDelegate.showPanel
            viewModel.loadIfDataChanged()
        }
    }

    // MARK: - 列表

    private var listContent: some View {
        ScrollView {
            ScrollViewReader { proxy in
                LazyVStack(spacing: 0) {
                    ForEach(Array(viewModel.snippets.enumerated()), id: \.element.id) { index, snippet in
                        SnippetRow(
                            snippet: snippet,
                            index: index,
                            isSelected: viewModel.selectedIndex == index
                        ) {
                            viewModel.paste(snippet)
                        } onDelete: {
                            viewModel.delete(snippet)
                        }
                        .id(snippet.id)
                        Divider().padding(.leading, 48)
                    }
                }
                .onChange(of: viewModel.selectedIndex) { idx in
                    if let idx, idx < viewModel.snippets.count {
                        // 不加动画：连按 ↑↓ 时动画会排队发黏（与历史列表对齐）
                        proxy.scrollTo(viewModel.snippets[idx].id, anchor: .center)
                    }
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "text.bubble")
                .font(.system(size: 28))
                .foregroundStyle(.tertiary)
            Text(viewModel.searchText.isEmpty ? "还没有模板" : "没有匹配的模板")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            Text(viewModel.searchText.isEmpty ? "点右上角 + 添加" : "换个关键词")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.vertical, 30)
    }

    // MARK: - 添加模板 sheet

    private var addSheet: some View {
        VStack(spacing: 12) {
            Text("添加模板")
                .font(.system(size: 14, weight: .medium))

            TextField("标题", text: $newTitle)
                .textFieldStyle(.roundedBorder)

            TextEditor(text: $newContent)
                .font(.system(size: 13))
                .frame(minHeight: 80)
                .padding(4)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))

            HStack {
                Spacer()
                Button("取消") {
                    showAddSheet = false
                    newTitle = ""
                    newContent = ""
                }
                Button("保存") {
                    if !newTitle.isEmpty && !newContent.isEmpty {
                        viewModel.add(title: newTitle, content: newContent)
                        showAddSheet = false
                        newTitle = ""
                        newContent = ""
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(newTitle.isEmpty || newContent.isEmpty)
            }
        }
        .padding(16)
        .frame(width: 360)
    }
}

/// 单条模板行
private struct SnippetRow: View {
    let snippet: ClipSnippet
    let index: Int
    let isSelected: Bool
    let onPaste: () -> Void
    let onDelete: () -> Void

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 10) {
            // 序号（⌘数字快速粘贴提示，与历史列表一致）
            Text("\(index + 1)")
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(isSelected ? .primary : .tertiary)
                .frame(width: 16, height: 20)

            Image(systemName: "text.quote")
                .font(.system(size: 14))
                .foregroundStyle(.tint)
                .frame(width: 20, height: 20)

            VStack(alignment: .leading, spacing: 2) {
                Text(snippet.title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                Text(snippet.preview)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            isSelected
                ? Color.accentColor.opacity(0.2)
                : (isHovering ? Color.primary.opacity(0.06) : Color.clear)
        )
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .contextMenu {
            Button("粘贴") { onPaste() }
            Divider()
            Button("删除", role: .destructive) { onDelete() }
        }
        .onTapGesture(count: 2) { onPaste() }
    }
}
