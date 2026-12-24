import AppKit
import SwiftUI

/// 统计 Tab：概览卡片、近 7 天趋势、类型分布与常用来源
struct StatsView: View {
    @ObservedObject var viewModel: StatsViewModel
    @State private var sourceNames: [String: String] = [:]

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "M/d"
        return formatter
    }()

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                overviewGrid
                if viewModel.stats.totalCount == 0 {
                    emptyState
                } else {
                    trendCard
                    typeDistributionCard
                    sourceRankingCard
                }
            }
            .padding(12)
        }
        .onAppear { viewModel.loadIfNeeded() }
        .task(id: viewModel.stats.topSources) {
            await resolveSourceNames()
        }
    }

    // MARK: - 概览卡片

    private var overviewGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
            StatCard(title: "今日复制", value: viewModel.stats.todayCount, systemImage: "bolt.fill", tint: .blue)
            StatCard(title: "近 7 天", value: viewModel.stats.weekCount, systemImage: "calendar", tint: .green)
            StatCard(title: "历史总数", value: viewModel.stats.totalCount, systemImage: "tray.full.fill", tint: .purple)
            StatCard(title: "收藏", value: viewModel.stats.favoriteCount, systemImage: "star.fill", tint: .orange)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "chart.bar")
                .font(.system(size: 32))
                .foregroundStyle(.tertiary)
            Text("还没有统计数据")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
            Text("复制一些内容后再来看看")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
    }

    // MARK: - 近 7 天趋势

    private var trendCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "近 7 天复制趋势", systemImage: "chart.bar.fill")
            let maxCount = max(1, viewModel.stats.dailyCounts.map(\.count).max() ?? 1)
            GeometryReader { geo in
                HStack(alignment: .bottom, spacing: 10) {
                    ForEach(viewModel.stats.dailyCounts) { day in
                        VStack(spacing: 4) {
                            Text("\(day.count)")
                                .font(.system(size: 9).monospacedDigit())
                                .foregroundStyle(.secondary)
                            RoundedRectangle(cornerRadius: 4)
                                .fill(day.count > 0 ? Color.accentColor : Color.secondary.opacity(0.2))
                                .frame(height: barHeight(count: day.count, maxCount: maxCount, available: geo.size.height - 36))
                            Text(Self.dayFormatter.string(from: day.date))
                                .font(.system(size: 9))
                                .foregroundStyle(.tertiary)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
            .frame(height: 110)
        }
        .cardStyle()
    }

    private func barHeight(count: Int, maxCount: Int, available: CGFloat) -> CGFloat {
        guard count > 0 else { return 3 }
        return max(6, available * CGFloat(count) / CGFloat(maxCount))
    }

    // MARK: - 类型分布

    private var typeDistributionCard: some View {
        let total = max(1, viewModel.stats.weekCount)
        return VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "近 7 天类型分布", systemImage: "square.grid.2x2.fill")
            ForEach(viewModel.stats.typeCounts) { entry in
                HStack(spacing: 8) {
                    Image(systemName: entry.type.iconName)
                        .font(.system(size: 11))
                        .foregroundStyle(.tint)
                        .frame(width: 16)
                    Text(entry.type.displayName)
                        .font(.system(size: 11))
                        .frame(width: 32, alignment: .leading)
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.secondary.opacity(0.12))
                            Capsule()
                                .fill(Color.accentColor.opacity(0.7))
                                .frame(width: entry.count > 0 ? max(4, geo.size.width * CGFloat(entry.count) / CGFloat(total)) : 0)
                        }
                    }
                    .frame(height: 8)
                    Text("\(entry.count)")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 28, alignment: .trailing)
                }
            }
        }
        .cardStyle()
    }

    // MARK: - 常用来源

    private var sourceRankingCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "常用来源 App（近 7 天 Top 8）", systemImage: "app.badge.fill")
            if viewModel.stats.topSources.isEmpty {
                Text("暂无来源 App 记录")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            } else {
                ForEach(Array(viewModel.stats.topSources.enumerated()), id: \.element.id) { index, item in
                    HStack(spacing: 8) {
                        Text("\(index + 1)")
                            .font(.system(size: 10, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.tertiary)
                            .frame(width: 14)
                        SourceIconView(source: item.source)
                        Text(sourceNames[item.source] ?? item.source)
                            .font(.system(size: 12))
                            .lineLimit(1)
                        Spacer()
                        Text("\(item.count) 次")
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .cardStyle()
    }

    private func resolveSourceNames() async {
        let sources = viewModel.stats.topSources.map(\.source)
        let names = await Task.detached(priority: .utility) { () -> [String: String] in
            var result: [String: String] = [:]
            for source in sources where source.contains(".") {
                guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: source) else { continue }
                let bundle = Bundle(url: appURL)
                let name = (bundle?.localizedInfoDictionary?["CFBundleDisplayName"] as? String)
                    ?? (bundle?.localizedInfoDictionary?["CFBundleName"] as? String)
                    ?? (bundle?.infoDictionary?["CFBundleName"] as? String)
                    ?? appURL.deletingPathExtension().lastPathComponent
                result[source] = name
            }
            return result
        }.value
        sourceNames = names
    }
}

private struct StatCard: View {
    let title: String
    let value: Int
    let systemImage: String
    let tint: Color

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage)
                .font(.system(size: 16))
                .foregroundStyle(tint)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(value)")
                    .font(.system(size: 20, weight: .semibold).monospacedDigit())
                Text(title)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct SourceIconView: View {
    let source: String
    @State private var icon: NSImage?

    var body: some View {
        Group {
            if let icon {
                Image(nsImage: icon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: "app.fill")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 18, height: 18)
        .task(id: source) {
            guard source.contains(".") else { return }
            icon = await ThumbnailCache.shared.loadAppIcon(forBundleID: source)
        }
    }
}

private struct SectionHeader: View {
    let title: String
    let systemImage: String

    var body: some View {
        Label(title, systemImage: systemImage)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.primary)
    }
}

private extension View {
    func cardStyle() -> some View {
        self
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 8))
    }
}
