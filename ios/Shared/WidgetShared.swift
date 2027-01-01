import Foundation
import Security

struct WidgetQuotaWindow: Codable, Identifiable {
    var id: String { kind }
    let kind: String
    let remaining: Double
    let resetAt: Date?

    var shortTitle: String {
        switch kind {
        case "5h": return "5h"
        case "weekly": return "周"
        default: return "额"
        }
    }

    var percentText: String {
        let pct = Int((max(0, min(1, remaining)) * 100).rounded())
        return "\(pct)%"
    }
}

struct WidgetQuotaGroup: Codable, Identifiable {
    let id: String
    let label: String
    let windows: [WidgetQuotaWindow]
}

struct WidgetAccountSnapshot: Codable, Identifiable {
    let id: String
    let displayName: String
    let avatarLetter: String
    let plan: String
    let groupName: String
    let familyRole: String
    let groups: [WidgetQuotaGroup]
    let fetchedAt: Date?
    let hasError: Bool
}

enum WidgetTheme: String, Codable, CaseIterable, Identifiable {
    case auto = "auto"
    case starry = "starry"
    case obsidian = "obsidian"
    case clearGlass = "clearGlass"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: return "跟随系统"
        case .starry: return "深邃星空（配暗色壁纸）"
        case .obsidian: return "暗夜磨砂（百搭深色）"
        case .clearGlass: return "通透玻璃"
        }
    }
}

struct WidgetBundleSnapshot: Codable {
    let updatedAt: Date
    let accounts: [WidgetAccountSnapshot]
    var autoRefreshEnabled: Bool?
    var theme: String?
}

struct WidgetCredentialRecord: Codable {
    var accessToken: String
    var refreshToken: String
    var expiry: Date?
}

struct WidgetAuthBundle: Codable {
    let clientSecret: String
    var credentials: [String: WidgetCredentialRecord]
    let autoRefreshEnabled: Bool
}

enum WidgetBridge {
    private static let fileName = "agquota_widget_snapshot.json"
    private static let keychainService = "com.ddq1999.agquota.widget"
    private static let keychainAccount = "snapshot_v1"
    private static let authKeychainAccount = "auth_bundle_v1"

    /// Auto-discovers entitlements embedded by signing tools (e.g. 全能签) so the
    /// main app and widget extension always agree on the same shared container
    /// regardless of which .p12 certificate / Team ID is used.
    private static func readEmbeddedEntitlements() -> (appGroups: [String], keychainGroups: [String], teamPrefix: String?) {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let startRange = data.range(of: Data("<plist".utf8)),
              let endRange = data.range(of: Data("</plist>".utf8), in: startRange.lowerBound..<data.endIndex) else {
            return ([], [], nil)
        }
        let plistData = data.subdata(in: startRange.lowerBound..<endRange.upperBound)
        guard let plist = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any] else {
            return ([], [], nil)
        }
        let entitlements = plist["Entitlements"] as? [String: Any]
        let rawAppGroups = entitlements?["com.apple.security.application-groups"] as? [String] ?? []
        let rawKeychainGroups = entitlements?["keychain-access-groups"] as? [String] ?? []
        let prefixes = plist["ApplicationIdentifierPrefix"] as? [String] ?? []
        return (rawAppGroups, rawKeychainGroups, prefixes.first)
    }

    private static func resolvedAppGroupURL() -> URL? {
        let info = readEmbeddedEntitlements()
        var candidates: [String] = []
        for g in info.appGroups {
            if g.contains("*") {
                candidates.append("group.com.ddq1999.agquota")
            } else if !g.isEmpty {
                candidates.append(g)
            }
        }
        if !candidates.contains("group.com.ddq1999.agquota") {
            candidates.append("group.com.ddq1999.agquota")
        }
        for groupID in candidates {
            if let dir = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID) {
                return dir.appendingPathComponent(fileName)
            }
        }
        return nil
    }

    private static func resolvedSharedKeychainGroup() -> String? {
        let info = readEmbeddedEntitlements()
        for kg in info.keychainGroups {
            if kg.hasSuffix(".*"), let team = info.teamPrefix, !team.isEmpty {
                return "\(team).com.ddq1999.agquota.widget"
            }
            if !kg.isEmpty && !kg.contains("*") {
                return kg
            }
        }
        if let team = info.teamPrefix, !team.isEmpty {
            return "\(team).com.ddq1999.agquota.widget"
        }
        return nil
    }

    static func saveSnapshot(_ snapshot: WidgetBundleSnapshot) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(snapshot) else { return }

        // Channel 1: Shared App Group file container (if certificate provides App Groups)
        if let fileURL = resolvedAppGroupURL() {
            try? data.write(to: fileURL, options: .atomic)
        }

        // Channel 2: Shared Keychain Access Group (works with wildcard keychain-access-groups)
        if let accessGroup = resolvedSharedKeychainGroup() {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: keychainService,
                kSecAttrAccount as String: keychainAccount,
                kSecAttrAccessGroup as String: accessGroup
            ]
            SecItemDelete(query as CFDictionary)
            var attrs = query
            attrs[kSecValueData as String] = data
            attrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            SecItemAdd(attrs as CFDictionary, nil)
        }
    }

    static func loadSnapshot() -> WidgetBundleSnapshot? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        // Channel 1: App Group file
        if let fileURL = resolvedAppGroupURL(),
           let data = try? Data(contentsOf: fileURL),
           let decoded = try? decoder.decode(WidgetBundleSnapshot.self, from: data) {
            return decoded
        }

        // Channel 2: Shared Keychain
        if let accessGroup = resolvedSharedKeychainGroup() {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: keychainService,
                kSecAttrAccount as String: keychainAccount,
                kSecAttrAccessGroup as String: accessGroup,
                kSecReturnData as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne
            ]
            var result: AnyObject?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            if status == errSecSuccess,
               let data = result as? Data,
               let decoded = try? decoder.decode(WidgetBundleSnapshot.self, from: data) {
                return decoded
            }
        }
        return nil
    }

    /// Auth tokens for background widget refresh are stored ONLY in iOS Shared Keychain
    /// (never written to plaintext App Group files).
    static func saveAuthBundle(_ bundle: WidgetAuthBundle) {
        guard let accessGroup = resolvedSharedKeychainGroup() else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(bundle) else { return }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: authKeychainAccount,
            kSecAttrAccessGroup as String: accessGroup
        ]
        SecItemDelete(query as CFDictionary)
        var attrs = query
        attrs[kSecValueData as String] = data
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(attrs as CFDictionary, nil)
    }

    static func loadAuthBundle() -> WidgetAuthBundle? {
        guard let accessGroup = resolvedSharedKeychainGroup() else { return nil }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: authKeychainAccount,
            kSecAttrAccessGroup as String: accessGroup,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(WidgetAuthBundle.self, from: data)
    }
}
