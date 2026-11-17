import Foundation

/// Cursor 官方用量记录(逐次请求),供「明细」按天 / 按模型汇总。接口未公开:
/// `DashboardService/GetFilteredUsageEvents`,与 cursor.com 用量页同源,Bearer 用 Cursor 本机登录的 access token。
///
/// - 只取时间、模型、token 数和 `totalCents`,不读请求内容。
/// - 只拉最近 `lookbackDays` 天,分页拉完才算成功;任何一页失败都整体放弃,调用方保留旧数据。
/// - 字段名同时兼容 camelCase / snake_case;数字兼容字符串(int64 在 JSON 里是字符串)。
enum CursorUsageClient {
    static let endpoint = URL(string: "https://api2.cursor.sh/aiserver.v1.DashboardService/GetFilteredUsageEvents")!
    nonisolated static let lookbackDays = 30
    nonisolated static let pageSize = 300
    nonisolated static let maxPages = 20

    nonisolated struct Result: Sendable {
        var entries: [UsageEntry]
        /// 覆盖的自然日(含没有用量的日子),用于按天替换聚合器里的 Cursor 桶。
        var days: Set<Date>
        var events: Int
    }

    nonisolated static func fetch(accessToken: String, now: Date = Date()) async -> Swift.Result<Result, QuotaError> {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        guard let start = calendar.date(byAdding: .day, value: -(lookbackDays - 1), to: today) else {
            return .failure(.decode("bad date range"))
        }
        let startMs = Int64(start.timeIntervalSince1970 * 1000)
        let endMs = Int64(now.timeIntervalSince1970 * 1000)

        var entries: [UsageEntry] = []
        var events = 0
        var page = 1
        while page <= maxPages {
            let body: [String: Any] = [
                "startDate": String(startMs),
                "endDate": String(endMs),
                "page": page,
                "pageSize": pageSize
            ]
            switch await post(body: body, accessToken: accessToken) {
            case .failure(let err):
                return .failure(err)
            case .success(let root):
                let rows = array(root, "usageEventsDisplay", "usage_events_display") ?? []
                events += rows.count
                entries.append(contentsOf: rows.compactMap { parseEvent($0) })
                let total = intValue(value(root, "totalUsageEventsCount", "total_usage_events_count"))
                let fetched = page * pageSize
                if rows.count < pageSize || (total > 0 && fetched >= total) {
                    page = maxPages + 1
                } else {
                    page += 1
                }
            }
        }

        var days: Set<Date> = []
        var day = start
        while day <= today {
            days.insert(day)
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        let inRange = entries.filter { days.contains($0.day) }
        return .success(Result(entries: inRange, days: days, events: events))
    }

    nonisolated private static func post(body: [String: Any], accessToken: String) async -> Swift.Result<[String: Any], QuotaError> {
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
        req.timeoutInterval = 20

        let data: Data, resp: URLResponse
        do { (data, resp) = try await URLSession.shared.data(for: req) }
        catch { return .failure(.transport("\(error)")) }
        guard let http = resp as? HTTPURLResponse else {
            return .failure(.transport("non-http"))
        }
        guard (200..<300).contains(http.statusCode) else {
            let msg = String(data: data, encoding: .utf8) ?? ""
            let oneLine = msg.replacingOccurrences(of: "\n", with: " ")
            let clipped = oneLine.count > 180 ? String(oneLine.prefix(180)) : oneLine
            return .failure(.http(http.statusCode, clipped))
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .failure(.decode("not json object"))
        }
        return .success(root)
    }

    /// 单条用量事件 → UsageEntry。没有时间戳的丢弃;没有 token 也没有花费的(如被拒请求)丢弃。
    nonisolated static func parseEvent(_ row: [String: Any]) -> UsageEntry? {
        let ms = doubleValue(value(row, "timestamp", "timestamp")) ?? 0
        guard ms > 0 else { return nil }
        let timestamp = Date(timeIntervalSince1970: ms / 1000)
        let usage = object(row, "tokenUsage", "token_usage") ?? [:]
        let input = intValue(value(usage, "inputTokens", "input_tokens"))
        let output = intValue(value(usage, "outputTokens", "output_tokens"))
        let cacheRead = intValue(value(usage, "cacheReadTokens", "cache_read_tokens"))
        let cacheWrite = intValue(value(usage, "cacheWriteTokens", "cache_write_tokens"))
        let cents = doubleValue(value(usage, "totalCents", "total_cents"))
            ?? dollars(value(row, "usageBasedCosts", "usage_based_costs")).map { $0 * 100 }
            ?? 0
        guard input + output + cacheRead + cacheWrite > 0 || cents > 0 else { return nil }

        let rawModel = (value(row, "model", "model") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let model = rawModel.isEmpty ? "cursor" : rawModel
        let cost = (Decimal(string: String(format: "%.4f", cents)) ?? 0) / 100
        return UsageEntry(
            app: .cursor,
            model: model,
            day: UsageDay.startOfDay(for: timestamp),
            timestamp: timestamp,
            inputTokens: input,
            outputTokens: output,
            cacheReadTokens: cacheRead,
            cacheCreationTokens: cacheWrite,
            costUSD: cost
        )
    }

    // MARK: - JSON helpers

    nonisolated private static func value(_ dict: [String: Any], _ camel: String, _ snake: String) -> Any? {
        dict[camel] ?? dict[snake]
    }

    nonisolated private static func object(_ dict: [String: Any], _ camel: String, _ snake: String) -> [String: Any]? {
        value(dict, camel, snake) as? [String: Any]
    }

    nonisolated private static func array(_ dict: [String: Any], _ camel: String, _ snake: String) -> [[String: Any]]? {
        value(dict, camel, snake) as? [[String: Any]]
    }

    nonisolated private static func doubleValue(_ any: Any?) -> Double? {
        if let n = any as? NSNumber { return n.doubleValue }
        if let s = any as? String { return Double(s) }
        return nil
    }

    nonisolated private static func intValue(_ any: Any?) -> Int {
        Int(doubleValue(any) ?? 0)
    }

    /// "$0.12" → 0.12
    nonisolated private static func dollars(_ any: Any?) -> Double? {
        guard let s = any as? String else { return doubleValue(any) }
        let cleaned = s.replacingOccurrences(of: "$", with: "").trimmingCharacters(in: .whitespaces)
        return Double(cleaned)
    }
}
