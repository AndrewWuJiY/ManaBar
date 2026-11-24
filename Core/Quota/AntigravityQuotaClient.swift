import Darwin
import Foundation

/// Antigravity 模型额度。数据来自 Gemini 桌面版在本机拉起的 Antigravity hub(`agy --hub`):
/// hub 启动时把端口和 CSRF token 写进 `~/.gemini/antigravity/daemon/hub_<port>.json`,
/// ManaBar 读这个文件,再调本机 `LanguageServerService/GetUserStatus`(只读)。
///
/// - 不读 Google OAuth token、不碰钥匙串,也不访问外网。
/// - hub 只在 Gemini 桌面版的 Antigravity 模式打开时运行(点「退出 Antigravity」会结束它)。
///   hub 不在时返回 `.localServiceUnavailable`,由调用方保留上一份快照。
/// - 接口未公开,字段缺失时给出明确错误,不把空响应当成 0%。
///
/// 额度按模型分组(Gemini 组、3P 组),每组同时有 5 小时和周两个窗口。
/// - `GetUserStatus` 只带每个模型的 5 小时窗口(remainingFraction + resetTime),还有邮箱和套餐。
/// - `RetrieveUserQuotaSummary` 带完整的「组 → 额度桶」,每个桶有窗口、剩余比例和重置时间,
///   与 Antigravity CLI `/quota` 看到的一致。拉到了就用它覆盖 5 小时并补上周额度;拉不到只显示 5 小时。
/// Gemini 组:`fiveHour` / `weekly`;3P 组(Claude / GPT-OSS 等):`otherModels` / `otherModelsWeekly`。
/// Google 自有模型(Gemini 4 Neon / Carbon / Argon / Hydrogen、Gemini 3.8 Flash 及底层为 `gemini-pro-orchestrator-*` 的 Orchestrator)归入 Gemini 组。
/// 订阅不包含的模型带 `disabled: true` + 空 quotaInfo,直接跳过。
enum AntigravityQuotaClient {
    struct FetchResult: Sendable {
        var snapshot: QuotaSnapshot
        var account: AntigravityAccount
    }

    nonisolated static let rpcPath = "exa.language_server_pb.LanguageServerService/GetUserStatus"
    nonisolated static let summaryPath = "exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary"
    nonisolated static let windowSeconds = 5 * 3600
    nonisolated static let weeklyWindowSeconds = 7 * 86400
    nonisolated static let requestMetadata = #"{"ideName":"antigravity","extensionName":"antigravity","locale":"en"}"#

    nonisolated static func fetch() async -> Result<FetchResult, QuotaError> {
        guard let hub = AntigravityHub.discover() else {
            return .failure(.localServiceUnavailable)
        }
        guard let url = URL(string: "http://127.0.0.1:\(hub.httpPort)/\(rpcPath)") else {
            return .failure(.localServiceUnavailable)
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 8
        req.httpBody = Data(#"{"metadata":{"ideName":"antigravity","extensionName":"antigravity","locale":"en"}}"#.utf8)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
        req.setValue(hub.csrfToken, forHTTPHeaderField: "X-Codeium-Csrf-Token")

        let data: Data, resp: URLResponse
        do { (data, resp) = try await URLSession.shared.data(for: req) }
        catch {
            // 发现文件还在但端口已不监听(hub 刚退出、pid 被复用):按本地服务不可用处理。
            let unreachable: [URLError.Code] = [.cannotConnectToHost, .networkConnectionLost, .timedOut]
            if let urlError = error as? URLError, unreachable.contains(urlError.code) {
                return .failure(.localServiceUnavailable)
            }
            return .failure(.transport("\(error)"))
        }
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
        let parsed = parse(root: root)
        guard case .success(var result) = parsed else { return parsed }
        // 周额度:另一个接口。失败只记日志,保留 GetUserStatus 的数据。
        switch await fetchSummary(hub: hub) {
        case .success(let summaryRoot):
            if let summary = parseSummary(root: summaryRoot, argonResetsAt: result.snapshot.argonWeekly?.resetsAt) {
                result.snapshot = apply(summary, to: result.snapshot)
            } else {
                print("[Antigravity 额度] 周额度解析不到 quota summary unparsed, keys=\(summaryRoot.keys.sorted())")
            }
        case .failure(let err):
            print("[Antigravity 额度] 周额度拉取失败 quota summary failed: \(err.description)")
        }
        return .success(result)
    }

    nonisolated private static func fetchSummary(hub: AntigravityHub) async -> Result<[String: Any], QuotaError> {
        guard let url = URL(string: "http://127.0.0.1:\(hub.httpPort)/\(summaryPath)") else {
            return .failure(.localServiceUnavailable)
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 10
        req.httpBody = Data(#"{"metadata":\#(requestMetadata),"forceRefresh":false}"#.utf8)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
        req.setValue(hub.csrfToken, forHTTPHeaderField: "X-Codeium-Csrf-Token")
        let data: Data, resp: URLResponse
        do { (data, resp) = try await URLSession.shared.data(for: req) }
        catch { return .failure(.transport("\(error)")) }
        guard let http = resp as? HTTPURLResponse else { return .failure(.transport("non-http")) }
        guard (200..<300).contains(http.statusCode) else {
            let msg = String(data: data, encoding: .utf8) ?? ""
            let oneLine = msg.replacingOccurrences(of: "\n", with: " ")
            return .failure(.http(http.statusCode, oneLine.count > 180 ? String(oneLine.prefix(180)) : oneLine))
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .failure(.decode("not json object"))
        }
        return .success(root)
    }

    // MARK: - Quota summary(5 小时 + 周)

    nonisolated struct GroupWindows: Sendable, Equatable {
        var fiveHour: QuotaWindow?
        var weekly: QuotaWindow?
    }

    nonisolated struct Summary: Sendable, Equatable {
        var gemini = GroupWindows()
        var argon = GroupWindows()
        var thirdParty = GroupWindows()
        /// 服务端在 Gemini 组说明中已显式列出 Argon,表明 Argon 与其他 Gemini 1P 模型共用同一池。
        var argonMergedIntoGemini = false
    }

    /// 响应形如 `{response: {groups: [{displayName, buckets: [{bucketId, displayName, window,
    /// remainingFraction, resetTime, disabled}]}]}}`。外层包装和字段名都按宽松方式找。
    /// `argonResetsAt`:从 `GetUserStatus` 拆出的 Argon 周重置时间,当 summary 里 Argon 桶名称不含 "argon" 时按重置时刻兜底区分。
    nonisolated static func parseSummary(
        root: [String: Any],
        now: Date = Date(),
        argonResetsAt: Date? = nil
    ) -> Summary? {
        guard let groups = findGroups(root), !groups.isEmpty else { return nil }
        var summary = Summary()
        var found = false
        var unnamedGeminiWeekly: [QuotaWindow] = []
        for group in groups {
            let groupTitle = [group["displayName"], group["display_name"]]
                .compactMap { $0 as? String }
                .joined(separator: " ")
                .lowercased()
            let groupDesc = (group["description"] as? String)?.lowercased() ?? ""
            // 仅按组标题识别独立 Argon 池;组 description 会列出组内全部成员(如 Gemini Models 包含 Argon),
            // 不能拿 description 匹配 Argon,否则会把整个 Gemini 组误划给 Argon。
            let groupIsArgon = isArgonGroup(groupTitle)
            let groupIsGemini = !groupIsArgon && (isFirstPartyGroup(groupTitle) || isFirstPartyGroup(groupDesc))
            if groupIsGemini && isArgonGroup(groupDesc) {
                summary.argonMergedIntoGemini = true
            }
            let buckets = (group["buckets"] as? [[String: Any]]) ?? []
            for bucket in buckets {
                if (bucket["disabled"] as? Bool) == true { continue }
                guard let (kind, window) = summaryWindow(bucket, now: now) else { continue }
                found = true
                let bucketKey = [bucket["displayName"], bucket["display_name"], bucket["bucketId"], bucket["bucket_id"]]
                    .compactMap { $0 as? String }
                    .joined(separator: " ")
                    .lowercased()
                if groupIsArgon || isArgonGroup(bucketKey) {
                    switch kind {
                    case .fiveHour: summary.argon.fiveHour = tighter(summary.argon.fiveHour, window)
                    case .weekly: summary.argon.weekly = tighter(summary.argon.weekly, window)
                    }
                    continue
                }
                let isGemini = groupIsGemini || isFirstPartyGroup(bucketKey)
                if isGemini && kind == .weekly {
                    unnamedGeminiWeekly.append(window)
                    continue
                }
                var target = isGemini ? summary.gemini : summary.thirdParty
                switch kind {
                case .fiveHour: target.fiveHour = tighter(target.fiveHour, window)
                case .weekly: target.weekly = tighter(target.weekly, window)
                }
                if isGemini { summary.gemini = target } else { summary.thirdParty = target }
            }
        }
        // 未按名称标出 "argon" 的 Gemini 周桶:若出现多个 Gemini 周桶且已知 Argon 的重置时刻(±90s),
        // 把匹配 Argon 重置时刻的那个归入 Argon 池,避免 Argon 周额度覆盖常规 Gemini 周额度;
        // 若只有一个未命名周桶则保留给常规 Gemini(Argon 自身已从 GetUserStatus 拿到周额度)。
        let canSplitByReset = unnamedGeminiWeekly.count > 1
        for window in unnamedGeminiWeekly {
            let matchesArgonReset: Bool = {
                guard canSplitByReset,
                      summary.argon.weekly == nil,
                      let targetReset = argonResetsAt,
                      let reset = window.resetsAt
                else { return false }
                return abs(reset.timeIntervalSince(targetReset)) <= 90
            }()
            if matchesArgonReset {
                summary.argon.weekly = tighter(summary.argon.weekly, window)
            } else {
                summary.gemini.weekly = tighter(summary.gemini.weekly, window)
            }
        }
        return found ? summary : nil
    }

    nonisolated private static func findGroups(_ root: [String: Any]) -> [[String: Any]]? {
        if let groups = root["groups"] as? [[String: Any]] { return groups }
        for key in ["response", "quotaSummary", "quota_summary", "summary"] {
            if let inner = root[key] as? [String: Any], let groups = findGroups(inner) { return groups }
        }
        return nil
    }

    nonisolated private enum WindowKind { case fiveHour, weekly }

    nonisolated private static func summaryWindow(_ bucket: [String: Any], now: Date) -> (WindowKind, QuotaWindow)? {
        let resetsAt = date(bucket["resetTime"] ?? bucket["reset_time"])
        let rawFraction = doubleValue(bucket["remainingFraction"] ?? bucket["remaining_fraction"])
        guard resetsAt != nil || rawFraction != nil else { return nil }
        // proto3 省略零值:有重置时间没有剩余比例 = 已用完。
        let fraction = rawFraction ?? 0

        let text = ["window", "displayName", "display_name", "bucketId", "bucket_id", "refreshWindowLabel"]
            .compactMap { bucket[$0] as? String }
            .joined(separator: " ")
            .lowercased()
        let kind: WindowKind
        if let seconds = durationSeconds(bucket["window"]) {
            kind = seconds >= 86400 ? .weekly : .fiveHour
        } else if text.contains("week") || text.contains("7d") || text.contains("7 d") || text.contains("168") {
            kind = .weekly
        } else if text.contains("5h") || text.contains("5 h") || text.contains("five") || text.contains("hour") {
            kind = .fiveHour
        } else if let resetsAt {
            kind = resetsAt.timeIntervalSince(now) > 6 * 3600 ? .weekly : .fiveHour
        } else {
            return nil
        }
        let window = QuotaWindow(
            usedPercent: clamp((1 - fraction) * 100),
            resetsAt: resetsAt,
            windowSeconds: kind == .weekly ? weeklyWindowSeconds : windowSeconds
        )
        return (kind, window)
    }

    /// protobuf Duration 的 JSON 形式 "18000s",或 `{seconds: 18000}`。
    nonisolated private static func durationSeconds(_ value: Any?) -> Double? {
        if let s = value as? String, s.hasSuffix("s"), let n = Double(s.dropLast()) { return n }
        if let obj = value as? [String: Any] { return doubleValue(obj["seconds"]) }
        return nil
    }

    nonisolated private static func tighter(_ a: QuotaWindow?, _ b: QuotaWindow) -> QuotaWindow {
        guard let a else { return b }
        return a.usedPercent >= b.usedPercent ? a : b
    }

    nonisolated static func apply(_ summary: Summary, to snapshot: QuotaSnapshot) -> QuotaSnapshot {
        var next = snapshot
        if let w = summary.gemini.fiveHour { next.fiveHour = w }
        if let w = summary.gemini.weekly { next.weekly = w }
        if let w = summary.argon.weekly ?? summary.argon.fiveHour {
            next.argonWeekly = w
        } else if summary.argonMergedIntoGemini {
            next.argonWeekly = nil
        } else if let argonReset = next.argonWeekly?.resetsAt,
                  let geminiWeeklyReset = summary.gemini.weekly?.resetsAt,
                  abs(argonReset.timeIntervalSince(geminiWeeklyReset)) <= 90 {
            next.argonWeekly = nil
        }
        if let w = summary.thirdParty.fiveHour { next.otherModels = w }
        if let w = summary.thirdParty.weekly { next.otherModelsWeekly = w }
        return next
    }

    nonisolated static func parse(root: [String: Any], now: Date = Date()) -> Result<FetchResult, QuotaError> {
        guard let status = root["userStatus"] as? [String: Any] else {
            return .failure(.unsupported("Antigravity 没有返回账号状态,确认已在 Gemini 桌面版登录"))
        }

        let configs = ((status["cascadeModelConfigData"] as? [String: Any])?["clientModelConfigs"] as? [[String: Any]]) ?? []
        var geminiFiveHour: [QuotaWindow] = []
        var geminiWeekly: [QuotaWindow] = []
        var argonWeeklyCandidates: [QuotaWindow] = []
        var othersFiveHour: [QuotaWindow] = []
        var othersWeekly: [QuotaWindow] = []
        var otherFamilies: [String] = []
        for config in configs {
            // 订阅不包含的模型带 `disabled: true` 和空的 `quotaInfo: {}`,
            // 不能当成「已用完」,否则会把 Gemini 组拉成 0%。
            if (config["disabled"] as? Bool) == true { continue }
            guard let quota = config["quotaInfo"] as? [String: Any] else { continue }
            let resetsAt = date(quota["resetTime"])
            let rawFraction = doubleValue(quota["remainingFraction"])
            guard resetsAt != nil || rawFraction != nil else { continue }
            let label = (config["label"] as? String) ?? ""
            // proto3 JSON 会省略零值:有 resetTime 但没有 remainingFraction 表示已用完。
            let fraction = rawFraction ?? 0
            // GetUserStatus 只返回单个最紧窗口:按距重置 > 6h 区分 5 小时与 7 天周窗口。
            let isWeekly = resetsAt.map { $0.timeIntervalSince(now) > 6 * 3600 } ?? false
            let window = QuotaWindow(
                usedPercent: clamp((1 - fraction) * 100),
                resetsAt: resetsAt,
                windowSeconds: isWeekly ? weeklyWindowSeconds : windowSeconds
            )
            if isArgonGroup(label) {
                if isWeekly {
                    // 仅周窗口进入独立 Argon 池候选,后面再核对是否与常规 Gemini 共用同一周桶。
                    argonWeeklyCandidates.append(window)
                } else {
                    // 返回 5 小时窗口说明 Argon 已并入 Gemini 常规共享池,直接归 Gemini 组。
                    geminiFiveHour.append(window)
                }
            } else if isFirstPartyGroup(label) {
                if isWeekly {
                    geminiWeekly.append(window)
                } else {
                    geminiFiveHour.append(window)
                }
            } else {
                if isWeekly {
                    othersWeekly.append(window)
                } else {
                    othersFiveHour.append(window)
                }
                if let family = modelFamily(label), !otherFamilies.contains(family) {
                    otherFamilies.append(family)
                }
            }
        }

        // 若 Argon 周窗口与常规 Gemini 周窗口重置时刻一致(±90s),说明二者共用同一周桶而非独立池。
        var argonWeekly: [QuotaWindow] = []
        for window in argonWeeklyCandidates {
            let sharedWithGemini: Bool = {
                guard let reset = window.resetsAt else { return false }
                return geminiWeekly.contains { other in
                    guard let otherReset = other.resetsAt else { return false }
                    return abs(reset.timeIntervalSince(otherReset)) <= 90
                }
            }()
            if sharedWithGemini {
                geminiWeekly.append(window)
            } else {
                argonWeekly.append(window)
            }
        }

        guard !geminiFiveHour.isEmpty || !geminiWeekly.isEmpty
            || !argonWeekly.isEmpty
            || !othersFiveHour.isEmpty || !othersWeekly.isEmpty
        else {
            return .failure(.unsupported("Antigravity 没有返回模型额度"))
        }

        let tier = status["userTier"] as? [String: Any]
        let planInfo = (status["planStatus"] as? [String: Any])?["planInfo"] as? [String: Any]
        let planName = nonEmpty(tier?["name"] as? String) ?? nonEmpty(planInfo?["planName"] as? String)
        let account = AntigravityAccount(
            email: nonEmpty(status["email"] as? String),
            planName: planName
        )
        let snapshot = QuotaSnapshot(
            app: .antigravity,
            fiveHour: tightest(geminiFiveHour) ?? tightest(geminiWeekly),
            weekly: tightest(geminiWeekly),
            weeklyOpus: nil,
            weeklySonnet: nil,
            planType: planName,
            fetchedAt: now,
            otherModels: tightest(othersFiveHour) ?? tightest(othersWeekly),
            otherModelsLabel: otherFamilies.isEmpty ? nil : otherFamilies.joined(separator: " · "),
            otherModelsWeekly: tightest(othersWeekly),
            argonWeekly: tightest(argonWeekly)
        )
        return .success(FetchResult(snapshot: snapshot, account: account))
    }

    /// 独立的 Gemini 4 Argon 池(含 `Gemini 4 Argon` 及 `Orchestrator (Argon)`),服务端只扣 7 天周额度。
    nonisolated static func isArgonGroup(_ text: String) -> Bool {
        text.lowercased().contains("argon")
    }

    /// Google 1P 模型组:Gemini 系列以及底层为 `gemini-pro-orchestrator-*` 的 Orchestrator。
    /// 归入 Gemini 组,避免 Orchestrator 混入 3P 把 `Claude · GPT-OSS` 备注挤截断。
    nonisolated static func isFirstPartyGroup(_ text: String) -> Bool {
        let lower = text.lowercased()
        return lower.contains("gemini")
            || lower.contains("orchestrator")
            || lower.contains("argon")
            || lower.contains("neon")
            || lower.contains("hydrogen")
            || lower.contains("carbon")
    }

    /// 清理旧缓存快照里可能残留的 1P 模型名(如 `"Orchestrator · Claude · GPT-OSS"` → `"Claude · GPT-OSS"`)。
    nonisolated static func cleanThirdPartyLabel(_ label: String?) -> String? {
        guard let label, !label.isEmpty else { return nil }
        let kept = label
            .components(separatedBy: " · ")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !isFirstPartyGroup($0) }
        return kept.isEmpty ? nil : kept.joined(separator: " · ")
    }

    /// "Claude Sonnet 4.6 (Thinking)" → "Claude","GPT-OSS 120B (Medium)" → "GPT-OSS"。
    nonisolated static func modelFamily(_ label: String) -> String? {
        let first = label.split(separator: " ").first.map(String.init) ?? ""
        return first.isEmpty ? nil : first
    }

    /// 同组模型通常共用一份额度;若不一致,取剩余最少的那个,避免高估。
    nonisolated private static func tightest(_ windows: [QuotaWindow]) -> QuotaWindow? {
        windows.max { $0.usedPercent < $1.usedPercent }
    }

    nonisolated private static func doubleValue(_ value: Any?) -> Double? {
        if let n = value as? NSNumber { return n.doubleValue }
        if let s = value as? String { return Double(s) }
        return nil
    }

    nonisolated private static func date(_ value: Any?) -> Date? {
        guard let raw = value as? String, !raw.isEmpty else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = formatter.date(from: raw) { return d }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: raw)
    }

    nonisolated private static func clamp(_ value: Double) -> Double {
        max(0, min(100, value))
    }

    nonisolated private static func nonEmpty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        return value
    }
}

/// Gemini 桌面版拉起的 Antigravity hub 的发现文件。
/// 形如 `{"pid":17954,"httpsPort":63204,"httpPort":63199,"lsVersion":"2.29.0","csrfToken":"…"}`。
/// csrfToken 仅内存使用,不打印、不持久化。
struct AntigravityHub: Sendable {
    var pid: Int32
    var httpPort: Int
    var csrfToken: String

    nonisolated static func daemonDirectory() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/antigravity/daemon", isDirectory: true)
    }

    /// 本机是否有正在运行的 hub。设置页 / 引导页据此显示「已连接」。
    nonisolated static func isRunning() -> Bool {
        discover() != nil
    }

    /// 取进程仍存活、修改时间最新的那份发现文件。旧 hub 退出后文件可能残留,按 pid 过滤。
    nonisolated static func discover() -> AntigravityHub? {
        let fm = FileManager.default
        let dir = daemonDirectory()
        guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return nil }
        var candidates: [(hub: AntigravityHub, modified: Date)] = []
        for name in names where name.hasPrefix("hub_") && name.hasSuffix(".json") {
            let url = dir.appendingPathComponent(name, isDirectory: false)
            guard let data = try? Data(contentsOf: url),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let pid = (obj["pid"] as? NSNumber)?.int32Value,
                  let port = (obj["httpPort"] as? NSNumber)?.intValue,
                  let token = obj["csrfToken"] as? String, !token.isEmpty,
                  port > 0, isAlive(pid: pid)
            else { continue }
            let modified = (try? fm.attributesOfItem(atPath: url.path)[.modificationDate] as? Date) ?? .distantPast
            candidates.append((AntigravityHub(pid: pid, httpPort: port, csrfToken: token), modified))
        }
        return candidates.max { $0.modified < $1.modified }?.hub
    }

    nonisolated private static func isAlive(pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        if kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }
}
