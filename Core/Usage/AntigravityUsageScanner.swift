import Foundation
import SQLite3

/// Antigravity 本地对话用量。全部是本机文件,不联网、不读对话内容。
///
/// 两个数据目录结构相同,都扫:Gemini 桌面版里的 Antigravity 用 `~/.gemini/antigravity`,
/// Antigravity CLI(`agy`)用 `~/.gemini/antigravity-cli`。每个对话有两份数据,按顺序一一对应:
/// - `brain/<id>/.system_generated/logs/transcript_full.jsonl`
///   每次模型生成是一行 `type == "PLANNER_RESPONSE"`,带 `created_at`、`input_tokens`、
///   `cache_read_tokens`、`output_tokens`,较新的版本还带 `model`(如 `gemini-3.8-flash-high`)。
///   只取这几个字段。
/// - `conversations/<id>.db`(SQLite)的 `gen_metadata` 表,
///   每行一次生成,protobuf 里有模型 ID(字段 1.19)和同样的 token 数
///   (字段 1.4:2 = 输入,5 = 缓存读,3 = 输出)。Antigravity 运行时可能锁着这个库,读不到很常见。
///
/// 模型优先取 transcript 行自带的 `model`;没有时再用 gen_metadata 按 (输入, 缓存读, 输出) 三元组配对;
/// 还配不上就沿用该对话上一个已知模型,再不行记为 `antigravity`。
/// 模型名去掉推理档位后缀(`-high`、`-n`、`-thinking` 等)再查价,和官方 API 模型名对齐。
/// 文件很小,每次全量重扫,结果按天替换聚合器里的 Antigravity 桶。
nonisolated enum AntigravityUsageScanner {
    nonisolated struct Result: Sendable {
        var entries: [UsageEntry]
        var conversations: Int
        var generations: Int
    }

    nonisolated static let fallbackModel = "antigravity"

    /// Gemini 桌面版 Antigravity 与 Antigravity CLI 各一个目录。
    nonisolated static func rootURLs() -> [URL] {
        let gemini = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini", isDirectory: true)
        return [
            gemini.appendingPathComponent("antigravity", isDirectory: true),
            gemini.appendingPathComponent("antigravity-cli", isDirectory: true)
        ]
    }

    nonisolated static func scan() -> Result {
        var total = Result(entries: [], conversations: 0, generations: 0)
        for root in rootURLs() {
            let part = scan(root: root)
            total.entries.append(contentsOf: part.entries)
            total.conversations += part.conversations
        }
        total.generations = total.entries.count
        return total
    }

    nonisolated static func scan(root: URL) -> Result {
        let fm = FileManager.default
        let brain = root.appendingPathComponent("brain", isDirectory: true)
        guard let ids = try? fm.contentsOfDirectory(atPath: brain.path) else {
            return Result(entries: [], conversations: 0, generations: 0)
        }

        var entries: [UsageEntry] = []
        var conversations = 0
        for id in ids.sorted() {
            let transcript = brain
                .appendingPathComponent(id, isDirectory: true)
                .appendingPathComponent(".system_generated/logs/transcript_full.jsonl", isDirectory: false)
            guard fm.fileExists(atPath: transcript.path) else { continue }
            let steps = readPlannerSteps(transcript)
            guard !steps.isEmpty else { continue }
            conversations += 1

            let db = root
                .appendingPathComponent("conversations", isDirectory: true)
                .appendingPathComponent("\(id).db", isDirectory: false)
            let generations = readGenerations(db)
            entries.append(contentsOf: merge(steps: steps, generations: generations))
        }
        return Result(entries: entries, conversations: conversations, generations: entries.count)
    }

    // MARK: - Pairing

    nonisolated struct TokenTriple: Hashable, Sendable {
        var input: Int
        var cacheRead: Int
        var output: Int
    }

    nonisolated struct Step: Sendable {
        var timestamp: Date
        var tokens: TokenTriple
        var cacheWrite: Int = 0
        /// transcript 行自带的模型名;旧版本没有。
        var model: String? = nil
        /// 同对话里通过 `<USER_SETTINGS_CHANGE>` 记录的当前选中模型名(兜底用)。
        var selectedModel: String? = nil
    }

    nonisolated struct Generation: Sendable {
        var model: String
        var tokens: TokenTriple
        var cacheWrite: Int = 0
    }

    nonisolated static func merge(steps: [Step], generations: [Generation]) -> [UsageEntry] {
        var modelsByTokens: [TokenTriple: [String]] = [:]
        for gen in generations where !gen.model.isEmpty && gen.model != fallbackModel {
            modelsByTokens[gen.tokens, default: []].append(gen.model)
        }
        let conversationKnownModel = steps.compactMap(\.model).first
            ?? steps.compactMap(\.selectedModel).first
            ?? generations.first(where: { !$0.model.isEmpty && $0.model != fallbackModel })?.model
        var lastModel: String?
        var entries: [UsageEntry] = []
        for step in steps {
            var model = lastModel ?? conversationKnownModel ?? fallbackModel
            if var queue = modelsByTokens[step.tokens], !queue.isEmpty {
                model = queue.removeFirst()
                modelsByTokens[step.tokens] = queue
            }
            if let selected = step.selectedModel, model == fallbackModel {
                model = selected
            }
            if let own = step.model {
                model = own
            }
            if model != fallbackModel {
                lastModel = model
            }
            let normalized = pricingModel(model)
            let t = step.tokens
            let cw = step.cacheWrite
            entries.append(UsageEntry(
                app: .antigravity,
                model: normalized,
                day: UsageDay.startOfDay(for: step.timestamp),
                timestamp: step.timestamp,
                inputTokens: t.input,
                outputTokens: t.output,
                cacheReadTokens: t.cacheRead,
                cacheCreationTokens: cw,
                costUSD: Pricing.cost(
                    model: normalized,
                    input: t.input,
                    output: t.output,
                    cacheRead: t.cacheRead,
                    cacheCreation: cw
                )
            ))
        }
        return entries
    }

    // MARK: - transcript_full.jsonl

    nonisolated static func readPlannerSteps(_ url: URL) -> [Step] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        let isoFraction = ISO8601DateFormatter()
        isoFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        var steps: [Step] = []
        var activeSelectedModel: String?
        for line in data.split(separator: UInt8(ascii: "\n")) where !line.isEmpty {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
            if let content = obj["content"] as? String,
               let switched = parseSelectedModel(from: content) {
                activeSelectedModel = switched
            }
            guard (obj["type"] as? String) == "PLANNER_RESPONSE",
                  let created = obj["created_at"] as? String,
                  let date = iso.date(from: created) ?? isoFraction.date(from: created)
            else { continue }
            let tokens = TokenTriple(
                input: intValue(obj["input_tokens"]),
                cacheRead: intValue(obj["cache_read_tokens"]),
                output: intValue(obj["output_tokens"])
            )
            let cacheWrite = intValue(obj["cache_write_tokens"] ?? obj["cache_creation_tokens"])
            guard tokens.input + tokens.cacheRead + cacheWrite + tokens.output > 0 else { continue }
            let model = (obj["model"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            steps.append(Step(
                timestamp: date,
                tokens: tokens,
                cacheWrite: cacheWrite,
                model: (model?.isEmpty ?? true) ? nil : model,
                selectedModel: activeSelectedModel
            ))
        }
        return steps
    }

    /// 从 `<USER_SETTINGS_CHANGE>` 中提取用户切换到的模型名,如:
    /// `The user changed setting \`Model Selection\` from None to Gemini 4 Argon (High).` → `Gemini 4 Argon (High)`。
    nonisolated static func parseSelectedModel(from content: String) -> String? {
        guard content.contains("Model Selection") else { return nil }
        let pattern = #"Model Selection`?\s+from\s+.+?\s+to\s+([^\.\n<]+)"#
        guard let range = content.range(of: pattern, options: .regularExpression) else { return nil }
        let matched = String(content[range])
        guard let toRange = matched.range(of: #"\s+to\s+"#, options: .regularExpression) else { return nil }
        let raw = matched[toRange.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, raw.lowercased() != "none" else { return nil }
        return raw
    }

    /// `gemini-3.8-flash-high` → `gemini-3.8-flash`,`claude-opus-5-5-max` → `claude-opus-5-5`,
    /// `Gemini 4 Argon (High)` → `gemini-4-argon`,`gemini-pro-orchestrator-neon` → `orchestrator`。
    /// Antigravity 在模型名后面挂推理档位或渠道后缀,官方价格表里没有这些变体。
    nonisolated static func pricingModel(_ raw: String) -> String {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // 去掉显示名末尾括号里的档位/变体说明,如 " (High)"、" (Medium)"、" (Thinking)"、" (Argon)"
        while let paren = cleaned.range(of: #"\s*\([^)]*\)$"#, options: .regularExpression) {
            cleaned.removeSubrange(paren)
        }
        cleaned = cleaned.replacingOccurrences(of: " ", with: "-")
        var m = Pricing.normalize(model: cleaned)
        if m.contains("orchestrator") {
            return "orchestrator"
        }
        // Claude 显示名里的版本号小数点转连字符:claude-opus-5.5 → claude-opus-5-5
        if m.hasPrefix("claude-") {
            m = m.replacingOccurrences(of: ".", with: "-")
        }
        let suffixes = [
            "-thinking", "-extra-low", "-xhigh", "-high", "-medium", "-low",
            "-minimal", "-max", "-none", "-n", "-maas", "-preview"
        ]
        var changed = true
        while changed {
            changed = false
            for suffix in suffixes where m.hasSuffix(suffix) && m.count > suffix.count {
                m.removeLast(suffix.count)
                changed = true
            }
        }
        return m
    }

    nonisolated private static func intValue(_ any: Any?) -> Int {
        if let n = any as? NSNumber { return n.intValue }
        if let s = any as? String { return Int(s) ?? 0 }
        return 0
    }

    // MARK: - conversations/<id>.db

    /// 只读打开,读 `gen_metadata` 的 protobuf。打不开(被占用、结构变化)时返回空,模型回退。
    nonisolated static func readGenerations(_ url: URL) -> [Generation] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(url.path, &db, flags, nil) == SQLITE_OK, let db else {
            sqlite3_close(db)
            return []
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 200)

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT data FROM gen_metadata ORDER BY idx", -1, &stmt, nil) == SQLITE_OK,
              let stmt
        else { return [] }
        defer { sqlite3_finalize(stmt) }

        var generations: [Generation] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let count = Int(sqlite3_column_bytes(stmt, 0))
            guard count > 0, let raw = sqlite3_column_blob(stmt, 0) else { continue }
            let blob = Data(bytes: raw, count: count)
            if let gen = parseGeneration(blob) {
                generations.append(gen)
            }
        }
        return generations
    }

    /// gen_metadata.data → 字段 1(生成元数据)→ 19 模型 ID、4 用量(2 输入 / 4 缓存写 / 5 缓存读 / 3 输出)。
    nonisolated static func parseGeneration(_ blob: Data) -> Generation? {
        let bytes = [UInt8](blob)
        guard let meta = ProtoReader.fields(bytes)[1]?.first?.bytes else { return nil }
        let metaFields = ProtoReader.fields(meta)
        let model = metaFields[19]?.first?.bytes.flatMap { String(bytes: $0, encoding: .utf8) }
        guard let usage = metaFields[4]?.first?.bytes else { return nil }
        let u = ProtoReader.fields(usage)
        let tokens = TokenTriple(
            input: Int(u[2]?.first?.varint ?? 0),
            cacheRead: Int(u[5]?.first?.varint ?? 0),
            output: Int(u[3]?.first?.varint ?? 0)
        )
        let cacheWrite = Int(u[4]?.first?.varint ?? 0)
        let trimmed = model?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return Generation(model: trimmed.isEmpty ? fallbackModel : trimmed, tokens: tokens, cacheWrite: cacheWrite)
    }
}

/// 最小 protobuf 读取器:只解一层字段,按字段号分组。不认识的 wire type 直接停止。
nonisolated enum ProtoReader {
    nonisolated struct Value: Sendable {
        var varint: UInt64?
        var bytes: [UInt8]?
    }

    nonisolated static func fields(_ data: [UInt8]) -> [Int: [Value]] {
        var result: [Int: [Value]] = [:]
        var i = 0
        while i < data.count {
            guard let key = readVarint(data, &i) else { break }
            let field = Int(key >> 3)
            let wireType = key & 7
            guard field > 0 else { break }
            switch wireType {
            case 0:
                guard let v = readVarint(data, &i) else { return result }
                result[field, default: []].append(Value(varint: v, bytes: nil))
            case 1:
                guard i + 8 <= data.count else { return result }
                i += 8
            case 2:
                guard let len = readVarint(data, &i), len <= UInt64(data.count - i) else { return result }
                let end = i + Int(len)
                result[field, default: []].append(Value(varint: nil, bytes: Array(data[i..<end])))
                i = end
            case 5:
                guard i + 4 <= data.count else { return result }
                i += 4
            default:
                return result
            }
        }
        return result
    }

    nonisolated private static func readVarint(_ data: [UInt8], _ i: inout Int) -> UInt64? {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while i < data.count, shift < 64 {
            let byte = data[i]
            i += 1
            result |= UInt64(byte & 0x7f) << shift
            if byte < 0x80 { return result }
            shift += 7
        }
        return nil
    }
}
