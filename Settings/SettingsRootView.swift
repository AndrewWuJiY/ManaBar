import SwiftUI

// MARK: - SettingsRootView
//
// 见 docs/04-界面布局.md §4。
// 使用 prototype 的 PrefsGroup + PrefsRow 卡片结构,放弃 Form .grouped。

struct SettingsRootView: View {
    @Environment(AppState.self) private var appState
    @State private var launchAtLoginError: String?
    @State private var page: SettingsPage = .accounts

    private enum SettingsPage: Hashable, CaseIterable {
        case accounts
        case menuBar
        case floating
        case widget
        case refresh
        case general

        var english: String {
            switch self {
            case .accounts: return "Accounts"
            case .menuBar: return "Menu Bar"
            case .floating: return "Floating HUD"
            case .widget: return "Widget"
            case .refresh: return "Refresh"
            case .general: return "General"
            }
        }

        var chinese: String {
            switch self {
            case .accounts: return "账号"
            case .menuBar: return "菜单栏"
            case .floating: return "悬浮窗"
            case .widget: return "小组件"
            case .refresh: return "刷新"
            case .general: return "通用"
            }
        }

        var icon: String {
            switch self {
            case .accounts: return "person"
            case .menuBar: return "menubar.rectangle"
            case .floating: return "macwindow"
            case .widget: return "square.grid.2x2"
            case .refresh: return "arrow.clockwise"
            case .general: return "gearshape"
            }
        }
    }

    var body: some View {
        @Bindable var settings = SettingsStore.shared

        HStack(spacing: 0) {
            // 与用量统计页侧栏同宽,两个标签页切换时分隔线不跳。
            settingsSidebar
                .frame(width: 224)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    switch page {
                    case .accounts:
                        accountsGroup(settings: settings)
                    case .menuBar:
                        menuBarGroup(settings: settings)
                    case .floating:
                        floatingGroup(settings: settings)
                    case .widget:
                        widgetGroup(settings: settings)
                    case .refresh:
                        refreshGroup(settings: settings)
                    case .general:
                        generalGroup(settings: settings)
                        footer
                    }
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 20)
                .frame(maxWidth: 680, alignment: .topLeading)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
    }

    private var settingsSidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(tr("Settings", "设置").uppercased())
                .font(.system(size: 10, weight: .semibold))
                .kerning(0.4)
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 6)
                .padding(.bottom, 6)
            ForEach(SettingsPage.allCases, id: \.self) { item in
                let selected = page == item
                Button {
                    page = item
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: item.icon)
                            .font(.system(size: 13))
                            .frame(width: 16, height: 16)
                            .foregroundStyle(selected ? Color.white : Color.secondary)
                        Text(tr(item.english, item.chinese))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(selected ? Color.white : Color.primary)
                        Spacer()
                    }
                    .padding(.vertical, 5)
                    .padding(.horizontal, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(selected ? Color.accentColor : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointingHandCursor()
            }
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 14)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(.regularMaterial)
    }

    // MARK: Accounts

    private func accountsGroup(settings: SettingsStore) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            // 主账号（自动检测）
            PrefsGroup(
                title: "Accounts",
                chinese: "账号",
                desc: "Auto-detected on your Mac. Toggle which services to display.",
                chineseDesc: "自动检测,自行勾选要显示的"
            ) {
                AccountRow(
                    title: "Codex",
                    subtitle: "OpenAI",
                    tint: .codexAccent,
                    logoName: "codex",
                    fallback: "C",
                    email: appState.codexAccount?.email,
                    plan: appState.codexAccount?.planType,
                    isOn: Binding(get: { settings.showCodex }, set: { settings.showCodex = $0 })
                )
                AccountRow(
                    title: "Claude Code",
                    subtitle: "Anthropic",
                    tint: .claudeAccent,
                    logoName: "claude",
                    fallback: "K",
                    email: appState.claudeAccount?.email,
                    plan: appState.claudeAccount?.subscriptionType,
                    isOn: Binding(get: { settings.showClaude }, set: { settings.showClaude = $0 })
                )
                AccountRow(
                    title: "Cursor",
                    subtitle: "Billing cycle",
                    tint: .cursorAccent,
                    logoName: "cursor",
                    fallback: "R",
                    email: appState.cursorAccount?.email,
                    plan: appState.cursorAccount?.planType,
                    detected: appState.cursorAccount?.accessToken?.isEmpty == false,
                    isOn: Binding(get: { settings.showCursor }, set: { newValue in
                        settings.showCursor = newValue
                        appState.publishWidgetState(force: true)
                        if newValue {
                            Task { await appState.refreshQuotas(reason: .userInitiated) }
                        }
                    })
                )
                // 没有本地凭据:Gemini 桌面版拉起的 hub 在运行即视为已连接。
                // 邮箱来自最近一次额度响应;与其他三行一致,设置页不受隐私模式影响。
                AccountRow(
                    title: "Antigravity",
                    subtitle: "Gemini app",
                    tint: .antigravityAccent,
                    logoName: "antigravity",
                    fallback: "A",
                    email: appState.antigravityAccount?.email,
                    plan: appState.antigravityAccount?.planName ?? appState.antigravityQuota?.planType,
                    detected: appState.antigravityHubRunning || appState.antigravityQuota != nil,
                    isOn: Binding(get: { settings.showAntigravity }, set: { newValue in
                        settings.showAntigravity = newValue
                        appState.publishWidgetState(force: true)
                        if newValue {
                            Task { await appState.refreshQuotas(reason: .userInitiated) }
                        }
                    })
                )
            }

            // 其他账号（手动导入）。目前只有 Codex 能安全地只读导入,其余服务在下面说明原因。
            PrefsGroup(
                title: "Other Accounts",
                chinese: "其他账号",
                desc: "Add more accounts to watch, view only. Your sign-in on this Mac is never switched.",
                chineseDesc: "添加更多要盯的账号，仅查看，不会切换本机登录状态"
            ) {
                ImportedCodexAccountsView()
                Divider()
                otherAccountsNote
            }
        }
    }

    /// 为什么其他服务暂时不能导入额外账号。
    private var otherAccountsNote: some View {
        VStack(alignment: .leading, spacing: 6) {
            otherAccountsNoteRow(
                name: "Claude Code",
                english: "Not supported: each refresh rotates Claude's sign-in token, which would sign the other device or CLI out.",
                chinese: "暂不支持：Claude 每次续期都会换新登录凭据，导入的账号会把原设备或 CLI 挤下线。"
            )
            otherAccountsNoteRow(
                name: "Cursor",
                english: "Only the account signed in to Cursor on this Mac for now.",
                chinese: "目前只读取本机 Cursor 当前登录的账号。"
            )
            otherAccountsNoteRow(
                name: "Antigravity",
                english: "Read from the Gemini app running on this Mac, so only its current account.",
                chinese: "额度来自本机运行中的 Gemini App，只能显示它当前登录的账号。"
            )
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func otherAccountsNoteRow(name: String, english: String, chinese: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(name)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 78, alignment: .leading)
            Text(tr(english, chinese))
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Menu Bar

    private func menuBarGroup(settings: SettingsStore) -> some View {
        PrefsGroup(
            title: "Menu Bar",
            chinese: "菜单栏",
            desc: "What appears next to the icon.",
            chineseDesc: "图标旁显示什么"
        ) {
            SettingsPreview(
                note: "Live data, updates as you change the options below.",
                chineseNote: "实时数据,改下面的选项会立即更新"
            ) {
                // 与菜单栏同一个视图,模板图在这里跟随主文字色,浅色 / 深色下与菜单栏观感一致。
                MenuBarLabel()
                    .padding(.horizontal, 10)
                    .frame(height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.primary.opacity(0.07))
                    )
            }
            Divider()
            PrefsRow(label: "Show Codex", chinese: "显示 Codex") {
                Toggle("", isOn: Binding(get: { settings.menuBarShowCodex }, set: { settings.menuBarShowCodex = $0 }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(.green)
            }
            PrefsRow(label: "Show Claude", chinese: "显示 Claude") {
                Toggle("", isOn: Binding(get: { settings.menuBarShowClaude }, set: { settings.menuBarShowClaude = $0 }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(.green)
            }
            PrefsRow(
                label: "Show Cursor",
                chinese: "显示 Cursor",
                desc: "Always the billing-cycle percent, whatever the quota period.",
                chineseDesc: "始终显示账期剩余,不跟额度周期切换"
            ) {
                Toggle("", isOn: Binding(get: { settings.menuBarShowCursor }, set: { settings.menuBarShowCursor = $0 }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(.green)
                    .disabled(!settings.showCursor)
            }
            PrefsRow(
                label: "Show Antigravity",
                chinese: "显示 Antigravity",
                desc: "Always the Gemini models' 5-hour percent, whatever the quota period.",
                chineseDesc: "始终显示 Gemini 模型 5 小时剩余,不跟额度周期切换"
            ) {
                Toggle("", isOn: Binding(get: { settings.menuBarShowAntigravity }, set: { settings.menuBarShowAntigravity = $0 }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(.green)
                    .disabled(!settings.showAntigravity)
            }
            PrefsRow(
                label: "Two-row layout",
                chinese: "双行紧凑",
                desc: "Icon on top, number below. About half as wide, so it is less likely to hide behind the notch.",
                chineseDesc: "上面图标、下面数字,宽度约减半,不容易被刘海挡住"
            ) {
                Toggle("", isOn: Binding(get: { settings.menuBarStacked }, set: { settings.menuBarStacked = $0 }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(.green)
            }
            PrefsRow(
                label: "Quota period",
                chinese: "额度周期",
                desc: "Which window to display in the menu bar.",
                chineseDesc: "菜单栏显示哪个窗口"
            ) {
                Picker("", selection: Binding(get: { settings.menuBarWindow }, set: { settings.menuBarWindow = $0 })) {
                    Text(tr("5-hour", "5 小时")).tag(MenuBarWindowChoice.fiveHour)
                    Text(tr("Weekly", "周额度")).tag(MenuBarWindowChoice.weekly)
                    Text(tr("Both", "都显示")).tag(MenuBarWindowChoice.both)
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }
        }
    }

    // MARK: Floating HUD

    private func floatingGroup(settings: SettingsStore) -> some View {
        PrefsGroup(
            title: "Floating HUD",
            chinese: "桌面悬浮窗",
            desc: "A small always-on-top window pinned to your desktop.",
            chineseDesc: "桌面常驻的小悬浮窗"
        ) {
            SettingsPreview(
                note: settings.floatingEnabled
                    ? "Live data, updates as you change the options below."
                    : "The floating window is off. Set up the rows now; they apply when you turn it on.",
                chineseNote: settings.floatingEnabled
                    ? "实时数据,改下面的选项会立即更新"
                    : "悬浮窗已关闭,可以先配好显示哪些行,打开后按这里生效"
            ) {
                // 与桌面悬浮窗同一个视图;预览不响应右键菜单(那里有「关闭悬浮窗」)。
                FloatingContentView(settings: settings)
                    .allowsHitTesting(false)
                    .opacity(settings.floatingEnabled ? 1 : 0.6)
            }
            Divider()
            PrefsRow(label: "Show floating window", chinese: "显示悬浮窗") {
                Toggle("", isOn: Binding(
                    get: { settings.floatingEnabled },
                    set: { newValue in
                        settings.floatingEnabled = newValue
                        FloatingPanelController.shared.sync()
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(.green)
            }
            PrefsRow(
                label: "Global hotkey ⌃⌥F",
                chinese: "全局快捷键 ⌃⌥F",
                desc: "Press ⌃⌥F in any app to show / hide the floating HUD.",
                chineseDesc: "在任意应用中按 ⌃⌥F 显示/隐藏悬浮窗;也可右键悬浮窗关闭"
            ) {
                Toggle("", isOn: Binding(
                    get: { settings.floatingHotkeyEnabled },
                    set: { settings.floatingHotkeyEnabled = $0 }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(.green)
            }
            PrefsRow(label: "Show Codex row", chinese: "显示 Codex 行") {
                Toggle("", isOn: Binding(
                    get: { settings.floatingShowCodex },
                    set: { newValue in
                        settings.floatingShowCodex = newValue
                        FloatingPanelController.shared.sync()
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(.green)
            }
            PrefsRow(label: "Show Claude row", chinese: "显示 Claude 行") {
                Toggle("", isOn: Binding(
                    get: { settings.floatingShowClaude },
                    set: { newValue in
                        settings.floatingShowClaude = newValue
                        FloatingPanelController.shared.sync()
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(.green)
            }
            PrefsRow(label: "Show Cursor row", chinese: "显示 Cursor 行") {
                Toggle("", isOn: Binding(
                    get: { settings.floatingShowCursor },
                    set: { newValue in
                        settings.floatingShowCursor = newValue
                        FloatingPanelController.shared.sync()
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(.green)
                .disabled(!settings.showCursor)
            }
            PrefsRow(label: "Show Antigravity row", chinese: "显示 Antigravity 行") {
                Toggle("", isOn: Binding(
                    get: { settings.floatingShowAntigravity },
                    set: { newValue in
                        settings.floatingShowAntigravity = newValue
                        FloatingPanelController.shared.sync()
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(.green)
                .disabled(!settings.showAntigravity)
            }
            PrefsRow(label: "Show 5h reset time", chinese: "显示 5h 重置时间") {
                Toggle("", isOn: Binding(
                    get: { settings.floatingShowReset },
                    set: { newValue in
                        settings.floatingShowReset = newValue
                        FloatingPanelController.shared.sync()
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(.green)
            }
        }
    }

    // MARK: Widget

    private func widgetGroup(settings: SettingsStore) -> some View {
        PrefsGroup(
            title: "Desktop Widget",
            chinese: "桌面小组件",
            desc: "The ManaBar widget on your desktop or in Notification Center.",
            chineseDesc: "桌面或通知中心里的 ManaBar 小组件"
        ) {
            SettingsPreview(
                note: "Actual size, live data. Changes reach the widget right away.",
                chineseNote: "实际尺寸、实时数据,改下面的选项会立即同步到小组件"
            ) {
                widgetPreview(settings: settings)
            }
            Divider()
            widgetToggle(label: "Show Codex row", chinese: "显示 Codex 行",
                         isOn: settings.widgetShowCodex, enabled: settings.showCodex) {
                settings.widgetShowCodex = $0
            }
            widgetToggle(label: "Show Claude row", chinese: "显示 Claude 行",
                         isOn: settings.widgetShowClaude, enabled: settings.showClaude) {
                settings.widgetShowClaude = $0
            }
            widgetToggle(label: "Show Cursor row", chinese: "显示 Cursor 行",
                         isOn: settings.widgetShowCursor, enabled: settings.showCursor) {
                settings.widgetShowCursor = $0
            }
            widgetToggle(label: "Show Antigravity row", chinese: "显示 Antigravity 行",
                         isOn: settings.widgetShowAntigravity, enabled: settings.showAntigravity) {
                settings.widgetShowAntigravity = $0
            }
            widgetToggle(label: "Show reset time", chinese: "显示重置时间",
                         isOn: settings.widgetShowReset, enabled: true) {
                settings.widgetShowReset = $0
            }
            Divider()
            // 系统不允许 App 替用户把小组件放到桌面,只能说明在哪里添加。
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "info.circle")
                    .font(.system(size: 10.5))
                Text(tr(
                    "To add it, right-click the desktop, choose Edit Widgets, and search for ManaBar.",
                    "添加方法:在桌面右键 → 编辑小组件,搜索 ManaBar"
                ))
                .font(.system(size: 11))
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .foregroundStyle(.tertiary)
            .padding(.vertical, 10)
            .padding(.horizontal, 14)
        }
    }

    /// 行开关:账号页关掉的服务置灰(小组件本来就不会显示它)。改动后立即写共享状态并刷新小组件。
    private func widgetToggle(
        label: String,
        chinese: String,
        isOn: Bool,
        enabled: Bool,
        set: @escaping (Bool) -> Void
    ) -> some View {
        PrefsRow(label: label, chinese: chinese) {
            Toggle("", isOn: Binding(
                get: { isOn },
                set: { newValue in
                    set(newValue)
                    appState.publishWidgetState(force: true)
                }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .tint(.green)
            .disabled(!enabled)
        }
    }

    /// 与桌面小组件同一份内容视图(Shared/WidgetQuotaView.swift),按 systemMedium 尺寸、
    /// 同样的内边距画,外面一层系统小组件观感的圆角底。
    private func widgetPreview(settings: SettingsStore) -> some View {
        let payload = WidgetQuotaPayload(
            codex: appState.codexQuota?.monitoredWindow(),
            claude: appState.claudeQuota?.monitoredWindow(),
            cursor: appState.cursorQuota?.monitoredWindow(),
            antigravity: appState.antigravityQuota?.monitoredWindow(),
            showCodex: settings.effectiveWidgetShowCodex,
            showClaude: settings.effectiveWidgetShowClaude,
            showCursor: settings.effectiveWidgetShowCursor,
            showAntigravity: settings.effectiveWidgetShowAntigravity,
            showReset: settings.widgetShowReset
        )
        return TimelineView(.periodic(from: .now, by: 60)) { context in
            WidgetQuotaContent(payload: payload, now: context.date, zh: L10n.current == .zh)
                .padding(.horizontal, WidgetQuotaLayout.horizontalPadding)
                .padding(.vertical, WidgetQuotaLayout.verticalPadding)
                .frame(width: WidgetQuotaLayout.mediumSize.width, height: WidgetQuotaLayout.mediumSize.height)
                .background(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(.fill.tertiary)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                )
        }
        .allowsHitTesting(false)
    }

    // MARK: Refresh

    private func refreshGroup(settings: SettingsStore) -> some View {
        PrefsGroup(
            title: "Refresh",
            chinese: "刷新",
            desc: "How often the app polls usage in the background.",
            chineseDesc: "后台轮询用量的频率"
        ) {
            PrefsRow(label: "Quota refresh", chinese: "额度刷新") {
                Picker("", selection: Binding(
                    get: { settings.quotaInterval },
                    set: { newValue in
                        settings.quotaInterval = newValue
                        appState.applySettingsChange()
                    }
                )) {
                    ForEach(QuotaIntervalChoice.allCases) { choice in
                        Text(choice.bilingualDisplayName).tag(choice)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }
            PrefsRow(label: "Log scan", chinese: "日志扫描") {
                Picker("", selection: Binding(
                    get: { settings.usageInterval },
                    set: { newValue in
                        settings.usageInterval = newValue
                        appState.applySettingsChange()
                    }
                )) {
                    ForEach(UsageIntervalChoice.allCases) { choice in
                        Text(choice.bilingualDisplayName).tag(choice)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }
            PrefsRow(
                label: "Reset time",
                chinese: "重置时间",
                desc: "How quota reset time is shown.",
                chineseDesc: "额度重置时间的显示方式"
            ) {
                Picker("", selection: Binding(
                    get: { settings.resetTimeDisplay },
                    set: { settings.resetTimeDisplay = $0 }
                )) {
                    Text(tr("Remaining", "剩余时长")).tag(ResetTimeDisplay.relative)
                    Text(tr("Exact time", "具体时间")).tag(ResetTimeDisplay.absolute)
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }
            PrefsRow(label: "Last refresh", chinese: "上次刷新") {
                Text(lastRefreshText)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            PrefsRow(
                label: "Service status dot",
                chinese: "服务状态圆点",
                desc: "Show OpenAI / Anthropic status next to each service in the popover.",
                chineseDesc: "在弹出窗口为每个服务显示官方状态页圆点"
            ) {
                Toggle("", isOn: Binding(get: { settings.showServiceStatus }, set: { settings.showServiceStatus = $0 }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(.green)
            }
        }
    }

    // MARK: General

    private func generalGroup(settings: SettingsStore) -> some View {
        PrefsGroup(title: "General", chinese: "通用") {
            PrefsRow(
                label: "Appearance",
                chinese: "外观",
                desc: "Applies to popover, main window and floating HUD.",
                chineseDesc: "对弹出窗口、主窗口和悬浮窗都生效"
            ) {
                Picker("", selection: Binding(
                    get: { settings.appAppearance },
                    set: { settings.appAppearance = $0 }
                )) {
                    Text(tr("System", "跟随系统")).tag(AppAppearanceChoice.system)
                    Text(tr("Light", "浅色")).tag(AppAppearanceChoice.light)
                    Text(tr("Dark", "深色")).tag(AppAppearanceChoice.dark)
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }
            PrefsRow(label: "Language", chinese: "语言") {
                Picker("", selection: Binding(
                    get: { settings.appLanguage },
                    set: { settings.appLanguage = $0 }
                )) {
                    ForEach(AppLanguage.allCases) { lang in
                        Text(lang.displayName).tag(lang)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }
            PrefsRow(
                label: "Privacy mode",
                chinese: "隐私模式",
                desc: "Hide email in the popover and account names for other Codex accounts.",
                chineseDesc: "弹出窗口中隐藏主账号邮箱,并隐藏 Codex 副账号名称"
            ) {
                Toggle("", isOn: Binding(get: { settings.privacyMode }, set: { settings.privacyMode = $0 }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(.green)
            }
            PrefsRow(label: "Launch at login", chinese: "开机自动启动") {
                Toggle("", isOn: Binding(
                    get: { settings.launchAtLogin },
                    set: { newValue in
                        do {
                            try settings.setLaunchAtLogin(newValue)
                            launchAtLoginError = nil
                        } catch {
                            launchAtLoginError = error.localizedDescription
                        }
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(.green)
            }
            if let launchAtLoginError {
                PrefsRow(label: "Error", chinese: "错误") {
                    Text(launchAtLoginError)
                        .font(.system(size: 11))
                        .foregroundStyle(.red)
                        .lineLimit(2)
                        .frame(maxWidth: 200, alignment: .trailing)
                }
            }
            PrefsRow(label: "Version", chinese: "版本") {
                Text(appVersion)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Text(tr("ManaBar \(shortVersion) · made with Liquid Glass",
                    "ManaBar \(shortVersion) · 双应用额度与本地用量统计"))
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
            Spacer()
        }
        .padding(.top, 8)
    }

    // MARK: Helpers

    private var lastRefreshText: String {
        let latest = [
            appState.codexRefreshState.lastSuccessAt,
            appState.claudeRefreshState.lastSuccessAt
        ].compactMap { $0 }.max()
        guard let latest else { return "—" }
        let timeFormatter = DateFormatter()
        timeFormatter.dateFormat = "HH:mm:ss"
        timeFormatter.locale = Locale(identifier: "en_US_POSIX")
        return "\(timeFormatter.string(from: latest)) · \(PopoverRootView.relativeAge(from: latest)) \(tr("ago", "前"))"
    }

    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        return info?["CFBundleShortVersionString"] as? String ?? "0.0"
    }

    private var shortVersion: String {
        let info = Bundle.main.infoDictionary
        return info?["CFBundleShortVersionString"] as? String ?? "1.0"
    }
}

// MARK: - PrefsGroup

private struct PrefsGroup<Content: View>: View {
    let title: String
    let chinese: String
    var desc: String? = nil
    var chineseDesc: String? = nil
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text(tr(title, chinese))
                    .font(.system(size: 12, weight: .semibold))
                    .kerning(-0.05)
                if let desc, let chineseDesc {
                    Text(tr(desc, chineseDesc))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 4)
            .padding(.bottom, 8)

            VStack(spacing: 0) {
                content()
            }
            .ccPanel(cornerRadius: 10)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }
}

// MARK: - SettingsPreview

/// 设置分组顶部的实时预览:按实际尺寸绘制菜单栏 / 悬浮窗,改选项立即更新。
private struct SettingsPreview<Content: View>: View {
    let note: String
    let chineseNote: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(spacing: 8) {
            content()
                .frame(maxWidth: .infinity)
                .frame(minHeight: 44)
            Text(tr(note, chineseNote))
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 14)
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity)
        .background(Color.primary.opacity(0.025))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - PrefsRow

private struct PrefsRow<Trailing: View>: View {
    let label: String
    let chinese: String
    var desc: String? = nil
    var chineseDesc: String? = nil
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(tr(label, chinese))
                    .font(.system(size: 12.5))
                if let desc, let chineseDesc {
                    Text(tr(desc, chineseDesc))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer()
            trailing()
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 14)
    }
}

// MARK: - AccountRow

private struct AccountRow: View {
    let title: String
    let subtitle: String
    let tint: Color
    let logoName: String
    let fallback: String
    let email: String?
    let plan: String?
    /// 覆盖「有邮箱才算已连接」。Cursor 钥匙串回退可能没有邮箱,但 token 已经在;
    /// Antigravity 看本地 hub 是否在运行。
    var detected: Bool? = nil
    @Binding var isOn: Bool

    private var isDetected: Bool { detected ?? (email != nil) }

    var body: some View {
        HStack(spacing: 11) {
            ServiceTile(logoName: logoName, fallback: fallback, tint: tint, size: 28, logoSize: 16, cornerRadius: 7)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .semibold))
                    Text("· \(subtitle)")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
                Text(detailText)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            HStack(spacing: 8) {
                statusBadge

                Toggle("", isOn: $isOn)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(.green)
                    .disabled(!isDetected)
            }
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 14)
    }

    private var detailText: String {
        if let email {
            if let plan, !plan.isEmpty {
                return "\(email) · \(plan)"
            }
            return email
        }
        if isDetected, let plan, !plan.isEmpty { return plan }
        if isDetected { return tr("Signed in", "已登录") }
        return tr("Not detected", "未识别")
    }

    @ViewBuilder
    private var statusBadge: some View {
        if isDetected {
            HStack(spacing: 4) {
                Circle().fill(Color.connectedStatus).frame(width: 7, height: 7)
                Text(tr("Connected", "已连接"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(Color.connectedStatus)
            }
        } else {
            HStack(spacing: 4) {
                Circle().fill(Color.orange).frame(width: 7, height: 7)
                Text(tr("Not detected", "未识别"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.orange)
            }
        }
    }
}

// MARK: - Bilingual display names for existing enums

extension QuotaIntervalChoice {
    var bilingualDisplayName: String {
        switch self {
        case .m1: return tr("1 minute", "1 分钟")
        case .m2: return tr("2 minutes", "2 分钟")
        case .m3: return tr("3 minutes", "3 分钟")
        case .m5: return tr("5 minutes", "5 分钟")
        case .m10: return tr("10 minutes", "10 分钟")
        }
    }
}

extension UsageIntervalChoice {
    var bilingualDisplayName: String {
        switch self {
        case .m1: return tr("1 minute", "1 分钟")
        case .m2: return tr("2 minutes", "2 分钟")
        case .m3: return tr("3 minutes", "3 分钟")
        case .m5: return tr("5 minutes", "5 分钟")
        case .m10: return tr("10 minutes", "10 分钟")
        }
    }
}
