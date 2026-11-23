import Foundation

enum QuotaApp: String, Sendable, Codable {
    case codex
    case claude
    case cursor
    case antigravity
}

enum QuotaSnapshotSource: String, Sendable, Codable {
    case api
    case cache
    case cliFallback

    var displayName: String {
        switch self {
        case .api: return "API"
        case .cache: return "缓存"
        case .cliFallback: return "Claude CLI"
        }
    }
}

enum QuotaRefreshReason: Sendable {
    case periodic
    case userInitiated
}

struct QuotaRefreshState: Sendable, Equatable {
    var lastSuccessAt: Date?
    var lastAttemptAt: Date?
    var backoffUntil: Date?
    var lastError: String?
    var inFlight: Bool = false
    var source: QuotaSnapshotSource?
}

struct QuotaWindow: Sendable, Equatable, Codable {
    /// 0~100，已用百分比
    var usedPercent: Double
    /// 窗口重置时间
    var resetsAt: Date?
    /// 窗口长度（秒），可空
    var windowSeconds: Int?

    var remainingPercent: Double {
        max(0, min(100, 100 - usedPercent))
    }

    /// 窗口长度不超过 8 天时按「周额度」称呼。Cursor 部分套餐的账期就是一周,
    /// 写成「账期」容易被当成按月;拿不到窗口长度时返回 false,仍叫账期。
    var isWeekLong: Bool {
        guard let windowSeconds, windowSeconds > 0 else { return false }
        return windowSeconds <= 8 * 86_400
    }
}

struct QuotaSnapshot: Sendable, Equatable, Codable {
    var app: QuotaApp
    var fiveHour: QuotaWindow?
    var weekly: QuotaWindow?
    var weeklyOpus: QuotaWindow?      // 仅 Claude
    var weeklySonnet: QuotaWindow?    // 仅 Claude
    var planType: String?
    var fetchedAt: Date
    /// Cursor 当前账期。Codex / Claude 不用。
    var billingCycle: QuotaWindow? = nil
    /// Cursor 按量付费上限。未开启时为空。
    var onDemand: QuotaWindow? = nil
    /// Antigravity 非 Gemini 模型组(Claude / GPT-OSS 等)的 5 小时窗口。
    /// Antigravity 的 Gemini 组放在 `fiveHour`,作为主数字;其余 App 不用。
    var otherModels: QuotaWindow? = nil
    /// Antigravity 3P 组里的模型系列名,如 "Claude · GPT-OSS",供界面在「3P」后括号备注。
    var otherModelsLabel: String? = nil
    /// Antigravity 3P 组的周窗口。Gemini 组的周窗口放在 `weekly`。
    var otherModelsWeekly: QuotaWindow? = nil
    /// Antigravity 独立的 Gemini 4 Argon 周窗口(服务端只给 7 天周桶,不走 5 小时池)。
    var argonWeekly: QuotaWindow? = nil

    /// 服务端返回了周窗口但没有 5h 窗口 ⇒ 该服务当前没有 5 小时限制
    /// (2026-07 OpenAI 暂时移除 Plus/Business/Pro 的 5h 限制)。
    /// Popover / 菜单栏 / 悬浮窗 / 统计环据此显示 ∞,而不是 "--"。
    var fiveHourUnlimited: Bool { fiveHour == nil && weekly != nil }

    /// 展示用窗口:重置时间已过 ⇒ 快照停在上个窗口,真实剩余未知,返回 nil 让各界面显示占位符,
    /// 避免把过期百分比配 `<1m` 当实时数据展示。`fiveHourUnlimited` 仍按原始字段判断。
    func displayFiveHour(now: Date = Date()) -> QuotaWindow? { Self.live(fiveHour, now: now) }
    func displayWeekly(now: Date = Date()) -> QuotaWindow? { Self.live(weekly, now: now) }
    func displayBillingCycle(now: Date = Date()) -> QuotaWindow? { Self.live(billingCycle, now: now) }
    func displayOnDemand(now: Date = Date()) -> QuotaWindow? { Self.live(onDemand, now: now) }
    func displayOtherModels(now: Date = Date()) -> QuotaWindow? { Self.live(otherModels, now: now) }
    func displayOtherModelsWeekly(now: Date = Date()) -> QuotaWindow? { Self.live(otherModelsWeekly, now: now) }
    func displayArgonWeekly(now: Date = Date()) -> QuotaWindow? { Self.live(argonWeekly, now: now) }

    /// 菜单栏、悬浮窗、小组件共用的主数字。
    /// Cursor 永远是账期剩余;Antigravity 永远是 Gemini 组 5h 窗口;
    /// Codex / Claude 优先 5h,没有 5h 限制时回退周窗口。
    func monitoredWindow(now: Date = Date()) -> QuotaWindow? {
        if app == .cursor { return displayBillingCycle(now: now) }
        if app == .antigravity { return displayFiveHour(now: now) }
        return fiveHourUnlimited ? displayWeekly(now: now) : displayFiveHour(now: now)
    }

    private static func live(_ window: QuotaWindow?, now: Date) -> QuotaWindow? {
        guard let window else { return nil }
        if let resetsAt = window.resetsAt, resetsAt <= now { return nil }
        return window
    }
}

enum QuotaError: Error, CustomStringConvertible {
    case missingToken
    case http(Int, String)
    case transport(String)
    case decode(String)
    case tokenRefreshFailed(String)
    /// 接口成功但没有可展示的个人额度,例如 Cursor 团队席位。
    case unsupported(String)
    /// OAuth 服务端拒绝了 refresh_token(典型为 `invalid_grant`),
    /// 通常是 Claude Code CLI / Desktop / cc-switch 等其他客户端抢先刷新使旧 token 失效,
    /// 或用户主动退登 / 改密码。此时只能重新登录。
    case tokenRevoked
    /// access_token 已过期。ManaBar 对 CLI 共享凭据只读、不自行续期,
    /// 需等对应 CLI(claude / codex)下次运行时刷新写回。
    case tokenExpired(QuotaApp)
    /// 本机没有可用的 Antigravity 本地服务(Gemini 桌面版未运行,或 hub 发现文件已失效)。
    case localServiceUnavailable

    var description: String {
        switch self {
        case .missingToken: return "missing access token"
        case .http(let code, let msg): return "http \(code): \(msg)"
        case .transport(let msg): return "transport: \(msg)"
        case .decode(let msg): return "decode: \(msg)"
        case .tokenRefreshFailed(let msg): return "token refresh failed: \(msg)"
        case .unsupported(let msg): return msg
        case .tokenRevoked:
            return "Claude 登录已失效,请在终端运行 claude 重新登录后再回来刷新"
        case .tokenExpired(let app):
            switch app {
            case .claude: return "Claude 凭据已过期,等待 Claude Code 续期(运行一次 claude 即可恢复)"
            case .codex: return "Codex 凭据已过期,等待 Codex CLI 续期(运行一次 codex 即可恢复)"
            case .cursor: return "Cursor 凭据已过期,打开一次 Cursor 即可恢复"
            case .antigravity: return "Antigravity 登录已失效,在 Gemini 桌面版重新登录后再刷新"
            }
        case .localServiceUnavailable:
            return "Gemini 桌面版的 Antigravity 没开,打开后自动更新;只用 CLI 时拿不到新额度"
        }
    }

    var httpStatusCode: Int? {
        if case .http(let code, _) = self { return code }
        return nil
    }

    var isRateLimited: Bool {
        httpStatusCode == 429
    }

    var isAuthFailure: Bool {
        httpStatusCode == 401 || httpStatusCode == 403
    }

    /// 是否为"需要用户重新登录"级别的失败。UI 可据此降级提示文案。
    var isAuthRevoked: Bool {
        if case .tokenRevoked = self { return true }
        return false
    }
}
