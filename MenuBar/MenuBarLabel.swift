import SwiftUI
import AppKit

struct MenuBarLabel: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        Image(nsImage: MenuBarBadgeImage.make(
            codex: appState.codexQuota,
            claude: appState.claudeQuota,
            cursor: appState.cursorQuota,
            antigravity: appState.antigravityQuota,
            showCodex: SettingsStore.shared.effectiveMenuBarShowCodex,
            showClaude: SettingsStore.shared.effectiveMenuBarShowClaude,
            showCursor: SettingsStore.shared.effectiveMenuBarShowCursor,
            showAntigravity: SettingsStore.shared.effectiveMenuBarShowAntigravity,
            window: SettingsStore.shared.menuBarWindow,
            stacked: SettingsStore.shared.menuBarStacked
        ))
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel(MenuBarBadgeImage.accessibilityLabel(
            codex: appState.codexQuota,
            claude: appState.claudeQuota,
            cursor: appState.cursorQuota,
            antigravity: appState.antigravityQuota,
            showCodex: SettingsStore.shared.effectiveMenuBarShowCodex,
            showClaude: SettingsStore.shared.effectiveMenuBarShowClaude,
            showCursor: SettingsStore.shared.effectiveMenuBarShowCursor,
            showAntigravity: SettingsStore.shared.effectiveMenuBarShowAntigravity,
            window: SettingsStore.shared.menuBarWindow
        ))
    }
}

enum MenuBarLogo {
    private static let cache = NSCache<NSString, NSImage>()
    private static let size = NSSize(width: 18, height: 18)

    static func rawImage(named name: String) -> NSImage? {
        if let cached = cache.object(forKey: name as NSString) { return cached }
        // Antigravity 用 png 剪影(官方标是渐变位图,没有矢量版)。
        guard let url = Bundle.main.url(forResource: name, withExtension: "svg")
                ?? Bundle.main.url(forResource: name, withExtension: "png"),
              let img = NSImage(contentsOf: url) else { return nil }
        img.size = size
        cache.setObject(img, forKey: name as NSString)
        return img
    }
}

enum MenuBarBadgeImage {
    private static let height: CGFloat = 22
    private static let font = NSFont.monospacedDigitSystemFont(
        ofSize: NSFont.menuBarFont(ofSize: 0).pointSize,
        weight: .regular
    )

    /// 一或两个服务保持原来的疏朗尺寸。三个并排时收紧，并去掉百分号。
    /// 两个间距都按「可见墨迹」量:图标可见边缘到数字第一笔、上一列数字最后一笔到下一个图标可见边缘。
    private struct Metrics {
        let icon: CGFloat
        let textGap: CGFloat
        let segmentGap: CGFloat
        let omitPercentSign: Bool

        static let regular = Metrics(icon: 18, textGap: 5, segmentGap: 12, omitPercentSign: false)
        static let compact = Metrics(icon: 16, textGap: 4, segmentGap: 9, omitPercentSign: true)

        static func forCount(_ count: Int) -> Metrics {
            count >= 3 ? .compact : .regular
        }
    }

    /// 官方立方体几乎顶满画布，Codex / Claude 的实心标只占格子的约 80%。
    /// 菜单栏里缩小，让外轮廓和另外两个对齐。
    private static let cursorIconScale: CGFloat = 0.82
    /// Antigravity 的拱形横向几乎顶满画布,同理缩小。
    private static let antigravityIconScale: CGFloat = 0.86

    /// 各 logo 画布里透明留白占绘制尺寸的比例。间距按可见边缘算，不按画布边缘。
    private struct LogoInk {
        let leading: CGFloat
        let trailing: CGFloat

        static func of(_ logo: String) -> LogoInk {
            switch logo {
            case "codex": return LogoInk(leading: 0.10, trailing: 0.11)
            case "claude": return LogoInk(leading: 0.10, trailing: 0.10)
            case "cursor": return LogoInk(leading: 0.06, trailing: 0.06)
            case "antigravity": return LogoInk(leading: 0.02, trailing: 0.02)
            default: return LogoInk(leading: 0, trailing: 0)
            }
        }
    }

    private struct Placement {
        /// 图标画布左缘(含透明留白)。
        let iconX: CGFloat
        let iconSize: CGFloat
        /// 文字的绘制原点(已扣掉字形左侧留白)。
        let textX: CGFloat
        let hasText: Bool
    }

    private static func iconExtent(logo: String, metrics: Metrics) -> CGFloat {
        let raw: CGFloat
        switch logo {
        case "cursor": raw = metrics.icon * cursorIconScale
        case "antigravity": raw = metrics.icon * antigravityIconScale
        default: raw = metrics.icon
        }
        return min(raw, height - 1)
    }

    /// 单行按墨迹顺排:logo 去掉画布留白,数字去掉字形左右留白(等宽数字「1」两侧各空出 1pt 多),
    /// 这样 `1`、`100`、`--`、`∞` 打头或收尾时,logo→数字、数字→下一个 logo、左右边距都不变。
    /// 单行不做等宽槽位:数字长短差很多时(`100/100` 和 `0/0`)槽位会在短数字后留出 30pt 以上的空洞。
    /// 返回的 x 从第一笔墨迹算起。
    private static func placements(
        items: [BadgeItem],
        texts: [NSAttributedString],
        metrics: Metrics
    ) -> (placed: [Placement], width: CGFloat) {
        var x: CGFloat = 0
        var placed: [Placement] = []
        for (index, item) in items.enumerated() {
            let size = iconExtent(logo: item.logo, metrics: metrics)
            let ink = LogoInk.of(item.logo)
            if index > 0 { x += metrics.segmentGap }
            let iconX = x - ink.leading * size
            x += size * (1 - ink.leading - ink.trailing)
            let bounds = inkBounds(texts[index])
            let hasText = bounds.width > 0
            var textX = x
            if hasText {
                x += metrics.textGap
                textX = x - bounds.minX
                x += bounds.width
            }
            placed.append(Placement(iconX: iconX, iconSize: size, textX: textX, hasText: hasText))
        }
        return (placed, x)
    }

    /// 字形的墨迹范围(相对绘制原点)。
    private static func inkBounds(_ text: NSAttributedString) -> NSRect {
        guard text.length > 0 else { return .zero }
        return text.boundingRect(
            with: NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesDeviceMetrics]
        )
    }

    static func make(
        codex: QuotaSnapshot?,
        claude: QuotaSnapshot?,
        cursor: QuotaSnapshot?,
        antigravity: QuotaSnapshot?,
        showCodex: Bool,
        showClaude: Bool,
        showCursor: Bool,
        showAntigravity: Bool,
        window: MenuBarWindowChoice,
        stacked: Bool = false
    ) -> NSImage {
        var items: [BadgeItem] = []
        if showCodex {
            items.append(badgeItem(logo: "codex", fallback: "C", snapshot: codex, window: window))
        }
        if showClaude {
            items.append(badgeItem(logo: "claude", fallback: "K", snapshot: claude, window: window))
        }
        if showCursor {
            items.append(badgeItem(logo: "cursor", fallback: "R", snapshot: cursor, window: window, singleWindow: true))
        }
        if showAntigravity {
            items.append(badgeItem(logo: "antigravity", fallback: "A", snapshot: antigravity, window: window, singleWindow: true))
        }

        if items.isEmpty {
            return placeholderImage()
        }
        if stacked {
            return stackedImage(items: items)
        }

        let metrics = Metrics.forCount(items.count)
        let colored = items.contains(where: \.critical)
        let styled = items.map {
            partsText($0, font: font, keepPercent: !metrics.omitPercentSign, colored: colored)
        }
        let (placed, width) = placements(items: items, texts: styled, metrics: metrics)

        // 用 drawingHandler 而非 lockFocus/unlockFocus:
        // 后者拍一张静态位图,可能在状态栏拿到外观/tint 上下文前就生成,导致 MenuBarExtra
        // 首帧空白、要点一下菜单栏才重绘。drawingHandler 会在系统每次需要渲染时(含首次显示、
        // 外观切换)重新调用,菜单栏图标启动即可见。
        let imageWidth = ceil(width) + edgeInset * 2
        // ceil 多出的零头两边平分,左右可见边距一致。
        let origin = edgeInset + (ceil(width) - width) / 2
        let image = NSImage(size: NSSize(width: imageWidth, height: height), flipped: false) { _ in
            for (index, item) in placed.enumerated() {
                let size = item.iconSize
                drawIcon(items[index], in: NSRect(x: origin + item.iconX, y: floor((height - size) / 2),
                                                  width: size, height: size),
                         tinted: colored)
                if item.hasText {
                    let text = styled[index]
                    let textSize = text.size()
                    text.draw(at: NSPoint(x: origin + item.textX, y: floor((height - textSize.height) / 2)))
                }
            }
            return true
        }
        image.isTemplate = !colored
        return image
    }

    // MARK: 双行紧凑

    /// 双行:每个服务一列,上面图标、下面数字(不带 %)。4 个服务约 85pt 宽,
    /// 单行同样内容要 170pt 左右,刘海屏上容易被挤到刘海后面被系统隐藏。
    /// 状态栏图像高度固定 22pt(刘海屏菜单栏虽有 38pt,状态项仍按 22pt 排),
    /// 12.5pt 图标 + 10.5pt 数字基本填满:数字顶约 8pt,图标从 9pt 起,中间留约 1pt。
    private static let stackedIcon: CGFloat = 12.5
    /// 数字基线离图像底边的距离。数字没有下伸部,贴近底边让上下两行之间留出空隙。
    private static let stackedBaseline: CGFloat = 0.5
    private static let stackedFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)

    /// 等宽列之间的间距。列宽按排版宽度取(含字形两侧约 0.5pt 留白),
    /// 最宽那列数字之间的可见间距约 8pt。
    private static let stackedInkGap: CGFloat = 7

    private static func stackedImage(items: [BadgeItem]) -> NSImage {
        let colored = items.contains(where: \.critical)
        let texts = items.map { partsText($0, font: stackedFont, keepPercent: false, colored: colored) }
        let iconSizes = items.map { item -> CGFloat in
            switch item.logo {
            case "cursor": return stackedIcon * cursorIconScale
            case "antigravity": return stackedIcon * antigravityIconScale
            default: return stackedIcon
            }
        }
        // 数字的墨迹范围(去掉字形左右留白)。
        let textInk = texts.map(inkBounds)
        // 图标的墨迹宽度(去掉画布透明留白)。
        let iconInk = zip(items, iconSizes).map { item, size -> CGFloat in
            let ink = LogoInk.of(item.logo)
            return size * (1 - ink.leading - ink.trailing)
        }
        // 所有列等宽:取当前最宽一列的排版宽度(等宽数字下只随位数变),
        // logo 因此等距排开、和数字是几无关;每列内容在列内居中。
        let slot = max(iconInk.max() ?? 0, texts.map { ceil($0.size().width) }.max() ?? 0)
        let columnInk = items.map { _ in slot }
        // 首列 / 末列内容比列窄时,两侧会空出一截;外边距按真实墨迹裁掉,左右可见边距仍是 edgeInset。
        func inset(_ index: Int) -> CGFloat {
            (slot - max(iconInk[index], ceil(textInk[index].width))) / 2
        }
        let leadTrim = inset(0)
        let trailTrim = inset(items.count - 1)
        let width = columnInk.reduce(0, +) + stackedInkGap * CGFloat(max(0, items.count - 1)) - leadTrim - trailTrim

        let image = NSImage(size: NSSize(width: ceil(width) + edgeInset * 2, height: height), flipped: false) { _ in
            var x: CGFloat = edgeInset + (ceil(width) - width) / 2 - leadTrim
            for (index, item) in items.enumerated() {
                let column = columnInk[index]
                let size = iconSizes[index]
                let ink = LogoInk.of(item.logo)
                // 图标在上半部,按 stackedIcon 方格竖向居中;横向按墨迹在列内居中。
                let boxY = height - stackedIcon - 0.5
                let iconInkX = x + (column - iconInk[index]) / 2
                let rect = NSRect(
                    x: iconInkX - ink.leading * size,
                    y: boxY + (stackedIcon - size) / 2,
                    width: size,
                    height: size
                )
                drawIcon(item, in: rect, tinted: colored)

                // 数字横向也按墨迹居中,扣掉字形自带的左侧留白。
                let textBounds = textInk[index]
                let textInkX = x + (column - textBounds.width) / 2
                texts[index].draw(
                    at: NSPoint(x: textInkX - textBounds.minX, y: stackedBaseline + stackedFont.descender)
                )
                x += column + stackedInkGap
            }
            return true
        }
        image.isTemplate = !colored
        return image
    }

    // MARK: 边距 / 见底提示

    /// 整个菜单栏项左右各留 2pt(从第一笔 / 最后一笔墨迹量起,单行、双行一致),
    /// 和相邻系统图标之间的节奏更接近系统自带项。
    private static let edgeInset: CGFloat = 2
    /// 低于这个剩余百分比时该列数字改用状态色(与悬浮窗的见底高亮同一阈值)。
    private static let criticalThreshold: Double = 10

    // 平时是模板图(系统负责黑 / 白和高亮)。有服务见底时整张图改为非模板:
    // 见底的数字画状态红,其余内容用 `textColor`,在绘制时按菜单栏外观解析成黑或白。

    /// 一个服务的数字。多段时用斜杠隔开,全部同一颜色;见底的那一段单独画状态红,不连带另一段。
    /// 单行、双行共用。
    ///
    /// 不再给周额度降不透明度:`textColor.withAlphaComponent` 在这里(drawingHandler 之外)调用时
    /// 会按 App 自己的外观立刻解析成固定色,深色模式 + 浅色菜单栏时变成白字、几乎看不见。
    /// 只用未加工的动态色(`textColor`、状态红),它们在绘制时才按菜单栏外观解析。
    private static func partsText(_ item: BadgeItem, font: NSFont, keepPercent: Bool, colored: Bool) -> NSAttributedString {
        let base: NSColor = colored ? .textColor : .black
        let red = NSColor(statusColor(remainingPercent: 0, tint: .clear))
        let result = NSMutableAttributedString()
        for (index, part) in item.parts.enumerated() {
            if index > 0 {
                result.append(NSAttributedString(string: "/", attributes: [
                    .font: font,
                    .foregroundColor: base
                ]))
            }
            let color: NSColor = colored && part.critical ? red : base
            result.append(NSAttributedString(
                string: keepPercent ? part.text : part.text.replacingOccurrences(of: "%", with: ""),
                attributes: [.font: font, .foregroundColor: color]
            ))
        }
        return result
    }

    private static func badgeItem(
        logo: String,
        fallback: String,
        snapshot: QuotaSnapshot?,
        window: MenuBarWindowChoice,
        singleWindow: Bool = false
    ) -> BadgeItem {
        let text = pctText(snapshot, window: window, singleWindow: singleWindow)
        let parts: [TextPart]
        if window == .both, logo == "cursor" || snapshot?.app == .cursor {
            // Cursor 没有 5h 窗口:前一段写 `·`(和「拉不到数据」的 `--` 区分),后一段是账期。
            let cycle = snapshot?.monitoredWindow()
            parts = [
                TextPart(text: notApplicable, critical: false),
                TextPart(text: pctOrPlaceholder(cycle), critical: isCritical(cycle))
            ]
        } else if window == .both, logo == "antigravity" || snapshot?.app == .antigravity {
            // Antigravity:Gemini 组 5h / 周。
            let fiveHour = snapshot?.displayFiveHour()
            let weekly = snapshot?.displayWeekly()
            parts = [
                TextPart(text: pctOrPlaceholder(fiveHour), critical: isCritical(fiveHour)),
                TextPart(text: pctOrPlaceholder(weekly), critical: isCritical(weekly))
            ]
        } else if window == .both, !isSingleWindow(snapshot, singleWindow: singleWindow) {
            // 「都显示」:5h 在前(无 5h 限制时写 ∞),周额度在后,各自判断是否见底。
            let unlimited = snapshot?.fiveHourUnlimited == true
            let fiveHour = unlimited ? nil : snapshot?.displayFiveHour()
            let weekly = snapshot?.displayWeekly()
            parts = [
                TextPart(text: unlimited ? "∞" : pctOrPlaceholder(fiveHour), critical: isCritical(fiveHour)),
                TextPart(text: pctOrPlaceholder(weekly), critical: isCritical(weekly))
            ]
        } else {
            let shown = shownWindows(snapshot, window: window, singleWindow: singleWindow)
            parts = [TextPart(text: text, critical: shown.contains { isCritical($0) })]
        }
        return BadgeItem(
            logo: logo,
            fallback: fallback,
            text: text,
            critical: parts.contains(where: \.critical),
            parts: parts
        )
    }

    private static func isCritical(_ window: QuotaWindow?) -> Bool {
        guard let window else { return false }
        return window.remainingPercent < criticalThreshold
    }

    private static func isSingleWindow(_ snap: QuotaSnapshot?, singleWindow: Bool) -> Bool {
        singleWindow || snap?.app == .cursor || snap?.app == .antigravity
    }

    /// 这一列实际显示的窗口。
    private static func shownWindows(
        _ snap: QuotaSnapshot?,
        window: MenuBarWindowChoice,
        singleWindow: Bool
    ) -> [QuotaWindow] {
        if isSingleWindow(snap, singleWindow: singleWindow) {
            return [snap?.monitoredWindow()].compactMap { $0 }
        }
        switch window {
        case .fiveHour:
            let primary = snap?.fiveHourUnlimited == true ? snap?.displayWeekly() : snap?.displayFiveHour()
            return [primary].compactMap { $0 }
        case .weekly:
            return [snap?.displayWeekly()].compactMap { $0 }
        case .both:
            return [snap?.displayFiveHour(), snap?.displayWeekly()].compactMap { $0 }
        }
    }

    static func accessibilityLabel(
        codex: QuotaSnapshot?,
        claude: QuotaSnapshot?,
        cursor: QuotaSnapshot?,
        antigravity: QuotaSnapshot?,
        showCodex: Bool,
        showClaude: Bool,
        showCursor: Bool,
        showAntigravity: Bool,
        window: MenuBarWindowChoice
    ) -> String {
        var parts: [String] = []
        if showCodex { parts.append("Codex \(pctText(codex, window: window))") }
        if showClaude { parts.append("Claude \(pctText(claude, window: window))") }
        if showCursor { parts.append("Cursor \(pctText(cursor, window: window, singleWindow: true))") }
        if showAntigravity { parts.append("Antigravity \(pctText(antigravity, window: window, singleWindow: true))") }
        return parts.isEmpty ? "ManaBar" : parts.joined(separator: ", ")
    }

    private static func pctText(
        _ snap: QuotaSnapshot?,
        window: MenuBarWindowChoice,
        singleWindow: Bool = false
    ) -> String {
        // Cursor(账期)和 Antigravity(Gemini 组 5h)只有一个主数字,不跟 5H / WK 切换。
        // 「都显示」时也拼成两段,和其它服务对齐:Cursor 没有 5h,写 `·/账期`;Antigravity 写 Gemini `5h/周`。
        if window == .both, snap?.app == .cursor {
            return "\(notApplicable)/\(pctOrPlaceholder(snap?.monitoredWindow()))"
        }
        if window == .both, snap?.app == .antigravity {
            return "\(pctOrPlaceholder(snap?.displayFiveHour()))/\(pctOrPlaceholder(snap?.displayWeekly()))"
        }
        if singleWindow || snap?.app == .cursor || snap?.app == .antigravity {
            return pctOrPlaceholder(snap?.monitoredWindow())
        }
        // 服务端取消 5h 限制时(如 2026-07 Codex):
        // - 5H 模式:∞ 在菜单栏没有信息量,回退显示周额度
        // - 都显示模式:保留 ∞/WK,让两个窗口语义完整
        switch window {
        case .fiveHour:
            if snap?.fiveHourUnlimited == true { return pctOrPlaceholder(snap?.displayWeekly()) }
            return pctOrPlaceholder(snap?.displayFiveHour())
        case .weekly:
            return pctOrPlaceholder(snap?.displayWeekly())
        case .both:
            let fiveHourText = snap?.fiveHourUnlimited == true ? "∞" : pctOrPlaceholder(snap?.displayFiveHour())
            return "\(fiveHourText)/\(pctOrPlaceholder(snap?.displayWeekly()))"
        }
    }

    /// 该服务没有这个窗口(Cursor 的 5h)。`--` 留给「有这个窗口但没拉到数据」。
    private static let notApplicable = "·"

    private static func pctOrPlaceholder(_ window: QuotaWindow?) -> String {
        guard let window else { return "--" }
        return "\(Int(window.remainingPercent.rounded()))%"
    }

    private static func placeholderImage() -> NSImage {
        let icon = Metrics.regular.icon
        let image = NSImage(size: NSSize(width: icon, height: height), flipped: false) { _ in
            if let img = MenuBarLogo.rawImage(named: "codex") {
                img.draw(in: NSRect(x: 0, y: floor((height - icon) / 2),
                                    width: icon, height: icon))
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    /// - Parameter tinted: 非模板图时为 true,把黑色 logo 染成当前菜单栏外观下的文字色。
    private static func drawIcon(_ item: BadgeItem, in rect: NSRect, tinted: Bool = false) {
        let size = rect.width
        let x = rect.minX
        if let img = MenuBarLogo.rawImage(named: item.logo) {
            img.draw(in: rect)
            if tinted {
                // 只覆盖刚画的 logo 像素(sourceAtop),数字在之后才画,不受影响。
                NSColor.textColor.setFill()
                rect.fill(using: .sourceAtop)
            }
            return
        }

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 9, weight: .semibold),
            .foregroundColor: tinted ? NSColor.textColor : NSColor.black
        ]
        let textSize = item.fallback.size(withAttributes: attrs)
        item.fallback.draw(at: NSPoint(x: x + floor((size - textSize.width) / 2),
                                       y: rect.minY + floor((size - textSize.height) / 2)),
                           withAttributes: attrs)
    }

    private struct BadgeItem {
        let logo: String
        let fallback: String
        let text: String
        /// 显示的窗口里有剩余低于 10% 的。
        var critical: Bool = false
        /// 双行布局按段绘制:「都显示」时是 5h、周额度两段,其余一段。
        var parts: [TextPart] = []
    }

    private struct TextPart {
        let text: String
        let critical: Bool
    }
}
