import SwiftUI
import AppKit

// MARK: - PopoverRootView
//
// 见 docs/04-界面布局.md §1。
// 结构:Header(标题 + 状态点 + 统计/刷新/设置 三个一级图标 + ⋯ kebab) /
//      Codex block(tile + 服务名/plan + reset / 56pt 环 + weekly 条 + stats 行) /
//      Claude block(同上)。footer 已合并到 header,不再单独存在。

struct PopoverRootView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.openWindow) private var openWindow
    @State private var refreshRotation: Double = 0

    var body: some View {
        VStack(spacing: 0) {
            header

            Divider()

            content
        }
        .frame(width: 340)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 1) {
                Text(tr("Usage", "用量"))
                    .font(.system(size: 13, weight: .semibold))

                // 用 TimelineView 每秒重新渲染一次,让 "Xs 前已刷新" 实时滚动。
                // Popover 不可见时 TimelineView 不会被调度,几乎零 CPU 成本。
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(headerSubtitle(now: context.date))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                }
            }

            Spacer()

            if let state = headerState {
                Circle()
                    .fill(state.color)
                    .frame(width: 7, height: 7)
                    .help(state.tooltip)
                    .padding(.trailing, 4)
            }

            Button(action: refresh) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(refreshRotation))
                    .animation(.easeInOut(duration: 0.7), value: refreshRotation)
            }
            .buttonStyle(PopoverIconButtonStyle())
            // 不加 disabled:按钮永远可点,每次点击都有图标转动的视觉反馈;
            // AppState.refreshNow() 内部已经做了 in-flight 去重,不会重复发请求。
            .help(tr("Refresh now", "立即刷新"))

            Button { activateAndOpenMain() } label: {
                Image(systemName: "chart.bar.xaxis")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(PopoverIconButtonStyle())
            .help(tr("Open Statistics", "查看统计"))

            // 悬浮窗开关:开启时高亮为强调色,与设置页「显示悬浮窗」/⌃⌥F 同一状态
            Button {
                SettingsStore.shared.floatingEnabled.toggle()
                FloatingPanelController.shared.sync()
            } label: {
                Image(systemName: "macwindow.on.rectangle")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(SettingsStore.shared.floatingEnabled ? Color.accentColor : Color(.secondaryLabelColor))
            }
            .buttonStyle(PopoverIconButtonStyle())
            .help(SettingsStore.shared.floatingEnabled
                  ? tr("Hide Floating HUD (⌃⌥F)", "隐藏悬浮窗 (⌃⌥F)")
                  : tr("Show Floating HUD (⌃⌥F)", "显示悬浮窗 (⌃⌥F)"))

            Button { activateAndOpenMain() } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(PopoverIconButtonStyle())
            .help(tr("Settings", "设置"))

            Button { NSApp.terminate(nil) } label: {
                Image(systemName: "power")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(PopoverIconButtonStyle())
            .help(tr("Quit", "退出"))
        }
        .padding(.top, 14)
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
    }

    /// `now` 由 header 的 TimelineView 提供,让"Xs 前已刷新"实时滚动。
    private func headerSubtitle(now: Date) -> String {
        let showCursor = SettingsStore.shared.showCursor
        let showAntigravity = SettingsStore.shared.showAntigravity
        let latest = [
            appState.codexRefreshState.lastSuccessAt,
            appState.claudeRefreshState.lastSuccessAt,
            showCursor ? appState.cursorRefreshState.lastSuccessAt : nil,
            showAntigravity ? appState.antigravityRefreshState.lastSuccessAt : nil
        ].compactMap { $0 }.max()

        if let latest {
            let age = Self.relativeAge(from: latest, now: now)
            return tr("refreshed \(age) ago", "\(age) 前已刷新")
        }
        if appState.codexQuotaError != nil || appState.claudeQuotaError != nil
            || (showCursor && appState.cursorQuotaError != nil)
            || (showAntigravity && appState.antigravityQuotaError != nil) {
            return tr("refresh failed", "刷新失败")
        }
        return tr("waiting…", "等待数据")
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        let showCodex = SettingsStore.shared.showCodex
        let showClaude = SettingsStore.shared.showClaude
        let showCursor = SettingsStore.shared.showCursor
        let showAntigravity = SettingsStore.shared.showAntigravity

        if !showCodex && !showClaude && !showCursor && !showAntigravity {
            VStack(spacing: 6) {
                Text(tr("No services enabled", "未启用任何服务"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(tr("Enable a service in Settings → Accounts", "到「设置 → 账号」开启"))
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
        } else {
            VStack(spacing: 0) {
                if showCodex {
                    ServiceBlockView(
                        title: "Codex",
                        subtitle: codexSubtitle,
                        tint: .codexAccent,
                        logoName: "codex",
                        fallback: "C",
                        app: .codex,
                        snapshot: appState.codexQuota,
                        error: appState.codexQuotaError,
                        weekSpend: weekSpend(for: .codex),
                        todayCost: appState.codexTodayCost,
                        serviceStatus: SettingsStore.shared.showServiceStatus ? appState.codexServiceStatus : nil
                    )
                }

                // 其他 Codex 账号分区（visible 为 0 时自动隐藏）
                let hasImported = appState.importedCodexAccounts.contains(where: \.visibleInPopover)
                if hasImported {
                    Divider().padding(.horizontal, 16)
                    OtherCodexAccountsSection()
                }

                if showClaude && (showCodex || hasImported) {
                    Divider().padding(.horizontal, 16)
                }
                if showClaude {
                    ServiceBlockView(
                        title: "Claude Code",
                        subtitle: claudeSubtitle,
                        tint: .claudeAccent,
                        logoName: "claude",
                        fallback: "K",
                        app: .claude,
                        snapshot: appState.claudeQuota,
                        error: appState.claudeQuotaError,
                        weekSpend: weekSpend(for: .claude),
                        todayCost: appState.claudeTodayCost,
                        serviceStatus: SettingsStore.shared.showServiceStatus ? appState.claudeServiceStatus : nil
                    )
                }

                if showCursor && (showCodex || hasImported || showClaude) {
                    Divider().padding(.horizontal, 16)
                }
                if showCursor {
                    ServiceBlockView(
                        title: "Cursor",
                        subtitle: cursorSubtitle,
                        tint: .cursorAccent,
                        logoName: "cursor",
                        fallback: "R",
                        app: .cursor,
                        snapshot: appState.cursorQuota,
                        error: appState.cursorQuotaError,
                        weekSpend: 0,
                        todayCost: nil,
                        serviceStatus: nil
                    )
                }

                if showAntigravity && (showCodex || hasImported || showClaude || showCursor) {
                    Divider().padding(.horizontal, 16)
                }
                if showAntigravity {
                    ServiceBlockView(
                        title: "Antigravity",
                        subtitle: antigravitySubtitle,
                        tint: .antigravityAccent,
                        logoName: "antigravity",
                        fallback: "A",
                        app: .antigravity,
                        snapshot: appState.antigravityQuota,
                        error: appState.antigravityQuotaError,
                        weekSpend: 0,
                        todayCost: nil,
                        serviceStatus: nil
                    )
                }
            }
        }
    }

    private var codexSubtitle: String {
        let privacy = SettingsStore.shared.privacyMode
        var parts: [String] = []
        if !privacy, let email = appState.codexAccount?.email, !email.isEmpty {
            parts.append(email)
        }
        if let plan = appState.codexAccount?.planType, !plan.isEmpty {
            parts.append(plan.capitalized)
        }
        if parts.isEmpty { parts.append("OpenAI") }
        return parts.joined(separator: " · ")
    }

    private var claudeSubtitle: String {
        let privacy = SettingsStore.shared.privacyMode
        var parts: [String] = []
        if !privacy, let email = appState.claudeAccount?.email, !email.isEmpty {
            parts.append(email)
        }
        if let plan = appState.claudeAccount?.subscriptionType, !plan.isEmpty {
            parts.append(plan.capitalized)
        }
        if parts.isEmpty { parts.append("Anthropic") }
        return parts.joined(separator: " · ")
    }

    private var cursorSubtitle: String {
        let privacy = SettingsStore.shared.privacyMode
        var parts: [String] = []
        if !privacy, let email = appState.cursorAccount?.email, !email.isEmpty {
            parts.append(email)
        }
        if let plan = appState.cursorAccount?.planType, !plan.isEmpty {
            parts.append(plan.capitalized)
        }
        if parts.isEmpty { parts.append("Cursor") }
        return parts.joined(separator: " · ")
    }

    private var antigravitySubtitle: String {
        let privacy = SettingsStore.shared.privacyMode
        var parts: [String] = []
        if !privacy, let email = appState.antigravityAccount?.email, !email.isEmpty {
            parts.append(email)
        }
        if let plan = appState.antigravityAccount?.planName ?? appState.antigravityQuota?.planType, !plan.isEmpty {
            parts.append(plan)
        }
        if parts.isEmpty { parts.append("Google") }
        return parts.joined(separator: " · ")
    }

    private func weekSpend(for app: UsageApp) -> Decimal {
        let (from, to) = Self.weekBounds()
        let totals = appState.usageService.aggregator.totals(app: app, from: from, to: to)
        return totals.costUSD
    }

    // MARK: Header state (live / stale / offline)

    private var headerState: CCRefreshState? {
        let settings = SettingsStore.shared
        let codex = appState.codexRefreshState
        let claude = appState.claudeRefreshState
        let cursor = appState.cursorRefreshState
        let antigravity = appState.antigravityRefreshState
        let codexLast = settings.showCodex ? codex.lastSuccessAt : nil
        let claudeLast = settings.showClaude ? claude.lastSuccessAt : nil
        let cursorLast = settings.showCursor ? cursor.lastSuccessAt : nil
        let antigravityLast = settings.showAntigravity ? antigravity.lastSuccessAt : nil
        let latest = [codexLast, claudeLast, cursorLast, antigravityLast].compactMap { $0 }.max()
        let hasError = (settings.showCodex && codex.lastError != nil)
            || (settings.showClaude && claude.lastError != nil)
            || (settings.showCursor && cursor.lastError != nil)
            || (settings.showAntigravity && antigravity.lastError != nil)

        guard let latest else {
            return hasError ? .offline : nil
        }

        let interval = settings.quotaInterval.seconds ?? 300
        let age = Date().timeIntervalSince(latest)
        if age <= interval * 1.5 { return .live }
        if age <= interval * 3 { return .stale }
        return .offline
    }

    // MARK: Open main window

    /// 菜单栏 App (`.accessory`) 默认不抢焦点,打开窗口后会被压在其他 App 后面;
    /// 先 `activate(ignoringOtherApps:)` 把进程置前,再 `openWindow` 才会出现在最前。
    private func activateAndOpenMain() {
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: "main")
    }

    // MARK: Refresh

    /// 用户点刷新按钮的处理:
    /// - **永远**先转一圈图标(无论内部状态),给用户即时视觉反馈
    /// - 启动一个非阻塞 Task 去做真正的刷新工作;UI 不等
    /// - 真正的去重 / 协调放在 `AppState.refreshNow()` 内部,这里只负责"启动"
    /// - 数据更新通过 @Observable 自动驱动 UI 刷新,不需要在这里 await 结果
    private func refresh() {
        refreshRotation += 360
        Task { await appState.refreshNow() }
    }

    // MARK: Helpers

    private static func weekBounds(now: Date = Date()) -> (Date, Date) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        cal.firstWeekday = 2
        let startOfToday = cal.startOfDay(for: now)
        let startOfTomorrow = cal.date(byAdding: .day, value: 1, to: startOfToday) ?? startOfToday
        let comps = cal.dateComponents([.yearForWeekOfYear, .weekOfYear], from: now)
        let weekStart = cal.date(from: comps) ?? startOfToday
        return (weekStart, startOfTomorrow)
    }

    /// 计算相对时间字符串。`now` 默认是当前时间;header 用 `TimelineView` 驱动时
    /// 把 timeline 提供的 `context.date` 传进来,避免和 `Date()` 真实时间细微偏差。
    static func relativeAge(from date: Date, now: Date = Date()) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 60 { return "\(seconds)s" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours)h" }
        return "\(hours / 24)d"
    }
}

// MARK: - ServiceBlockView

private struct ServiceBlockView: View {
    let title: String
    let subtitle: String
    let tint: Color
    let logoName: String
    let fallback: String
    let app: QuotaApp
    let snapshot: QuotaSnapshot?
    let error: String?
    let weekSpend: Decimal
    let todayCost: Decimal?
    let serviceStatus: ServiceStatus?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerRow
            if isAntigravity {
                antigravityGroupsRow
            } else {
                bodyRow
            }
            if showsSecondaryRow {
                weeklyRow
            }
            if let message = shortError(error) {
                Text(message)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var headerRow: some View {
        HStack(spacing: 9) {
            ServiceTile(logoName: logoName, fallback: fallback, tint: tint)

            (
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .kerning(-0.1)
                    .foregroundColor(.primary)
                + Text("   ")
                + Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            )
            .lineLimit(1)
            .truncationMode(.tail)

            Spacer(minLength: 0)

            if let status = serviceStatus, status.indicator != .unknown {
                Circle()
                    .fill(status.indicator.dotColor)
                    .frame(width: 6, height: 6)
                    .help(serviceStatusTooltip(status))
            }
        }
    }

    private func serviceStatusTooltip(_ status: ServiceStatus) -> String {
        let trimmed = status.description?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let head = trimmed.isEmpty ? status.indicator.label : trimmed
        guard let updatedAt = status.updatedAt else { return head }
        let age = PopoverRootView.relativeAge(from: updatedAt)
        return tr("\(head) · updated \(age) ago", "\(head) · \(age) 前更新")
    }

    private var bodyRow: some View {
        HStack(alignment: .center, spacing: 16) {
            // 左:5h 大百分比 + 小标签;服务端取消 5h 限制时显示 ∞
            VStack(alignment: .center, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Text(fiveHourValueText)
                        .font(.system(size: 32, weight: .semibold))
                        .monospacedDigit()
                        .kerning(-0.8)
                        .foregroundStyle(fiveHourColor)
                        .lineLimit(1)
                    if !fiveHourUnlimited {
                        Text("%")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(fiveHourColor.opacity(0.75))
                    }
                }
                .fixedSize()

                Text(primaryCaption)
                    .font(.system(size: 9, weight: .semibold))
                    .kerning(0.5)
                    .foregroundStyle(.tertiary)
            }

            // 右:5h 进度条 + 两行(数值 / label)
            VStack(alignment: .leading, spacing: 8) {
                ProgressBar(value: fiveHourRemaining / 100, tint: fiveHourColor, height: 7)

                VStack(spacing: 1) {
                    HStack(spacing: 0) {
                        ResetTimeText(resetsAt: primaryWindow?.resetsAt)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        Spacer(minLength: 8)

                        if showsCost {
                            HStack(spacing: 10) {
                                statInline(value: formatCostInt(todayCost), english: "today", chinese: "今日")
                                statInline(value: formatCostInt(weekSpend), english: "this week", chinese: "本周")
                            }
                        }
                    }

                    HStack(spacing: 0) {
                        BilingualInline(english: "reset", chinese: "重置")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.tertiary)

                        Spacer(minLength: 0)

                        if showsCost {
                            BilingualInline(english: "cost", chinese: "花费")
                                .font(.system(size: 9.5))
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Antigravity 三个独立额度池(Gemini 常规 / Gemini 4 Argon / 3P)按行竖排:
    /// 每行占满 Popover 整宽,避免多池并排时数字与模型备注被挤截断。
    private var antigravityGroupsRow: some View {
        let argon = snapshot?.displayArgonWeekly()
        return VStack(alignment: .leading, spacing: 10) {
            antigravityPoolRow(
                window: snapshot?.displayFiveHour(),
                weekly: snapshot?.displayWeekly(),
                caption: tr("GEMINI · 5-HOUR", "GEMINI · 五小时"),
                note: nil
            )
            if let argon {
                Divider()
                antigravityPoolRow(
                    window: argon,
                    weekly: nil,
                    caption: tr("ARGON · WEEKLY", "ARGON · 周额度"),
                    note: nil
                )
            }
            Divider()
            antigravityPoolRow(
                window: snapshot?.displayOtherModels(),
                weekly: snapshot?.displayOtherModelsWeekly(),
                caption: tr("3P · 5-HOUR", "3P · 五小时"),
                note: snapshot?.otherModelsLabel
            )
        }
    }

    /// 单个 Antigravity 池:上面一行「大数字 + 池标签/备注 + 重置倒计时」+ 5pt 进度条,
    /// 有对应周额度时下方紧跟一行细条。
    private func antigravityPoolRow(window: QuotaWindow?, weekly: QuotaWindow?, caption: String, note: String?) -> some View {
        let remaining = window?.remainingPercent ?? 0
        let color = window == nil ? Color.secondary : statusColor(remainingPercent: remaining, tint: tint)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Text(window.map { "\(Int($0.remainingPercent.rounded()))" } ?? "--")
                        .font(.system(size: 22, weight: .semibold))
                        .monospacedDigit()
                        .kerning(-0.5)
                        .foregroundStyle(color)
                    Text("%")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(color.opacity(0.75))
                }
                .fixedSize()

                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(caption)
                        .font(.system(size: 9.5, weight: .semibold))
                        .kerning(0.5)
                        .foregroundStyle(.tertiary)
                        .fixedSize()
                    if let note {
                        Text(note)
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }

                Spacer(minLength: 6)

                ResetTimeText(resetsAt: window?.resetsAt)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
            }
            ProgressBar(value: remaining / 100, tint: color, height: 5)
            if let weekly {
                groupWeeklyRow(weekly)
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func groupWeeklyRow(_ weekly: QuotaWindow) -> some View {
        let remaining = weekly.remainingPercent
        let color = statusColor(remainingPercent: remaining, tint: tint)
        return HStack(spacing: 6) {
            Text(tr("WEEK", "周额度"))
                .font(.system(size: 9, weight: .semibold))
                .kerning(0.5)
                .foregroundStyle(.tertiary)
                .fixedSize()
            ProgressBar(value: remaining / 100, tint: color, height: 2.5)
            Text("\(Int(remaining.rounded()))%")
                .font(.system(size: 10.5, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(color)
                .fixedSize()
            ResetTimeText(resetsAt: weekly.resetsAt)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
        }
    }

    private var weeklyRow: some View {
        HStack(spacing: 10) {
            Text(secondaryTag)
                .font(.system(size: 9, weight: .semibold))
                .kerning(0.6)
                .foregroundStyle(.tertiary)
                .frame(width: 40, alignment: .leading)

            ProgressBar(value: secondaryRemaining / 100, tint: secondaryColor, height: 2.5)

            Text(secondaryPercentText)
                .font(.system(size: 10.5, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(secondaryColor)

            ResetTimeText(resetsAt: secondaryWindow?.resetsAt)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)

        }
    }

    private func statInline(value: String, english: String, chinese: String) -> some View {
        HStack(spacing: 4) {
            BilingualInline(english: english, chinese: chinese)
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
            Text(value)
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.primary)
        }
    }

    // MARK: Derived data

    private var isCursor: Bool { app == .cursor }
    private var isAntigravity: Bool { app == .antigravity }

    /// Cursor / Antigravity 没有本地会话日志,不显示今日 / 本周花费。
    private var showsCost: Bool { !isCursor && !isAntigravity }

    /// 底部一行只放不同周期的额度:Codex / Claude 的周额度,Cursor 开了按量付费时的按量。
    /// Antigravity 的两组都是 5 小时,已在上面并排显示。
    private var showsSecondaryRow: Bool {
        if isCursor { return snapshot?.onDemand != nil }
        if isAntigravity { return false }
        return true
    }

    /// 第二行标签:周额度 / 按量。都是剩余百分比。
    private var secondaryTag: String {
        if isCursor { return tr("OD", "按量") }
        return tr("WEEK", "周额度")
    }

    private var fiveHourUnlimited: Bool {
        !isCursor && !isAntigravity && snapshot?.fiveHourUnlimited == true
    }

    private var primaryWindow: QuotaWindow? {
        if isCursor { return snapshot?.displayBillingCycle() }
        return snapshot?.displayFiveHour()
    }

    private var secondaryWindow: QuotaWindow? {
        if isCursor { return snapshot?.displayOnDemand() }
        if isAntigravity { return snapshot?.displayOtherModels() }
        return snapshot?.displayWeekly()
    }

    private var primaryCaption: String {
        if isCursor {
            return primaryWindow?.isWeekLong == true
                ? tr("WEEKLY · CYCLE", "WEEKLY · 周额度")
                : tr("CYCLE · BILLING", "CYCLE · 账期")
        }
        if isAntigravity { return tr("5-HOUR · GEMINI", "5-HOUR · GEMINI") }
        if fiveHourUnlimited { return tr("5-HOUR · UNLIMITED", "5-HOUR · 无限制") }
        return "5-HOUR · 五小时"
    }

    private var fiveHourRemaining: Double {
        if fiveHourUnlimited { return 100 }
        return primaryWindow?.remainingPercent ?? 0
    }

    private var secondaryRemaining: Double {
        secondaryWindow?.remainingPercent ?? 0
    }

    private var fiveHourColor: Color {
        if fiveHourUnlimited { return statusColor(remainingPercent: 100, tint: tint) }
        guard primaryWindow != nil else { return .secondary }
        return statusColor(remainingPercent: fiveHourRemaining, tint: tint)
    }

    private var secondaryColor: Color {
        guard secondaryWindow != nil else { return .secondary }
        return statusColor(remainingPercent: secondaryRemaining, tint: tint)
    }

    private var fiveHourValueText: String {
        if fiveHourUnlimited { return "∞" }
        guard let window = primaryWindow else { return "--" }
        return "\(Int(window.remainingPercent.rounded()))"
    }

    private var secondaryPercentText: String {
        guard let window = secondaryWindow else { return "--%" }
        return "\(Int(window.remainingPercent.rounded()))%"
    }

    /// 取整美元金额:`<$1` 用于 0 ~ 0.99,`$0` 仅在 nil/0 时显示。
    private func formatCostInt(_ value: Decimal?) -> String {
        guard let value else { return "—" }
        let d = NSDecimalNumber(decimal: value).doubleValue
        if d <= 0 { return "$0" }
        if d < 1 { return "<$1" }
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.maximumFractionDigits = 0
        formatter.minimumFractionDigits = 0
        return "$\(formatter.string(from: NSDecimalNumber(decimal: value)) ?? "0")"
    }

    private func shortError(_ error: String?) -> String? {
        guard let error, !error.isEmpty else { return nil }
        // URLSession 的原始错误串(NSURLErrorDomain Code=-1001 之类)对用户没有信息量,
        // 统一收敛为一句人话;快照保留策略已保证展示的是上次成功数据。
        if error.contains("NSURLErrorDomain") {
            return tr("Network hiccup — showing last successful data",
                      "网络波动,当前展示上次成功获取的数据")
        }
        let oneLine = error.replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if oneLine.count <= 110 { return oneLine }
        return String(oneLine.prefix(107)) + "..."
    }
}
