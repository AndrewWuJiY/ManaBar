import Foundation

/// 扫 `~/.codex/sessions` 与 `~/.codex/archived_sessions` 下的 `*.jsonl` 和 `*.jsonl.zst`。
/// 关键事件：
///   - `type=turn_context`，`payload.model` 提供当前模型（剥前缀 / 日期后缀）。
///   - `type=event_msg`，`payload.type=token_count`，`payload.info.last_token_usage` 是本次调用的真实 token；
///     使用 last_token_usage 直接累计，不再做累计 delta；info == null 时跳过。
/// Codex `input_tokens` 含 cache_read，需在 billable 时扣掉。
///
/// 压缩包是一整帧 zstd，不能按字节偏移续读。文件的 mtime 和大小都没变就直接跳过，不再解开。
/// 同一会话的明文已经扫到末尾后，后出现的 `.jsonl.zst` 不再重放，避免和已经进桶的用量加两次。
enum CodexJSONLScanner {
    struct Result: Sendable {
        var entries: [UsageEntry]
        var newState: [String: ScanFileState]
        var ingestedSessionIds: [String]
        var filesScanned: Int
        var linesParsed: Int
        /// 这一轮真正解开的 `.jsonl.zst` 个数。没变的压缩包不计。
        var zstDecoded: Int
    }

    nonisolated static func scan(
        previous: [String: ScanFileState],
        ingestedSessionIds: [String] = []
    ) -> Result {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let roots = [
            home.appendingPathComponent(".codex/sessions", isDirectory: true),
            home.appendingPathComponent(".codex/archived_sessions", isDirectory: true)
        ]
        var files: [URL] = []
        for root in roots {
            files.append(contentsOf: JSONLDirectoryEnumerator.files(at: root, includingZstd: true))
        }
        let plaintext = files.filter { !isZstd($0) }
        let compressed = files.filter { isZstd($0) }
        let livePlaintextIDs = Set(plaintext.map { sessionID(for: $0) })

        var newState: [String: ScanFileState] = previous
        var ingested = Set(ingestedSessionIds)
        var entries: [UsageEntry] = []
        var linesParsed = 0
        var zstDecoded = 0

        for url in plaintext {
            let path = url.path
            let attrs = try? FileManager.default.attributesOfItem(atPath: path)
            let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            let size = (attrs?[.size] as? NSNumber)?.uint64Value ?? 0

            var state = previous[path] ?? ScanFileState(mtime: 0, offset: 0)
            if state.mtime == mtime, state.offset == size {
                newState[path] = state
                if size > 0 {
                    ingested.insert(sessionID(for: url))
                }
                continue
            }
            if state.offset > size {
                state.offset = 0
                state.lastModel = nil
            }

            guard let read = JSONLLineReader.read(url: url, fromOffset: state.offset) else {
                newState[path] = state
                continue
            }

            var currentModel = state.lastModel
            for line in read.lines {
                linesParsed += 1
                if let entry = parseLine(line, model: &currentModel) {
                    entries.append(entry)
                }
            }

            state.mtime = mtime
            state.offset = read.newOffset
            state.lastModel = currentModel
            newState[path] = state
            if size > 0, state.offset == size {
                ingested.insert(sessionID(for: url))
            }
        }

        for url in compressed {
            let path = url.path
            let id = sessionID(for: url)
            let attrs = try? FileManager.default.attributesOfItem(atPath: path)
            let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            let size = (attrs?[.size] as? NSNumber)?.uint64Value ?? 0

            var state = previous[path] ?? ScanFileState(mtime: 0, offset: 0)
            if state.mtime == mtime, state.offset == size {
                newState[path] = state
                continue
            }
            // 明文还在，或这份会话已经进过桶：压缩版不读。明文还在时不记水位，
            // 这样明文稍后被删掉、且当时还没扫到末尾时，下一轮仍能把压缩版补上。
            if livePlaintextIDs.contains(id) {
                continue
            }
            if ingested.contains(id) {
                state.mtime = mtime
                state.offset = size
                state.lastModel = nil
                newState[path] = state
                continue
            }

            let accumulator = UnsafeMutablePointer<CodexZstdAccum>.allocate(capacity: 1)
            accumulator.initialize(to: CodexZstdAccum(model: state.lastModel))
            defer {
                accumulator.deinitialize(count: 1)
                accumulator.deallocate()
            }
            let decoded = url.path.withCString {
                ManaBarZstdForEachLine($0, accumulator, codexZstdEmitLine)
            } == 0
            guard decoded else { continue }

            entries.append(contentsOf: accumulator.pointee.entries)
            linesParsed += accumulator.pointee.linesParsed
            zstDecoded += 1
            state.mtime = mtime
            state.offset = size
            state.lastModel = accumulator.pointee.model
            newState[path] = state
            ingested.insert(id)
        }

        let alive = Set(files.map { $0.path })
        for key in newState.keys where !alive.contains(key) {
            newState.removeValue(forKey: key)
        }

        return Result(
            entries: entries,
            newState: newState,
            ingestedSessionIds: ingested.sorted(),
            filesScanned: files.count,
            linesParsed: linesParsed,
            zstDecoded: zstDecoded
        )
    }

    /// `turn_context` 只更新 `model` 并返回 nil。不是用量事件的行也返回 nil。
    fileprivate nonisolated static func parseLine(_ line: String, model: inout String?) -> UsageEntry? {
        guard let data = line.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let type = root["type"] as? String

        if type == "turn_context" {
            if let payload = root["payload"] as? [String: Any],
               let name = payload["model"] as? String {
                model = name
            }
            return nil
        }
        guard type == "event_msg",
              let payload = root["payload"] as? [String: Any],
              (payload["type"] as? String) == "token_count" else {
            return nil
        }
        guard let info = payload["info"] as? [String: Any],
              let last = info["last_token_usage"] as? [String: Any] else {
            return nil
        }
        let inputTotal = (last["input_tokens"] as? Int) ?? 0
        let cachedInput = (last["cached_input_tokens"] as? Int) ?? 0
        let output = (last["output_tokens"] as? Int) ?? 0
        let billableInput = max(0, inputTotal - cachedInput)
        if output == 0 && billableInput == 0 && cachedInput == 0 { return nil }

        let timestamp: Date
        if let raw = root["timestamp"] as? String, let parsed = parseISO(raw) {
            timestamp = parsed
        } else {
            timestamp = Date()
        }
        let modelName = model ?? "unknown"
        let cost = Pricing.cost(
            model: modelName,
            input: billableInput,
            output: output,
            cacheRead: cachedInput,
            cacheCreation: 0
        )
        return UsageEntry(
            app: .codex,
            model: Pricing.normalize(model: modelName),
            day: UsageDay.startOfDay(for: timestamp),
            timestamp: timestamp,
            inputTokens: billableInput,
            outputTokens: output,
            cacheReadTokens: cachedInput,
            cacheCreationTokens: 0,
            costUSD: cost
        )
    }

    private nonisolated static func isZstd(_ url: URL) -> Bool {
        url.lastPathComponent.lowercased().hasSuffix(".jsonl.zst")
    }

    /// 明文和压缩版用同一段文件名（去掉后缀）认作同一会话。
    private nonisolated static func sessionID(for url: URL) -> String {
        var name = url.lastPathComponent
        let lower = name.lowercased()
        if lower.hasSuffix(".jsonl.zst") {
            name.removeLast(".jsonl.zst".count)
        } else if lower.hasSuffix(".jsonl") {
            name.removeLast(".jsonl".count)
        }
        return name
    }

    private nonisolated static func parseISO(_ s: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: s) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: s)
    }
}

/// 一份压缩会话解开过程中的累计。回调在同一次扫描的后台线程里同步发生。
private struct CodexZstdAccum {
    var model: String?
    var entries: [UsageEntry] = []
    var linesParsed = 0
}

private nonisolated func codexZstdEmitLine(
    _ context: UnsafeMutableRawPointer?,
    _ bytes: UnsafePointer<CChar>?,
    _ length: Int
) {
    guard let context, let bytes, length > 0 else { return }
    let accumulator = context.assumingMemoryBound(to: CodexZstdAccum.self)
    let data = Data(bytes: bytes, count: length)
    guard let line = String(data: data, encoding: .utf8) else { return }
    accumulator.pointee.linesParsed += 1
    if let entry = CodexJSONLScanner.parseLine(line, model: &accumulator.pointee.model) {
        accumulator.pointee.entries.append(entry)
    }
}
