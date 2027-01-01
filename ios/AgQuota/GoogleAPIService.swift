import CryptoKit
import Foundation
import Security

enum GoogleAPIError: LocalizedError {
    case missingClientSecret
    case invalidInput(String)
    case reauthRequired(String)
    case validationRequired(String, String)
    case httpError(Int, String)
    case decodingError(String)

    var errorDescription: String? {
        switch self {
        case .missingClientSecret:
            return "未配置 OAuth client_secret（GOCSPX-...）。请先点右上角设置填入。"
        case .invalidInput(let msg):
            return msg
        case .reauthRequired(let msg):
            return msg
        case .validationRequired(let msg, _):
            return msg
        case .httpError(let code, let msg):
            return "请求失败 (HTTP \(code))：\(msg)"
        case .decodingError(let msg):
            return "解析失败：\(msg)"
        }
    }
}

enum GoogleAPIService {
    static let clientID = "1071006060591-tmhssin2h21lcre235vtolojh4g403ep.apps.googleusercontent.com"
    static let authEndpoint = "https://accounts.google.com/o/oauth2/v2/auth"
    static let tokenEndpoint = "https://oauth2.googleapis.com/token"
    static let userInfoEndpoint = "https://www.googleapis.com/oauth2/v2/userinfo"
    static let cloudCodeBase = "https://daily-cloudcode-pa.googleapis.com/v1internal"
    static let redirectURI = "http://127.0.0.1:51121/oauth-callback"
    static let scopes = [
        "openid",
        "email",
        "profile",
        "https://www.googleapis.com/auth/cloud-platform",
        "https://www.googleapis.com/auth/aicode",
        "https://www.googleapis.com/auth/cclog",
        "https://www.googleapis.com/auth/experimentsandconfigs"
    ].joined(separator: " ")

    // MARK: - PKCE OAuth

    static func makeOAuthSession() throws -> OAuthSession {
        let stateBytes = randomBytes(count: 16)
        let verifierBytes = randomBytes(count: 32)
        let state = stateBytes.map { String(format: "%02x", $0) }.joined()
        let verifier = base64URLEncode(verifierBytes)
        let challengeHash = SHA256.hash(data: Data(verifier.utf8))
        let challenge = base64URLEncode(Data(challengeHash))

        var components = URLComponents(string: authEndpoint)!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: scopes),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "select_account consent"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256")
        ]
        guard let url = components.url else {
            throw GoogleAPIError.invalidInput("无法生成 Google 授权链接")
        }
        return OAuthSession(
            state: state,
            codeVerifier: verifier,
            redirectURI: redirectURI,
            authURL: url
        )
    }

    static func extractAuthCode(from input: String, expectedState: String) throws -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw GoogleAPIError.invalidInput("请粘贴授权后的完整回调链接")
        }

        if trimmed.contains("://") || trimmed.contains("?") {
            let candidate = trimmed.contains("://") ? trimmed : "http://127.0.0.1/oauth-callback?\(trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "?")))"
            guard let comp = URLComponents(string: candidate), let items = comp.queryItems else {
                throw GoogleAPIError.invalidInput("回调链接格式不正确")
            }
            if let err = items.first(where: { $0.name == "error" })?.value, !err.isEmpty {
                throw GoogleAPIError.invalidInput("Google 授权返回错误：\(err)")
            }
            if let returnedState = items.first(where: { $0.name == "state" })?.value,
               !returnedState.isEmpty,
               returnedState != expectedState {
                throw GoogleAPIError.invalidInput("state 校验不一致，请重新生成授权链接")
            }
            guard let code = items.first(where: { $0.name == "code" })?.value, !code.isEmpty else {
                throw GoogleAPIError.invalidInput("回调链接里没有找到 code 参数")
            }
            return code
        }
        return trimmed
    }

    static func exchangeCode(
        code: String,
        session: OAuthSession,
        clientSecret: String
    ) async throws -> StoredCredential {
        let secret = clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !secret.isEmpty else { throw GoogleAPIError.missingClientSecret }

        let form: [String: String] = [
            "client_id": clientID,
            "client_secret": secret,
            "code": code,
            "code_verifier": session.codeVerifier,
            "grant_type": "authorization_code",
            "redirect_uri": session.redirectURI
        ]
        let (status, data) = try await postForm(url: tokenEndpoint, params: form)
        guard (200..<300).contains(status) else {
            let text = String(data: data, encoding: .utf8) ?? ""
            throw GoogleAPIError.httpError(status, String(text.prefix(240)))
        }
        return try parseTokenResponse(data: data, existingRefreshToken: "")
    }

    static func refreshToken(
        credential: StoredCredential,
        clientSecret: String
    ) async throws -> StoredCredential {
        let secret = clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !secret.isEmpty else { throw GoogleAPIError.missingClientSecret }
        guard !credential.refreshToken.isEmpty else {
            throw GoogleAPIError.reauthRequired("缺少 refresh_token，请重新登录")
        }

        let form: [String: String] = [
            "client_id": clientID,
            "client_secret": secret,
            "grant_type": "refresh_token",
            "refresh_token": credential.refreshToken
        ]
        let (status, data) = try await postForm(url: tokenEndpoint, params: form)
        let bodyText = String(data: data, encoding: .utf8) ?? ""
        if bodyText.contains("invalid_grant") {
            throw GoogleAPIError.reauthRequired("登录已失效（invalid_grant），请重新授权")
        }
        guard (200..<300).contains(status) else {
            throw GoogleAPIError.httpError(status, String(bodyText.prefix(200)))
        }
        return try parseTokenResponse(data: data, existingRefreshToken: credential.refreshToken, existingIDToken: credential.idToken)
    }

    // MARK: - Import Raw Token JSON

    static func parseImportedCredential(_ raw: String) throws -> StoredCredential {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "go-keyring-base64:"
        if trimmed.hasPrefix(prefix) {
            let b64 = String(trimmed.dropFirst(prefix.count))
            guard let decoded = Data(base64Encoded: b64),
                  let str = String(data: decoded, encoding: .utf8) else {
                throw GoogleAPIError.invalidInput("Base64 解码失败")
            }
            trimmed = str
        }
        guard let data = trimmed.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw GoogleAPIError.invalidInput("JSON 格式不正确")
        }

        let tokenDict = (json["token"] as? [String: Any]) ?? json
        let access = (tokenDict["access_token"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let refresh = (tokenDict["refresh_token"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let tokenType = (tokenDict["token_type"] as? String ?? "Bearer").trimmingCharacters(in: .whitespacesAndNewlines)
        let expiry = AppDateFormat.parseRFC3339(tokenDict["expiry"] as? String)
        let idToken = (json["id_token"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        guard !access.isEmpty || !refresh.isEmpty else {
            throw GoogleAPIError.invalidInput("缺少 access_token 和 refresh_token")
        }
        return StoredCredential(
            accessToken: access,
            refreshToken: refresh,
            tokenType: tokenType.isEmpty ? "Bearer" : tokenType,
            expiry: expiry,
            idToken: idToken
        )
    }

    // MARK: - Identity & Quota

    static func decodeJWTClaims(_ idToken: String) -> (id: String, email: String, name: String) {
        let parts = idToken.split(separator: ".")
        guard parts.count >= 2 else { return ("", "", "") }
        var seg = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = seg.count % 4
        if rem > 0 {
            seg.append(String(repeating: "=", count: 4 - rem))
        }
        guard let data = Data(base64Encoded: seg),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ("", "", "")
        }
        let id = (obj["sub"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let email = (obj["email"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let rawName = (obj["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return (id, email, rawName.isEmpty ? email : rawName)
    }

    static func fetchUserInfo(accessToken: String) async -> (id: String, email: String, name: String) {
        guard !accessToken.isEmpty, let url = URL(string: userInfoEndpoint) else {
            return ("", "", "")
        }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ("", "", "")
        }
        let id = (obj["id"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let email = (obj["email"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let rawName = (obj["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return (id, email, rawName.isEmpty ? email : rawName)
    }

    static func fetchQuota(accessToken: String) async throws -> (quota: QuotaSnapshot?, plan: String, error: Error?) {
        let userAgent = "ag-quota/1.0 (antigravity/hub/2.32.2)"
        let prodCloudCodeBase = "https://cloudcode-pa.googleapis.com/v1internal"

        // Plan tier and cloudaicompanionProject are fetched independently so tier
        // still updates even when quota returns HTTP 403.
        var plan = ""
        var projectID = ""
        if let (status, data) = try? await postJSON(
            url: cloudCodeBase + ":loadCodeAssist",
            accessToken: accessToken,
            userAgent: userAgent,
            body: ["metadata": ["ideType": "ANTIGRAVITY"]]
        ), (200..<300).contains(status) {
            let info = parseLoadCodeAssist(data: data)
            plan = info.plan
            projectID = info.projectID
        }

        // Try daily endpoint (with project if available, then empty body), then prod endpoint.
        var attempts: [(String, [String: Any])] = []
        if !projectID.isEmpty {
            attempts.append((cloudCodeBase + ":retrieveUserQuotaSummary", ["project": projectID]))
        }
        attempts.append((cloudCodeBase + ":retrieveUserQuotaSummary", [:]))
        if !projectID.isEmpty {
            attempts.append((prodCloudCodeBase + ":retrieveUserQuotaSummary", ["project": projectID]))
        } else {
            attempts.append((prodCloudCodeBase + ":retrieveUserQuotaSummary", [:]))
        }

        var firstError: Error?
        for (url, body) in attempts {
            do {
                let (status, data) = try await postJSON(
                    url: url,
                    accessToken: accessToken,
                    userAgent: userAgent,
                    body: body
                )
                if status == 401 {
                    return (nil, plan, GoogleAPIError.reauthRequired("Token 已过期或失效 (HTTP 401)"))
                }
                if (200..<300).contains(status) {
                    let groups = try parseQuotaSummary(data: data)
                    return (QuotaSnapshot(groups: groups, fetchedAt: Date()), plan, nil)
                }
                if firstError == nil {
                    let parsed = parseAPIError(data: data)
                    if let vURL = parsed.validationURL, !vURL.isEmpty {
                        let msg = parsed.message.isEmpty ? "需要验证账号后才能查看额度" : parsed.message
                        firstError = GoogleAPIError.validationRequired(msg, vURL)
                    } else {
                        let msg = parsed.message.isEmpty ? (String(data: data, encoding: .utf8) ?? "") : parsed.message
                        firstError = GoogleAPIError.httpError(status, String(msg.prefix(500)))
                    }
                }
            } catch {
                if firstError == nil { firstError = error }
            }
        }

        return (nil, plan, firstError ?? GoogleAPIError.httpError(0, "无法获取额度"))
    }

    // MARK: - Helpers

    private static func parseTokenResponse(
        data: Data,
        existingRefreshToken: String,
        existingIDToken: String = ""
    ) throws -> StoredCredential {
        struct TokenResponse: Decodable {
            let access_token: String?
            let refresh_token: String?
            let expires_in: Double?
            let token_type: String?
            let id_token: String?
        }
        guard let decoded = try? JSONDecoder().decode(TokenResponse.self, from: data),
              let access = decoded.access_token, !access.isEmpty else {
            throw GoogleAPIError.decodingError("token 响应缺少 access_token")
        }
        let expiry = decoded.expires_in.map { Date().addingTimeInterval($0) }
        return StoredCredential(
            accessToken: access,
            refreshToken: (decoded.refresh_token?.isEmpty == false ? decoded.refresh_token! : existingRefreshToken),
            tokenType: decoded.token_type ?? "Bearer",
            expiry: expiry,
            idToken: (decoded.id_token?.isEmpty == false ? decoded.id_token! : existingIDToken)
        )
    }

    private static func parseAPIError(data: Data) -> (message: String, validationURL: String?) {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let err = root["error"] as? [String: Any] else {
            return ("", nil)
        }
        var message = (err["message"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var foundURL: String?

        if let details = err["details"] as? [[String: Any]] {
            for item in details {
                if let meta = item["metadata"] as? [String: Any] {
                    for key in ["validation_url", "validationUrl", "appeal_url", "appealUrl", "verification_url", "url"] {
                        if let u = meta[key] as? String, u.hasPrefix("http") {
                            foundURL = u
                            break
                        }
                    }
                    if message.isEmpty, let msg = meta["validation_error_message"] as? String, !msg.isEmpty {
                        message = msg
                    } else if let extra = meta["validation_error_message"] as? String, !extra.isEmpty, !message.contains(extra) {
                        message = "\(message)\n\(extra)"
                    }
                }
                if foundURL == nil, let links = item["links"] as? [[String: Any]] {
                    for link in links {
                        let desc = (link["description"] as? String ?? "").lowercased()
                        if let u = link["url"] as? String, u.hasPrefix("http"),
                           (desc.contains("verify") || desc.contains("appeal") || u.contains("verify") || u.contains("validation")) {
                            foundURL = u
                            break
                        }
                    }
                }
                if foundURL != nil { break }
            }
        }
        return (message, foundURL)
    }

    private static func parseLoadCodeAssist(data: Data) -> (plan: String, projectID: String) {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ("", "")
        }
        let paidID = (obj["paidTier"] as? [String: Any])?["id"] as? String ?? ""
        let curID = (obj["currentTier"] as? [String: Any])?["id"] as? String ?? ""
        let rawTier = !paidID.isEmpty ? paidID : curID
        let lower = rawTier.lowercased()
        let plan: String
        if lower.contains("ultra") {
            plan = "ULTRA"
        } else if lower.contains("pro") {
            plan = "PRO"
        } else if !lower.isEmpty {
            plan = "FREE"
        } else {
            plan = ""
        }

        var projectID = ""
        if let pStr = obj["cloudaicompanionProject"] as? String {
            projectID = pStr.trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let pObj = obj["cloudaicompanionProject"] as? [String: Any],
                  let pid = pObj["id"] as? String {
            projectID = pid.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return (plan, projectID)
    }

    private static func parseQuotaSummary(data: Data) throws -> [QuotaGroup] {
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
        guard let decoded = try? JSONDecoder().decode(Summary.self, from: data) else {
            throw GoogleAPIError.decodingError("额度接口 JSON 结构异常")
        }
        var result: [QuotaGroup] = []
        for g in decoded.groups ?? [] {
            var label = (g.displayName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let low = label.lowercased()
            var gid = low.isEmpty ? "other" : low
            if low.contains("argon") {
                label = "Argon"
                gid = "argon"
            } else if low.contains("gemini") {
                label = "Gemini"
                gid = "gemini"
            } else if low.contains("claude") {
                label = "Claude"
                gid = "claude"
            }

            var windows: [QuotaWindow] = []
            for bk in g.buckets ?? [] {
                // Proto3 JSON omits 0.0, so nil remainingFraction means exhausted.
                let rem = max(0.0, min(1.0, bk.remainingFraction ?? 0.0))
                let wLow = (bk.window ?? "").lowercased()
                let idLow = (bk.id ?? "").lowercased()
                let kind: String
                if wLow.contains("5h") {
                    kind = "5h"
                } else if wLow.contains("week") || idLow.contains("weekly") {
                    kind = "weekly"
                } else {
                    kind = "extra"
                }
                let resetAt = AppDateFormat.parseRFC3339(bk.resetTime)
                windows.append(QuotaWindow(kind: kind, remaining: rem, resetAt: resetAt))
            }
            if !windows.isEmpty {
                let order: [String: Int] = ["5h": 0, "weekly": 1, "extra": 2]
                windows.sort { (order[$0.kind] ?? 9) < (order[$1.kind] ?? 9) }
                result.append(QuotaGroup(id: gid, label: label, windows: windows))
            }
        }
        return result
    }

    private static func postForm(url urlString: String, params: [String: String]) async throws -> (Int, Data) {
        guard let url = URL(string: urlString) else {
            throw GoogleAPIError.invalidInput("无效 URL")
        }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=?")
        let body = params.map { key, value in
            let ek = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let ev = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(ek)=\(ev)"
        }.joined(separator: "&")
        req.httpBody = Data(body.utf8)

        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        return (code, data)
    }

    private static func postJSON(
        url urlString: String,
        accessToken: String,
        userAgent: String,
        body: [String: Any]
    ) async throws -> (Int, Data) {
        guard let url = URL(string: urlString) else {
            throw GoogleAPIError.invalidInput("无效 URL")
        }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.httpMethod = "POST"
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        return (code, data)
    }

    private static func randomBytes(count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        return Data(bytes)
    }

    private static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
