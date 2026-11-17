import Foundation

/// 顺序即展示顺序:Codex 永远在 Claude 前(项目规则),Cursor、Antigravity 跟在后面。
enum UsageApp: String, Sendable, Codable, Hashable, CaseIterable {
    case codex
    case claude
    /// 来自 Cursor 官方用量接口(按天按模型汇总,花费由 Cursor 返回)。
    case cursor
    /// 来自 Antigravity 本地对话记录(`~/.gemini/antigravity`),花费按价格表折算。
    case antigravity

    var displayName: String {
        switch self {
        case .codex: return "Codex"
        case .claude: return "Claude Code"
        case .cursor: return "Cursor"
        case .antigravity: return "Antigravity"
        }
    }

    /// 明细表「服务」列等窄位置用。
    var shortName: String {
        switch self {
        case .claude: return "Claude"
        default: return displayName
        }
    }

    var sortOrder: Int {
        switch self {
        case .codex: return 0
        case .claude: return 1
        case .cursor: return 2
        case .antigravity: return 3
        }
    }

    /// 花费是否按本地价格表折算。Cursor 的花费直接取接口返回值,不查价格表。
    var usesLocalPricing: Bool { self != .cursor }
}

/// 单次 API 调用解析出的用量记录（内存中流转，不直接持久化）。
struct UsageEntry: Sendable, Equatable {
    var app: UsageApp
    var model: String
    var day: Date              // 本地时区 0 点
    var timestamp: Date
    var inputTokens: Int       // 已扣 cacheRead（Codex 解析时已处理）
    var outputTokens: Int
    var cacheReadTokens: Int
    var cacheCreationTokens: Int
    var costUSD: Decimal
}

/// (day, app, model) 聚合桶；UsageAggregator 内存表的值。
struct UsageBucket: Sendable, Equatable, Codable {
    var app: UsageApp
    var model: String
    var day: Date
    var inputTokens: Int
    var outputTokens: Int
    var cacheReadTokens: Int
    var cacheCreationTokens: Int
    var costUSD: Decimal
}

struct UsageTotals: Sendable, Equatable {
    var inputTokens: Int = 0
    var outputTokens: Int = 0
    var cacheReadTokens: Int = 0
    var cacheCreationTokens: Int = 0
    var costUSD: Decimal = 0

    static let zero = UsageTotals()

    mutating func add(_ bucket: UsageBucket) {
        inputTokens += bucket.inputTokens
        outputTokens += bucket.outputTokens
        cacheReadTokens += bucket.cacheReadTokens
        cacheCreationTokens += bucket.cacheCreationTokens
        costUSD += bucket.costUSD
    }

    /// 含缓存的输入侧 token(input + cache_read + cache_creation)。与 cc-switch / ccusage 的 input 口径一致。
    var inputWithCacheTokens: Int {
        inputTokens + cacheReadTokens + cacheCreationTokens
    }

    /// 全量 token(输入含缓存 + 输出)。与 cc-switch / ccusage 的总量口径一致。
    var totalTokens: Int {
        inputWithCacheTokens + outputTokens
    }
}

/// Decimal <-> String 编解码，避免 Double 精度漂。
extension Decimal {
    var asPlainString: String {
        var copy = self
        return NSDecimalString(&copy, Locale(identifier: "en_US_POSIX"))
    }

    init?(plainString: String) {
        self.init(string: plainString, locale: Locale(identifier: "en_US_POSIX"))
    }
}

/// UsageBucket 的 Codable 用 Decimal 字符串。
extension UsageBucket {
    enum CodingKeys: String, CodingKey {
        case app, model, day, inputTokens, outputTokens, cacheReadTokens, cacheCreationTokens, costUSD
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.app = try c.decode(UsageApp.self, forKey: .app)
        self.model = try c.decode(String.self, forKey: .model)
        self.day = try c.decode(Date.self, forKey: .day)
        self.inputTokens = try c.decode(Int.self, forKey: .inputTokens)
        self.outputTokens = try c.decode(Int.self, forKey: .outputTokens)
        self.cacheReadTokens = try c.decode(Int.self, forKey: .cacheReadTokens)
        self.cacheCreationTokens = try c.decode(Int.self, forKey: .cacheCreationTokens)
        let costStr = try c.decode(String.self, forKey: .costUSD)
        self.costUSD = Decimal(plainString: costStr) ?? 0
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(app, forKey: .app)
        try c.encode(model, forKey: .model)
        try c.encode(day, forKey: .day)
        try c.encode(inputTokens, forKey: .inputTokens)
        try c.encode(outputTokens, forKey: .outputTokens)
        try c.encode(cacheReadTokens, forKey: .cacheReadTokens)
        try c.encode(cacheCreationTokens, forKey: .cacheCreationTokens)
        try c.encode(costUSD.asPlainString, forKey: .costUSD)
    }
}

extension UsageBucket {
    /// 有可信花费:Cursor 由官方返回;其余服务要在价格表里查得到。查不到时界面显示「未定价」。
    var isPriced: Bool {
        !app.usesLocalPricing || Pricing.hasPrice(model: model)
    }
}

enum UsageDay {
    /// 本地时区 0 点。
    static func startOfDay(for date: Date) -> Date {
        Calendar.current.startOfDay(for: date)
    }
}
