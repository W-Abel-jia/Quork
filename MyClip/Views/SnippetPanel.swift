import SwiftUI

/// 快捷回复模板面板
struct SnippetPanel: View {
    @ObservedObject var viewModel: SnippetViewModel
    @State private var showAddSheet = false
    @State private var newTitle = ""
    @State private var newContent = ""

    var body: some View {
        VStack(spacing: 0) {
            // 标题
            HStack {
                Text("快捷回复")
                    .font(.system(size: 14, weight: .medium))
                Spacer()
                Button {
                    showAddSheet = true
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 13, weight: .medium))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            // 搜索栏
            SearchBar(text: $viewModel.searchText)
                .padding(.horizontal, 12)
                .padding(.bottom, 8)

            Divider()

            // 模板列表
            if viewModel.snippets.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "text.bubble")
                        .font(.system(size: 28))
                        .foregroundStyle(.tertiary)
                    Text("还没有模板")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                    Text("点右上角 + 添加")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.vertical, 30)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(viewModel.snippets) { snippet in
                            SnippetRow(snippet: snippet) {
                                viewModel.paste(snippet)
                            } onDelete: {
                                viewModel.delete(snippet)
                            }
                            Divider().padding(.leading, 12)
                        }
                    }
                }
            }
        }
        .frame(minWidth: 380, minHeight: 360)
        .background(.regularMaterial)
        .sheet(isPresented: $showAddSheet) {
            addSheet
        }
        .onAppear {
            viewModel.loadAll()
        }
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
    let onPaste: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 10) {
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
        .contentShape(Rectangle())
        .contextMenu {
            Button("粘贴") { onPaste() }
            Divider()
            Button("删除", role: .destructive) { onDelete() }
        }
        .onTapGesture(count: 2) { onPaste() }
    }
}