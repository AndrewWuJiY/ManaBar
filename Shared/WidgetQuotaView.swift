import SwiftUI

// MARK: - WidgetQuotaContent
//
// 桌面小组件(ManaBarWidget)与设置页预览共用的内容视图,两个 target 都编译本文件,
// 预览和桌面上的小组件始终是同一份排版。容器(圆角背景、内边距)各自负责:
// 小组件用 `.containerBackground`,设置页预览自己画圆角底(见 SettingsRootView 的 widgetPreview)。
//
//
// medium 约 330×155pt。排版原则:**百分比是主信息,必须是视觉焦点**。
// 初版把它压到 15pt、和 11pt 的服务名挤在一行,结果整块内容缩在中间一条,
// 上下大片留白——看着"空"的根因不是背景太大,是内容没撑起来。
//
// 现在的层级:百分比 26pt semibold(焦点)> tile 34pt(识别)> 服务名 13pt(标签)> 倒计时 11pt(次要)。
// 进度条 9pt 高,圆角胶囊,与容器圆角呼应(Liquid Glass 的同心原则)。
// 两行用 Spacer 上下撑开而不是居中堆叠,让内容占满容器。
//
// 刻意**不**给每行加卡片背景/玻璃层:CLAUDE.md 实现约束里写明不自造大面积背景与玻璃阴影,
// 密度问题靠排版解决,不靠加装饰。见 docs/草案-桌面小组件.md §3.4。

/// 小组件要画的数据。`now` 用 entry 的时刻而不是 Date(),倒计时才会随 timeline 推进。
struct WidgetQuotaPayload {
    let codex: QuotaWindow?
    let claude: QuotaWindow?
    let cursor: QuotaWindow?
    let antigravity: QuotaWindow?
    let showCodex: Bool
    let showClaude: Bool
    let showCursor: Bool
    let showAntigravity: Bool
    var showReset: Bool = true
}

enum WidgetQuotaLayout {
    /// macOS systemMedium 的内容尺寸(约 329×155pt)。设置页预览按这个尺寸画。
    static let mediumSize = CGSize(width: 329, height: 155)
    static let horizontalPadding: CGFloat = 14
    static let verticalPadding: CGFloat = 8
}

struct WidgetQuotaContent: View {
    let payload: WidgetQuotaPayload
    let now: Date
    let zh: Bool

    var body: some View {
        let visible = [payload.showCodex, payload.showClaude, payload.showCursor, payload.showAntigravity].filter { $0 }.count
        let compact = visible >= 3
        let gap: CGFloat = compact ? 6 : 14
        return VStack(spacing: 0) {
            Spacer(minLength: 0)
            // Codex、Claude、Cursor、Antigravity 依次排列。三行及以上时收紧,medium 小组件才放得下。
            if payload.showCodex {
                QuotaRow(
                    logoName: "codex",
                    fallback: "C",
                    name: "Codex",
                    tint: .codexAccent,
                    window: payload.codex,
                    now: now,
                    compact: compact,
                    showReset: payload.showReset
                )
            }
            if payload.showCodex && (payload.showClaude || payload.showCursor || payload.showAntigravity) {
                Spacer(minLength: gap)
            }
            if payload.showClaude {
                QuotaRow(
                    logoName: "claude",
                    fallback: "K",
                    name: "Claude Code",
                    tint: .claudeAccent,
                    window: payload.claude,
                    now: now,
                    compact: compact,
                    showReset: payload.showReset
                )
            }
            if payload.showClaude && (payload.showCursor || payload.showAntigravity) {
                Spacer(minLength: gap)
            }
            if payload.showCursor {
                QuotaRow(
                    logoName: "cursor",
                    fallback: "R",
                    name: "Cursor",
                    tint: .cursorAccent,
                    window: payload.cursor,
                    now: now,
                    compact: compact,
                    showReset: payload.showReset
                )
            }
            if payload.showCursor && payload.showAntigravity {
                Spacer(minLength: gap)
            }
            if payload.showAntigravity {
                QuotaRow(
                    logoName: "antigravity",
                    fallback: "A",
                    name: "Antigravity",
                    tint: .antigravityAccent,
                    window: payload.antigravity,
                    now: now,
                    compact: compact,
                    showReset: payload.showReset
                )
            }
            if visible == 0 {
                Text(zh ? "未启用" : "No services")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

}

private struct QuotaRow: View {
    let logoName: String
    let fallback: String
    let name: String
    let tint: Color
    let window: QuotaWindow?
    /// 该 entry 代表的时刻,不是 Date()——倒计时按它计算才会随 timeline 推进。
    let now: Date
    var compact: Bool = false
    var showReset: Bool = true

    var body: some View {
        HStack(spacing: compact ? 10 : 12) {
            ServiceTile(
                logoName: logoName,
                fallback: fallback,
                tint: tint,
                size: compact ? 22 : 34,
                logoSize: compact ? 14 : 21,
                cornerRadius: compact ? 6 : 10
            )

            VStack(alignment: .leading, spacing: compact ? 3 : 8) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(name)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .layoutPriority(1)

                    // 桌面小组件在用户点击桌面时会去饱和至近单色,交通灯状态色那时基本失效。
                    // 低额度两档补一个符号做冗余,不靠颜色单独传递状态。见草案 §3.5。
                    if let symbol = warningSymbol {
                        Image(systemName: symbol)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(barColor)
                    }

                    if let reset = resetLabel {
                        Text(reset)
                            .font(.system(size: 11, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary.opacity(0.8))
                            .lineLimit(1)
                    }

                    Spacer(minLength: 6)

                    Text(percentText)
                        .font(.system(size: compact ? 16 : 26, weight: .semibold))
                        .kerning(-0.5)
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .layoutPriority(2)
                }

                // 进度条独占整行,右端与百分比对齐:两行等长,是这块里最强的对齐线。
                ProgressBar(value: barValue, tint: barColor, height: compact ? 4 : 9)
            }
        }
    }

    /// 紧凑重置时间,形如 "· 4h25m"。与悬浮窗同一个 compactRelativeReset(Shared/QuotaVisuals.swift)。
    ///
    /// 用静态文本而不是 Text(date:style:):后者固有宽度在布局期不确定,会在 HStack 里抢走超额宽度,
    /// 把服务名和百分比压成 0 宽、内容溢出到 tile 底下。文本的走动交给 timeline 的多个 entry。
    /// 没有 resetsAt 时整段不渲染,不留占位符。
    private var resetLabel: String? {
        guard showReset, let resetsAt = window?.resetsAt, resetsAt > now else { return nil }
        return "\u{00B7} " + compactRelativeReset(resetsAt, now: now)
    }

    private var barValue: Double {
        guard let window else { return 0 }
        return window.remainingPercent / 100
    }

    private var percentText: String {
        guard let window else { return "--%" }
        return "\(Int(window.remainingPercent.rounded()))%"
    }

    private var barColor: Color {
        statusColor(remainingPercent: window?.remainingPercent, tint: tint)
    }

    private var warningSymbol: String? {
        guard let value = window?.remainingPercent else { return nil }
        if value <= 0 { return "exclamationmark.octagon.fill" }
        if value < 20 { return "exclamationmark.triangle.fill" }
        return nil
    }
}
