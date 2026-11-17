import Foundation
import Observation

/// 按 (day, app, model) 聚合的内存表。
///
/// 标记为 `@Observable`：`snapshot()` / `todayCost(...)` / `totals(...)` 在 SwiftUI
/// body 内访问 `buckets` 时会自动登记依赖，扫描完成后 `ingest` 写回 `buckets`
/// 触发的变更会驱动所有读这个聚合器的视图自动刷新。视图侧无需任何额外订阅。
@MainActor
@Observable
final class UsageAggregator {
    private var buckets: [BucketKey: UsageBucket] = [:]

    struct BucketKey: Hashable {
        let day: Date
        let app: UsageApp
        let model: String
    }

    func load(from snapshot: [UsageBucket]) {
        buckets.removeAll(keepingCapacity: true)
        for b in snapshot {
            let key = BucketKey(day: b.day, app: b.app, model: b.model)
            buckets[key] = b
        }
    }

    func ingest(_ entries: [UsageEntry]) {
        for e in entries {
            let key = BucketKey(day: e.day, app: e.app, model: e.model)
            if var b = buckets[key] {
                b.inputTokens += e.inputTokens
                b.outputTokens += e.outputTokens
                b.cacheReadTokens += e.cacheReadTokens
                b.cacheCreationTokens += e.cacheCreationTokens
                b.costUSD += e.costUSD
                buckets[key] = b
            } else {
                buckets[key] = UsageBucket(
                    app: e.app,
                    model: e.model,
                    day: e.day,
                    inputTokens: e.inputTokens,
                    outputTokens: e.outputTokens,
                    cacheReadTokens: e.cacheReadTokens,
                    cacheCreationTokens: e.cacheCreationTokens,
                    costUSD: e.costUSD
                )
            }
        }
    }

    /// 整批替换某个服务在给定日期上的桶(Cursor 接口拉回、Antigravity 全量重扫用)。
    /// 只动 `days` 里的日期,更早的历史保留。
    func replace(app: UsageApp, days: Set<Date>, with entries: [UsageEntry]) {
        buckets = buckets.filter { !($0.key.app == app && days.contains($0.key.day)) }
        ingest(entries)
    }

    /// 某服务的全部桶,价格表重算时用来保住不靠价格表的数据(Cursor)。
    func snapshot(app: UsageApp) -> [UsageBucket] {
        buckets.values.filter { $0.app == app }
    }

    func snapshot() -> [UsageBucket] {
        Array(buckets.values)
    }

    func todayCost(for app: UsageApp, now: Date = Date()) -> Decimal {
        let today = UsageDay.startOfDay(for: now)
        var sum: Decimal = 0
        for b in buckets.values where b.app == app && b.day == today {
            sum += b.costUSD
        }
        return sum
    }

    /// 给 M6 复用：按时间范围 / 应用聚合。
    func totals(app: UsageApp, from: Date, to: Date) -> UsageTotals {
        var totals = UsageTotals.zero
        for b in buckets.values where b.app == app && b.day >= from && b.day < to {
            totals.add(b)
        }
        return totals
    }
}
