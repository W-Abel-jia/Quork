import SwiftUI

/// 多选模式下的批量操作工具栏
struct MultiSelectToolbar: View {
    @ObservedObject var viewModel: HistoryViewModel

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Button(viewModel.isCurrentPageAllSelected ? "取消全选" : "全选本页") {
                    viewModel.toggleSelectAllOnPage()
                }
                .buttonStyle(.borderless)
                .font(.system(size: 11))

                Text("已选 \(viewModel.selectedIDs.count) 项")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)

                Spacer()

                Button("完成") {
                    viewModel.exitSelectionMode()
                }
                .buttonStyle(.borderless)
                .font(.system(size: 11))
            }

            HStack(spacing: 6) {
                Button("合并复制") { viewModel.mergeSelectedText(paste: false) }
                    .disabled(viewModel.selectedIDs.count < 2)
                Button("合并粘贴") { viewModel.mergeSelectedText(paste: true) }
                    .disabled(viewModel.selectedIDs.count < 2)
                Button("收藏") { viewModel.batchToggleFavorite() }
                    .disabled(viewModel.selectedIDs.isEmpty)
                Button("导出") { viewModel.exportSelected() }
                    .disabled(viewModel.selectedIDs.isEmpty)
                Button("删除", role: .destructive) { viewModel.batchDelete() }
                    .disabled(viewModel.selectedIDs.isEmpty)
                Spacer(minLength: 0)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .font(.system(size: 11))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.thinMaterial)
        .overlay(alignment: .top) { Divider() }
    }
}
