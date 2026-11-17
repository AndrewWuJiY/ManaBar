import Foundation

enum CredentialSource: String, Sendable {
    case file
    case keychain
}

struct CodexAccount: Sendable, Equatable {
    var email: String?
    var planType: String?
    var accountId: String?
    var chatgptUserId: String?
    var lastRefresh: Date?
    var expiredGuess: Bool
    var rawClaimKeys: [String]
    /// 仅内存使用，不打印 / 不持久化到 UserDefaults
    var accessToken: String?
    var refreshToken: String?
    var idToken: String?
}

struct CursorAccount: Sendable, Equatable {
    var source: CredentialSource
    var email: String?
    var planType: String?
    var expiresAt: Date?
    var expiredGuess: Bool
    /// 仅内存使用,不打印 / 不持久化到 UserDefaults
    var accessToken: String?
}

/// Antigravity 账号信息。没有本地凭据可读:只来自 Gemini 桌面版本地服务的 GetUserStatus 响应,
/// 每次拉额度时一并更新。email 仅内存使用,不打印 / 不写缓存。
struct AntigravityAccount: Sendable, Equatable {
    var email: String?
    /// 如 "Google AI Pro"(userTier.name),缺失时回退 planInfo.planName。
    var planName: String?
}

struct ClaudeAccount: Sendable, Equatable {
    var source: CredentialSource
    var email: String?
    var subscriptionType: String?
    var expiresAt: Date?
    var expiredGuess: Bool
    /// 仅内存使用，不打印 / 不持久化到 UserDefaults
    var accessToken: String?
    var refreshToken: String?
}

enum CredentialError: Error, CustomStringConvertible {
    case fileNotFound(String)
    case invalidJSON(String)
    case keychainUnavailable(String)
    case decodeFailed(String)

    var description: String {
        switch self {
        case .fileNotFound(let p): return "file not found: \(p)"
        case .invalidJSON(let p): return "invalid JSON at: \(p)"
        case .keychainUnavailable(let m): return "keychain unavailable: \(m)"
        case .decodeFailed(let m): return "decode failed: \(m)"
        }
    }
}
