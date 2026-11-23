import AppKit
import Foundation
import Observation
import WidgetKit

@Observable
@MainActor
final class AppState {
    var codexAccount: CodexAccount?
    var claudeAccount: ClaudeAccount?
    var cursorAccount: CursorAccount?
    var codexError: String?
    var claudeError: String?
    var cursorError: String?
    /// 来自最近一次成功的 GetUserStatus,不是本地凭据。见 AntigravityQuotaClient。
    var antigravityAccount: AntigravityAccount?
    /// 本机是否有 Antigravity hub(Gemini 桌面版拉起)在运行。每次刷新时重新探测。
    var antigravityHubRunning = false

    // MARK: 导入的 Codex 副账号
    //
    // 用户手动粘贴 auth.json 添加的"其他账号"。与默认账号(`~/.codex/auth.json`)解耦,
    // 允许重复出现,token 走 Keychain (见 ImportedCodexStore)。
    // - `importedCodexAccounts` 元数据列表,保持添加顺序。
    // - `importedCodexQuotas / Sources / Errors / RefreshStates` 按 account.id 索引,
    //   只在该账号 `visibleInPopover` 为 true 时才刷新与展示。
    var importedCodexAccounts: [ImportedCodexAccount] = []
    var importedCodexQuotas: [String: QuotaSnapshot] = [:]
    var importedCodexSources: [String: QuotaSnapshotSource] = [:]
    var importedCodexErrors: [String: String] = [:]
    var importedCodexRefreshStates: [String: QuotaRefreshState] = [:]

    /// 主窗口当前 tab,允许 ⌘1 / ⌘, 等命令从外部驱动切换
    var mainTab: MainTab = .stats

    /// 首次启动时由 bootstrap 设为 true,触发 Onboarding 窗口
    var shouldShowOnboarding: Bool = false

    /// 场景外的代码(如悬浮窗右键菜单)请求打开主窗口时置 true,
    /// 由 MenuBarLabelRoot 的 onChange 消费并调 openWindow(悬浮窗不在 SwiftUI 场景里,拿不到 openWindow)
    var shouldOpenMainWindow: Bool = false

    var codexQuota: QuotaSnapshot?
    var claudeQuota: QuotaSnapshot?
    var cursorQuota: QuotaSnapshot?
    var antigravityQuota: QuotaSnapshot?
    var codexQuotaError: String?
    var claudeQuotaError: String?
    var cursorQuotaError: String?
    var antigravityQuotaError: String?
    var codexQuotaSource: QuotaSnapshotSource?
    var claudeQuotaSource: QuotaSnapshotSource?
    var cursorQuotaSource: QuotaSnapshotSource?
    var antigravityQuotaSource: QuotaSnapshotSource?
    var codexRefreshState = QuotaRefreshState()
    var claudeRefreshState = QuotaRefreshState()
    var cursorRefreshState = QuotaRefreshState()
    var antigravityRefreshState = QuotaRefreshState()
    var quotaHistory = QuotaHistoryPayload()

    var codexTodayCost: Decimal?
    var claudeTodayCost: Decimal?

    /// OpenAI / Anthropic statuspage.io 最新快照,失败时保留上一份。
    var codexServiceStatus: ServiceStatus?
    var claudeServiceStatus: ServiceStatus?

    let usageService = UsageService()
    private let scheduler = Scheduler()
    private var didBootstrap = false
    private var quotaCache = QuotaCachePayload()
    private var claudeFallbackBackoffUntil: Date?
    /// Cursor 用量记录(明细用)。与额度分开节流:成功后 15 分钟内不再拉,429 后按统一退避。
    private var cursorUsageLastSuccessAt: Date?
    private var cursorUsageBackoffUntil: Date?
    private var cursorUsageInFlight = false
    /// 最近一次拉 Cursor 用量失败的原因;成功后清空。旧数据保留不动。
    var cursorUsageError: String?
    /// 最近一次 CLI 兜底失败时展示的错误文案;nil = 从未执行或上次成功。冷却期内据此决定展示内容。
    private var claudeFallbackLastError: String?

    /// 远程价格表（LiteLLM）最近一次成功拉取时间；nil = 本机从未拉取成功。
    @ObservationIgnored private var remotePricingFetchedAt: Date?
    @ObservationIgnored private var remotePricingInFlight = false

    /// `refreshNow()` 的去重锁。同一时刻只允许一个真正在跑的整体刷新;
    /// 期间额外的 `refreshNow()` 调用立即返回(no-op),不再排队。
    /// UI 的"刷新按钮"依然每点必转图标,只是不会真的发起重复请求。
    private var refreshInFlight: Task<Void, Never>?

    /// `ClaudeDelegatedRefresh` 完成成功时的通知订阅。
    /// 保留引用以便释放时取消(目前 AppState 生命周期 = App 生命周期,实际不会释放)。
    private var delegatedRefreshObserver: NSObjectProtocol?

    private let minSuccessInterval: TimeInterval = 60
    private let rateLimitBackoff: TimeInterval = 10 * 60

    func bootstrap() async {
        guard !didBootstrap else { return }
        didBootstrap = true

        subscribeToDelegatedRefreshSuccess()
        loadQuotaCache()
        // 启动即发一次:否则小组件要等到第一轮额度刷新落盘才脱离空态。
        publishWidgetState(force: true)
        loadQuotaHistory()
        reloadImportedCodexAccounts()
        // 必须在 usageService.bootstrap 之前：先把上次缓存的远程价格表注入 Pricing，
        // 指纹才与上次落盘的 usage-rollup 一致，启动不会误触发全量重算。
        loadRemotePricingCache()
        usageService.bootstrap(appState: self)
        await loadCodex()
        maybeShowKeychainPrompt()
        await loadClaude()
        await loadCursor()
        await detectAntigravityHub()
        logCredentialSummary()

        if !SettingsStore.shared.didCompleteOnboarding {
            shouldShowOnboarding = true
        }

        let settings = SettingsStore.shared
        scheduler.start(
            appState: self,
            quotaInterval: settings.quotaInterval.seconds,
            usageInterval: settings.usageInterval.seconds
        )
        // 启动后台触发一次 JSONL 扫描，让今日 cost 立刻更新（不阻塞 bootstrap）
        Task { await usageService.scanNow() }
        // 启动后异步拉一次服务状态;后续由 Scheduler 5 分钟刷新一次
        Task { await refreshServiceStatus() }
        // 远程价格表:距上次成功拉取超过 12h 才真正请求;后续由 Scheduler 每小时检查一次
        Task { await refreshRemotePricing() }
    }

    /// 设置变更后，把刷新间隔同步到 Scheduler
    func applySettingsChange() {
        let settings = SettingsStore.shared
        scheduler.setQuotaInterval(settings.quotaInterval.seconds)
        scheduler.setUsageInterval(settings.usageInterval.seconds)
    }

    func refreshNow() async {
        // 去重:已有刷新在跑就直接返回,避免用户连点导致多份并发请求。
        // UI 端不依赖这里的 await 时长,按钮立刻就响应了。
        if refreshInFlight != nil { return }
        let task = Task<Void, Never> { [weak self] in
            guard let self else { return }
            await self.refreshQuotas(reason: .userInitiated)
            await self.usageService.scanNow()
            await self.refreshServiceStatus()
        }
        refreshInFlight = task
        await task.value
        refreshInFlight = nil
    }

    /// 订阅 `ClaudeDelegatedRefresh` 后台委托刷新成功的通知。
    /// 一旦 claude CLI 在后台帮我们刷新了 token 并写回了 keychain,
    /// 这里会自动触发一次完整刷新,UI 拿到新数据,用户全程无感。
    private func subscribeToDelegatedRefreshSuccess() {
        delegatedRefreshObserver = NotificationCenter.default.addObserver(
            forName: .claudeDelegatedRefreshDidSucceed,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            // queue: .main 保证回调线程,再 Task 进 MainActor 做异步刷新。
            Task { @MainActor [weak self] in
                guard let self else { return }
                // 用 .periodic 而不是 .userInitiated,避免被当作"用户操作"
                // 影响速率限制 / 退避策略。
                await self.refreshQuotas(reason: .periodic)
            }
        }
    }

    /// 每次刷新(手动 / Scheduler 定时)都先重读本地凭据,以便用户在外部
    /// (如 cc-switch)切换账号后 ManaBar 能感知到。loadCodex / loadClaude
    /// 内部会比较 accountId / email,若身份变化则清掉旧的额度缓存,避免
    /// 出现"新账号 + 旧额度"的错配。
    func refreshQuotas(reason: QuotaRefreshReason = .periodic) async {
        await loadCodex()
        await loadClaude()
        await loadCursor()
        await detectAntigravityHub()
        await loadCodexQuota(reason: reason)
        await loadClaudeQuota(reason: reason)
        await loadCursorQuota(reason: reason)
        await loadAntigravityQuota(reason: reason)
        await loadAllImportedCodexQuotas(reason: reason)
        logQuotaSummary()
    }

    /// 启动时同步读取远程价格表缓存并注入 Pricing(文件是解析后的精简表,很小)。
    private func loadRemotePricingCache() {
        guard let cache = RemotePricing.loadCache() else { return }
        Pricing.applyRemote(RemotePricing.table(from: cache))
        remotePricingFetchedAt = cache.fetchedAt
        print("[pricing 价格] 使用缓存的远程价格表 using cached remote table: \(cache.models.count) models from \(cache.source), fetchedAt=\(cache.fetchedAt)")
    }

    /// 拉取 LiteLLM 远程价格表。距上次成功拉取不足 `RemotePricing.refreshInterval` 时直接返回。
    /// 失败保留当前价格表(上次缓存或内置表),不清空;价格有变化 → 触发全量重扫重算历史花费。
    func refreshRemotePricing() async {
        if let last = remotePricingFetchedAt,
           Date().timeIntervalSince(last) < RemotePricing.refreshInterval {
            return
        }
        guard !remotePricingInFlight else { return }
        remotePricingInFlight = true
        defer { remotePricingInFlight = false }

        do {
            let payload = try await Task.detached(priority: .utility) {
                let payload = try await RemotePricing.fetch()
                do {
                    try RemotePricing.saveCache(payload)
                } catch {
                    print("[pricing 价格] 远程价格表写盘失败 remote cache save failed: \(error)")
                }
                return payload
            }.value
            remotePricingFetchedAt = payload.fetchedAt
            let changed = Pricing.applyRemote(RemotePricing.table(from: payload))
            print("[pricing 价格] 远程价格表已更新 remote table fetched: \(payload.models.count) models from \(payload.source), changed=\(changed)")
            if changed {
                await usageService.rescanForPricingChange()
            }
        } catch {
            print("[pricing 价格] 远程价格表不可用,沿用当前价格 remote pricing unavailable, keep current table: \(error)")
        }
    }

    /// 拉取 OpenAI / Anthropic statuspage 状态。失败保留旧快照,不清空。
    /// 两个请求并发,任意一个失败不影响另一个。
    func refreshServiceStatus() async {
        async let codex = Self.fetchServiceStatus(url: ServiceStatusClient.openAIStatusURL, tag: "openai")
        async let claude = Self.fetchServiceStatus(url: ServiceStatusClient.anthropicStatusURL, tag: "anthropic")
        let codexResult = await codex
        let claudeResult = await claude
        if let codexResult { codexServiceStatus = codexResult }
        if let claudeResult { claudeServiceStatus = claudeResult }
    }

    private static func fetchServiceStatus(url: URL, tag: String) async -> ServiceStatus? {
        do {
            return try await ServiceStatusClient.fetch(from: url)
        } catch {
            print("[service-status] \(tag) fetch failed: \(error)")
            return nil
        }
    }

    func quotaStatusLine(for app: QuotaApp) -> String? {
        let snapshot: QuotaSnapshot?
        let source: QuotaSnapshotSource?
        let error: String?
        let state: QuotaRefreshState
        switch app {
        case .codex:
            snapshot = codexQuota
            source = codexQuotaSource
            error = codexQuotaError
            state = codexRefreshState
        case .claude:
            snapshot = claudeQuota
            source = claudeQuotaSource
            error = claudeQuotaError
            state = claudeRefreshState
        case .cursor:
            snapshot = cursorQuota
            source = cursorQuotaSource
            error = cursorQuotaError
            state = cursorRefreshState
        case .antigravity:
            snapshot = antigravityQuota
            source = antigravityQuotaSource
            error = antigravityQuotaError
            state = antigravityRefreshState
        }

        var parts: [String] = []
        if let snapshot, !format(snapshot).isEmpty {
            parts.append(format(snapshot))
        }
        if let source {
            parts.append(source.displayName)
        }
        if let lastSuccessAt = state.lastSuccessAt {
            parts.append("更新 \(relativeAge(from: lastSuccessAt))前")
        }
        if let backoffUntil = state.backoffUntil, backoffUntil > Date() {
            parts.append("限流退避 \(relativeAge(until: backoffUntil))")
        }
        if let error, !error.isEmpty {
            parts.append("错误: \(shortError(error))")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func loadQuotaCache() {
        quotaCache = QuotaCache.load()
        if let record = quotaCache.codex {
            codexQuota = record.snapshot
            codexQuotaSource = .cache
            codexRefreshState.lastSuccessAt = record.updatedAt
            codexRefreshState.source = .cache
        }
        if let record = quotaCache.claude {
            claudeQuota = record.snapshot
            claudeQuotaSource = .cache
            claudeRefreshState.lastSuccessAt = record.updatedAt
            claudeRefreshState.source = .cache
        }
        if let record = quotaCache.cursor {
            cursorQuota = record.snapshot
            cursorQuotaSource = .cache
            cursorRefreshState.lastSuccessAt = record.updatedAt
            cursorRefreshState.source = .cache
        }
        if var record = quotaCache.antigravity {
            record.snapshot.otherModelsLabel = AntigravityQuotaClient.cleanThirdPartyLabel(record.snapshot.otherModelsLabel)
            quotaCache.antigravity = record
            antigravityQuota = record.snapshot
            antigravityQuotaSource = .cache
            antigravityRefreshState.lastSuccessAt = record.updatedAt
            antigravityRefreshState.source = .cache
        }
        for (id, record) in quotaCache.importedCodex ?? [:] {
            importedCodexQuotas[id] = record.snapshot
            importedCodexSources[id] = .cache
            var state = QuotaRefreshState()
            state.lastSuccessAt = record.updatedAt
            state.source = .cache
            importedCodexRefreshStates[id] = state
        }
    }

    private func loadQuotaHistory() {
        quotaHistory = QuotaHistoryStore.load()
        saveQuotaHistory()
    }

    // MARK: - Imported Codex accounts

    /// 从磁盘读取元数据列表,移除内存中已经不存在的账号的运行时状态。
    /// 设置页增删账号后由调用方触发。
    func reloadImportedCodexAccounts() {
        importedCodexAccounts = ImportedCodexStore.loadAll()
        let alive = Set(importedCodexAccounts.map(\.id))
        importedCodexQuotas = importedCodexQuotas.filter { alive.contains($0.key) }
        importedCodexSources = importedCodexSources.filter { alive.contains($0.key) }
        importedCodexErrors = importedCodexErrors.filter { alive.contains($0.key) }
        importedCodexRefreshStates = importedCodexRefreshStates.filter { alive.contains($0.key) }
        var importedCache = quotaCache.importedCodex ?? [:]
        importedCache = importedCache.filter { alive.contains($0.key) }
        quotaCache.importedCodex = importedCache.isEmpty ? nil : importedCache
        saveQuotaCache()
    }

    /// 增 / 改:同 account_id 静默覆盖 token,元数据按入参更新;新增时落到列表末尾。
    func upsertImportedCodexAccount(
        from parsed: ImportedCodexPaste.Parsed,
        alias: String,
        visibleInPopover: Bool
    ) throws {
        let tokens = ImportedCodexTokens(
            accessToken: parsed.accessToken,
            refreshToken: parsed.refreshToken,
            idToken: parsed.idToken
        )
        try ImportedCodexStore.saveTokens(tokens, accountId: parsed.id)

        var list = ImportedCodexStore.loadAll()
        if let idx = list.firstIndex(where: { $0.id == parsed.id }) {
            var existing = list[idx]
            existing.alias = alias
            existing.email = parsed.email ?? existing.email
            existing.planType = parsed.planType ?? existing.planType
            existing.visibleInPopover = visibleInPopover
            list[idx] = existing
        } else {
            list.append(ImportedCodexAccount(
                id: parsed.id,
                alias: alias,
                email: parsed.email,
                planType: parsed.planType,
                visibleInPopover: visibleInPopover,
                addedAt: Date()
            ))
        }
        try ImportedCodexStore.saveAll(list)
        reloadImportedCodexAccounts()
    }

    /// 仅更新元数据(别名、颜色、显示开关),不动 token。
    func updateImportedCodexMetadata(id: String, mutate: (inout ImportedCodexAccount) -> Void) {
        var list = ImportedCodexStore.loadAll()
        guard let idx = list.firstIndex(where: { $0.id == id }) else { return }
        mutate(&list[idx])
        do { try ImportedCodexStore.saveAll(list) } catch {
            print("[imported-codex] save metadata failed: \(error)")
            return
        }
        reloadImportedCodexAccounts()
    }

    /// 按给定 id 顺序重排导入账号(忽略不存在的 id,缺失的追加到末尾)。
    func reorderImportedCodexAccounts(orderedIds: [String]) {
        let list = ImportedCodexStore.loadAll()
        let byId = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
        var seen = Set<String>()
        var reordered: [ImportedCodexAccount] = []
        for id in orderedIds {
            guard let acc = byId[id], !seen.contains(id) else { continue }
            reordered.append(acc)
            seen.insert(id)
        }
        for acc in list where !seen.contains(acc.id) {
            reordered.append(acc)
        }
        guard reordered.map(\.id) != list.map(\.id) else { return }
        do { try ImportedCodexStore.saveAll(reordered) } catch {
            print("[imported-codex] reorder failed: \(error)")
            return
        }
        reloadImportedCodexAccounts()
    }

    /// 删除:同步清 Keychain、元数据、运行时状态与缓存。
    func removeImportedCodexAccount(id: String) {
        ImportedCodexStore.deleteTokens(accountId: id)
        let list = ImportedCodexStore.loadAll().filter { $0.id != id }
        do { try ImportedCodexStore.saveAll(list) } catch {
            print("[imported-codex] delete failed: \(error)")
        }
        reloadImportedCodexAccounts()
    }

    func importedCodexQuota(for account: ImportedCodexAccount) -> QuotaSnapshot? {
        if importedCodexAccountMirrorsPrimary(account) { return codexQuota }
        return importedCodexQuotas[account.id]
    }

    func importedCodexError(for account: ImportedCodexAccount) -> String? {
        if importedCodexAccountMirrorsPrimary(account) { return codexQuotaError }
        return importedCodexErrors[account.id]
    }

    func importedCodexRefreshState(for account: ImportedCodexAccount) -> QuotaRefreshState {
        if importedCodexAccountMirrorsPrimary(account) { return codexRefreshState }
        return importedCodexRefreshStates[account.id] ?? QuotaRefreshState()
    }

    /// 对所有 `visibleInPopover` 为 true 的导入账号并发拉一遍配额,并发上限 3。
    private func loadAllImportedCodexQuotas(reason: QuotaRefreshReason) async {
        let visible = importedCodexAccounts.filter(\.visibleInPopover)
        guard !visible.isEmpty else { return }
        let maxConcurrent = 3
        var index = 0
        while index < visible.count {
            let batch = Array(visible[index..<min(index + maxConcurrent, visible.count)])
            await withTaskGroup(of: Void.self) { group in
                for account in batch {
                    group.addTask { [weak self] in
                        guard let self else { return }
                        await self.loadImportedCodexQuota(account: account, reason: reason)
                    }
                }
            }
            index += maxConcurrent
        }
    }

    private func loadImportedCodexQuota(account: ImportedCodexAccount, reason: QuotaRefreshReason) async {
        if importedCodexAccountMirrorsPrimary(account) {
            mirrorPrimaryCodexQuota(toImportedId: account.id)
            syncPrimaryCodexTokensToImported(id: account.id)
            return
        }

        guard beginImportedCodexRefresh(id: account.id, reason: reason) else { return }
        defer { importedCodexRefreshStates[account.id]?.inFlight = false }

        guard let tokens = ImportedCodexStore.loadTokens(accountId: account.id) else {
            markImportedCodexFailure(id: account.id, message: "missing tokens in keychain")
            return
        }
        let refreshed = await CodexTokenRefresher.ensureFreshAccessToken(
            currentAccessToken: tokens.accessToken,
            refreshToken: tokens.refreshToken,
            writeBack: .importedAccount(id: account.id)
        )
        let activeToken: String
        switch refreshed {
        case .success(let t):
            activeToken = t
        case .failure(let err):
            markImportedCodexFailure(id: account.id, message: err.description, error: err)
            return
        }
        let result = await CodexQuotaClient.fetch(accessToken: activeToken, accountId: account.chatgptAccountId)
        switch result {
        case .success(let snapshot):
            storeImportedCodex(id: account.id, snapshot: snapshot, source: .api)
        case .failure(let err):
            markImportedCodexFailure(id: account.id, message: err.description, error: err)
        }
    }

    private func importedCodexAccountMirrorsPrimary(_ account: ImportedCodexAccount) -> Bool {
        guard let primary = codexAccount,
              let primaryAccountId = nonEmpty(primary.accountId),
              let importedAccountId = nonEmpty(account.chatgptAccountId),
              primaryAccountId == importedAccountId
        else { return false }

        let primaryUserId = nonEmpty(primary.chatgptUserId)
        let importedUserId = importedCodexUserId(from: account)
        if let primaryUserId, let importedUserId {
            return primaryUserId == importedUserId
        }
        return true
    }

    private func importedCodexUserId(from account: ImportedCodexAccount) -> String? {
        guard let colon = account.id.firstIndex(of: ":") else { return nil }
        let tail = String(account.id[account.id.index(after: colon)...])
        return nonEmpty(tail)
    }

    private func mirrorPrimaryCodexQuota(toImportedId id: String) {
        importedCodexQuotas[id] = codexQuota
        importedCodexSources[id] = codexQuotaSource
        importedCodexErrors[id] = codexQuotaError
        importedCodexRefreshStates[id] = codexRefreshState

        if let snapshot = codexQuota, codexQuotaSource == .api {
            recordImportedCodexQuotaHistory(
                id: id,
                snapshot: snapshot,
                sampledAt: codexRefreshState.lastSuccessAt ?? Date()
            )
        }

        var cache = quotaCache.importedCodex ?? [:]
        if cache.removeValue(forKey: id) != nil {
            quotaCache.importedCodex = cache.isEmpty ? nil : cache
            saveQuotaCache()
        }
    }

    private func syncPrimaryCodexTokensToImported(id: String) {
        guard let account = codexAccount,
              let accessToken = nonEmpty(account.accessToken)
        else { return }
        let tokens = ImportedCodexTokens(
            accessToken: accessToken,
            refreshToken: nonEmpty(account.refreshToken),
            idToken: nonEmpty(account.idToken)
        )
        do {
            try ImportedCodexStore.saveTokens(tokens, accountId: id)
        } catch {
            print("[imported-codex] sync primary tokens failed: \(error)")
        }
    }

    private func nonEmpty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        return value
    }

    private func beginImportedCodexRefresh(id: String, reason: QuotaRefreshReason) -> Bool {
        let now = Date()
        var state = importedCodexRefreshStates[id] ?? QuotaRefreshState()
        guard !state.inFlight else { return false }
        if let backoffUntil = state.backoffUntil, backoffUntil > now {
            state.lastError = backoffMessage(until: backoffUntil)
            importedCodexRefreshStates[id] = state
            importedCodexErrors[id] = state.lastError
            return false
        }
        if reason == .periodic,
           let lastSuccessAt = state.lastSuccessAt,
           now.timeIntervalSince(lastSuccessAt) < minSuccessInterval
        {
            return false
        }
        state.inFlight = true
        state.lastAttemptAt = now
        importedCodexRefreshStates[id] = state
        return true
    }

    private func storeImportedCodex(id: String, snapshot: QuotaSnapshot, source: QuotaSnapshotSource) {
        let updatedAt = Date()
        importedCodexQuotas[id] = snapshot
        importedCodexSources[id] = source
        importedCodexErrors[id] = nil
        var state = importedCodexRefreshStates[id] ?? QuotaRefreshState()
        state.lastSuccessAt = updatedAt
        state.lastError = nil
        state.backoffUntil = nil
        state.source = source
        importedCodexRefreshStates[id] = state

        var cache = quotaCache.importedCodex ?? [:]
        cache[id] = QuotaCacheRecord(snapshot: snapshot, source: source, updatedAt: updatedAt)
        quotaCache.importedCodex = cache
        saveQuotaCache()
        recordImportedCodexQuotaHistory(id: id, snapshot: snapshot, sampledAt: updatedAt)
    }

    private func markImportedCodexFailure(id: String, message: String, error: QuotaError? = nil) {
        importedCodexErrors[id] = message
        var state = importedCodexRefreshStates[id] ?? QuotaRefreshState()
        state.lastError = message
        if error?.isRateLimited == true {
            state.backoffUntil = Date().addingTimeInterval(rateLimitBackoff)
        }
        importedCodexRefreshStates[id] = state
    }

    private func saveQuotaCache() {
        do {
            try QuotaCache.save(quotaCache)
        } catch {
            print("[QuotaCache 额度缓存] 写盘失败 save failed: \(error)")
        }
        publishWidgetState()
    }

    /// 把小组件需要、而 quota-cache.json 里没有的东西写进 App Group 容器,并戳一次心跳,
    /// 然后请 WidgetKit 重刷 timeline。见 docs/草案-桌面小组件.md §4.1。
    ///
    /// 心跳每次都写(小组件靠它把空态翻转时刻往后推),但 reload 做 10 秒节流:
    /// 一轮刷新里主账号 + 每个导入的副账号都会各调一次 saveQuotaCache,没必要 reload 那么多次。
    /// `force` 用于 Scheduler 的定期心跳——那一次的目的就是 reload,不能被节流吃掉。
    func publishWidgetState(force: Bool = false) {
        let settings = SettingsStore.shared
        WidgetSharedStore.save(
            WidgetSharedState(
                heartbeatAt: Date(),
                showCodex: settings.effectiveWidgetShowCodex,
                showClaude: settings.effectiveWidgetShowClaude,
                showCursor: settings.effectiveWidgetShowCursor,
                showAntigravity: settings.effectiveWidgetShowAntigravity,
                showReset: settings.widgetShowReset,
                language: settings.resolvedLanguage == .zh ? "zh" : "en"
            )
        )

        let now = Date()
        if !force, let last = lastWidgetReloadAt, now.timeIntervalSince(last) < 10 {
            return
        }
        lastWidgetReloadAt = now
        WidgetCenter.shared.reloadTimelines(ofKind: WidgetSharedStore.widgetKind)
    }

    private var lastWidgetReloadAt: Date?

    private func recordCodexQuotaHistory(snapshot: QuotaSnapshot, sampledAt: Date) {
        recordQuotaHistory(
            accountKey: QuotaHistoryAccountKey.codexPrimary(accountId: codexAccount?.accountId),
            app: .codex,
            kind: .codexPrimary,
            snapshot: snapshot,
            sampledAt: sampledAt
        )
    }

    private func recordClaudeQuotaHistory(snapshot: QuotaSnapshot, sampledAt: Date) {
        recordQuotaHistory(
            accountKey: QuotaHistoryAccountKey.claudePrimary(),
            app: .claude,
            kind: .claudePrimary,
            snapshot: snapshot,
            sampledAt: sampledAt
        )
    }

    private func recordCursorQuotaHistory(snapshot: QuotaSnapshot, sampledAt: Date) {
        // Cursor 只有账期 / 周额度(X Subscription 下与 Grok Bot 共用周额度池),
        // 投影到 weekly 复用同一套记录逻辑。
        guard let cycle = snapshot.billingCycle else { return }
        var projected = snapshot
        projected.fiveHour = nil
        projected.weekly = cycle
        recordQuotaHistory(
            accountKey: QuotaHistoryAccountKey.cursorPrimary(),
            app: .cursor,
            kind: .cursorPrimary,
            snapshot: projected,
            sampledAt: sampledAt
        )
    }

    private func recordAntigravityQuotaHistory(snapshot: QuotaSnapshot, sampledAt: Date) {
        recordQuotaHistory(
            accountKey: QuotaHistoryAccountKey.antigravityPrimary(),
            app: .antigravity,
            kind: .antigravityPrimary,
            snapshot: snapshot,
            sampledAt: sampledAt
        )
        // Gemini 4 Argon 独立周额度池:投影到 weekly 复用同一套记录逻辑。
        if let argon = snapshot.argonWeekly {
            var projected = snapshot
            projected.fiveHour = nil
            projected.weekly = argon
            projected.otherModels = nil
            projected.otherModelsWeekly = nil
            projected.argonWeekly = nil
            recordQuotaHistory(
                accountKey: QuotaHistoryAccountKey.antigravityArgon(),
                app: .antigravity,
                kind: .antigravityArgon,
                snapshot: projected,
                sampledAt: sampledAt
            )
        }
        // 3P 组单独一条曲线:把它的 5H / 周窗口放进 fiveHour / weekly,复用同一套记录逻辑。
        guard let thirdParty = snapshot.otherModels else { return }
        var projected = snapshot
        projected.fiveHour = thirdParty
        projected.weekly = snapshot.otherModelsWeekly
        projected.otherModels = nil
        projected.otherModelsWeekly = nil
        projected.argonWeekly = nil
        recordQuotaHistory(
            accountKey: QuotaHistoryAccountKey.antigravityThirdParty(),
            app: .antigravity,
            kind: .antigravityThirdParty,
            snapshot: projected,
            sampledAt: sampledAt
        )
    }

    private func recordImportedCodexQuotaHistory(id: String, snapshot: QuotaSnapshot, sampledAt: Date) {
        recordQuotaHistory(
            accountKey: QuotaHistoryAccountKey.codexImported(id: id),
            app: .codex,
            kind: .codexImported,
            snapshot: snapshot,
            sampledAt: sampledAt
        )
    }

    private func recordQuotaHistory(
        accountKey: String,
        app: QuotaApp,
        kind: QuotaHistoryAccountKind,
        snapshot: QuotaSnapshot,
        sampledAt: Date
    ) {
        let next = QuotaHistoryStore.record(
            payload: quotaHistory,
            accountKey: accountKey,
            app: app,
            kind: kind,
            snapshot: snapshot,
            sampledAt: sampledAt
        )
        guard next != quotaHistory else { return }
        quotaHistory = next
        saveQuotaHistory()
    }

    private func saveQuotaHistory() {
        do {
            try QuotaHistoryStore.save(quotaHistory)
        } catch {
            print("[QuotaHistory 额度历史] 写盘失败 save failed: \(error)")
        }
    }

    private func loadCodex() async {
        do {
            let next = try await Task.detached(priority: .utility) {
                try CodexAuth.load()
            }.value
            if codexIdentityChanged(previous: codexAccount, next: next) {
                resetCodexQuotaState()
            }
            self.codexAccount = next
            self.codexError = nil
        } catch {
            self.codexAccount = nil
            self.codexError = "\(error)"
        }
    }

    /// 比较 accountId 优先,缺失时回退到 email。仅当能确认"前后是不同账号"
    /// 时返回 true;previous 为 nil(首次加载)不算变化,避免误清启动缓存。
    private func codexIdentityChanged(previous: CodexAccount?, next: CodexAccount) -> Bool {
        guard let previous else { return false }
        if let a = previous.accountId, let b = next.accountId, !a.isEmpty, !b.isEmpty {
            return a != b
        }
        return previous.email != next.email
    }

    private func resetCodexQuotaState() {
        codexQuota = nil
        codexQuotaSource = nil
        codexQuotaError = nil
        codexRefreshState = QuotaRefreshState()
        quotaCache.codex = nil
        saveQuotaCache()
    }

    /// 没有本地凭据文件、且尚未提示过时,先用一个模态 alert 告诉用户
    /// 接下来会弹出系统 Keychain 授权窗口,避免一上来就被系统弹窗吓到。
    private func maybeShowKeychainPrompt() {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/.credentials.json")
        let hasFile = FileManager.default.fileExists(atPath: url.path)
        let settings = SettingsStore.shared
        guard !hasFile, !settings.didShowKeychainPrompt else { return }

        let alert = NSAlert()
        alert.messageText = tr("Allow Keychain Access", "允许访问 Keychain")
        alert.informativeText = tr(
            "ManaBar reads the Claude credential stored in your macOS Keychain to query your quota. After you continue, macOS will ask for permission — choose \"Always Allow\".",
            "ManaBar 需要读取 macOS 钥匙串里的 Claude 凭据来查询额度。点击「继续」后会弹出系统授权窗口,请选择「始终允许」。"
        )
        alert.alertStyle = .informational
        alert.addButton(withTitle: tr("Continue", "继续"))
        alert.runModal()
        settings.didShowKeychainPrompt = true
    }

    private func loadClaude() async {
        do {
            let next = try await Task.detached(priority: .utility) {
                try ClaudeAuth.load()
            }.value
            if claudeIdentityChanged(previous: claudeAccount, next: next) {
                resetClaudeQuotaState()
            }
            self.claudeAccount = next
            self.claudeError = nil
        } catch {
            self.claudeAccount = nil
            self.claudeError = "\(error)"
        }
    }

    private func claudeIdentityChanged(previous: ClaudeAccount?, next: ClaudeAccount) -> Bool {
        guard let previous else { return false }
        return previous.email != next.email
    }

    private func resetClaudeQuotaState() {
        claudeQuota = nil
        claudeQuotaSource = nil
        claudeQuotaError = nil
        claudeRefreshState = QuotaRefreshState()
        quotaCache.claude = nil
        saveQuotaCache()
    }

    private func loadCursor() async {
        let needsPrompt = await Task.detached(priority: .utility) {
            CursorAuth.storedTokenNeedsKeychain()
        }.value
        if needsPrompt, !SettingsStore.shared.didShowCursorKeychainPrompt {
            explainCursorKeychainPrompt()
        }
        do {
            let next = try await Task.detached(priority: .utility) {
                try CursorAuth.load()
            }.value
            if cursorIdentityChanged(previous: cursorAccount, next: next) {
                resetCursorQuotaState()
            }
            self.cursorAccount = next
            self.cursorError = nil
        } catch {
            self.cursorAccount = nil
            self.cursorError = Self.cursorLoadMessage(error)
        }
    }

    /// Cursor 把 access token 用钥匙串「Cursor Safe Storage」加密。先说明,再让系统弹授权。
    private func explainCursorKeychainPrompt() {
        let alert = NSAlert()
        alert.messageText = tr("Allow Keychain Access", "允许访问钥匙串")
        alert.informativeText = tr(
            "Cursor encrypts its sign-in with the Keychain item \"Cursor Safe Storage\". After you continue, macOS will ask for permission — choose \"Always Allow\".",
            "Cursor 把登录信息加密存在钥匙串的「Cursor Safe Storage」里。点击「继续」后会弹出系统授权，请选择「始终允许」。"
        )
        alert.alertStyle = .informational
        alert.addButton(withTitle: tr("Continue", "继续"))
        alert.runModal()
        SettingsStore.shared.didShowCursorKeychainPrompt = true
    }

    private static func cursorLoadMessage(_ error: Error) -> String {
        guard let cred = error as? CredentialError else { return "\(error)" }
        switch cred {
        case .keychainUnavailable:
            return "需要允许读取钥匙串「Cursor Safe Storage」，请选择「始终允许」"
        case .decodeFailed:
            return "Cursor 登录信息无法解密，打开一次 Cursor 后再刷新"
        default:
            return cred.description
        }
    }

    private func cursorIdentityChanged(previous: CursorAccount?, next: CursorAccount) -> Bool {
        guard let previous else { return false }
        return previous.email != next.email
    }

    private func resetCursorQuotaState() {
        cursorQuota = nil
        cursorQuotaSource = nil
        cursorQuotaError = nil
        cursorRefreshState = QuotaRefreshState()
        quotaCache.cursor = nil
        saveQuotaCache()
    }

    /// Antigravity 没有本地凭据可读,只探测 Gemini 桌面版拉起的 hub 是否在运行。
    private func detectAntigravityHub() async {
        antigravityHubRunning = await Task.detached(priority: .utility) {
            AntigravityHub.isRunning()
        }.value
    }

    private func antigravityIdentityChanged(previous: AntigravityAccount?, next: AntigravityAccount) -> Bool {
        guard let previous, let a = previous.email, let b = next.email else { return false }
        return a != b
    }

    private func resetAntigravityQuotaState() {
        antigravityQuota = nil
        antigravityQuotaSource = nil
        antigravityQuotaError = nil
        antigravityRefreshState = QuotaRefreshState()
        quotaCache.antigravity = nil
        saveQuotaCache()
    }

    private func loadCodexQuota(reason: QuotaRefreshReason) async {
        guard beginCodexRefresh(reason: reason) else { return }
        defer { codexRefreshState.inFlight = false }

        guard let account = codexAccount else {
            markCodexFailure("no codex account")
            return
        }
        guard let token = account.accessToken else {
            markCodexFailure(QuotaError.missingToken.description)
            return
        }
        // 默认账号的 ~/.codex/auth.json 与 codex CLI 共享,只读不续期,见 CodexTokenRefresher。
        let activeToken: String
        switch CodexTokenRefresher.readOnlyAccessToken(token) {
        case .success(let t):
            activeToken = t
        case .failure(let err):
            markCodexFailure(err.description)
            return
        }
        let result = await CodexQuotaClient.fetch(
            accessToken: activeToken,
            accountId: account.accountId
        )
        switch result {
        case .success(let snapshot):
            storeCodex(snapshot: snapshot, source: .api)
        case .failure(let err):
            markCodexFailure(err.description, error: err)
        }
    }

    private func loadClaudeQuota(reason: QuotaRefreshReason) async {
        guard beginClaudeRefresh(reason: reason) else { return }
        defer { claudeRefreshState.inFlight = false }

        guard var account = claudeAccount else {
            markClaudeFailure("no claude account")
            return
        }
        guard account.accessToken?.isEmpty == false else {
            // Keychain 条目可能只剩无 token 的空壳(新版 CLI 凭据已搬家),
            // 交给 CLI 兜底;错误栏由兜底结果决定,避免兜底成功后仍挂着错误。
            await loadClaudeCLIFallback(apiError: .missingToken)
            return
        }
        let refreshed = await ClaudeTokenRefresher.ensureFreshAccessToken(account: &account)
        let activeToken: String
        switch refreshed {
        case .success(let t):
            activeToken = t
            if t != claudeAccount?.accessToken {
                claudeAccount = account
            }
        case .failure(let err):
            // OAuth 主路走不通(凭据缺失 / 空壳 / 已过期待 CLI 续期)时改走 CLI 兜底:
            // 新版 CLI 可能把凭据存到别处,此时本机 claude 会话通常仍然健康,
            // /usage 一样能拿到额度。受 claudeFallbackBackoffUntil(10 分钟)
            // 冷却保护,周期刷新触发也不会频繁唤起 CLI。错误栏同样由兜底结果决定。
            await loadClaudeCLIFallback(apiError: err)
            return
        }
        let result = await ClaudeQuotaClient.fetch(accessToken: activeToken)
        switch result {
        case .success(let snapshot):
            storeClaude(snapshot: snapshot, source: .api)
        case .failure(let err):
            markClaudeFailure(err.description, error: err)
            if reason == .userInitiated, claudeQuota == nil {
                await loadClaudeCLIFallback(apiError: err)
            }
        }
    }

    private func loadClaudeCLIFallback(apiError: QuotaError) async {
        let now = Date()
        if let claudeFallbackBackoffUntil, claudeFallbackBackoffUntil > now {
            // 冷却期不是故障:上次兜底成功就保持现有快照、不报错;
            // 上次失败则继续展示那次的真实原因。
            if let lastError = claudeFallbackLastError {
                markClaudeFailure(lastError)
            }
            return
        }

        claudeFallbackBackoffUntil = now.addingTimeInterval(rateLimitBackoff)
        let result = await ClaudeCLIFallbackQuotaClient.fetch()
        switch result {
        case .success(let snapshot):
            claudeFallbackLastError = nil
            storeClaude(snapshot: snapshot, source: .cliFallback)
        case .failure(let err):
            // CLI 本身未登录时主路原因没有信息量,直接给出可操作的提示。
            let message = err.isAuthRevoked
                ? err.description
                : "\(apiError.description); cli fallback failed: \(err.description)"
            claudeFallbackLastError = message
            markClaudeFailure(message, error: err)
        }
    }

    /// 账号开关关闭时不打 Cursor 的非公开接口。本地凭据仍会读,设置页能看到是否已登录。
    private func loadCursorQuota(reason: QuotaRefreshReason) async {
        guard SettingsStore.shared.showCursor else { return }
        guard beginCursorRefresh(reason: reason) else { return }
        defer { cursorRefreshState.inFlight = false }

        guard let account = cursorAccount else {
            markCursorFailure(cursorError ?? "no cursor account")
            return
        }
        guard let token = account.accessToken, !token.isEmpty else {
            markCursorFailure(QuotaError.missingToken.description)
            return
        }
        if CursorAuth.isExpired(token) {
            let err = QuotaError.tokenExpired(.cursor)
            markCursorFailure(err.description, error: err)
            return
        }
        let result = await CursorQuotaClient.fetch(accessToken: token)
        switch result {
        case .success(let snapshot):
            var stored = snapshot
            stored.planType = account.planType
            storeCursor(snapshot: stored, source: .api)
            await loadCursorUsage(accessToken: token, reason: reason)
        case .failure(let err):
            if err.isAuthFailure {
                markCursorFailure(QuotaError.tokenExpired(.cursor).description, error: err)
            } else {
                markCursorFailure(err.description, error: err)
            }
        }
    }

    /// 额度拉成功后顺带拉用量记录,写进「明细」的 Cursor 桶。失败只记原因,保留已有用量。
    private func loadCursorUsage(accessToken: String, reason: QuotaRefreshReason) async {
        let now = Date()
        guard !cursorUsageInFlight else { return }
        if let until = cursorUsageBackoffUntil, until > now { return }
        let minInterval: TimeInterval = reason == .periodic ? 15 * 60 : 2 * 60
        if let last = cursorUsageLastSuccessAt, now.timeIntervalSince(last) < minInterval { return }
        cursorUsageInFlight = true
        defer { cursorUsageInFlight = false }

        switch await CursorUsageClient.fetch(accessToken: accessToken, now: now) {
        case .success(let result):
            await usageService.applyCursorUsage(result.entries, days: result.days)
            cursorUsageLastSuccessAt = Date()
            cursorUsageBackoffUntil = nil
            cursorUsageError = nil
            print("[CursorUsage 用量] events=\(result.events) entries=\(result.entries.count) days=\(result.days.count)")
        case .failure(let err):
            if err.isRateLimited {
                cursorUsageBackoffUntil = Date().addingTimeInterval(rateLimitBackoff)
            }
            cursorUsageError = err.description
            print("[CursorUsage 用量] 拉取失败 fetch failed: \(err.description)")
        }
    }

    /// 账号开关关闭时不访问本地服务。hub 不在时保留上一份快照,只更新错误提示。
    private func loadAntigravityQuota(reason: QuotaRefreshReason) async {
        guard SettingsStore.shared.showAntigravity else { return }
        guard beginAntigravityRefresh(reason: reason) else { return }
        defer { antigravityRefreshState.inFlight = false }

        let result = await AntigravityQuotaClient.fetch()
        switch result {
        case .success(let fetched):
            antigravityHubRunning = true
            if antigravityIdentityChanged(previous: antigravityAccount, next: fetched.account) {
                resetAntigravityQuotaState()
            }
            antigravityAccount = fetched.account
            storeAntigravity(snapshot: fetched.snapshot, source: .api)
        case .failure(let err):
            if case .localServiceUnavailable = err { antigravityHubRunning = false }
            markAntigravityFailure(err.description, error: err)
        }
    }

    private func beginAntigravityRefresh(reason: QuotaRefreshReason) -> Bool {
        let now = Date()
        guard !antigravityRefreshState.inFlight else { return false }
        if let backoffUntil = antigravityRefreshState.backoffUntil, backoffUntil > now {
            markAntigravityFailure(backoffMessage(until: backoffUntil))
            return false
        }
        if reason == .periodic,
           let lastSuccessAt = antigravityRefreshState.lastSuccessAt,
           now.timeIntervalSince(lastSuccessAt) < minSuccessInterval
        {
            return false
        }
        antigravityRefreshState.inFlight = true
        antigravityRefreshState.lastAttemptAt = now
        return true
    }

    private func storeAntigravity(snapshot: QuotaSnapshot, source: QuotaSnapshotSource) {
        let updatedAt = Date()
        antigravityQuota = snapshot
        antigravityQuotaSource = source
        antigravityQuotaError = nil
        antigravityRefreshState.lastSuccessAt = updatedAt
        antigravityRefreshState.lastError = nil
        antigravityRefreshState.backoffUntil = nil
        antigravityRefreshState.source = source
        quotaCache.antigravity = QuotaCacheRecord(snapshot: snapshot, source: source, updatedAt: updatedAt)
        saveQuotaCache()
        recordAntigravityQuotaHistory(snapshot: snapshot, sampledAt: updatedAt)
    }

    private func markAntigravityFailure(_ message: String, error: QuotaError? = nil) {
        antigravityQuotaError = message
        antigravityRefreshState.lastError = message
        if error?.isRateLimited == true {
            antigravityRefreshState.backoffUntil = Date().addingTimeInterval(rateLimitBackoff)
        }
    }

    private func beginCodexRefresh(reason: QuotaRefreshReason) -> Bool {
        let now = Date()
        guard !codexRefreshState.inFlight else { return false }
        if let backoffUntil = codexRefreshState.backoffUntil, backoffUntil > now {
            markCodexFailure(backoffMessage(until: backoffUntil))
            return false
        }
        if reason == .periodic,
           let lastSuccessAt = codexRefreshState.lastSuccessAt,
           now.timeIntervalSince(lastSuccessAt) < minSuccessInterval
        {
            return false
        }
        codexRefreshState.inFlight = true
        codexRefreshState.lastAttemptAt = now
        return true
    }

    private func beginCursorRefresh(reason: QuotaRefreshReason) -> Bool {
        let now = Date()
        guard !cursorRefreshState.inFlight else { return false }
        if let backoffUntil = cursorRefreshState.backoffUntil, backoffUntil > now {
            markCursorFailure(backoffMessage(until: backoffUntil))
            return false
        }
        if reason == .periodic,
           let lastSuccessAt = cursorRefreshState.lastSuccessAt,
           now.timeIntervalSince(lastSuccessAt) < minSuccessInterval
        {
            return false
        }
        cursorRefreshState.inFlight = true
        cursorRefreshState.lastAttemptAt = now
        return true
    }

    private func beginClaudeRefresh(reason: QuotaRefreshReason) -> Bool {
        let now = Date()
        guard !claudeRefreshState.inFlight else { return false }
        if let backoffUntil = claudeRefreshState.backoffUntil, backoffUntil > now {
            markClaudeFailure(backoffMessage(until: backoffUntil))
            return false
        }
        if reason == .periodic,
           let lastSuccessAt = claudeRefreshState.lastSuccessAt,
           now.timeIntervalSince(lastSuccessAt) < minSuccessInterval
        {
            return false
        }
        claudeRefreshState.inFlight = true
        claudeRefreshState.lastAttemptAt = now
        return true
    }

    private func storeCodex(snapshot: QuotaSnapshot, source: QuotaSnapshotSource) {
        let updatedAt = Date()
        codexQuota = snapshot
        codexQuotaSource = source
        codexQuotaError = nil
        codexRefreshState.lastSuccessAt = updatedAt
        codexRefreshState.lastError = nil
        codexRefreshState.backoffUntil = nil
        codexRefreshState.source = source
        quotaCache.codex = QuotaCacheRecord(snapshot: snapshot, source: source, updatedAt: updatedAt)
        saveQuotaCache()
        recordCodexQuotaHistory(snapshot: snapshot, sampledAt: updatedAt)
    }

    private func storeCursor(snapshot: QuotaSnapshot, source: QuotaSnapshotSource) {
        let updatedAt = Date()
        cursorQuota = snapshot
        cursorQuotaSource = source
        cursorQuotaError = nil
        cursorRefreshState.lastSuccessAt = updatedAt
        cursorRefreshState.lastError = nil
        cursorRefreshState.backoffUntil = nil
        cursorRefreshState.source = source
        quotaCache.cursor = QuotaCacheRecord(snapshot: snapshot, source: source, updatedAt: updatedAt)
        saveQuotaCache()
        recordCursorQuotaHistory(snapshot: snapshot, sampledAt: updatedAt)
    }

    private func storeClaude(snapshot: QuotaSnapshot, source: QuotaSnapshotSource) {
        let updatedAt = Date()
        claudeQuota = snapshot
        claudeQuotaSource = source
        claudeQuotaError = nil
        claudeRefreshState.lastSuccessAt = updatedAt
        claudeRefreshState.lastError = nil
        if source == .api {
            claudeRefreshState.backoffUntil = nil
        }
        claudeRefreshState.source = source
        quotaCache.claude = QuotaCacheRecord(snapshot: snapshot, source: source, updatedAt: updatedAt)
        saveQuotaCache()
        recordClaudeQuotaHistory(snapshot: snapshot, sampledAt: updatedAt)
    }

    private func markCodexFailure(_ message: String, error: QuotaError? = nil) {
        codexQuotaError = message
        codexRefreshState.lastError = message
        if error?.isRateLimited == true {
            codexRefreshState.backoffUntil = Date().addingTimeInterval(rateLimitBackoff)
        }
    }

    private func markCursorFailure(_ message: String, error: QuotaError? = nil) {
        cursorQuotaError = message
        cursorRefreshState.lastError = message
        if error?.isRateLimited == true {
            cursorRefreshState.backoffUntil = Date().addingTimeInterval(rateLimitBackoff)
        }
    }

    private func markClaudeFailure(_ message: String, error: QuotaError? = nil) {
        claudeQuotaError = message
        claudeRefreshState.lastError = message
        if error?.isRateLimited == true {
            claudeRefreshState.backoffUntil = Date().addingTimeInterval(rateLimitBackoff)
        }
    }

    private func backoffMessage(until: Date) -> String {
        "rate limited; retry in \(relativeAge(until: until))"
    }

    private func logCredentialSummary() {
        if let c = codexAccount {
            print("[Credentials 凭据] Codex: email=\(c.email ?? "—") plan=\(c.planType ?? "—") account_id=\(c.accountId ?? "—") expiredGuess=\(c.expiredGuess) hasAccessToken=\(c.accessToken != nil) hasRefreshToken=\(c.refreshToken != nil)")
        } else {
            print("[Credentials 凭据] Codex 未加载: error=\(codexError ?? "unknown")")
        }
        if let c = claudeAccount {
            print("[Credentials 凭据] Claude: source=\(c.source.rawValue) email=\(c.email ?? "—") plan=\(c.subscriptionType ?? "—") expiresAt=\(c.expiresAt.map { "\($0)" } ?? "—") expiredGuess=\(c.expiredGuess) hasAccessToken=\(c.accessToken != nil)")
        } else {
            print("[Credentials 凭据] Claude 未加载: error=\(claudeError ?? "unknown")")
        }
        if let c = cursorAccount {
            print("[Credentials 凭据] Cursor: source=\(c.source.rawValue) email=\(c.email ?? "—") plan=\(c.planType ?? "—") expiredGuess=\(c.expiredGuess) hasAccessToken=\(c.accessToken != nil)")
        } else {
            print("[Credentials 凭据] Cursor 未加载: error=\(cursorError ?? "unknown")")
        }
        print("[Credentials 凭据] Antigravity: hubRunning=\(antigravityHubRunning)")
    }

    private func logQuotaSummary() {
        if let q = codexQuota {
            print("[Quota 额度] Codex: source=\(codexQuotaSource?.rawValue ?? "—") plan=\(q.planType ?? "—") \(format(q))")
        } else {
            print("[Quota 额度] Codex 拉取失败: error=\(codexQuotaError ?? "unknown")")
        }
        if let q = claudeQuota {
            print("[Quota 额度] Claude: source=\(claudeQuotaSource?.rawValue ?? "—") \(format(q))")
            if let opus = q.weeklyOpus { print("       └─ weeklyOpus=\(format(window: opus))") }
            if let sonnet = q.weeklySonnet { print("       └─ weeklySonnet=\(format(window: sonnet))") }
        } else {
            print("[Quota 额度] Claude 拉取失败: error=\(claudeQuotaError ?? "unknown")")
        }
        if !SettingsStore.shared.showCursor {
            print("[Quota 额度] Cursor 未启用")
        } else if let q = cursorQuota {
            print("[Quota 额度] Cursor: source=\(cursorQuotaSource?.rawValue ?? "—") plan=\(q.planType ?? "—") \(format(q))")
        } else {
            print("[Quota 额度] Cursor 拉取失败: error=\(cursorQuotaError ?? "unknown")")
        }
        if !SettingsStore.shared.showAntigravity {
            print("[Quota 额度] Antigravity 未启用")
        } else if let q = antigravityQuota {
            print("[Quota 额度] Antigravity: source=\(antigravityQuotaSource?.rawValue ?? "—") plan=\(q.planType ?? "—") \(format(q))")
        } else {
            print("[Quota 额度] Antigravity 拉取失败: error=\(antigravityQuotaError ?? "unknown")")
        }
    }

    private func format(_ q: QuotaSnapshot) -> String {
        let parts = [
            q.fiveHour.map { "5h=\(format(window: $0))" },
            q.weekly.map { "1w=\(format(window: $0))" },
            q.billingCycle.map { "cycle=\(format(window: $0))" },
            q.onDemand.map { "ondemand=\(format(window: $0))" },
            q.argonWeekly.map { "argon=\(format(window: $0))" },
            q.otherModels.map { "other=\(format(window: $0))" }
        ].compactMap { $0 }
        return parts.joined(separator: " ")
    }

    private func format(window w: QuotaWindow) -> String {
        let pct = String(format: "%.1f%% left", w.remainingPercent)
        let reset: String
        if let r = w.resetsAt {
            let mins = Int(r.timeIntervalSinceNow / 60)
            reset = mins > 0 ? "resets in ~\(mins)m" : "resets now"
        } else {
            reset = "resets ?"
        }
        return "\(pct) (\(reset))"
    }

    private func relativeAge(from date: Date) -> String {
        let seconds = max(0, Int(Date().timeIntervalSince(date)))
        if seconds < 60 { return "\(seconds)s" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes)m" }
        return "\(minutes / 60)h"
    }

    private func relativeAge(until date: Date) -> String {
        let seconds = max(0, Int(date.timeIntervalSince(Date())))
        if seconds < 60 { return "\(seconds)s" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes)m" }
        return "\(minutes / 60)h"
    }

    private func shortError(_ error: String) -> String {
        let oneLine = error.replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if oneLine.count <= 120 { return oneLine }
        return String(oneLine.prefix(117)) + "..."
    }
}
