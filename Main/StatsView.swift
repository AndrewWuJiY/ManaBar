import SwiftUI
import Charts
import AppKit
import UniformTypeIdentifiers

// MARK: - StatsRange

enum StatsRange: Hashable, CaseIterable {
    case today
    case yesterday
    case thisWeek
    case thisMonth
    case thisYear
    case last7
    case last30
    case all
    case custom

    var englishLabel: String {
        switch self {
        case .today: return "Today"
        case .yesterday: return "Yesterday"
        case .thisWeek: return "Week"
        case .thisMonth: return "Month"
        case .thisYear: return "Year"
        case .last7: return "7d"
        case .last30: return "30d"
        case .all: return "All"
        case .custom: return "Custom"
        }
    }

    var chineseLabel: String {
        switch self {
        case .today: return "今天"
        case .yesterday: return "昨天"
        case .thisWeek: return "本周"
        case .thisMonth: return "本月"
        case .thisYear: return "本年"
        case .last7: return "7 天"
        case .last30: return "30 天"
        case .all: return "全部"
        case .custom: return "自定义"
        }
    }

    private static var weekStartMondayCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        cal.firstWeekday = 2
        return cal
    }

    func bounds(now: Date = Date(), customFrom: Date, customTo: Date) -> (from: Date, to: Date) {
        let cal = Self.weekStartMondayCalendar
        let startOfToday = cal.startOfDay(for: now)
        let startOfTomorrow = cal.date(byAdding: .day, value: 1, to: startOfToday) ?? startOfToday

        switch self {
        case .today:
            return (startOfToday, startOfTomorrow)
        case .yesterday:
            let yesterdayStart = cal.date(byAdding: .day, value: -1, to: startOfToday) ?? startOfToday
            return (yesterdayStart, startOfToday)
        case .thisWeek:
            let comps = cal.dateComponents([.yearForWeekOfYear, .weekOfYear], from: now)
            let weekStart = cal.date(from: comps) ?? startOfToday
            return (weekStart, startOfTomorrow)
        case .thisMonth:
            let comps = cal.dateComponents([.year, .month], from: now)
            let monthStart = cal.date(from: comps) ?? startOfToday
            return (monthStart, startOfTomorrow)
        case .thisYear:
            let comps = cal.dateComponents([.year], from: now)
            let yearStart = cal.date(from: comps) ?? startOfToday
            return (yearStart, startOfTomorrow)
        case .last7:
            let from = cal.date(byAdding: .day, value: -6, to: startOfToday) ?? startOfToday
            return (from, startOfTomorrow)
        case .last30:
            let from = cal.date(byAdding: .day, value: -29, to: startOfToday) ?? startOfToday
            return (from, startOfTomorrow)
        case .all:
            return (.distantPast, .distantFuture)
        case .custom:
            let from = cal.startOfDay(for: customFrom)
            let toBase = cal.startOfDay(for: customTo)
            let to = cal.date(byAdding: .day, value: 1, to: toBase) ?? toBase
            return (from, max(from, to))
        }
    }

    /// 上一个等长区间(用于 delta 对比)。`.all` / `.custom` 返回 nil(无法对比)。
    func previousBounds(now: Date = Date(), customFrom: Date, customTo: Date) -> (from: Date, to: Date)? {
        switch self {
        case .all, .custom:
            return nil
        default:
            break
        }
        let current = bounds(now: now, customFrom: customFrom, customTo: customTo)
        let length = current.to.timeIntervalSince(current.from)
        guard length > 0, length.isFinite else { return nil }
        return (current.from.addingTimeInterval(-length), current.from)
    }
}

// MARK: - Service filter (sidebar)

enum StatsServiceFilter: Hashable, CaseIterable {
    case all
    case codex
    case claude
    case cursor
    case antigravity

    /// 是否参与「本地用量」花费统计。四个服务现在都有用量来源:
    /// Codex / Claude 本机日志,Cursor 官方用量接口,Antigravity 本机对话记录。
    var hasLocalUsage: Bool { usageApp != nil || self == .all }

    /// 对应的用量服务;`.all` 没有。
    var usageApp: UsageApp? {
        switch self {
        case .all: return nil
        case .codex: return .codex
        case .claude: return .claude
        case .cursor: return .cursor
        case .antigravity: return .antigravity
        }
    }

    var englishLabel: String {
        switch self {
        case .all: return "All"
        case .codex: return "Codex"
        case .claude: return "Claude Code"
        case .cursor: return "Cursor"
        case .antigravity: return "Antigravity"
        }
    }

    var chineseLabel: String {
        switch self {
        case .all: return "全部"
        case .codex: return "Codex"
        case .claude: return "Claude Code"
        case .cursor: return "Cursor"
        case .antigravity: return "Antigravity"
        }
    }

    var tint: Color? {
        switch self {
        case .all: return nil
        case .codex: return .codexAccent
        case .claude: return .claudeAccent
        case .cursor: return .cursorAccent
        case .antigravity: return .antigravityAccent
        }
    }
}

enum StatsViewMode: Hashable {
    case overview
    case timeline
    case breakdown
}

// MARK: - Breakdown sort

/// 明细表可排序列。
enum BreakdownColumn: Hashable {
    case date
    case service
    case model
    case input
    case cacheRead
    case cacheWrite
    case output
    case total
    case cost
}

// MARK: - StatsView

struct StatsView: View {
    @Environment(AppState.self) private var appState
    @State private var range: StatsRange = .today
    @State private var serviceFilter: StatsServiceFilter = .all
    @State private var viewMode: StatsViewMode = .overview
    @State private var customFrom: Date = Calendar.current.startOfDay(
        for: Date().addingTimeInterval(-7 * 86400)
    )
    @State private var customTo: Date = Calendar.current.startOfDay(for: Date())
    @State private var breakdownSortColumn: BreakdownColumn = .date
    @State private var breakdownSortAscending: Bool = false
    /// 时间轴看哪个窗口。选 5 小时时,没有 5H 限制的服务仍显示周额度。
    @State private var timelineWindow: QuotaHistoryWindowKind = .fiveHour

    var body: some View {
        let settings = SettingsStore.shared
        HStack(spacing: 0) {
            // 侧栏数字带周期标签(如「周 49%」)后,200pt 放不下「Claude Code」「Antigravity」全名。
            sidebar
                .frame(width: 224)

            Divider()

            VStack(spacing: 0) {
                statsToolbar
                if range == .custom {
                    customRangeRow
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .overlay(alignment: .bottom) { Divider() }
                }
                ScrollView {
                    mainContent
                }
            }
        }
        .onChange(of: settings.showCodex) { _, on in
            if !on, serviceFilter == .codex { serviceFilter = .all }
        }
        .onChange(of: settings.showClaude) { _, on in
            if !on, serviceFilter == .claude { serviceFilter = .all }
        }
        .onChange(of: settings.showCursor) { _, on in
            if !on, serviceFilter == .cursor { serviceFilter = .all }
        }
        .onChange(of: settings.showAntigravity) { _, on in
            if !on, serviceFilter == .antigravity { serviceFilter = .all }
        }
    }

    @ViewBuilder
    private var mainContent: some View {
        switch viewMode {
        case .overview:
            overviewContent
        case .timeline:
            timelineContent
        case .breakdown:
            breakdownContent
        }
    }

    private var overviewContent: some View {
        VStack(alignment: .leading, spacing: 22) {
            if visibleQuotaFilters.isEmpty {
                placeholderHeight(220, message: tr("No services enabled", "未启用任何服务"))
                    .ccPanel(cornerRadius: 12)
            } else {
                quotaSection
                if spendApps.isEmpty {
                    noLocalUsageNote
                } else {
                    usageSection
                }
            }
        }
        .padding(20)
    }

    private var timelineContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            timelineHeader
            if showHistoryStartNote { historyStartNote }
            if timelineSections.isEmpty {
                placeholderHeight(220, message: tr("No accounts", "暂无账号"))
                    .ccPanel(cornerRadius: 12)
            } else {
                let sections = timelineSections
                let sharedDomain = QuotaTimelineSection.sharedDomain(sections)
                ForEach(sections) { section in
                    QuotaTimelineAccountPanel(section: section, xDomain: sharedDomain)
                }
            }
        }
        .padding(20)
    }

    // MARK: Breakdown

    private var breakdownContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !serviceFilter.hasLocalUsage {
                placeholderHeight(
                    220,
                    message: tr(
                        "\(serviceFilter.englishLabel) has no usage records",
                        "\(serviceFilter.chineseLabel) 暂无用量记录"
                    )
                )
                .ccPanel(cornerRadius: 12)
            } else {
            localSpendNote
            VStack(alignment: .leading, spacing: 0) {
                if breakdownRows.isEmpty {
                    placeholderHeight(220, message: tr("No data", "无数据"))
                } else {
                    breakdownTable
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .ccPanel(cornerRadius: 12)
            }
        }
        .padding(20)
    }

    private var breakdownTable: some View {
        VStack(spacing: 0) {
            breakdownHeaderRow
            ForEach(breakdownRows) { row in
                Divider()
                breakdownRowView(row.bucket)
            }
            Divider().overlay(Color.secondary.opacity(0.28))
            breakdownFooterRow
        }
    }

    private var breakdownHeaderRow: some View {
        HStack(spacing: 0) {
            breakdownHeader("Date", "日期", column: .date, width: 92, alignment: .leading)
            breakdownHeader("Service", "服务", column: .service, width: 90, alignment: .leading)
            breakdownHeader("Model", "模型", column: .model, width: nil, alignment: .leading)
            breakdownHeader("In", "输入", column: .input, width: 72, alignment: .trailing)
            breakdownHeader("Cache R", "缓存读", column: .cacheRead, width: 84, alignment: .trailing)
            breakdownHeader("Cache W", "缓存写", column: .cacheWrite, width: 84, alignment: .trailing)
            breakdownHeader("Out", "输出", column: .output, width: 72, alignment: .trailing)
            breakdownHeader("Total", "总计", column: .total, width: 84, alignment: .trailing)
            breakdownHeader("Cost", "花费", column: .cost, width: 92, alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    private func breakdownHeader(
        _ english: String,
        _ chinese: String,
        column: BreakdownColumn,
        width: CGFloat?,
        alignment: Alignment
    ) -> some View {
        let trailing = alignment == .trailing
        return Button {
            if breakdownSortColumn == column {
                breakdownSortAscending.toggle()
            } else {
                breakdownSortColumn = column
                breakdownSortAscending = false
            }
        } label: {
            HStack(spacing: 3) {
                if trailing { Spacer(minLength: 0) }
                Text(tr(english, chinese))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(breakdownSortColumn == column ? Color.primary : .secondary)
                if breakdownSortColumn == column {
                    Image(systemName: breakdownSortAscending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                if !trailing { Spacer(minLength: 0) }
            }
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: alignment)
            .frame(width: width, alignment: alignment)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
    }

    private func breakdownRowView(_ bucket: UsageBucket) -> some View {
        HStack(spacing: 0) {
            Text(StatsFormatter.day(bucket.day))
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(.primary)
                .frame(width: 92, alignment: .leading)

            HStack(spacing: 5) {
                ServiceMark(color: bucket.app.tint, size: 7)
                Text(bucket.app.shortName)
                    .font(.system(size: 11.5))
                Spacer(minLength: 0)
            }
            .frame(width: 90, alignment: .leading)

            Text(bucket.model)
                .font(.system(size: 11.5))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)

            breakdownTokenCell(bucket.inputTokens, width: 72)
            breakdownTokenCell(bucket.cacheReadTokens, width: 84)
            breakdownTokenCell(bucket.cacheCreationTokens, width: 84)
            breakdownTokenCell(bucket.outputTokens, width: 72)
            breakdownTokenCell(bucket.breakdownTotalTokens, width: 84)

            let priced = bucket.isPriced
            Text(priced ? StatsFormatter.cost(bucket.costUSD) : StatsFormatter.unpriced)
                .font(.system(size: 11.5, weight: priced ? .semibold : .regular, design: priced ? .monospaced : .default))
                .foregroundStyle(priced ? HierarchicalShapeStyle.primary : HierarchicalShapeStyle.secondary)
                .frame(width: 92, alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    private func breakdownTokenCell(_ value: Int, width: CGFloat) -> some View {
        Text(StatsFormatter.compactToken(value))
            .font(.system(size: 11.5, design: .monospaced))
            .foregroundStyle(.secondary)
            .frame(width: width, alignment: .trailing)
    }

    private var breakdownFooterRow: some View {
        let totals = currentTotalsAll
        let rowCount = filteredBuckets.count
        // 未定价行的花费按 0 计入合计,这里标出行数,避免把合计当成全部花费。
        let unpricedCount = filteredBuckets.filter { !$0.isPriced }.count
        let label = unpricedCount > 0
            ? "\(tr("Total", "合计")) · \(rowCount) \(tr("rows", "行")) · \(unpricedCount) \(tr("unpriced", "行未定价"))"
            : "\(tr("Total", "合计")) · \(rowCount) \(tr("rows", "行"))"
        return HStack(spacing: 0) {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: 182, alignment: .leading)
            Spacer(minLength: 0)
            breakdownTokenCell(totals.inputTokens, width: 72)
            breakdownTokenCell(totals.cacheReadTokens, width: 84)
            breakdownTokenCell(totals.cacheCreationTokens, width: 84)
            breakdownTokenCell(totals.outputTokens, width: 72)
            breakdownTokenCell(totals.totalTokens, width: 84)
            Text(StatsFormatter.cost(totals.costUSD))
                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(.primary)
                .frame(width: 92, alignment: .trailing)
                .help(unpricedCount > 0
                      ? tr("Priced rows only. Unpriced rows count as $0.", "只含已计价的行，未定价的行按 $0 计。")
                      : "")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    /// 当前筛选(区间 + 服务)下的 bucket 行,按选中列排序。
    private var breakdownRows: [BreakdownRow] {
        let asc = breakdownSortAscending
        func cmp<T: Comparable>(_ a: T, _ b: T) -> Bool { asc ? a < b : a > b }

        let sorted = filteredBuckets.sorted { a, b in
            switch breakdownSortColumn {
            case .date:
                if a.day != b.day { return cmp(a.day, b.day) }
            case .service:
                if a.app != b.app { return cmp(appOrder(a.app), appOrder(b.app)) }
            case .model:
                if a.model != b.model { return cmp(a.model, b.model) }
            case .input:
                if a.inputTokens != b.inputTokens { return cmp(a.inputTokens, b.inputTokens) }
            case .cacheRead:
                if a.cacheReadTokens != b.cacheReadTokens { return cmp(a.cacheReadTokens, b.cacheReadTokens) }
            case .cacheWrite:
                if a.cacheCreationTokens != b.cacheCreationTokens { return cmp(a.cacheCreationTokens, b.cacheCreationTokens) }
            case .output:
                if a.outputTokens != b.outputTokens { return cmp(a.outputTokens, b.outputTokens) }
            case .total:
                if a.breakdownTotalTokens != b.breakdownTotalTokens { return cmp(a.breakdownTotalTokens, b.breakdownTotalTokens) }
            case .cost:
                if a.costUSD != b.costUSD { return cmp(a.costUSD, b.costUSD) }
            }
            // 同值兜底:日期降序 → Codex 先于 Claude → 花费降序。
            if a.day != b.day { return a.day > b.day }
            if a.app != b.app { return appOrder(a.app) < appOrder(b.app) }
            return a.costUSD > b.costUSD
        }
        return sorted.map { BreakdownRow(bucket: $0) }
    }

    /// Codex 永远排在 Claude 前(项目规则),Cursor、Antigravity 在后。
    private func appOrder(_ app: UsageApp) -> Int {
        app.sortOrder
    }

    private func exportBreakdownCSV() {
        let rows = breakdownRows
        guard !rows.isEmpty else { return }

        var csv = "date,service,model,input,cache_read,cache_write,output,total,cost_usd\n"
        for row in rows {
            let b = row.bucket
            let service = b.app.shortName
            let model = "\"\(b.model.replacingOccurrences(of: "\"", with: "\"\""))\""
            csv += "\(StatsFormatter.day(b.day)),\(service),\(model),"
            csv += "\(b.inputTokens),\(b.cacheReadTokens),\(b.cacheCreationTokens),"
            csv += "\(b.outputTokens),\(b.breakdownTotalTokens),\(b.costUSD.asPlainString)\n"
        }

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "manabar-usage-\(StatsFormatter.day(Date())).csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? csv.data(using: .utf8)?.write(to: url)
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 16) {
            sidebarGroup(title: "Service", chinese: "服务") {
                sidebarItem(
                    english: "All",
                    chinese: "全部",
                    active: serviceFilter == .all
                ) {
                    serviceFilter = .all
                }
                ForEach(enabledFilters, id: \.self) { item in
                    let quota = sidebarQuota(item)
                    sidebarItem(
                        english: item.englishLabel,
                        chinese: item.chineseLabel,
                        tint: item.tint,
                        trailing: quota.text,
                        trailingAlert: quota.remaining,
                        active: serviceFilter == item
                    ) {
                        serviceFilter = item
                    }
                }
            }

            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 14)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(.regularMaterial)
    }

    @ViewBuilder
    private func sidebarGroup<Content: View>(
        title: String,
        chinese: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(tr(title, chinese).uppercased())
                .font(.system(size: 10, weight: .semibold))
                .kerning(0.4)
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 6)
                .padding(.bottom, 4)
            content()
        }
    }

    private func sidebarItem(
        english: String,
        chinese: String,
        tint: Color? = nil,
        trailing: String? = nil,
        trailingAlert remaining: Double? = nil,
        active: Bool,
        action: @escaping () -> Void
    ) -> some View {
        // 剩余低于 20% 时数字走状态色(橙 / 红),扫一眼就能看到哪个服务快用完了。
        let low = remaining.map { $0 < 20 } ?? false
        let trailingColor: Color = active
            ? Color.white.opacity(0.88)
            : (low ? statusColor(remainingPercent: remaining, tint: .secondary) : Color.secondary)
        return Button(action: action) {
            HStack(spacing: 8) {
                if let tint {
                    ServiceMark(color: active ? .white : tint, size: 8)
                        .frame(width: 13, height: 13, alignment: .center)
                } else {
                    Color.clear.frame(width: 13, height: 13)
                }

                Text(tr(english, chinese))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(active ? Color.white : Color.primary)
                    .lineLimit(1)
                    .layoutPriority(1)

                Spacer(minLength: 6)

                if let trailing {
                    Text(trailing)
                        .font(.system(size: 12, weight: low ? .semibold : .regular))
                        .monospacedDigit()
                        .foregroundStyle(trailingColor)
                        .lineLimit(1)
                }
            }
            .padding(.vertical, 5)
            .padding(.horizontal, 8)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(active ? Color.accentColor : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
    }

    // MARK: Toolbar

    private var statsToolbar: some View {
        HStack(spacing: 8) {
            Picker("", selection: $viewMode) {
                Text(tr("Overview", "概览")).tag(StatsViewMode.overview)
                Text(tr("Timeline", "时间轴")).tag(StatsViewMode.timeline)
                Text(tr("Breakdown", "明细")).tag(StatsViewMode.breakdown)
            }
            .pickerStyle(.segmented)
            .fixedSize()

            Spacer(minLength: 12)

            if viewMode == .breakdown {
                Button(action: exportBreakdownCSV) {
                    HStack(spacing: 5) {
                        Image(systemName: "square.and.arrow.down")
                        Text(tr("Export CSV", "导出 CSV"))
                    }
                    .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(breakdownRows.isEmpty || !serviceFilter.hasLocalUsage)
                .pointingHandCursor()
            }

            Picker("", selection: $range) {
                ForEach(StatsRange.allCases, id: \.self) { item in
                    Text(tr(item.englishLabel, item.chineseLabel)).tag(item)
                }
            }
            .pickerStyle(.menu)
            .fixedSize()
        }
        .padding(.horizontal, 16)
        .frame(height: 42)
        .overlay(alignment: .bottom) { Divider() }
    }

    /// Claude 花费统计本机 CLI + 桌面 App 会话,网页/移动端消耗只反映在额度环、不计入花费。
    /// 放在「本地用量」标题下。不用 hover(`.help()` 在 .accessory 应用里仍不稳)。
    private var localSpendNote: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: "info.circle")
                .font(.system(size: 10.5))
            Text(localSpendNoteText)
                .font(.system(size: 11))
        }
        .foregroundStyle(.tertiary)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// 只说明当前筛选里出现的服务各自的用量来源。
    private var localSpendNoteText: String {
        let apps = Set(spendApps)
        var parts: [String] = []
        if apps.contains(.claude) {
            parts.append(tr(
                "Claude counts local CLI + desktop app sessions; web / mobile usage shows only in the quota",
                "Claude 统计本机 CLI 与桌面 App 会话,网页 / 移动端消耗只体现在额度环"
            ))
        }
        if apps.contains(.cursor) {
            parts.append(tr(
                "Cursor uses the official usage records (cost as billed); shared-pool usage from Grok Bot / web shows only in the quota",
                "Cursor 取官方用量记录、花费按账单计,Grok Bot / 网页端共用额度池的消耗只体现在额度环"
            ))
        }
        if apps.contains(.antigravity) {
            parts.append(tr(
                "Antigravity is estimated from local conversation records at API prices",
                "Antigravity 按本机对话记录、以 API 价格折算"
            ))
        }
        if parts.isEmpty {
            parts.append(tr("Spend is estimated from local logs at API prices", "花费按本机日志、以 API 价格折算"))
        }
        return parts.joined(separator: tr("; ", ";"))
    }

    private var customRangeRow: some View {
        HStack(spacing: 12) {
            DatePicker(tr("From", "起"), selection: $customFrom, displayedComponents: .date)
                .datePickerStyle(.compact)
            DatePicker(tr("To", "止"), selection: $customTo, in: customFrom..., displayedComponents: .date)
                .datePickerStyle(.compact)
            Spacer()
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
    }

    // MARK: Overview

    private var quotaSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader(
                title: tr("Current quota", "当前额度"),
                subtitle: tr(
                    "Live remaining. It does not follow the date range. Click a card to focus that service.",
                    "实时剩余，不跟下面的日期走。点一张卡片只看这个服务。"
                )
            )
            quotaGrid
        }
    }

    @ViewBuilder
    private var quotaGrid: some View {
        let items = visibleQuotaFilters
        if items.count <= 1, let only = items.first {
            if only == .antigravity {
                quotaCard(only)
            } else {
                quotaCard(only)
                    .frame(maxWidth: 380, alignment: .leading)
            }
        } else {
            // Codex / Claude Code / Cursor 三个单栏卡并排一行;Antigravity(含多组额度池)单独占一整行。
            // 同一行的卡片等高:HStack 固定为内容高度,卡片再撑满这一行(LazyVGrid 做不到行内等高)。
            let topRow = items.filter { $0 != .antigravity }
            let hasAntigravity = items.contains(.antigravity)
            VStack(spacing: 12) {
                if !topRow.isEmpty {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(topRow, id: \.self) { item in
                            quotaCard(item)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                if hasAntigravity {
                    quotaCard(.antigravity)
                }
            }
        }
    }

    private func quotaCard(_ filter: StatsServiceFilter) -> QuotaHeroCard {
        switch filter {
        case .codex:
            return standardQuotaCard(
                filter: .codex,
                snapshot: appState.codexQuota,
                title: "Codex",
                plan: accountPlan(appState.codexAccount?.planType),
                logoName: "codex",
                fallback: "C",
                tint: .codexAccent
            )
        case .claude:
            return standardQuotaCard(
                filter: .claude,
                snapshot: appState.claudeQuota,
                title: "Claude Code",
                plan: accountPlan(appState.claudeAccount?.subscriptionType),
                logoName: "claude",
                fallback: "K",
                tint: .claudeAccent
            )
        case .cursor:
            return cursorQuotaCard()
        case .antigravity:
            return antigravityQuotaCard()
        case .all:
            return cursorQuotaCard()
        }
    }

    /// 四张卡片同一结构:头部(tile + 名称 + 套餐),下面「环在左、文字在右」,最底下一条不同周期的额度。
    /// Antigravity 两组左右分栏,其余一栏。同一行等高,环和底部长条自然对齐。
    private func standardQuotaCard(
        filter: StatsServiceFilter,
        snapshot: QuotaSnapshot?,
        title: String,
        plan: String,
        logoName: String,
        fallback: String,
        tint: Color
    ) -> QuotaHeroCard {
        let unlimited = snapshot?.fiveHourUnlimited == true
        let primary = snapshot?.monitoredWindow()
        let weekly = unlimited ? nil : snapshot?.displayWeekly()
        let column = QuotaHeroCard.Column(
            title: unlimited ? tr("Weekly left", "周额度剩余") : tr("5-hour left", "5 小时剩余"),
            note: unlimited ? tr("no 5h cap", "无 5 小时限制") : nil,
            detail: primary.map { formatResetHint($0.resetsAt) } ?? tr("Shown after refresh", "刷新后显示"),
            remaining: primary?.remainingPercent,
            meter: weekly.map {
                .init(
                    label: tr("Weekly left", "周额度剩余"),
                    detail: formatResetHint($0.resetsAt),
                    percent: $0.remainingPercent,
                    onShowHistory: { showWeeklyHistory(filter) }
                )
            }
        )
        return QuotaHeroCard(
            title: title,
            plan: plan,
            logoName: logoName,
            fallback: fallback,
            tint: tint,
            columns: [column],
            action: { focus(filter) }
        )
    }

    private func cursorQuotaCard() -> QuotaHeroCard {
        let cycle = appState.cursorQuota?.displayBillingCycle()
        let onDemand = appState.cursorQuota?.displayOnDemand()
        let isWeekLong = cycle?.isWeekLong == true
        let column = QuotaHeroCard.Column(
            title: cursorUnsupported
                ? tr("Unsupported", "暂不支持")
                : (isWeekLong ? tr("Weekly left", "周额度剩余") : tr("Billing cycle left", "账期剩余")),
            note: (!cursorUnsupported && isWeekLong) ? tr("incl. Grok Bot pool", "含 Grok Bot 共用池") : nil,
            detail: cycle.map { formatResetHint($0.resetsAt) } ?? tr("Shown after refresh", "刷新后显示"),
            remaining: cycle?.remainingPercent,
            meter: onDemand.map {
                .init(label: tr("On-demand left", "按量剩余"), detail: formatResetHint($0.resetsAt), percent: $0.remainingPercent)
            }
        )
        return QuotaHeroCard(
            title: "Cursor",
            plan: cursorPlanLine,
            logoName: "cursor",
            fallback: "R",
            tint: .cursorAccent,
            logoSize: 11,
            columns: [column],
            action: { focus(.cursor) }
        )
    }

    /// Antigravity:独占一整行,按 Gemini 常规 / Gemini 4 Argon(如有)/ 3P 分栏展示。
    /// Gemini 与 3P 各有一个 5 小时环 + 周额度条;Argon 只有 7 天周额度环。
    private func antigravityQuotaCard() -> QuotaHeroCard {
        let snapshot = appState.antigravityQuota
        func column(title: String, note: String?, fiveHour: QuotaWindow?, weekly: QuotaWindow?) -> QuotaHeroCard.Column {
            QuotaHeroCard.Column(
                title: title,
                note: note,
                caption: tr("5-hour left", "5 小时剩余"),
                detail: fiveHour.map { formatResetHint($0.resetsAt) } ?? tr("Shown after refresh", "刷新后显示"),
                remaining: fiveHour?.remainingPercent,
                meter: weekly.map {
                    .init(
                        label: tr("Weekly left", "周额度剩余"),
                        detail: formatResetHint($0.resetsAt),
                        percent: $0.remainingPercent,
                        onShowHistory: { showWeeklyHistory(.antigravity) }
                    )
                }
            )
        }
        var columns: [QuotaHeroCard.Column] = [
            column(title: "Gemini", note: nil,
                   fiveHour: snapshot?.displayFiveHour(), weekly: snapshot?.displayWeekly())
        ]
        if let argon = snapshot?.displayArgonWeekly() {
            columns.append(QuotaHeroCard.Column(
                title: "Gemini 4 Argon",
                note: nil,
                caption: tr("Weekly left", "周额度剩余"),
                detail: formatResetHint(argon.resetsAt),
                remaining: argon.remainingPercent,
                meter: nil
            ))
        }
        columns.append(
            column(title: "3P", note: snapshot?.otherModelsLabel.map { tr("incl. \($0)", "含 \($0)") },
                   fiveHour: snapshot?.displayOtherModels(), weekly: snapshot?.displayOtherModelsWeekly())
        )
        return QuotaHeroCard(
            title: "Antigravity",
            plan: antigravityPlanLine,
            logoName: "antigravity",
            fallback: "A",
            tint: .antigravityAccent,
            columns: columns,
            action: { focus(.antigravity) }
        )
    }

    /// 当前筛选里只剩 Cursor / Antigravity 时,说明这里没有它们的本地花费。
    private var noLocalUsageNote: some View {
        let names = visibleQuotaFilters.filter { !$0.hasLocalUsage }
        let english = names.map(\.englishLabel).joined(separator: " / ")
        let chinese = names.map(\.chineseLabel).joined(separator: " / ")
        return VStack(alignment: .leading, spacing: 4) {
            Text(tr("\(english) has no local usage", "\(chinese) 没有本地用量"))
                .font(.system(size: 13, weight: .semibold))
            Text(tr(
                "The remaining quota is above. This page does not count their spend, and there is no per-model breakdown.",
                "剩余额度就在上面。这里不统计它们的花费，也没有按模型的明细。"
            ))
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .ccPanel(cornerRadius: 12)
    }

    private var usageSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader(
                title: tr("Local usage", "本地用量"),
                subtitle: usageSubtitle
            )
            localSpendNote
                .padding(.bottom, 4)
            metricStrip
            compositionCard
                .padding(.top, 4)
        }
    }

    private var metricStrip: some View {
        HStack(spacing: 0) {
            ForEach(Array(metricItems.enumerated()), id: \.element.id) { index, item in
                metricCell(label: item.label, value: item.value, delta: item.delta)
                    .overlay(alignment: .leading) {
                        if index > 0 {
                            Rectangle()
                                .fill(Color.primary.opacity(0.12))
                                .frame(width: 0.5)
                        }
                    }
            }
        }
        .ccPanel(cornerRadius: 12)
    }

    private func metricCell(label: String, value: String, delta: Double?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 22, weight: .semibold))
                .kerning(-0.4)
                .monospacedDigit()
                .foregroundStyle(.primary)
            if let delta {
                // 花费 / token 涨跌没有好坏之分,用中性色,只靠箭头表达方向。
                Text(formatSpendDelta(delta))
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            } else {
                Color.clear.frame(height: 14)
            }
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var compositionCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(tr("Composition", "构成"))
                .font(.system(size: 13, weight: .semibold))
            Text(dailySamples.count < 2
                 ? tr("Spend share for this range.", "这个范围的花费占比。")
                 : tr("Stacked by day, bottom to top in legend order.", "按天堆叠，从下到上与图例顺序一致。"))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .padding(.top, 3)
                .padding(.bottom, 12)

            shareBar
            shareLegend
                .padding(.top, 10)

            if dailySamples.count > 1 {
                DailyUsageChart(samples: dailySamples)
                    .frame(height: 160)
                    .padding(.top, 6)
            }

            compositionModels
                .padding(.top, 8)
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .ccPanel(cornerRadius: 12)
    }

    private var shareBar: some View {
        // 0 花费的服务不画色段(否则最小宽度会让它露出一小截);图例里仍保留 `$0.00 · 0%`。
        let parts = spendShares.filter { $0.value > 0 }
        let total = parts.reduce(0) { $0 + $1.value }
        return Group {
            if total <= 0 {
                Capsule()
                    .fill(Color.secondary.opacity(0.18))
                    .frame(height: 10)
            } else {
                GeometryReader { proxy in
                    let gaps = CGFloat(max(parts.count - 1, 0)) * 3
                    let usable = max(0, proxy.size.width - gaps)
                    HStack(spacing: 3) {
                        ForEach(parts, id: \.app) { part in
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(part.app.tint)
                                .frame(width: max(6, usable * CGFloat(part.value / total)))
                        }
                    }
                }
                .frame(height: 10)
            }
        }
    }

    private var shareLegend: some View {
        let parts = spendShares
        let total = parts.reduce(0) { $0 + $1.value }
        return HStack(spacing: 16) {
            ForEach(parts, id: \.app) { part in
                let pct = total > 0 ? Int((part.value / total * 100).rounded()) : 0
                HStack(spacing: 6) {
                    ServiceMark(
                        color: part.app.tint,
                        size: 8
                    )
                    Text(part.app.displayName)
                    Text(StatsFormatter.cost(currentTotals(part.app).costUSD))
                        .fontWeight(.semibold)
                        .foregroundStyle(.primary)
                        .monospacedDigit()
                    Text("· \(pct)%")
                        .monospacedDigit()
                }
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }

    private var compositionModels: some View {
        VStack(spacing: 0) {
            if spendModelRows.isEmpty {
                VStack(spacing: 4) {
                    Text(tr("No usage in this range", "这个范围没有用量"))
                        .font(.system(size: 13, weight: .semibold))
                    Text(tr("Try another date, or confirm the service is enabled.", "换一个日期，或确认服务已经打开。"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
            } else {
                ForEach(Array(spendModelRows.enumerated()), id: \.element.id) { index, row in
                    VStack(spacing: 0) {
                    if index > 0 { Divider() }
                    HStack(spacing: 10) {
                        ServiceMark(
                            color: row.app.tint,
                            size: 8
                        )
                        VStack(alignment: .leading, spacing: 1) {
                            Text(row.model)
                                .font(.system(size: 13, weight: .semibold))
                                .lineLimit(1)
                            Text("\(tr("in", "入")) \(StatsFormatter.compactToken(row.totals.inputWithCacheTokens)) · \(tr("out", "出")) \(StatsFormatter.compactToken(row.totals.outputTokens))")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Spacer(minLength: 8)
                        let priced = !row.app.usesLocalPricing || Pricing.hasPrice(model: row.model)
                        Text(priced ? StatsFormatter.cost(row.totals.costUSD) : StatsFormatter.unpriced)
                            .font(.system(size: 13, weight: priced ? .semibold : .regular))
                            .foregroundStyle(priced ? HierarchicalShapeStyle.primary : HierarchicalShapeStyle.secondary)
                            .monospacedDigit()
                    }
                    .padding(.vertical, 10)
                    }
                }
            }
        }
        .overlay(alignment: .top) { Divider() }
    }

    private func sectionHeader(title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
            Text(subtitle)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 2)
    }

    // MARK: Timeline

    private var timelineHeader: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Text(tr("Quota changes", "额度变化"))
                    .font(.system(size: 18, weight: .semibold))
                Text(tr(
                    "Dots mark quota changes; the line runs on to now. Under 5-hour, services without a 5-hour cap show weekly.",
                    "圆点是额度变化的时间点,线一直延续到现在。选 5 小时时,没有 5 小时限制的服务显示周额度。"
                ))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 6) {
                Picker("", selection: $timelineWindow) {
                    Text(tr("5-hour", "5 小时")).tag(QuotaHistoryWindowKind.fiveHour)
                    Text(tr("Weekly", "周额度")).tag(QuotaHistoryWindowKind.weekly)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.small)
                .fixedSize()
                Text(timelineDateLabel)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var timelineDateLabel: String {
        if range == .all { return tr("All time", "全部") }
        let (from, to) = rangeBounds
        let fromStr = StatsFormatter.day(from)
        let toStr = StatsFormatter.day(to.addingTimeInterval(-1))
        return fromStr == toStr ? fromStr : "\(fromStr) ~ \(toStr)"
    }

    /// 额度历史里最早一条事件的时间(跨天留存从改动当天才开始累积)。
    private var earliestHistoryDate: Date? {
        let history = appState.quotaHistory
        guard timelineWindow == .weekly else {
            return history.events.map(\.sampledAt).min()
        }
        // 周额度从这一版起才和 5H 一起记录,按周额度自己的事件和基线起点算。
        let eventDates = history.events.filter { $0.windowKind == .weekly }.map(\.sampledAt)
        let sampleDates = history.lastSamples.values
            .filter { $0.windowKind == .weekly }
            .map { $0.trackingSince ?? $0.sampledAt }
        return (eventDates + sampleDates).min()
    }

    /// 选中区间起点早于已记录的最早一天时,提示"更早还没有数据",避免误以为筛选失灵。
    private var showHistoryStartNote: Bool {
        guard range != .today, let earliest = earliestHistoryDate else { return false }
        return rangeBounds.from < Calendar.current.startOfDay(for: earliest)
    }

    private var historyStartNote: some View {
        let dateStr = earliestHistoryDate.map(StatsFormatter.day) ?? ""
        return HStack(spacing: 4) {
            Image(systemName: "info.circle")
                .font(.system(size: 10.5))
            Text(tr(
                "Quota history starts \(dateStr); earlier data isn't recorded yet",
                "额度历史从 \(dateStr) 起记录;更早暂无数据"
            ))
            .font(.system(size: 11))
        }
        .foregroundStyle(.tertiary)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func timelineIncludes(_ filter: StatsServiceFilter) -> Bool {
        serviceFilter == .all || serviceFilter == filter
    }

    private var timelineSections: [QuotaTimelineSection] {
        var sections: [QuotaTimelineSection] = []

        if timelineIncludes(.codex) && settingsStore.showCodex {
            let key = QuotaHistoryAccountKey.codexPrimary(accountId: appState.codexAccount?.accountId)
            if shouldShowTimelineSection(key: key, snapshot: appState.codexQuota, accountExists: appState.codexAccount != nil) {
                sections.append(timelineSection(
                    key: key,
                    title: tr("Codex · Primary", "Codex · 主账号"),
                    tint: .codexAccent,
                    snapshot: appState.codexQuota
                ))
            }

            for (idx, account) in appState.importedCodexAccounts.enumerated() {
                let key = QuotaHistoryAccountKey.codexImported(id: account.id)
                sections.append(timelineSection(
                    key: key,
                    title: importedCodexTimelineTitle(account, index: idx),
                    tint: .codexAccent,
                    snapshot: appState.importedCodexQuota(for: account)
                ))
            }
        }

        if timelineIncludes(.claude) && settingsStore.showClaude {
            let key = QuotaHistoryAccountKey.claudePrimary()
            if shouldShowTimelineSection(key: key, snapshot: appState.claudeQuota, accountExists: appState.claudeAccount != nil) {
                sections.append(timelineSection(
                    key: key,
                    title: "Claude Code",
                    tint: .claudeAccent,
                    snapshot: appState.claudeQuota
                ))
            }
        }

        if timelineIncludes(.cursor) && settingsStore.showCursor {
            let key = QuotaHistoryAccountKey.cursorPrimary()
            // Cursor 只有账期 / 周额度(X Subscription 下与 Grok Bot 共用周额度池),投影到 weekly 复用时间轴逻辑。
            let projected: QuotaSnapshot? = appState.cursorQuota.flatMap { snapshot in
                guard let cycle = snapshot.billingCycle else { return nil }
                var next = snapshot
                next.fiveHour = nil
                next.weekly = cycle
                return next
            }
            if shouldShowTimelineSection(key: key, snapshot: projected, accountExists: appState.cursorAccount != nil) {
                let isWeekLong = appState.cursorQuota?.billingCycle?.isWeekLong == true
                sections.append(timelineSection(
                    key: key,
                    title: isWeekLong ? tr("Cursor (incl. Grok Bot)", "Cursor（含 Grok Bot）") : "Cursor",
                    tint: .cursorAccent,
                    snapshot: projected,
                    windowBadgeOverride: isWeekLong ? tr("Weekly", "周") : tr("Cycle", "账期")
                ))
            }
        }

        if timelineIncludes(.antigravity) && settingsStore.showAntigravity {
            // Gemini 常规组、Gemini 4 Argon 独立周池、3P 组(Claude / GPT-OSS 等)各自一条。
            let key = QuotaHistoryAccountKey.antigravityPrimary()
            if shouldShowTimelineSection(key: key, snapshot: appState.antigravityQuota, accountExists: appState.antigravityAccount != nil) {
                sections.append(timelineSection(
                    key: key,
                    title: "Antigravity · Gemini",
                    tint: .antigravityAccent,
                    snapshot: appState.antigravityQuota
                ))
            }
            let argonKey = QuotaHistoryAccountKey.antigravityArgon()
            let argon: QuotaSnapshot? = appState.antigravityQuota.flatMap { snapshot in
                guard let w = snapshot.argonWeekly else { return nil }
                var projected = snapshot
                projected.fiveHour = nil
                projected.weekly = w
                return projected
            }
            if shouldShowTimelineSection(key: argonKey, snapshot: argon, accountExists: false) {
                sections.append(timelineSection(
                    key: argonKey,
                    title: "Antigravity · Gemini 4 Argon",
                    tint: .antigravityAccent,
                    snapshot: argon,
                    windowBadgeOverride: tr("Weekly", "周")
                ))
            }
            let thirdPartyKey = QuotaHistoryAccountKey.antigravityThirdParty()
            // 3P 组投影成 fiveHour,复用 5H 的当前值 / 窗口推断。没有 3P 组时为 nil。
            let thirdParty: QuotaSnapshot? = appState.antigravityQuota.flatMap { snapshot in
                guard let other = snapshot.otherModels else { return nil }
                var projected = snapshot
                projected.fiveHour = other
                projected.weekly = snapshot.otherModelsWeekly
                return projected
            }
            if shouldShowTimelineSection(key: thirdPartyKey, snapshot: thirdParty, accountExists: false) {
                let models = appState.antigravityQuota?.otherModelsLabel
                sections.append(timelineSection(
                    key: thirdPartyKey,
                    title: models.map { "Antigravity · 3P(\($0))" } ?? "Antigravity · 3P",
                    tint: .antigravityAccent,
                    snapshot: thirdParty
                ))
            }
        }

        return sections
    }

    private func timelineSection(
        key: String,
        title: String,
        tint: Color,
        snapshot: QuotaSnapshot?,
        windowBadgeOverride: String? = nil
    ) -> QuotaTimelineSection {
        let window = effectiveTimelineWindow(key: key, snapshot: snapshot)
        let events = timelineEvents(for: key, window: window)
        let sample = QuotaHistoryStore.sample(in: appState.quotaHistory, accountKey: key, window: window)
        // 曲线画到区间末尾或现在(取早的);区间整个在未来时不画尾巴。
        let (from, to) = rangeBounds
        let now = Date()
        let plotEnd: Date? = from < now ? min(to, now) : nil
        // 区间内平线或首条变动之前的起始基线:取「区间起点」和「开始连续记录的时间」里较晚的那个。
        // 若当前样本的 trackingSince 晚于首条变动但区间之前已有历史事件,回退到区间起点。
        let hasPriorEvent = from > .distantPast && appState.quotaHistory.events.contains {
            $0.accountKey == key && $0.windowKind == window && $0.sampledAt < from
        }
        let sampleStart = sample.map { max(from, $0.trackingSince ?? $0.sampledAt) }
        let plotStart: Date? = {
            if let sampleStart, let first = events.first, sampleStart >= first.sampledAt, hasPriorEvent {
                return from
            }
            if let sampleStart { return sampleStart }
            return hasPriorEvent ? from : nil
        }()
        return QuotaTimelineSection(
            accountKey: key,
            title: title,
            tint: tint,
            window: window,
            windowBadgeOverride: windowBadgeOverride,
            currentRemaining: sample?.remainingPercent ?? roundedRemaining(snapshot, window: window),
            totalDelta: events.reduce(0) { $0 + $1.deltaPercent },
            latestEventAt: events.last?.sampledAt,
            events: events,
            plotStart: plotStart,
            plotEnd: plotEnd
        )
    }

    /// 这个账号在时间轴上实际显示的窗口:选周额度就是周;选 5 小时时,
    /// 没有 5H 窗口(无 5 小时限制)的服务退回周额度,与记录逻辑一致。
    private func effectiveTimelineWindow(key: String, snapshot: QuotaSnapshot?) -> QuotaHistoryWindowKind {
        guard timelineWindow == .fiveHour else { return .weekly }
        if let snapshot {
            return snapshot.fiveHourUnlimited ? .weekly : .fiveHour
        }
        let history = appState.quotaHistory
        if QuotaHistoryStore.sample(in: history, accountKey: key, window: .fiveHour) == nil,
           QuotaHistoryStore.sample(in: history, accountKey: key, window: .weekly) != nil {
            return .weekly
        }
        return .fiveHour
    }

    private func shouldShowTimelineSection(key: String, snapshot: QuotaSnapshot?, accountExists: Bool) -> Bool {
        let history = appState.quotaHistory
        return accountExists
            || snapshot != nil
            || QuotaHistoryStore.sample(in: history, accountKey: key, window: .fiveHour) != nil
            || QuotaHistoryStore.sample(in: history, accountKey: key, window: .weekly) != nil
            || history.events.contains { $0.accountKey == key }
    }

    private func timelineEvents(for key: String, window: QuotaHistoryWindowKind) -> [QuotaChangeEvent] {
        let (from, to) = rangeBounds
        return appState.quotaHistory.events
            .filter { $0.accountKey == key && $0.windowKind == window && $0.sampledAt >= from && $0.sampledAt < to }
            .sorted { $0.sampledAt < $1.sampledAt }
    }

    private func roundedRemaining(_ snapshot: QuotaSnapshot?, window: QuotaHistoryWindowKind) -> Int? {
        let source = window == .fiveHour ? snapshot?.fiveHour : snapshot?.weekly
        guard let remaining = source?.remainingPercent else { return nil }
        return max(0, min(100, Int(remaining.rounded())))
    }

    /// 从概览的周额度条跳过来:只看这个服务的周额度曲线。
    /// 今天 / 昨天太短,看不出周额度是哪天掉下来的,改成近 7 天。
    private func showWeeklyHistory(_ filter: StatsServiceFilter) {
        serviceFilter = filter
        timelineWindow = .weekly
        if range == .today || range == .yesterday {
            range = .last7
        }
        viewMode = .timeline
    }

    private func importedCodexTimelineTitle(_ account: ImportedCodexAccount, index: Int) -> String {
        if SettingsStore.shared.privacyMode {
            return tr("Codex · Account \(index + 1)", "Codex · 账号 \(index + 1)")
        }
        if !account.alias.isEmpty { return "Codex · \(account.alias)" }
        if let email = account.email, !email.isEmpty {
            return "Codex · \(email.components(separatedBy: "@").first ?? email)"
        }
        return "Codex · \(account.id)"
    }

    private func modelGroup(title: String, tint: Color, rows: [ModelRow]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                ServiceMark(color: tint, size: 6, cornerRadius: 1.5)
                Text(title.uppercased())
                    .font(.system(size: 10, weight: .semibold))
                    .kerning(0.4)
                    .foregroundStyle(.tertiary)
            }
            if rows.isEmpty {
                Text(tr("No data", "无数据"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 12)
            } else {
                ForEach(rows) { row in
                    HStack {
                        Text(row.model)
                            .font(.system(size: 12.5))
                        Spacer()
                        Text("\(tr("in", "入")) \(StatsFormatter.compactToken(row.totals.inputWithCacheTokens))")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        Text("\(tr("out", "出")) \(StatsFormatter.compactToken(row.totals.outputTokens))")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        let priced = Pricing.hasPrice(model: row.model)
                        Text(priced ? StatsFormatter.cost(row.totals.costUSD) : StatsFormatter.unpriced)
                            .font(.system(size: 12.5, weight: priced ? .semibold : .regular))
                            .foregroundStyle(priced ? HierarchicalShapeStyle.primary : HierarchicalShapeStyle.secondary)
                            .monospacedDigit()
                            .frame(width: 96, alignment: .trailing)
                    }
                    .padding(.leading, 12)
                }
            }
        }
    }

    // MARK: Data helpers

    private var settingsStore: SettingsStore { SettingsStore.shared }

    private var enabledFilters: [StatsServiceFilter] {
        var items: [StatsServiceFilter] = []
        if settingsStore.showCodex { items.append(.codex) }
        if settingsStore.showClaude { items.append(.claude) }
        if settingsStore.showCursor { items.append(.cursor) }
        if settingsStore.showAntigravity { items.append(.antigravity) }
        return items
    }

    private var visibleQuotaFilters: [StatsServiceFilter] {
        switch serviceFilter {
        case .all:
            return enabledFilters
        default:
            return enabledFilters.contains(serviceFilter) ? [serviceFilter] : []
        }
    }

    private var spendApps: [UsageApp] {
        visibleQuotaFilters.compactMap { filter in
            switch filter {
            case .all: return nil
            default: return filter.usageApp
            }
        }
    }

    /// 侧栏数字:带周期标签,取几个窗口里剩得最少的那个。
    /// 5 小时还剩 73% 但周额度只剩 3% 时显示「周 3%」,不会被 5 小时的数字盖住。
    private func sidebarQuota(_ filter: StatsServiceFilter) -> (text: String?, remaining: Double?) {
        let fiveHour = tr("5h", "5h")
        let weekly = tr("Wk", "周")
        let candidates: [(label: String, window: QuotaWindow?)]
        switch filter {
        case .all:
            return (nil, nil)
        case .codex:
            candidates = [(fiveHour, appState.codexQuota?.displayFiveHour()), (weekly, appState.codexQuota?.displayWeekly())]
        case .claude:
            candidates = [(fiveHour, appState.claudeQuota?.displayFiveHour()), (weekly, appState.claudeQuota?.displayWeekly())]
        case .cursor:
            let cycle = appState.cursorQuota?.displayBillingCycle()
            candidates = [(cycle?.isWeekLong == true ? weekly : tr("Cycle", "账期"), cycle)]
        case .antigravity:
            // 看 Gemini 常规池(5h / 周)与独立 Argon 周池里剩得最少的那个。
            candidates = [
                (fiveHour, appState.antigravityQuota?.displayFiveHour()),
                (weekly, appState.antigravityQuota?.displayWeekly()),
                (weekly, appState.antigravityQuota?.displayArgonWeekly())
            ]
        }
        // 同值时保留在前的 5h。
        let tightest = candidates
            .compactMap { item in item.window.map { (label: item.label, remaining: $0.remainingPercent) } }
            .min { $0.remaining < $1.remaining }
        guard let tightest else { return ("—", nil) }
        return ("\(tightest.label) \(Int(tightest.remaining.rounded()))%", tightest.remaining)
    }

    private func focus(_ filter: StatsServiceFilter) {
        serviceFilter = serviceFilter == filter ? .all : filter
    }

    private func accountPlan(_ raw: String?) -> String {
        if let raw, !raw.isEmpty { return raw }
        return tr("This Mac", "本机账号")
    }

    private var cursorUnsupported: Bool {
        guard appState.cursorQuota?.displayBillingCycle() == nil else { return false }
        let error = appState.cursorQuotaError ?? ""
        return error.contains("暂不支持")
            || error.localizedCaseInsensitiveContains("unsupported")
            || error.contains("没有个人")
    }

    private var cursorPlanLine: String {
        if appState.cursorQuota?.displayBillingCycle() != nil {
            return accountPlan(appState.cursorAccount?.planType)
        }
        if let error = appState.cursorQuotaError, !error.isEmpty {
            return error
        }
        if appState.cursorAccount?.accessToken?.isEmpty == false {
            return tr("Signed in. Quota hasn't come back yet.", "已登录，额度尚未返回")
        }
        return tr("Not detected", "未识别")
    }

    private var antigravityPlanLine: String {
        if appState.antigravityQuota?.displayFiveHour() != nil {
            return accountPlan(appState.antigravityAccount?.planName ?? appState.antigravityQuota?.planType)
        }
        if let error = appState.antigravityQuotaError, !error.isEmpty {
            return error
        }
        if appState.antigravityHubRunning {
            return tr("Antigravity is open. Quota hasn't come back yet.", "Antigravity 已打开，额度尚未返回")
        }
        return tr("Open Antigravity in the Gemini app", "在 Gemini 桌面版里打开 Antigravity 后显示")
    }

    private var usageSubtitle: String {
        let rangeName = tr(range.englishLabel, range.chineseLabel)
        if range == .thisWeek, dailySamples.count <= 1 {
            return "\(rangeName) · \(tr("The week starts on Monday. Only one day has usage so far.", "本周从周一开始，目前只有一天有用量。"))"
        }
        return "\(rangeName) · \(tr("Summed by day.", "按天汇总。"))"
    }

    private func formatSpendDelta(_ value: Double) -> String {
        let arrow = value > 0 ? "↑" : "↓"
        return "\(arrow) \(String(format: "%.1f", Swift.abs(value)))%"
    }

    private var metricItems: [MetricItem] {
        var items: [MetricItem] = [
            MetricItem(
                id: "tokens",
                label: "Tokens",
                value: StatsFormatter.compactToken(currentTotalsAll.totalTokens),
                delta: deltaPercent(
                    current: Double(currentTotalsAll.totalTokens),
                    previous: Double(previousTotalsAll.totalTokens)
                )
            )
        ]
        if spendApps.count >= 2 {
            items.append(MetricItem(
                id: "spend",
                label: tr("Spend", "花费"),
                value: StatsFormatter.cost(currentTotalsAll.costUSD),
                delta: deltaPercent(
                    current: currentTotalsAll.costUSD.doubleValue,
                    previous: previousTotalsAll.costUSD.doubleValue
                )
            ))
        }
        for app in spendApps {
            items.append(MetricItem(
                id: app.rawValue,
                label: app.displayName,
                value: StatsFormatter.cost(currentTotals(app).costUSD),
                delta: deltaPercent(
                    current: currentTotals(app).costUSD.doubleValue,
                    previous: previousTotals(app).costUSD.doubleValue
                )
            ))
        }
        return items
    }

    private var spendShares: [SpendShare] {
        spendApps.map { app in
            SpendShare(app: app, value: currentTotals(app).costUSD.doubleValue)
        }
    }

    private var spendModelRows: [SpendModelRow] {
        spendApps.flatMap { app in
            modelRows(for: app).map {
                SpendModelRow(app: app, model: $0.model, totals: $0.totals)
            }
        }
    }

    private var rangeBounds: (from: Date, to: Date) {
        range.bounds(customFrom: customFrom, customTo: customTo)
    }

    private var previousRangeBounds: (from: Date, to: Date)? {
        range.previousBounds(customFrom: customFrom, customTo: customTo)
    }

    private var filteredBuckets: [UsageBucket] {
        let (from, to) = rangeBounds
        let apps = Set(spendApps)
        return appState.usageService.aggregator.snapshot()
            .filter { $0.day >= from && $0.day < to && apps.contains($0.app) }
    }

    private var currentTotalsAll: UsageTotals {
        var t = UsageTotals.zero
        for b in filteredBuckets { t.add(b) }
        return t
    }

    private func currentTotals(_ app: UsageApp) -> UsageTotals {
        var t = UsageTotals.zero
        for b in filteredBuckets where b.app == app { t.add(b) }
        return t
    }

    private var previousTotalsAll: UsageTotals {
        guard let bounds = previousRangeBounds else { return .zero }
        let apps = Set(spendApps)
        let buckets = appState.usageService.aggregator.snapshot()
            .filter { $0.day >= bounds.from && $0.day < bounds.to && apps.contains($0.app) }
        var t = UsageTotals.zero
        for b in buckets { t.add(b) }
        return t
    }

    private func previousTotals(_ app: UsageApp) -> UsageTotals {
        guard let bounds = previousRangeBounds else { return .zero }
        let buckets = appState.usageService.aggregator.snapshot()
            .filter { $0.app == app && $0.day >= bounds.from && $0.day < bounds.to }
        var t = UsageTotals.zero
        for b in buckets { t.add(b) }
        return t
    }

    private func deltaPercent(current: Double, previous: Double) -> Double? {
        guard previousRangeBounds != nil else { return nil }
        guard previous > 0 else { return nil }
        return ((current - previous) / previous) * 100
    }

    private var dailySamples: [DailySample] {
        var byDay: [Date: [UsageApp: Decimal]] = [:]
        for b in filteredBuckets {
            byDay[b.day, default: [:]][b.app, default: 0] += b.costUSD
        }
        let apps = spendApps
        return byDay
            .map { DailySample(day: $0.key, apps: apps, costs: $0.value) }
            .sorted { $0.day < $1.day }
    }

    private func modelRows(for app: UsageApp) -> [ModelRow] {
        var byModel: [String: UsageTotals] = [:]
        for b in filteredBuckets where b.app == app {
            var t = byModel[b.model] ?? .zero
            t.add(b)
            byModel[b.model] = t
        }
        return byModel
            .map { ModelRow(model: $0.key, totals: $0.value) }
            .sorted { $0.totals.costUSD > $1.totals.costUSD }
    }

    private func placeholderHeight(_ height: CGFloat, message: String) -> some View {
        Text(message)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .frame(height: height)
    }
}

// MARK: - Overview models

private struct MetricItem: Identifiable {
    let id: String
    let label: String
    let value: String
    let delta: Double?
}

private struct SpendShare {
    let app: UsageApp
    let value: Double
}

private struct SpendModelRow: Identifiable {
    var id: String { "\(app.rawValue)|\(model)" }
    let app: UsageApp
    let model: String
    let totals: UsageTotals
}

private struct QuotaHeroCard: View {
    /// 一栏:左边 58pt 剩余环,右边 2~3 行文字;下面可选一条不同周期的额度。
    struct Column {
        /// 环右侧第一行(13pt semibold),如「5 小时剩余」「账期剩余」「Gemini」。
        var title: String
        /// 标题后的补充(11pt secondary),如「含 Claude · GPT-OSS」。
        var note: String? = nil
        /// 标题下的说明(12pt secondary),分组时写窗口名「5 小时剩余」。
        var caption: String? = nil
        /// 最后一行(12pt),重置时间。
        var detail: String
        var remaining: Double?
        var meter: Meter? = nil
    }

    struct Meter {
        var label: String
        var detail: String?
        var percent: Double
        /// 有值时整条可点,跳到时间轴看这个窗口的变化(周额度条用)。
        var onShowHistory: (() -> Void)? = nil
    }

    let title: String
    let plan: String
    let logoName: String
    let fallback: String
    let tint: Color
    var logoSize: CGFloat = 13
    let columns: [Column]
    let action: () -> Void

    // 卡片整体用点按手势而不是 Button:里面的周额度条是独立按钮,嵌在 Button 里点击会被外层吃掉。
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            HStack(alignment: .top, spacing: 0) {
                ForEach(Array(columns.enumerated()), id: \.offset) { index, column in
                    if index > 0 {
                        Divider()
                            .padding(.horizontal, 14)
                    }
                    columnView(column)
                }
            }
            .padding(.top, 14)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .ccPanel(cornerRadius: 12)
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
        .pointingHandCursor()
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: Text(tr("Show only this service", "只看这个服务")), action)
    }

    private var header: some View {
        HStack(spacing: 10) {
            ServiceTile(
                logoName: logoName,
                fallback: fallback,
                tint: tint,
                size: 22,
                logoSize: logoSize,
                cornerRadius: 6
            )
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text(plan)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
        }
    }

    private func columnView(_ column: Column) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                ring(column.remaining)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(column.title)
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                        if let note = column.note {
                            Text(note)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                    if let caption = column.caption {
                        Text(caption)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Text(column.detail)
                        .font(.system(size: 12))
                        .monospacedDigit()
                        .foregroundStyle(column.caption == nil ? .secondary : .primary)
                        .lineLimit(1)
                }
            }
            if let meter = column.meter {
                meterView(meter)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func ring(_ remaining: Double?) -> some View {
        ProgressRing(value: (remaining ?? 0) / 100, tint: ringColor(remaining), diameter: 58, stroke: 5) {
            Text(remaining.map { "\(Int($0.rounded()))%" } ?? "—")
                .font(.system(size: 13, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(.primary)
        }
    }

    private func ringColor(_ remaining: Double?) -> Color {
        guard let remaining else { return Color.secondary.opacity(0.35) }
        if remaining > 50 { return tint }
        if remaining < 10 { return statusColor(remainingPercent: 0, tint: tint) }
        return statusColor(remainingPercent: remaining, tint: tint)
    }

    @ViewBuilder
    private func meterView(_ meter: Meter) -> some View {
        if let open = meter.onShowHistory {
            Button(action: open) {
                meterBody(meter, linked: true)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointingHandCursor()
            .accessibilityHint(Text(tr("Shows how this quota changed", "查看这个额度的变化")))
        } else {
            meterBody(meter, linked: false)
        }
    }

    private func meterBody(_ meter: Meter, linked: Bool) -> some View {
        let color = statusColor(remainingPercent: meter.percent, tint: tint)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(meter.label)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let detail = meter.detail {
                    Text(detail)
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                Text("\(Int(meter.percent.rounded()))%")
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(color)
                if linked {
                    // 提示这条能点:跳到时间轴看周额度变化。
                    Image(systemName: "chart.xyaxis.line")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }
            }
            ProgressBar(value: meter.percent / 100, tint: color, height: 5)
        }
        .padding(.top, 14)
    }
}

// MARK: - Panel container

private struct Panel<Content: View>: View {
    let title: String
    let chinese: String
    var right: AnyView? = nil
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(tr(title, chinese))
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer()
                if let right { right }
            }
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .ccPanel(cornerRadius: 12)
    }
}

private struct LegendChip: View {
    let color: Color
    let label: String

    var body: some View {
        HStack(spacing: 5) {
            ServiceMark(color: color, size: 9)
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - KPI card

private struct KPICard: View {
    let english: String
    let chinese: String
    let value: String
    let delta: Double?
    let tint: Color?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                if let tint {
                    ServiceMark(color: tint, size: 6, cornerRadius: 1.5)
                }
                Text(tr(english, chinese))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(value)
                    .font(.system(size: 22, weight: .semibold))
                    .kerning(-0.5)
                    .monospacedDigit()
                    .foregroundStyle(tint ?? .primary)
                if let delta {
                    Text(formatDelta(delta))
                        .font(.system(size: 11, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(delta > 0 ? Color.green : Color.red)
                }
            }
        }
        .padding(.vertical, 11)
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .ccPanel(cornerRadius: 10)
    }

    private func formatDelta(_ value: Double) -> String {
        let arrow = value >= 0 ? "↑" : "↓"
        let abs = Swift.abs(value)
        return "\(arrow) \(String(format: "%.1f", abs))%"
    }
}

// MARK: - By service row

private struct ByServiceRow: View {
    let title: String
    let subtitle: String
    let tint: Color
    let value: Decimal
    let totalValue: Decimal
    let tokens: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                ServiceMark(color: tint, size: 8)
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                Spacer()
                Text(StatsFormatter.cost(value))
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
            }
            ProgressBar(value: ratio, tint: tint, height: 5)
                .padding(.leading, 16)
            HStack {
                Text("\(StatsFormatter.compactToken(tokens)) Tokens")
                    .font(.system(size: 10.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(Int((ratio * 100).rounded()))% \(tr("of spend", "占比"))")
                    .font(.system(size: 10.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .padding(.leading, 16)
        }
        .padding(.vertical, 8)
    }

    private var ratio: Double {
        guard totalValue > 0 else { return 0 }
        let n = NSDecimalNumber(decimal: value).doubleValue
        let d = NSDecimalNumber(decimal: totalValue).doubleValue
        guard d > 0 else { return 0 }
        return n / d
    }
}

// MARK: - Limit ring row

private struct LimitRingRow: View {
    let label: String
    let window: QuotaWindow?
    let tint: Color
    /// 服务端未下发 5h 窗口(取消限制)时为 true,显示 ∞ + 满环
    var unlimited: Bool = false

    var body: some View {
        HStack(spacing: 11) {
            ProgressRing(
                value: unlimited ? 1 : (window?.remainingPercent ?? 0) / 100,
                tint: ringColor,
                diameter: 32,
                stroke: 4
            ) {
                Text(percentText)
                    .font(.system(size: 9.5, weight: .semibold))
                    .monospacedDigit()
            }
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    ServiceMark(color: tint, size: 7)
                    Text(label)
                        .font(.system(size: 12, weight: .medium))
                }
                Text(resetText)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Spacer()
        }
        .padding(.vertical, 7)
    }

    private var ringColor: Color {
        if unlimited { return tint }
        guard let remaining = window?.remainingPercent else { return .secondary }
        if remaining > 50 { return tint }
        if remaining < 10 { return statusColor(remainingPercent: 0, tint: tint) }
        return statusColor(remainingPercent: remaining, tint: tint)
    }

    private var percentText: String {
        if unlimited { return "∞" }
        guard let window else { return "--" }
        return "\(Int(window.remainingPercent.rounded()))"
    }

    private var resetText: String {
        if unlimited { return tr("No 5-hour limit", "无 5 小时限制") }
        return formatResetHint(window?.resetsAt)
    }
}

// MARK: - Quota timeline

private struct QuotaTimelineAccountPanel: View {
    let section: QuotaTimelineSection
    /// 所有账号共用的 X 轴范围,上下几张图的时刻对得齐。
    let xDomain: ClosedRange<Date>?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            let points = section.linePoints
            if section.events.isEmpty, !points.isEmpty, let value = section.currentRemaining {
                // 没有变动也画出当前值的平线,一眼能看到「一直是多少」。
                QuotaTimelineChart(events: [], points: points, tint: section.tint, sharedDomain: xDomain)
                    .frame(height: 180)
                Text(tr("No change in this range. Remaining has stayed at \(value)%.", "该区间额度没有变化,一直是 \(value)%"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            } else if section.events.isEmpty {
                Text(tr("No changes in range", "该区间暂无变动"))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 120)
            } else {
                QuotaTimelineChart(events: section.events, points: points, tint: section.tint, sharedDomain: xDomain)
                    .frame(height: 180)
                QuotaTimelineTable(events: section.events)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .ccPanel(cornerRadius: 12)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            HStack(spacing: 7) {
                ServiceMark(color: section.tint, size: 8)
                Text(section.title)
                    .font(.system(size: 13, weight: .semibold))
                if let label = windowLabel {
                    Text(label)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule().fill(Color.secondary.opacity(0.12))
                        )
                }
            }
            Spacer()
            timelineMetric(label: tr("Current", "当前"), value: currentText)
            timelineMetric(
                label: tr("Net", "净变"),
                value: StatsFormatter.quotaDelta(section.totalDelta),
                valueColor: section.totalDelta < 0 ? .red : .green
            )
            timelineMetric(label: tr("Latest", "最近"), value: latestText)
        }
    }

    private func timelineMetric(label: String, value: String, valueColor: Color = .primary) -> some View {
        VStack(alignment: .trailing, spacing: 1) {
            Text(label)
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                .foregroundStyle(valueColor)
        }
    }

    private var windowLabel: String? {
        if let override = section.windowBadgeOverride { return override }
        switch section.window {
        case .fiveHour: return tr("5H", "5H")
        case .weekly: return tr("Weekly", "周")
        case nil: return nil
        }
    }

    private var currentText: String {
        guard let value = section.currentRemaining else { return "--" }
        return "\(value)%"
    }

    private var latestText: String {
        guard let date = section.latestEventAt else { return "--" }
        return Calendar.current.isDateInToday(date)
            ? StatsFormatter.time(date)
            : StatsFormatter.monthDayTime(date)
    }
}

private struct QuotaTimelineChart: View {
    /// 真实变动,画点、可悬浮查看。
    let events: [QuotaChangeEvent]
    /// 折线 / 面积的点(含尾部延伸)。
    let points: [QuotaTimelinePoint]
    let tint: Color
    /// 外部给定的共用 X 轴范围;为空时按本图的点自己算。
    var sharedDomain: ClosedRange<Date>? = nil
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovered: QuotaChangeEvent?

    /// 给 X 轴首尾各留约 4% padding,避免首点贴着 Y 轴标签、尾点贴着右缘。
    /// 单点(lo == hi)时给 ±5 分钟,防止 domain 退化。
    private var xDomain: ClosedRange<Date> {
        if let sharedDomain { return sharedDomain }
        return Self.domain(for: points.map(\.date))
    }

    /// 首尾各留约 4% padding;单点时给 ±5 分钟。
    static func domain(for dates: [Date]) -> ClosedRange<Date> {
        guard let lo = dates.min(), let hi = dates.max() else {
            let now = Date()
            return now.addingTimeInterval(-300)...now.addingTimeInterval(300)
        }
        guard lo < hi else {
            return lo.addingTimeInterval(-300)...lo.addingTimeInterval(300)
        }
        let pad = hi.timeIntervalSince(lo) * 0.04
        return lo.addingTimeInterval(-pad)...hi.addingTimeInterval(pad)
    }

    /// X 轴刻度。按跨度挑一个整齐的步长(10 分钟 … 30 天),对齐到整点 / 整天,最多 6 个。
    /// 不用 `.automatic`:它会给出 12:38 这类不整齐的时刻;也不再按「domain 首尾是否同一天」
    /// 判断日期模式——首尾的 4% padding 越过 0 点时,单日区间会被误判成跨天,每个刻度都写成同一天。
    /// 离首尾太近的刻度去掉,避免标签被裁成「1…」。
    private var axisTicks: (dates: [Date], dateMode: Bool) {
        let lo = xDomain.lowerBound
        let hi = xDomain.upperBound
        let span = hi.timeIntervalSince(lo)
        guard span > 0 else { return ([], false) }
        let minute: TimeInterval = 60
        let hour: TimeInterval = 3600
        let day: TimeInterval = 86400
        let steps: [TimeInterval] = [
            10 * minute, 15 * minute, 30 * minute,
            hour, 2 * hour, 3 * hour, 4 * hour, 6 * hour, 12 * hour,
            day, 2 * day, 7 * day, 14 * day, 30 * day
        ]
        let step = steps.first { span / $0 <= 6 } ?? 30 * day
        let calendar = Calendar.current
        var tick = calendar.startOfDay(for: lo)
        if step < day {
            // 步长整除 24 小时,从当天 0 点起累加即是整点刻度。
            let offset = lo.timeIntervalSince(tick)
            tick = tick.addingTimeInterval((offset / step).rounded(.up) * step)
        } else {
            while tick < lo {
                tick = calendar.date(byAdding: .day, value: 1, to: tick) ?? hi
            }
        }
        let first = lo.addingTimeInterval(span * 0.03)
        let last = hi.addingTimeInterval(-span * 0.06)
        var dates: [Date] = []
        while tick <= hi {
            if tick >= first && tick <= last { dates.append(tick) }
            if step < day {
                tick = tick.addingTimeInterval(step)
            } else {
                tick = calendar.date(byAdding: .day, value: Int(step / day), to: tick) ?? hi.addingTimeInterval(1)
            }
        }
        return (dates, step >= day)
    }

    /// 刻度文字:按天步长写 `MM-dd`;按时刻写 `HH:mm`,落在 0 点的刻度写日期,跨天时一眼能看到分界。
    private func axisLabel(_ date: Date, dateMode: Bool) -> String {
        if dateMode { return StatsFormatter.monthDay(date) }
        let calendar = Calendar.current
        if calendar.startOfDay(for: date) == date { return StatsFormatter.monthDay(date) }
        return StatsFormatter.time(date)
    }

    var body: some View {
        Chart(points) { point in
            AreaMark(
                x: .value("Time", point.date),
                yStart: .value("Base", 0),
                yEnd: .value("Remaining", point.value)
            )
            .foregroundStyle(tint.opacity(0.12))
            .interpolationMethod(.stepEnd)

            LineMark(
                x: .value("Time", point.date),
                y: .value("Remaining", point.value)
            )
            .foregroundStyle(tint)
            .lineStyle(StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
            .interpolationMethod(.stepEnd)
        }
        .chartXScale(domain: xDomain)
        .chartYScale(domain: 0...100)
        .chartXAxis {
            let ticks = axisTicks
            AxisMarks(values: ticks.dates) { value in
                AxisGridLine()
                    .foregroundStyle(.quaternary)
                AxisValueLabel {
                    if let date = value.as(Date.self) {
                        Text(axisLabel(date, dateMode: ticks.dateMode))
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(Color.primary.opacity(0.65))
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: [0, 20, 50, 80, 100]) { value in
                AxisGridLine()
                    .foregroundStyle(.quaternary)
                AxisValueLabel {
                    if let intValue = value.as(Int.self) {
                        Text("\(intValue)%")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(Color.primary.opacity(0.65))
                    }
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geo in
                if let anchor = proxy.plotFrame {
                    let plot = geo[anchor]
                    ForEach(events) { event in
                        if let xPos = proxy.position(forX: event.sampledAt),
                           let yPos = proxy.position(forY: event.afterRemainingPercent) {
                            timelineDot
                                .position(x: plot.minX + xPos, y: plot.minY + yPos)
                        }
                    }
                }
                Rectangle()
                    .fill(.clear)
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            hovered = event(at: location, proxy: proxy, geo: geo)
                        case .ended:
                            hovered = nil
                        }
                    }
                if let hovered, let anchor = proxy.plotFrame,
                   let xPos = proxy.position(forX: hovered.sampledAt) {
                    let plot = geo[anchor]
                    let yPos = proxy.position(forY: hovered.afterRemainingPercent) ?? 0
                    ChartCallout(lines: calloutLines(hovered))
                        .position(
                            x: clampX(plot.minX + xPos, in: plot),
                            y: clampY(plot.minY + yPos - 30, in: plot)
                        )
                }
            }
        }
    }

    /// 样式稿的点:直径 6.4pt 的实心圆,1.5pt 卡片色描边,把点和折线、面积隔开。
    private var timelineDot: some View {
        Circle()
            .fill(tint)
            .frame(width: 6.4, height: 6.4)
            .overlay(Circle().stroke(dotRing, lineWidth: 1.5))
    }

    private var dotRing: Color {
        colorScheme == .dark ? Color(white: 0.22) : .white
    }

    private func event(at location: CGPoint, proxy: ChartProxy, geo: GeometryProxy) -> QuotaChangeEvent? {
        guard let anchor = proxy.plotFrame else { return nil }
        let plot = geo[anchor]
        let xInPlot = location.x - plot.minX
        guard xInPlot >= 0, xInPlot <= plot.width else { return nil }
        guard let time: Date = proxy.value(atX: xInPlot, as: Date.self) else { return nil }
        return events.min {
            abs($0.sampledAt.timeIntervalSince(time)) < abs($1.sampledAt.timeIntervalSince(time))
        }
    }

    private func clampX(_ x: CGFloat, in plot: CGRect) -> CGFloat {
        min(max(x, plot.minX + 48), plot.maxX - 48)
    }

    private func clampY(_ y: CGFloat, in plot: CGRect) -> CGFloat {
        min(max(y, plot.minY + 22), plot.maxY - 22)
    }

    private func calloutLines(_ e: QuotaChangeEvent) -> [ChartCallout.Line] {
        // 今天的变动只写时刻,其它日子带上日期。
        let header = Calendar.current.isDateInToday(e.sampledAt)
            ? StatsFormatter.time(e.sampledAt)
            : StatsFormatter.monthDayTime(e.sampledAt)
        return [
            ChartCallout.Line(label: header, value: nil, color: nil),
            ChartCallout.Line(label: tr("Remaining", "剩余"), value: "\(e.afterRemainingPercent)%", color: nil),
            ChartCallout.Line(label: tr("Change", "变动"), value: StatsFormatter.quotaDelta(e.deltaPercent), color: nil)
        ]
    }
}

private struct QuotaTimelineTable: View {
    let events: [QuotaChangeEvent]

    private var rows: [QuotaChangeEvent] {
        events.sorted { $0.sampledAt > $1.sampledAt }
    }

    /// 按本地日期分组(倒序),时间列只写时分,跨天时靠分组行区分「今天 / 昨天 / 日期」。
    private var dayGroups: [QuotaTimelineDayGroup] {
        let calendar = Calendar.current
        var groups: [QuotaTimelineDayGroup] = []
        for event in rows {
            let day = calendar.startOfDay(for: event.sampledAt)
            if groups.last?.day == day {
                groups[groups.count - 1].events.append(event)
            } else {
                groups.append(QuotaTimelineDayGroup(day: day, events: [event]))
            }
        }
        return groups
    }

    /// 行数超过这个值时,表体收进固定高度的内部滚动区,表头不动;
    /// 否则一个账号一天几十次变动会把整页拉得很长,后面的账号要滚很久才看得到。
    private static let maxVisibleRows = 8
    /// 单行约 28pt(上下 7pt padding + 11.5pt 文字)+ 0.5pt 分隔线,8 行约 236pt。
    private static let scrollBodyHeight: CGFloat = 236

    var body: some View {
        let groups = dayGroups
        let rowCount = groups.reduce(0) { $0 + 1 + $1.events.count }
        VStack(spacing: 0) {
            headerRow
            if rowCount > Self.maxVisibleRows {
                ScrollView(.vertical) {
                    tableBody(groups)
                }
                .frame(height: Self.scrollBodyHeight)
            } else {
                tableBody(groups)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.secondary.opacity(0.14), lineWidth: 0.5)
        )
    }

    private func tableBody(_ groups: [QuotaTimelineDayGroup]) -> some View {
        VStack(spacing: 0) {
            ForEach(groups) { group in
                Divider()
                dayRow(group.day)
                ForEach(group.events) { event in
                    Divider()
                    row(event)
                }
            }
        }
    }

    private var headerRow: some View {
        HStack {
            tableHeader("Time", "时间", width: 82, alignment: .leading)
            tableHeader("Change", "变动值", width: 82, alignment: .trailing)
            tableHeader("After", "变动后剩余", width: 104, alignment: .trailing)
            tableHeader("Reset", "重置时间", width: 130, alignment: .trailing)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.secondary.opacity(0.06))
    }

    private func dayRow(_ day: Date) -> some View {
        HStack {
            Text(StatsFormatter.relativeDay(day))
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color.secondary.opacity(0.04))
        .accessibilityAddTraits(.isHeader)
    }

    private func row(_ event: QuotaChangeEvent) -> some View {
        HStack {
            tableText(StatsFormatter.time(event.sampledAt), width: 82, alignment: .leading)
            tableText(StatsFormatter.quotaDelta(event.deltaPercent), width: 82, alignment: .trailing)
                .foregroundStyle(event.deltaPercent < 0 ? Color.red : Color.green)
            tableText("\(event.afterRemainingPercent)%", width: 104, alignment: .trailing)
                .foregroundStyle(statusColor(remainingPercent: Double(event.afterRemainingPercent), tint: .secondary))
            tableText(StatsFormatter.resetTime(event.resetsAt), width: 130, alignment: .trailing)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    private func tableHeader(
        _ english: String,
        _ chinese: String,
        width: CGFloat,
        alignment: Alignment
    ) -> some View {
        Text(tr(english, chinese))
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: width, alignment: alignment)
    }

    private func tableText(_ text: String, width: CGFloat, alignment: Alignment) -> some View {
        Text(text)
            .font(.system(size: 11.5, design: .monospaced))
            .foregroundStyle(.primary)
            .frame(width: width, alignment: alignment)
    }
}

// MARK: - Daily usage chart (hover tooltip)

private struct DailyUsageChart: View {
    let samples: [DailySample]
    @State private var hovered: DailySample?

    var body: some View {
        Chart(samples) { sample in
            ForEach(sample.apps, id: \.self) { app in
                BarMark(
                    x: .value("Day", sample.day, unit: .day),
                    y: .value("Cost", sample.cost(app).doubleValue),
                    stacking: .standard
                )
                .foregroundStyle(app.tint)
                .cornerRadius(2)
                .opacity(barOpacity(sample))
            }
        }
        .chartXAxis {
            AxisMarks(values: .stride(by: .day, count: max(1, samples.count / 5))) { _ in
                AxisValueLabel(format: .dateTime.month(.abbreviated).day(), centered: true)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(Color.primary.opacity(0.65))
            }
        }
        .chartYAxis(.hidden)
        .chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle()
                    .fill(.clear)
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            hovered = sample(at: location, proxy: proxy, geo: geo)
                        case .ended:
                            hovered = nil
                        }
                    }
                if let hovered, let anchor = proxy.plotFrame,
                   let xPos = proxy.position(forX: hovered.day) {
                    let plot = geo[anchor]
                    Rectangle()
                        .fill(Color.primary.opacity(0.12))
                        .frame(width: 1, height: plot.height)
                        .position(x: plot.minX + xPos, y: plot.midY)
                    ChartCallout(lines: calloutLines(hovered))
                        .position(x: clampX(plot.minX + xPos, in: plot), y: plot.minY + 24)
                }
            }
        }
    }

    private func barOpacity(_ s: DailySample) -> Double {
        guard let hovered else { return 1 }
        return hovered.id == s.id ? 1 : 0.4
    }

    private func sample(at location: CGPoint, proxy: ChartProxy, geo: GeometryProxy) -> DailySample? {
        guard let anchor = proxy.plotFrame else { return nil }
        let plot = geo[anchor]
        let xInPlot = location.x - plot.minX
        guard xInPlot >= 0, xInPlot <= plot.width else { return nil }
        guard let day: Date = proxy.value(atX: xInPlot, as: Date.self) else { return nil }
        return samples.min {
            abs($0.day.timeIntervalSince(day)) < abs($1.day.timeIntervalSince(day))
        }
    }

    private func clampX(_ x: CGFloat, in plot: CGRect) -> CGFloat {
        min(max(x, plot.minX + 52), plot.maxX - 52)
    }

    private func calloutLines(_ s: DailySample) -> [ChartCallout.Line] {
        [ChartCallout.Line(label: StatsFormatter.day(s.day), value: nil, color: nil)]
            + s.apps.map { app in
                ChartCallout.Line(label: app.shortName, value: StatsFormatter.cost(s.cost(app)), color: app.tint)
            }
    }
}

// MARK: - Chart hover callout

private struct ChartCallout: View {
    struct Line: Identifiable {
        let id = UUID()
        let label: String
        let value: String?
        let color: Color?
    }
    let lines: [Line]

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(lines) { line in
                HStack(spacing: 5) {
                    if let color = line.color {
                        ServiceMark(color: color, size: 7)
                    }
                    Text(line.label)
                        .font(.system(size: 10.5, weight: line.value == nil ? .semibold : .regular))
                        .foregroundStyle(line.value == nil ? Color.primary : .secondary)
                    if let value = line.value {
                        Spacer(minLength: 10)
                        Text(value)
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(.primary)
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(.regularMaterial)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Color.secondary.opacity(0.18), lineWidth: 0.5)
        )
        .fixedSize()
        .allowsHitTesting(false)
        .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
    }
}

// MARK: - Daily / Model row models

private struct DailySample: Identifiable {
    var id: Date { day }
    let day: Date
    /// 参与堆叠的服务,按展示顺序(Codex 在最下)。
    let apps: [UsageApp]
    let costs: [UsageApp: Decimal]

    func cost(_ app: UsageApp) -> Decimal { costs[app] ?? 0 }
}

extension UsageApp {
    var tint: Color {
        switch self {
        case .codex: return .codexAccent
        case .claude: return .claudeAccent
        case .cursor: return .cursorAccent
        case .antigravity: return .antigravityAccent
        }
    }
}

private struct ModelRow: Identifiable {
    var id: String { model }
    let model: String
    let totals: UsageTotals
}

/// 明细表一行 = 一个 (day × app × model) bucket。
/// id 用三元组拼接,聚合器保证其唯一。
private struct BreakdownRow: Identifiable {
    let bucket: UsageBucket
    var id: String { "\(bucket.day.timeIntervalSince1970)-\(bucket.app.rawValue)-\(bucket.model)" }
}

private struct QuotaTimelineSection: Identifiable {
    var id: String { accountKey }
    let accountKey: String
    let title: String
    let tint: Color
    /// 当前监测的额度窗口(5H / 周),无可用窗口时为 nil。
    let window: QuotaHistoryWindowKind?
    /// 覆盖默认窗口 badge 文案(例如 Cursor 非周账期显示「账期」而非「周」)。
    var windowBadgeOverride: String? = nil
    let currentRemaining: Int?
    let totalDelta: Int
    let latestEventAt: Date?
    let events: [QuotaChangeEvent]
    /// 无变动时平线的起点。
    let plotStart: Date?
    /// 曲线末端(区间末尾或现在,取早的)。
    let plotEnd: Date?

    /// 折线 / 面积用的点:
    /// - 没有变动时画一条当前值的平线;
    /// - 有变动时先补上首条变动之前的 `beforeRemainingPercent` 基线点(从 `plotStart` 画到首条变动时刻),
    ///   再接各变动点的 `afterRemainingPercent` 和尾部延伸到 `plotEnd`,
    ///   这样「一直 100% 突然一笔归零」也能完整呈现 100% 平线与竖直下跌的趋势。
    /// 圆点仍只标在真实变动上。
    var linePoints: [QuotaTimelinePoint] {
        if events.isEmpty {
            guard let start = plotStart, let end = plotEnd, let value = currentRemaining, start <= end else {
                return []
            }
            return [
                QuotaTimelinePoint(id: 0, date: start, value: value),
                QuotaTimelinePoint(id: 1, date: end, value: value)
            ]
        }
        var points: [QuotaTimelinePoint] = []
        if let first = events.first {
            let leadingDate: Date
            if let start = plotStart, start < first.sampledAt {
                leadingDate = start
            } else {
                leadingDate = first.sampledAt
            }
            points.append(QuotaTimelinePoint(id: 0, date: leadingDate, value: first.beforeRemainingPercent))
        }
        for event in events {
            points.append(QuotaTimelinePoint(id: points.count, date: event.sampledAt, value: event.afterRemainingPercent))
        }
        if let last = events.last, let end = plotEnd, end > last.sampledAt {
            points.append(QuotaTimelinePoint(id: points.count, date: end, value: last.afterRemainingPercent))
        }
        return points
    }
}

private extension QuotaTimelineSection {
    /// 各账号的点合在一起算一个 X 轴范围。某个服务晚开始记录,它的线就从对应时刻起画,
    /// 不会被单独拉满整张图、看起来像一直都是这个值。
    static func sharedDomain(_ sections: [QuotaTimelineSection]) -> ClosedRange<Date>? {
        let dates = sections.flatMap { $0.linePoints.map(\.date) }
        guard !dates.isEmpty else { return nil }
        return QuotaTimelineChart.domain(for: dates)
    }
}

private struct QuotaTimelineDayGroup: Identifiable {
    var id: Date { day }
    let day: Date
    var events: [QuotaChangeEvent]
}

private struct QuotaTimelinePoint: Identifiable {
    let id: Int
    let date: Date
    let value: Int
}

// MARK: - Formatter

enum StatsFormatter {
    /// 价格表（远程 + 内置）里查不到的模型不显示 $0.00，避免被误读成免费。
    @MainActor
    static var unpriced: String { tr("Unpriced", "未定价") }

    static func cost(_ value: Decimal) -> String {
        let ns = NSDecimalNumber(decimal: value)
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.locale = Locale(identifier: "en_US_POSIX")
        f.groupingSeparator = ","
        f.minimumFractionDigits = 2
        f.maximumFractionDigits = 2
        return "$\(f.string(from: ns) ?? "0.00")"
    }

    static func token(_ value: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.locale = Locale(identifier: "en_US_POSIX")
        f.groupingSeparator = ","
        return f.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    /// 紧凑显示。中文用 万 / 亿,英文用 k / M / B。
    /// zh:  6772.37 万  /  1.23 亿  /  1,234
    /// en:  67.7M  /  248.3k  /  1,234
    @MainActor
    static func compactToken(_ value: Int) -> String {
        let v = Double(value)
        switch L10n.current {
        case .zh:
            if v >= 100_000_000 {
                return "\(trimTrailingZeros(v / 100_000_000)) 亿"
            }
            if v >= 10_000 {
                return "\(trimTrailingZeros(v / 10_000)) 万"
            }
            return token(value)
        case .en:
            if v >= 1_000_000_000 {
                return String(format: "%.2fB", v / 1_000_000_000)
            }
            if v >= 1_000_000 {
                return String(format: "%.2fM", v / 1_000_000)
            }
            if v >= 1_000 {
                return String(format: "%.1fk", v / 1_000)
            }
            return "\(value)"
        }
    }

    /// 保留两位小数,去掉末尾多余的 0(如 6772.30 → 6772.3,1234.00 → 1234)。
    private static func trimTrailingZeros(_ value: Double) -> String {
        let s = String(format: "%.2f", value)
        var trimmed = s
        if trimmed.contains(".") {
            while trimmed.hasSuffix("0") { trimmed.removeLast() }
            if trimmed.hasSuffix(".") { trimmed.removeLast() }
        }
        return trimmed
    }

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    static func day(_ date: Date) -> String {
        dayFormatter.string(from: date)
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm"
        return f
    }()

    static func time(_ date: Date) -> String {
        timeFormatter.string(from: date)
    }

    private static let monthDayTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    /// 跨天时间线浮层用:`MM-dd HH:mm`。
    static func monthDayTime(_ date: Date) -> String {
        monthDayTimeFormatter.string(from: date)
    }

    /// 变动表的日期分组行:`今天 · 11-18` / `昨天 · 11-17` / `11-16 周日`。
    @MainActor
    static func relativeDay(_ date: Date) -> String {
        let calendar = Calendar.current
        let monthDay = monthDayFormatter.string(from: date)
        if calendar.isDateInToday(date) { return "\(tr("Today", "今天")) · \(monthDay)" }
        if calendar.isDateInYesterday(date) { return "\(tr("Yesterday", "昨天")) · \(monthDay)" }
        let weekday = calendar.component(.weekday, from: date) - 1
        let english = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
        let chinese = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]
        return "\(monthDay) \(tr(english[weekday], chinese[weekday]))"
    }

    /// `MM-dd`,时间轴 X 轴按天的刻度用。
    static func monthDay(_ date: Date) -> String {
        monthDayFormatter.string(from: date)
    }

    private static let monthDayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MM-dd"
        return f
    }()

    static func resetTime(_ date: Date?) -> String {
        guard let date else { return "--" }
        // 非当天(如周窗口在 7 天后重置)带上日期,只显示 HH:mm 会误导。
        return Calendar.current.isDateInToday(date) ? time(date) : monthDayTime(date)
    }

    static func quotaDelta(_ value: Int) -> String {
        if value > 0 { return "+\(value)%" }
        return "\(value)%"
    }
}

// MARK: - Decimal helper

private extension Decimal {
    var doubleValue: Double {
        NSDecimalNumber(decimal: self).doubleValue
    }
}

// MARK: - UsageBucket helper

private extension UsageBucket {
    /// 全量 token(输入含缓存 + 输出),口径与 UsageTotals.totalTokens 一致。
    var breakdownTotalTokens: Int {
        inputTokens + cacheReadTokens + cacheCreationTokens + outputTokens
    }
}
