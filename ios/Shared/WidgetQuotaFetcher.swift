import Foundation

enum WidgetQuotaFetcher {
    private static let clientID = "1071006060591-tmhssin2h21lcre235vtolojh4g403ep.apps.googleusercontent.com"
    private static let tokenEndpoint = "https://oauth2.googleapis.com/token"
    private static let dailyBase = "https://daily-cloudcode-pa.googleapis.com/v1internal"
    private static let prodBase = "https://cloudcode-pa.googleapis.com/v1internal"
    private static let userAgent = "ag-quota/1.0 (antigravity/hub/2.32.2)"

    /// Refreshes up to the top 8 accounts in the cached snapshot if stale (> 15 min)
    /// and background auto-refresh is enabled. Keeps cached bars if any account fails offline.
    static func refreshIfNeeded(minInterval: TimeInterval = 15 * 60) async -> WidgetBundleSnapshot? {
        guard let existing = WidgetBridge.loadSnapshot(), !existing.accounts.isEmpty else {
            return WidgetBridge.loadSnapshot()
        }
        guard var auth = WidgetBridge.loadAuthBundle(), auth.autoRefreshEnabled else {
            return existing
        }
        if Date().timeIntervalSince(existing.updatedAt) < minInterval {
            return existing
        }

        let maxCount = min(existing.accounts.count, 8)
        var updatedAccounts = existing.accounts
        var anyChanged = false
        var authChanged = false

        for idx in 0..<maxCount {
            let acc = updatedAccounts[idx]
            guard var cred = auth.credentials[acc.id] else { continue }

            // Refresh access_token proactively if expiring within 5 minutes
            let needsTokenRefresh: Bool = {
                if cred.accessToken.isEmpty { return true }
                if let exp = cred.expiry {
                    return exp.timeIntervalSinceNow < 300
                }
                return false
            }()

            if needsTokenRefresh && !cred.refreshToken.isEmpty && !auth.clientSecret.isEmpty {
                if let refreshed = await refreshAccessToken(cred: cred, clientSecret: auth.clientSecret) {
                    cred = refreshed
                    auth.credentials[acc.id] = cred
                    authChanged = true
                }
            }
            guard !cred.accessToken.isEmpty else { continue }

            var fetched = await fetchOne(accessToken: cred.accessToken)
            // Retry once after token refresh on HTTP 401
            if fetched.unauthorized && !cred.refreshToken.isEmpty && !auth.clientSecret.isEmpty {
                if let refreshed = await refreshAccessToken(cred: cred, clientSecret: auth.clientSecret) {
                    cred = refreshed
                    auth.credentials[acc.id] = cred
                    authChanged = true
                    fetched = await fetchOne(accessToken: cred.accessToken)
                }
            }

            if let groups = fetched.groups {
                updatedAccounts[idx] = WidgetAccountSnapshot(
                    id: acc.id,
                    displayName: acc.displayName,
                    avatarLetter: acc.avatarLetter,
                    plan: fetched.plan.isEmpty ? acc.plan : fetched.plan,
                    groupName: acc.groupName,
                    familyRole: acc.familyRole,
                    groups: groups,
                    fetchedAt: Date(),
                    hasError: false
                )
                anyChanged = true
            }
        }

        if authChanged {
            WidgetBridge.saveAuthBundle(auth)
        }
        if anyChanged {
            let fresh = WidgetBundleSnapshot(
                updatedAt: Date(),
                accounts: updatedAccounts,
                autoRefreshEnabled: auth.autoRefreshEnabled,
                theme: existing.theme
            )
            WidgetBridge.saveSnapshot(fresh)
            return fresh
        }
        return existing
    }

    private static func refreshAccessToken(
        cred: WidgetCredentialRecord,
        clientSecret: String
    ) async -> WidgetCredentialRecord? {
        guard let url = URL(string: tokenEndpoint) else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=?")
        let params: [String: String] = [
            "client_id": clientID,
            "client_secret": clientSecret,
            "grant_type": "refresh_token",
            "refresh_token": cred.refreshToken
        ]
        let body = params.map { k, v in
            let ek = k.addingPercentEncoding(withAllowedCharacters: allowed) ?? k
            let ev = v.addingPercentEncoding(withAllowedCharacters: allowed) ?? v
            return "\(ek)=\(ev)"
        }.joined(separator: "&")
        req.httpBody = Data(body.utf8)

        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let newAccess = obj["access_token"] as? String, !newAccess.isEmpty else {
            return nil
        }
        let expiresIn = obj["expires_in"] as? Double
        return WidgetCredentialRecord(
            accessToken: newAccess,
            refreshToken: (obj["refresh_token"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? cred.refreshToken,
            expiry: expiresIn.map { Date().addingTimeInterval($0) }
        )
    }

    private static func fetchOne(accessToken: String) async -> (groups: [WidgetQuotaGroup]?, plan: String, unauthorized: Bool) {
        var plan = ""
        var projectID = ""

        if let (st, data) = await postJSON(
            url: dailyBase + ":loadCodeAssist",
            accessToken: accessToken,
            body: ["metadata": ["ideType": "ANTIGRAVITY"]]
        ), (200..<300).contains(st),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let paidID = (obj["paidTier"] as? [String: Any])?["id"] as? String ?? ""
            let curID = (obj["currentTier"] as? [String: Any])?["id"] as? String ?? ""
            let lower = (!paidID.isEmpty ? paidID : curID).lowercased()
            if lower.contains("ultra") { plan = "ULTRA" }
            else if lower.contains("pro") { plan = "PRO" }
            else if !lower.isEmpty { plan = "FREE" }

            if let pStr = obj["cloudaicompanionProject"] as? String {
                projectID = pStr.trimmingCharacters(in: .whitespacesAndNewlines)
            } else if let pObj = obj["cloudaicompanionProject"] as? [String: Any],
                      let pid = pObj["id"] as? String {
                projectID = pid.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        var attempts: [(String, [String: Any])] = []
        if !projectID.isEmpty {
            attempts.append((dailyBase + ":retrieveUserQuotaSummary", ["project": projectID]))
        }
        attempts.append((dailyBase + ":retrieveUserQuotaSummary", [:]))
        if !projectID.isEmpty {
            attempts.append((prodBase + ":retrieveUserQuotaSummary", ["project": projectID]))
        }

        for (url, body) in attempts {
            guard let (st, data) = await postJSON(url: url, accessToken: accessToken, body: body) else {
                continue
            }
            if st == 401 {
                return (nil, plan, true)
            }
            if (200..<300).contains(st), let groups = parseQuotaGroups(data: data) {
                return (groups, plan, false)
            }
        }
        return (nil, plan, false)
    }

    private static func postJSON(url urlString: String, accessToken: String, body: [String: Any]) async -> (Int, Data)? {
        guard let url = URL(string: urlString),
              let bodyData = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.httpMethod = "POST"
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.httpBody = bodyData

        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse else {
            return nil
        }
        return (http.statusCode, data)
    }

    private static func parseQuotaGroups(data: Data) -> [WidgetQuotaGroup]? {
        struct Bucket: Decodable {
            let id: String?
            let window: String?
            let remainingFraction: Double?
            let resetTime: String?
        }
        struct RawGroup: Decodable {
            let displayName: String?
            let buckets: [Bucket]?
        }
        struct Summary: Decodable {
            let groups: [RawGroup]?
        }
        guard let decoded = try? JSONDecoder().decode(Summary.self, from: data) else { return nil }

        let isoFrac = ISO8601DateFormatter()
        isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoPlain = ISO8601DateFormatter()
        isoPlain.formatOptions = [.withInternetDateTime]

        var result: [WidgetQuotaGroup] = []
        for g in decoded.groups ?? [] {
            var label = (g.displayName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let low = label.lowercased()
            var gid = low.isEmpty ? "other" : low
            if low.contains("argon") { label = "Argon"; gid = "argon" }
            else if low.contains("gemini") { label = "Gemini"; gid = "gemini" }
            else if low.contains("claude") { label = "Claude"; gid = "claude" }

            var windows: [WidgetQuotaWindow] = []
            for bk in g.buckets ?? [] {
                let rem = max(0.0, min(1.0, bk.remainingFraction ?? 0.0))
                let wLow = (bk.window ?? "").lowercased()
                let idLow = (bk.id ?? "").lowercased()
                let kind: String
                if wLow.contains("5h") { kind = "5h" }
                else if wLow.contains("week") || idLow.contains("weekly") { kind = "weekly" }
                else { kind = "extra" }
                var resetAt: Date?
                if let rt = bk.resetTime?.trimmingCharacters(in: .whitespacesAndNewlines), !rt.isEmpty {
                    resetAt = isoFrac.date(from: rt) ?? isoPlain.date(from: rt)
                }
                windows.append(WidgetQuotaWindow(kind: kind, remaining: rem, resetAt: resetAt))
            }
            if !windows.isEmpty {
                let order: [String: Int] = ["5h": 0, "weekly": 1, "extra": 2]
                windows.sort { (order[$0.kind] ?? 9) < (order[$1.kind] ?? 9) }
                result.append(WidgetQuotaGroup(id: gid, label: label, windows: windows))
            }
        }
        return result
    }
}
