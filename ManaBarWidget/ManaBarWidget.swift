import SwiftUI
import WidgetKit

// MARK: - ManaBarWidget
//
// 见 docs/草案-桌面小组件.md。
// 小组件是独立进程,拿不到 AppState,也**不能**自己拉额度(Keychain / token 刷新 / CLI 兜底都在主 App)。
// 它只做一件事:读 App Group 容器里的 quota-cache.json + widget-state.json,把结果画出来。
//
// P1 阶段:数据通路打通,视图是能看的最小实现。
// 布局定稿、共享组件抽取(ServiceTile / ProgressBar / statusColor)、URL 跳转在 P2,见草案 §3.4 / §5。

// MARK: - Entry

struct QuotaEntry: TimelineEntry {
    let date: Date
    let zh: Bool
    /// nil = 主 App 未运行 / 从未运行 → 空态。
    /// 刻意不在空态里保留旧百分比:既然选了空态而不是过期数据,就不该让用户误读为实时额度。
    let payload: WidgetQuotaPayload?
}

// MARK: - Provider

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> QuotaEntry {
        QuotaEntry(date: Date(), zh: true, payload: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (QuotaEntry) -> Void) {
        completion(Self.entry(at: Date()))
    }

    /// 倒计时的推进步长。重置时间显示到分钟,3 分钟精度足够,也不会让 entry 数量失控。
    private static let countdownStep: TimeInterval = 3 * 60

    /// 生成一串数据态 entry(推进倒计时)+ 末尾一个空态 entry(心跳到期)。
    ///
    /// 两件事靠它完成:
    ///
    /// 1. **倒计时走动**。小组件里 TimelineView(.periodic) 不工作,而 Text(date:style:) 的
    ///    固有宽度在布局期不确定、会挤垮同行元素,所以重置时间用静态文本渲染。静态文本要动,
    ///    只能靠 timeline 里不同 date 的 entry 推进——每个 entry 用自己的 date 当"现在"算倒计时。
    /// 2. **空态自动翻转**。主 App 退出时没有机会通知小组件(被强杀 / 崩溃时更是如此),
    ///    而 timeline 不会自己重算。所以把"该翻空态的时刻"直接预埋进去:
    ///    主 App 活着 → 每 5 分钟 reload,这个时刻被不断推后,用户永远看不到空态;
    ///    主 App 停了 → 没有新的 reload,时间走到就自动翻空态,不需要任何进程配合。
    func getTimeline(in context: Context, completion: @escaping (Timeline<QuotaEntry>) -> Void) {
        let now = Date()
        let current = Self.entry(at: now)

        guard current.payload != nil, let state = WidgetSharedStore.load() else {
            completion(Timeline(entries: [current], policy: .atEnd))
            return
        }

        let expiry = state.heartbeatAt.addingTimeInterval(WidgetSharedStore.staleThreshold)
        guard expiry > now else {
            completion(Timeline(entries: [current], policy: .atEnd))
            return
        }

        var entries: [QuotaEntry] = []
        var tick = now
        while tick < expiry {
            entries.append(Self.entry(at: tick))
            tick.addTimeInterval(Self.countdownStep)
        }
        entries.append(QuotaEntry(date: expiry, zh: current.zh, payload: nil))

        completion(Timeline(entries: entries, policy: .atEnd))
    }

    private static func entry(at date: Date) -> QuotaEntry {
        guard let state = WidgetSharedStore.load() else {
            // 从未运行过主 App:容器里什么都没有。与"主 App 已退出"走同一套空态,文案不区分。
            return QuotaEntry(date: date, zh: true, payload: nil)
        }

        let zh = state.language == "zh"
        guard date.timeIntervalSince(state.heartbeatAt) < WidgetSharedStore.staleThreshold else {
            return QuotaEntry(date: date, zh: zh, payload: nil)
        }

        let cache = QuotaCache.load()
        return QuotaEntry(
            date: date,
            zh: zh,
            payload: .init(
                codex: monitoredWindow(of: cache.codex),
                claude: monitoredWindow(of: cache.claude),
                cursor: monitoredWindow(of: cache.cursor),
                antigravity: monitoredWindow(of: cache.antigravity),
                showCodex: state.showCodex,
                showClaude: state.showClaude,
                showCursor: state.showCursor,
                showAntigravity: state.showAntigravity,
                showReset: state.showReset
            )
        )
    }

    /// 5h 优先、无 5h 窗口时回退周窗口——与悬浮窗同一套取值规则(见 FloatingContentView)。
    ///
    /// 必须先把 record 解包再取窗口:写成 `record?.snapshot.fiveHour ?? record?.snapshot.weekly`
    /// 时可选链末端本身已是 Optional,`??` 的右侧永远取不到,Codex 这类没有 5h 限制的服务会显示 --%。
    private static func monitoredWindow(of record: QuotaCacheRecord?) -> QuotaWindow? {
        guard let snapshot = record?.snapshot else { return nil }
        // 重置时间已过的窗口按无数据处理。Cursor 取账期,Antigravity 取 Gemini 组,其余 5h 优先。
        return snapshot.monitoredWindow()
    }
}

// MARK: - View
//
// 排版见 Shared/WidgetQuotaView.swift(与设置页预览共用)。

struct ManaBarWidgetEntryView: View {
    var entry: QuotaEntry

    var body: some View {
        if let payload = entry.payload {
            WidgetQuotaContent(payload: payload, now: entry.date, zh: entry.zh)
        } else {
            emptyState
        }
    }

    /// 刻意不显示任何百分比:既然选了空态而不是过期数据,就不该让用户误读为实时额度。
    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "menubar.rectangle")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(.secondary)
            VStack(spacing: 3) {
                Text(entry.zh ? "ManaBar 未运行" : "ManaBar isn\u{2019}t running")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.primary)
                Text(entry.zh ? "点按启动" : "Click to launch")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Widget

struct ManaBarWidget: Widget {
    let kind: String = WidgetSharedStore.widgetKind

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: Provider()) { entry in
            ManaBarWidgetEntryView(entry: entry)
                .padding(.horizontal, WidgetQuotaLayout.horizontalPadding)
                .padding(.vertical, WidgetQuotaLayout.verticalPadding)
                .containerBackground(.fill.tertiary, for: .widget)
                .widgetURL(URL(string: "manabar://stats"))
        }
        .configurationDisplayName("ManaBar")
        .description("Codex、Claude Code、Cursor 与 Antigravity 的剩余额度")
        // 只做 medium。三行及以上时关掉系统内容边距,否则最后一行会被裁掉。
        .supportedFamilies([.systemMedium])
        .contentMarginsDisabled()
    }
}
