import Foundation

enum QuotaHistoryAccountKind: String, Sendable, Codable {
    case codexPrimary
    case codexImported
    case claudePrimary
    /// Cursor 账期 / 周额度(含 X Subscription 下与 Grok Bot 共用的周额度池)。
    case cursorPrimary
    /// Antigravity Gemini 组(5 小时窗口)。
    case antigravityPrimary
    /// Antigravity 独立的 Gemini 4 Argon 周额度池。
    case antigravityArgon
    /// Antigravity 3P 组(Claude / GPT-OSS 等第三方模型,5 小时窗口)。
    case antigravityThirdParty
}

/// 被记录的额度窗口类型。5H 和周额度各自独立记录(各有一条基线和一串事件);
/// 服务没有 5H 窗口时(如 2026-07 起 OpenAI 移除 Plus/Business/Pro 的 5h 限制)只有周额度。
enum QuotaHistoryWindowKind: String, Sendable, Codable {
    case fiveHour
    case weekly
}

struct QuotaHistorySample: Sendable, Equatable, Codable {
    var accountKey: String
    var app: QuotaApp
    var kind: QuotaHistoryAccountKind
    var sampledAt: Date
    var remainingPercent: Int
    var resetsAt: Date?
    /// 旧数据(仅记录 5H 的时期)没有此字段,按 5H 处理。
    var window: QuotaHistoryWindowKind?
    /// 这条基线从什么时候开始连续记录(窗口类型切换会重新开始)。
    /// 时间线在区间内没有变动时,用它决定平线从哪里画起。旧数据没有此字段。
    var trackingSince: Date? = nil

    var windowKind: QuotaHistoryWindowKind { window ?? .fiveHour }
}

struct QuotaChangeEvent: Sendable, Equatable, Codable, Identifiable {
    var id: String
    var accountKey: String
    var app: QuotaApp
    var kind: QuotaHistoryAccountKind
    var sampledAt: Date
    var beforeRemainingPercent: Int
    var afterRemainingPercent: Int
    var deltaPercent: Int
    var resetsAt: Date?
    /// 旧数据(仅记录 5H 的时期)没有此字段,按 5H 处理。
    var window: QuotaHistoryWindowKind?

    var windowKind: QuotaHistoryWindowKind { window ?? .fiveHour }
}

struct QuotaHistoryPayload: Sendable, Equatable, Codable {
    /// v2(2026-06):由「只存今天」改为按保留窗口跨天留存,供时间线按区间回看。
    static let currentVersion = 2

    var version: Int = Self.currentVersion
    var dayStart: Date = QuotaHistoryStore.todayStart()
    var lastSamples: [String: QuotaHistorySample] = [:]
    var events: [QuotaChangeEvent] = []
}

/// 逐条容错解码:读不懂的单条样本 / 事件(例如新版本写入、旧版本不认识的服务)直接跳过,
/// 不让一条记录拖垮整个文件。否则整文件解码失败会退回空历史,下次写盘就把旧历史覆盖掉。
extension QuotaHistoryPayload {
    enum CodingKeys: String, CodingKey {
        case version, dayStart, lastSamples, events
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? Self.currentVersion
        dayStart = try c.decodeIfPresent(Date.self, forKey: .dayStart) ?? QuotaHistoryStore.todayStart()
        let samples = try c.decodeIfPresent([String: LossyHistoryItem<QuotaHistorySample>].self, forKey: .lastSamples) ?? [:]
        lastSamples = samples.compactMapValues(\.value)
        let rawEvents = try c.decodeIfPresent([LossyHistoryItem<QuotaChangeEvent>].self, forKey: .events) ?? []
        events = rawEvents.compactMap(\.value)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(dayStart, forKey: .dayStart)
        try c.encode(lastSamples, forKey: .lastSamples)
        try c.encode(events, forKey: .events)
    }
}

private struct LossyHistoryItem<T: Decodable>: Decodable {
    let value: T?

    init(from decoder: Decoder) throws {
        value = try? T(from: decoder)
    }
}

enum QuotaHistoryAccountKey {
    nonisolated static func codexPrimary(accountId: String?) -> String {
        if let id = nonEmpty(accountId) {
            return "codex:primary:\(id)"
        }
        return "codex:primary"
    }

    nonisolated static func codexImported(id: String) -> String {
        "codex:imported:\(id)"
    }

    nonisolated static func claudePrimary() -> String {
        "claude:primary"
    }

    nonisolated static func cursorPrimary() -> String {
        "cursor:primary"
    }

    nonisolated static func antigravityPrimary() -> String {
        "antigravity:primary"
    }

    nonisolated static func antigravityArgon() -> String {
        "antigravity:argon"
    }

    nonisolated static func antigravityThirdParty() -> String {
        "antigravity:3p"
    }

    /// `lastSamples` 里存放基线的键。5H 沿用账号 key(兼容旧数据),周额度加 `#weekly` 后缀。
    nonisolated static func sampleSlot(_ accountKey: String, window: QuotaHistoryWindowKind) -> String {
        switch window {
        case .fiveHour: return accountKey
        case .weekly: return "\(accountKey)#weekly"
        }
    }

    nonisolated private static func nonEmpty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        return value
    }
}

enum QuotaHistoryStore {
    nonisolated private static let fileName = "quota-history.json"
    /// v1 旧文件名(只存当天)。升级时一次性迁移其内容。
    nonisolated private static let legacyFileName = "quota-history-today.json"
    nonisolated private static let bundleDirectory = "ManaBar"
    /// 跨天保留窗口(天)。超过的事件在 prune 时丢弃,避免文件无限增长。
    nonisolated static let retentionDays = 90

    nonisolated static func load(now: Date = Date()) -> QuotaHistoryPayload {
        if let payload = decodeFile(fileURL()), payload.version == QuotaHistoryPayload.currentVersion {
            return prune(payload, now: now)
        }
        // 文件在但读不了(损坏或格式不认识):先挪到一边留底,不让下次写盘把它覆盖掉。
        preserveUnreadableFile(now: now)
        // 迁移:旧版 v1 只存当天的 quota-history-today.json,搬进新存储。
        if let legacy = decodeFile(legacyFileURL()) {
            var migrated = QuotaHistoryPayload(dayStart: todayStart(now: now))
            migrated.lastSamples = legacy.lastSamples
            migrated.events = legacy.events
            return prune(migrated, now: now)
        }
        return QuotaHistoryPayload(dayStart: todayStart(now: now))
    }

    nonisolated private static func decodeFile(_ url: URL) -> QuotaHistoryPayload? {
        guard let data = try? Data(contentsOf: url),
              let payload = try? JSONDecoder().decode(QuotaHistoryPayload.self, from: data)
        else { return nil }
        return payload
    }

    /// 把读不了的历史文件改名为 `quota-history.unreadable-<时间戳>.json`,方便事后找回。
    nonisolated private static func preserveUnreadableFile(now: Date) {
        let url = fileURL()
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return }
        let stamp = Int(now.timeIntervalSince1970)
        let backup = url.deletingLastPathComponent()
            .appendingPathComponent("quota-history.unreadable-\(stamp).json", isDirectory: false)
        do {
            try fm.moveItem(at: url, to: backup)
            print("[QuotaHistory 额度历史] 无法解析,已另存 unreadable file moved to \(backup.lastPathComponent)")
        } catch {
            print("[QuotaHistory 额度历史] 另存失败 backup failed: \(error)")
        }
    }

    nonisolated static func save(_ payload: QuotaHistoryPayload) throws {
        let url = fileURL()
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(payload)
        try data.write(to: url, options: [.atomic])
    }

    nonisolated static func record(
        payload: QuotaHistoryPayload,
        accountKey: String,
        app: QuotaApp,
        kind: QuotaHistoryAccountKind,
        snapshot: QuotaSnapshot,
        sampledAt: Date
    ) -> QuotaHistoryPayload {
        var next = migrateLegacyWeeklySample(prune(payload, now: sampledAt), accountKey: accountKey)
        // 5H 和周额度各记一条基线:概览看到周额度见底时,时间轴能回答它是什么时候掉下来的。
        if let fiveHour = snapshot.fiveHour {
            next = track(next, accountKey: accountKey, app: app, kind: kind,
                         window: fiveHour, windowKind: .fiveHour, sampledAt: sampledAt)
        }
        if let weekly = snapshot.weekly {
            next = track(next, accountKey: accountKey, app: app, kind: kind,
                         window: weekly, windowKind: .weekly, sampledAt: sampledAt)
        }
        return next
    }

    /// 某个账号某个窗口的基线。旧版本在没有 5H 时把周额度基线存在账号 key 下,这里一并兼容。
    nonisolated static func sample(
        in payload: QuotaHistoryPayload,
        accountKey: String,
        window: QuotaHistoryWindowKind
    ) -> QuotaHistorySample? {
        if let sample = payload.lastSamples[QuotaHistoryAccountKey.sampleSlot(accountKey, window: window)],
           sample.windowKind == window {
            return sample
        }
        if window == .weekly, let legacy = payload.lastSamples[accountKey], legacy.windowKind == .weekly {
            return legacy
        }
        return nil
    }

    /// 旧版本(只记一个窗口)在无 5H 时把周额度基线放在账号 key 下;挪到周额度专用槽位,
    /// 让 5H 槽位只放 5H,周额度的连续记录不因升级而中断。
    nonisolated private static func migrateLegacyWeeklySample(
        _ payload: QuotaHistoryPayload,
        accountKey: String
    ) -> QuotaHistoryPayload {
        guard let legacy = payload.lastSamples[accountKey], legacy.windowKind == .weekly else { return payload }
        var next = payload
        let slot = QuotaHistoryAccountKey.sampleSlot(accountKey, window: .weekly)
        if next.lastSamples[slot] == nil {
            next.lastSamples[slot] = legacy
        }
        next.lastSamples[accountKey] = nil
        return next
    }

    nonisolated private static func track(
        _ payload: QuotaHistoryPayload,
        accountKey: String,
        app: QuotaApp,
        kind: QuotaHistoryAccountKind,
        window: QuotaWindow,
        windowKind: QuotaHistoryWindowKind,
        sampledAt: Date
    ) -> QuotaHistoryPayload {
        var next = payload
        let slot = QuotaHistoryAccountKey.sampleSlot(accountKey, window: windowKind)
        let remaining = roundedPercent(window.remainingPercent)
        let previous = next.lastSamples[slot]

        let continuing = previous?.windowKind == windowKind
        next.lastSamples[slot] = QuotaHistorySample(
            accountKey: accountKey,
            app: app,
            kind: kind,
            sampledAt: sampledAt,
            remainingPercent: remaining,
            resetsAt: window.resetsAt,
            window: windowKind,
            trackingSince: continuing ? (previous?.trackingSince ?? previous?.sampledAt) : Optional(sampledAt)
        )

        // 无基线,或槽位里是另一种窗口(旧数据):只重置基线,不把跨窗口差值当成一次变动。
        guard let previous, previous.windowKind == windowKind else {
            return next
        }
        guard previous.remainingPercent != remaining else {
            return next
        }

        let delta = remaining - previous.remainingPercent
        next.events.append(QuotaChangeEvent(
            id: eventId(slot: slot, sampledAt: sampledAt, before: previous.remainingPercent, after: remaining),
            accountKey: accountKey,
            app: app,
            kind: kind,
            sampledAt: sampledAt,
            beforeRemainingPercent: previous.remainingPercent,
            afterRemainingPercent: remaining,
            deltaPercent: delta,
            resetsAt: window.resetsAt,
            window: windowKind
        ))
        return next
    }

    nonisolated static func todayStart(now: Date = Date()) -> Date {
        Calendar.current.startOfDay(for: now)
    }

    nonisolated static func fileURL() -> URL {
        supportDirectory().appendingPathComponent(fileName, isDirectory: false)
    }

    nonisolated private static func legacyFileURL() -> URL {
        supportDirectory().appendingPathComponent(legacyFileName, isDirectory: false)
    }

    nonisolated private static func supportDirectory() -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        return support.appendingPathComponent(bundleDirectory, isDirectory: true)
    }

    /// 保留窗口起点(含):今天 0 点往前推 retentionDays-1 天。
    nonisolated static func retentionStart(now: Date = Date()) -> Date {
        let start = todayStart(now: now)
        return Calendar.current.date(byAdding: .day, value: -(retentionDays - 1), to: start) ?? start
    }

    nonisolated private static func prune(_ payload: QuotaHistoryPayload, now: Date) -> QuotaHistoryPayload {
        let cutoff = retentionStart(now: now)
        var next = payload
        next.version = QuotaHistoryPayload.currentVersion
        next.dayStart = todayStart(now: now)
        // 事件按保留窗口裁剪并保持时间升序。
        next.events = next.events
            .filter { $0.sampledAt >= cutoff }
            .sorted { $0.sampledAt < $1.sampledAt }
        // lastSamples 是跨天 delta 的 baseline,保留;仅丢弃超出窗口很久未更新的账号。
        next.lastSamples = next.lastSamples.filter { $0.value.sampledAt >= cutoff }
        return next
    }

    nonisolated private static func roundedPercent(_ value: Double) -> Int {
        max(0, min(100, Int(value.rounded())))
    }

    /// 5H 槽位就是账号 key,id 与旧版一致;周额度槽位带 `#weekly`,同一时刻两个窗口的事件不会撞 id。
    nonisolated private static func eventId(
        slot: String,
        sampledAt: Date,
        before: Int,
        after: Int
    ) -> String {
        "\(slot)|\(Int(sampledAt.timeIntervalSince1970))|\(before)|\(after)"
    }
}
