import SwiftUI
import WidgetKit

struct AgQuotaEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetBundleSnapshot?
}

struct AgQuotaProvider: TimelineProvider {
    func placeholder(in context: Context) -> AgQuotaEntry {
        AgQuotaEntry(date: Date(), snapshot: Self.sampleSnapshot())
    }

    func getSnapshot(in context: Context, completion: @escaping (AgQuotaEntry) -> Void) {
        let snap = WidgetBridge.loadSnapshot() ?? (context.isPreview ? Self.sampleSnapshot() : nil)
        completion(AgQuotaEntry(date: Date(), snapshot: snap))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<AgQuotaEntry>) -> Void) {
        Task {
            let snap = await WidgetQuotaFetcher.refreshIfNeeded(minInterval: 15 * 60)
            let now = Date()
            let entry = AgQuotaEntry(date: now, snapshot: snap)
            // Schedule next automatic background refresh in ~25 minutes (within iOS WidgetKit budget).
            let nextUpdate = Calendar.current.date(byAdding: .minute, value: 25, to: now) ?? now.addingTimeInterval(1500)
            completion(Timeline(entries: [entry], policy: .after(nextUpdate)))
        }
    }

    private static func sampleSnapshot() -> WidgetBundleSnapshot {
        let now = Date()
        let sampleAccount = WidgetAccountSnapshot(
            id: "sample-1",
            displayName: "主力号",
            avatarLetter: "A",
            plan: "PRO",
            groupName: "家庭组 1",
            familyRole: "车主",
            groups: [
                WidgetQuotaGroup(id: "gemini", label: "Gemini", windows: [
                    WidgetQuotaWindow(kind: "5h", remaining: 0.86, resetAt: now.addingTimeInterval(3 * 3600)),
                    WidgetQuotaWindow(kind: "weekly", remaining: 0.92, resetAt: now.addingTimeInterval(5 * 86400))
                ]),
                WidgetQuotaGroup(id: "claude", label: "Claude", windows: [
                    WidgetQuotaWindow(kind: "5h", remaining: 1.0, resetAt: nil),
                    WidgetQuotaWindow(kind: "weekly", remaining: 0.75, resetAt: now.addingTimeInterval(4 * 86400))
                ])
            ],
            fetchedAt: now,
            hasError: false
        )
        return WidgetBundleSnapshot(updatedAt: now, accounts: [sampleAccount])
    }
}

struct AgQuotaWidgetEntryView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode
    let entry: AgQuotaEntry

    private var accounts: [WidgetAccountSnapshot] {
        entry.snapshot?.accounts ?? []
    }

    private var theme: WidgetTheme {
        WidgetTheme(rawValue: entry.snapshot?.theme ?? "") ?? .auto
    }

    private var forcesDarkText: Bool {
        theme == .starry || theme == .obsidian
    }

    var body: some View {
        Group {
            if accounts.isEmpty {
                emptyView
            } else {
                switch family {
                case .systemSmall:
                    smallLayout(account: accounts[0])
                case .systemMedium:
                    mediumLayout(accounts: Array(accounts.prefix(2)))
                case .systemLarge:
                    largeLayout(accounts: Array(accounts.prefix(4)))
                case .systemExtraLarge:
                    extraLargeLayout(accounts: Array(accounts.prefix(8)))
                default:
                    mediumLayout(accounts: Array(accounts.prefix(2)))
                }
            }
        }
        .applyWidgetTheme(theme, forcesDark: forcesDarkText)
    }

    private var emptyView: some View {
        VStack(spacing: 6) {
            Image(systemName: "chart.bar.fill")
                .font(.title2)
                .foregroundStyle(Color(red: 0.914, green: 0.427, blue: 0.282))
            Text("AgQuota")
                .font(.subheadline.weight(.semibold))
            Text("请先打开 App 刷新一次额度")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Small (Top 1 account)

    private func smallLayout(account: WidgetAccountSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Circle()
                    .fill(Color(red: 0.914, green: 0.427, blue: 0.282))
                    .frame(width: 18, height: 18)
                    .overlay(
                        Text(account.avatarLetter)
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                    )
                Text(account.displayName)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 2)
                if !account.plan.isEmpty {
                    planPill(account.plan)
                }
            }

            if account.groups.isEmpty {
                Spacer()
                Text(account.hasError ? "需要检查账号状态" : "暂无额度数据")
                    .font(.caption2)
                    .foregroundStyle(account.hasError ? .orange : .secondary)
                Spacer()
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(account.groups.prefix(2)) { group in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(group.label)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                            ForEach(group.windows.prefix(2)) { win in
                                compactBarRow(window: win)
                            }
                        }
                    }
                }
                Spacer(minLength: 0)
            }

            if let updated = entry.snapshot?.updatedAt {
                Text(relativeTime(updated, now: entry.date))
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Medium (Top 2 accounts side-by-side)

    private func mediumLayout(accounts: [WidgetAccountSnapshot]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            widgetHeader(showing: accounts.count)
            HStack(alignment: .top, spacing: 8) {
                ForEach(accounts) { acc in
                    compactAccountCard(acc)
                }
            }
            .frame(maxHeight: .infinity)
        }
    }

    // MARK: - Large (Top 4 accounts stacked)

    private func largeLayout(accounts: [WidgetAccountSnapshot]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            widgetHeader(showing: accounts.count)
            VStack(spacing: 8) {
                ForEach(accounts) { acc in
                    wideAccountCard(acc)
                }
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: - ExtraLarge for iPad (Up to 8 accounts in 2x4 grid)

    private func extraLargeLayout(accounts: [WidgetAccountSnapshot]) -> some View {
        let columns = [
            GridItem(.flexible(), spacing: 10, alignment: .top),
            GridItem(.flexible(), spacing: 10, alignment: .top)
        ]
        return VStack(alignment: .leading, spacing: 8) {
            widgetHeader(showing: accounts.count)
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(accounts) { acc in
                    wideAccountCard(acc)
                }
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: - Shared Components

    private func widgetHeader(showing: Int) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(Color(red: 0.914, green: 0.427, blue: 0.282))
                .frame(width: 8, height: 8)
            Text("AgQuota")
                .font(.caption.weight(.bold))
            Text("· \(self.accounts.count) 个账号")
                .font(.caption2)
                .foregroundStyle(.secondary)
            Spacer()
            if let updated = entry.snapshot?.updatedAt {
                Text(relativeTime(updated, now: entry.date))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func compactAccountCard(_ account: WidgetAccountSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Text(account.displayName)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 2)
                if !account.plan.isEmpty {
                    planPill(account.plan)
                }
            }
            if !account.groupName.isEmpty || !account.familyRole.isEmpty {
                HStack(spacing: 4) {
                    if !account.groupName.isEmpty {
                        Text(account.groupName)
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(.indigo)
                            .lineLimit(1)
                    }
                    if !account.familyRole.isEmpty {
                        Text(account.familyRole)
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(account.familyRole == "车主" ? .orange : .teal)
                    }
                }
            }

            if account.groups.isEmpty {
                Spacer(minLength: 2)
                Text(account.hasError ? "账号异常" : "暂无额度")
                    .font(.caption2)
                    .foregroundStyle(account.hasError ? .orange : .secondary)
                Spacer(minLength: 2)
            } else {
                ForEach(account.groups.prefix(2)) { group in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(group.label)
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                        ForEach(group.windows.prefix(2)) { win in
                            compactBarRow(window: win)
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            cardBackgroundColor,
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(cardStrokeColor, lineWidth: 0.5)
        )
    }

    private func wideAccountCard(_ account: WidgetAccountSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Circle()
                    .fill(Color(red: 0.25, green: 0.56, blue: 0.72))
                    .frame(width: 18, height: 18)
                    .overlay(
                        Text(account.avatarLetter)
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                    )
                Text(account.displayName)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                if !account.plan.isEmpty {
                    planPill(account.plan)
                }
                if !account.familyRole.isEmpty {
                    Text(account.familyRole)
                        .font(.system(size: 9, weight: .semibold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background((account.familyRole == "车主" ? Color.orange : Color.teal).opacity(0.15), in: Capsule())
                        .foregroundStyle(account.familyRole == "车主" ? .orange : .teal)
                }
                if !account.groupName.isEmpty {
                    Text(account.groupName)
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.indigo)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }

            if account.groups.isEmpty {
                Text(account.hasError ? "需要检查账号状态" : "暂无额度数据")
                    .font(.caption2)
                    .foregroundStyle(account.hasError ? .orange : .secondary)
            } else {
                ForEach(account.groups.prefix(2)) { group in
                    HStack(spacing: 6) {
                        Text(group.label)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 40, alignment: .leading)
                        ForEach(group.windows.prefix(2)) { win in
                            compactBarRow(window: win)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            cardBackgroundColor,
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(cardStrokeColor, lineWidth: 0.5)
        )
    }

    private var cardBackgroundColor: Color {
        if forcesDarkText {
            return Color.white.opacity(0.08)
        }
        return Color.primary.opacity(renderingMode == .fullColor ? 0.06 : 0.08)
    }

    private var cardStrokeColor: Color {
        if forcesDarkText {
            return Color.white.opacity(0.12)
        }
        return Color.primary.opacity(0.07)
    }

    private func compactBarRow(window: WidgetQuotaWindow) -> some View {
        HStack(spacing: 4) {
            Text(window.shortTitle)
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
                .fixedSize()
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.14))
                    Capsule()
                        .fill(barColor(for: window.remaining))
                        .frame(width: max(0, min(1, window.remaining)) * geo.size.width)
                        .widgetAccentable()
                }
            }
            .frame(height: 5)
            Text(window.percentText)
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .fixedSize()
        }
    }

    private func planPill(_ plan: String) -> some View {
        Text(plan)
            .font(.system(size: 9, weight: .semibold))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Color.gray.opacity(0.16), in: Capsule())
            .foregroundStyle(.secondary)
    }

    private func barColor(for remaining: Double) -> Color {
        if remaining <= 0.10 { return .red }
        if remaining <= 0.30 { return .orange }
        return Color(red: 0.20, green: 0.68, blue: 0.36)
    }

    private func relativeTime(_ date: Date, now: Date) -> String {
        let diff = max(0, Int(now.timeIntervalSince(date)))
        if diff < 60 { return "刚刚更新" }
        if diff < 3600 { return "\(diff / 60)分钟前" }
        if diff < 86400 { return "\(diff / 3600)小时前" }
        return "\(diff / 86400)天前"
    }
}

private extension View {
    @ViewBuilder
    func forcedDarkIfNeeded(_ enabled: Bool) -> some View {
        if enabled {
            self.environment(\.colorScheme, .dark)
        } else {
            self
        }
    }

    @ViewBuilder
    func applyWidgetTheme(_ theme: WidgetTheme, forcesDark: Bool) -> some View {
        if #available(iOSApplicationExtension 17.0, iOS 17.0, *) {
            switch theme {
            case .auto:
                self.forcedDarkIfNeeded(forcesDark)
                    .containerBackground(.fill.tertiary, for: .widget)
            case .starry:
                self.forcedDarkIfNeeded(forcesDark)
                    .containerBackground(for: .widget) {
                        LinearGradient(
                            colors: [
                                Color(red: 0.09, green: 0.13, blue: 0.24),
                                Color(red: 0.15, green: 0.21, blue: 0.36)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    }
            case .obsidian:
                self.forcedDarkIfNeeded(forcesDark)
                    .containerBackground(for: .widget) {
                        LinearGradient(
                            colors: [
                                Color(red: 0.09, green: 0.10, blue: 0.12),
                                Color(red: 0.15, green: 0.16, blue: 0.20)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    }
            case .clearGlass:
                self.forcedDarkIfNeeded(forcesDark)
                    .containerBackground(.clear, for: .widget)
            }
        } else {
            switch theme {
            case .starry:
                self.forcedDarkIfNeeded(forcesDark)
                    .padding(12)
                    .background(
                        LinearGradient(
                            colors: [
                                Color(red: 0.09, green: 0.13, blue: 0.24),
                                Color(red: 0.15, green: 0.21, blue: 0.36)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            case .obsidian:
                self.forcedDarkIfNeeded(forcesDark)
                    .padding(12)
                    .background(Color(red: 0.11, green: 0.12, blue: 0.15))
            default:
                self.forcedDarkIfNeeded(forcesDark)
                    .padding(12)
                    .background(.ultraThinMaterial)
            }
        }
    }
}

@main
struct AgQuotaWidgetBundle: WidgetBundle {
    var body: some Widget {
        AgQuotaWidget()
    }
}

struct AgQuotaWidget: Widget {
    let kind: String = "AgQuotaWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: AgQuotaProvider()) { entry in
            AgQuotaWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("AgQuota 额度看板")
        .description("在 iPad / iPhone 桌面直接查看多个反重力账号的 Gemini / Claude 剩余额度。")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge])
    }
}
