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
    private struct Metrics {
        let icon: CGFloat
        let textGap: CGFloat
        let segmentGap: CGFloat
        let omitPercentSign: Bool

        static let regular = Metrics(icon: 18, textGap: 3, segmentGap: 9, omitPercentSign: false)
        static let compact = Metrics(icon: 16, textGap: 2, segmentGap: 6, omitPercentSign: true)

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
            case "antigravity": return LogoInk(leading: 0.03, trailing: 0.03)
            default: return LogoInk(leading: 0, trailing: 0)
            }
        }
    }

    private struct Placement {
        let iconX: CGFloat
        let iconSize: CGFloat
        let textX: CGFloat
        let text: String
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

    /// Codex / Claude 的留白已经含在 textGap、segmentGap 里。其它标按自己的留白补齐，可见间距才一致。
    private static func placements(
        items: [BadgeItem],
        texts: [String],
        textWidths: [CGFloat],
        metrics: Metrics
    ) -> [Placement] {
        let referencePad = metrics.icon * 0.10
        let iconTextVisual = metrics.textGap + referencePad
        let segmentVisual = metrics.segmentGap + referencePad
        var x: CGFloat = 0
        var placed: [Placement] = []
        for (index, item) in items.enumerated() {
            let size = iconExtent(logo: item.logo, metrics: metrics)
            let ink = LogoInk.of(item.logo)
            if index > 0 {
                x += segmentVisual - ink.leading * size
            }
            let iconX = x
            x += size
            let text = texts[index]
            var textX = x
            if !text.isEmpty {
                textX = x - ink.trailing * size + iconTextVisual
                x = textX + ceil(textWidths[index])
            }
            placed.append(Placement(iconX: iconX, iconSize: size, textX: textX, text: text))
        }
        return placed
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
            items.append(BadgeItem(logo: "codex", fallback: "C", text: pctText(codex, window: window)))
        }
        if showClaude {
            items.append(BadgeItem(logo: "claude", fallback: "K", text: pctText(claude, window: window)))
        }
        if showCursor {
            items.append(BadgeItem(logo: "cursor", fallback: "R", text: pctText(cursor, window: window, singleWindow: true)))
        }
        if showAntigravity {
            items.append(BadgeItem(logo: "antigravity", fallback: "A", text: pctText(antigravity, window: window, singleWindow: true)))
        }

        if items.isEmpty {
            return placeholderImage()
        }
        if stacked {
            return stackedImage(items: items)
        }

        let metrics = Metrics.forCount(items.count)
        let attrs = textAttributes
        let displayTexts = items.map { metrics.omitPercentSign ? $0.text.replacingOccurrences(of: "%", with: "") : $0.text }
        let textWidths = displayTexts.map { $0.size(withAttributes: attrs).width }
        let placed = placements(items: items, texts: displayTexts, textWidths: textWidths, metrics: metrics)
        let width = placed.map { item in
            item.text.isEmpty ? item.iconX + item.iconSize : item.textX + ceil(item.text.size(withAttributes: attrs).width)
        }.max() ?? 0

        // 用 drawingHandler 而非 lockFocus/unlockFocus:
        // 后者拍一张静态位图,可能在状态栏拿到外观/tint 上下文前就生成,导致 MenuBarExtra
        // 首帧空白、要点一下菜单栏才重绘。drawingHandler 会在系统每次需要渲染时(含首次显示、
        // 外观切换)重新调用,菜单栏图标启动即可见。
        let imageWidth = max(ceil(width), metrics.icon)
        let image = NSImage(size: NSSize(width: imageWidth, height: height), flipped: false) { _ in
            for (index, item) in placed.enumerated() {
                drawIcon(items[index], x: item.iconX, size: item.iconSize)
                if !item.text.isEmpty {
                    let textSize = item.text.size(withAttributes: attrs)
                    item.text.draw(at: NSPoint(x: item.textX, y: floor((height - textSize.height) / 2)),
                                   withAttributes: attrs)
                }
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    // MARK: 双行紧凑

    /// 双行:每个服务一列,上面图标、下面数字(不带 %)。4 个服务约 85pt 宽,
    /// 单行同样内容要 170pt 左右,刘海屏上容易被挤到刘海后面被系统隐藏。
    /// 状态栏图像高度固定 22pt(刘海屏菜单栏虽有 38pt,状态项仍按 22pt 排),
    /// 12.5pt 图标 + 10.5pt 数字基本填满:数字顶约 8pt,图标从 9pt 起,中间留约 1pt。
    private static let stackedIcon: CGFloat = 12.5
    private static let stackedColumnGap: CGFloat = 7
    /// 数字基线离图像底边的距离。数字没有下伸部,贴近底边让上下两行之间留出空隙。
    private static let stackedBaseline: CGFloat = 0.5
    private static let stackedFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)

    private static func stackedImage(items: [BadgeItem]) -> NSImage {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: stackedFont,
            .foregroundColor: NSColor.black
        ]
        let texts = items.map { $0.text.replacingOccurrences(of: "%", with: "") }
        let iconSizes = items.map { item -> CGFloat in
            switch item.logo {
            case "cursor": return stackedIcon * cursorIconScale
            case "antigravity": return stackedIcon * antigravityIconScale
            default: return stackedIcon
            }
        }
        let textWidths = texts.map { ceil($0.size(withAttributes: attrs).width) }
        let columnWidths = zip(iconSizes, textWidths).map { max(stackedIcon, $0, $1) }
        let width = columnWidths.reduce(0, +) + stackedColumnGap * CGFloat(max(0, items.count - 1))

        let image = NSImage(size: NSSize(width: ceil(width), height: height), flipped: false) { _ in
            var x: CGFloat = 0
            for (index, item) in items.enumerated() {
                let column = columnWidths[index]
                let size = iconSizes[index]
                // 图标在上半部,按 stackedIcon 方格居中,缩小过的标(Cursor / Antigravity)视觉上与其他对齐。
                let boxY = height - stackedIcon - 0.5
                let rect = NSRect(
                    x: x + (column - size) / 2,
                    y: boxY + (stackedIcon - size) / 2,
                    width: size,
                    height: size
                )
                drawIcon(item, in: rect)

                let text = texts[index]
                let textX = x + (column - textWidths[index]) / 2
                text.draw(at: NSPoint(x: textX, y: stackedBaseline + stackedFont.descender), withAttributes: attrs)
                x += column + stackedColumnGap
            }
            return true
        }
        image.isTemplate = true
        return image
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

    private static var textAttributes: [NSAttributedString.Key: Any] {
        [
            .font: font,
            .foregroundColor: NSColor.black
        ]
    }

    private static func pctText(
        _ snap: QuotaSnapshot?,
        window: MenuBarWindowChoice,
        singleWindow: Bool = false
    ) -> String {
        // Cursor(账期)和 Antigravity(Gemini 组 5h)只有一个主数字,
        // 不跟 5H / WK / 都显示切换,也不拼成两段。见 QuotaSnapshot.monitoredWindow。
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

    private static func drawIcon(_ item: BadgeItem, x: CGFloat, size: CGFloat) {
        drawIcon(item, in: NSRect(x: x, y: floor((height - size) / 2), width: size, height: size))
    }

    private static func drawIcon(_ item: BadgeItem, in rect: NSRect) {
        let size = rect.width
        let x = rect.minX
        if let img = MenuBarLogo.rawImage(named: item.logo) {
            img.draw(in: rect)
            return
        }

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 9, weight: .semibold),
            .foregroundColor: NSColor.black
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
    }
}
