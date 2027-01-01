import Foundation

struct StoredCredential: Codable {
    var accessToken: String
    var refreshToken: String
    var tokenType: String
    var expiry: Date?
    var idToken: String

    init(
        accessToken: String,
        refreshToken: String,
        tokenType: String = "Bearer",
        expiry: Date? = nil,
        idToken: String = ""
    ) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.tokenType = tokenType
        self.expiry = expiry
        self.idToken = idToken
    }
}

enum FamilyRole: String, Codable, CaseIterable, Identifiable {
    case none = ""
    case owner = "车主"
    case member = "成员"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .none: return "无"
        case .owner: return "车主"
        case .member: return "成员"
        }
    }
}

struct AccountRecord: Codable, Identifiable {
    let id: String
    var email: String
    var name: String
    var alias: String
    var groupName: String?
    var familyRole: String?
    var plan: String
    var needsReauth: Bool
    var quota: QuotaSnapshot?
    var quotaError: String
    var validationURL: String?
    var addedAt: Date

    var displayName: String {
        if !alias.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return alias
        }
        if !name.isEmpty { return name }
        if !email.isEmpty { return email }
        return id
    }

    var trimmedGroupName: String {
        (groupName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var resolvedRole: FamilyRole {
        FamilyRole(rawValue: familyRole ?? "") ?? .none
    }

    var avatarLetter: String {
        let ch = displayName.trimmingCharacters(in: .whitespacesAndNewlines).first
        return ch.map { String($0).uppercased() } ?? "A"
    }
}

struct QuotaSnapshot: Codable {
    let groups: [QuotaGroup]
    let fetchedAt: Date
}

struct QuotaGroup: Codable, Identifiable {
    let id: String
    let label: String
    let windows: [QuotaWindow]
}

struct QuotaWindow: Codable, Identifiable {
    var id: String { kind }
    let kind: String // "5h", "weekly", "extra"
    let remaining: Double
    let resetAt: Date?

    var title: String {
        switch kind {
        case "5h": return "5 小时"
        case "weekly": return "每周"
        default: return "额度"
        }
    }

    var percentText: String {
        let pct = Int((max(0, min(1, remaining)) * 100).rounded())
        return "\(pct)%"
    }
}

struct OAuthSession {
    let state: String
    let codeVerifier: String
    let redirectURI: String
    let authURL: URL
}

enum AppDateFormat {
    private static let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let isoPlain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func parseRFC3339(_ raw: String?) -> Date? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        return isoFractional.date(from: raw) ?? isoPlain.date(from: raw)
    }

    static func resetCountdown(to target: Date?, now: Date = Date()) -> String? {
        guard let target = target else { return nil }
        let seconds = Int(target.timeIntervalSince(now))
        if seconds <= 0 { return "即将重置" }
        let days = seconds / 86400
        let hours = (seconds % 86400) / 3600
        let mins = (seconds % 3600) / 60
        if days > 0 {
            return "\(days)d \(hours)h后重置"
        }
        if hours > 0 {
            return "\(hours)h \(mins)m后重置"
        }
        return "\(max(1, mins))m后重置"
    }

    static func relativeUpdated(from date: Date?, now: Date = Date()) -> String {
        guard let date = date else { return "未更新" }
        let diff = Int(now.timeIntervalSince(date))
        if diff < 60 { return "刚刚更新" }
        if diff < 3600 { return "\(diff / 60)分钟前更新" }
        if diff < 86400 { return "\(diff / 3600)小时前更新" }
        return "\(diff / 86400)天前更新"
    }
}
