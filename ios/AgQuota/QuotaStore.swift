import CryptoKit
import Foundation
import WidgetKit

@MainActor
final class QuotaStore: ObservableObject {
    @Published var accounts: [AccountRecord] = []
    @Published var isRefreshing = false
    @Published var refreshProgressText: String = ""
    @Published var globalError: String?
    @Published var clientSecret: String {
        didSet {
            KeychainStore.saveString(clientSecret.trimmingCharacters(in: .whitespacesAndNewlines), account: secretKey)
            syncWidgetAuthBundle()
        }
    }
    @Published var widgetAutoRefresh: Bool {
        didSet {
            UserDefaults.standard.set(widgetAutoRefresh, forKey: widgetAutoRefreshKey)
            syncWidgetSnapshot()
        }
    }
    @Published var widgetTheme: WidgetTheme {
        didSet {
            UserDefaults.standard.set(widgetTheme.rawValue, forKey: widgetThemeKey)
            syncWidgetSnapshot()
        }
    }

    private let accountsMetaKey = "agquota.accounts.meta"
    private let secretKey = "agquota.oauth.clientSecret"
    private let widgetAutoRefreshKey = "agquota.widget.autoRefresh"
    private let widgetThemeKey = "agquota.widget.theme"

    init() {
        if UserDefaults.standard.object(forKey: widgetAutoRefreshKey) == nil {
            self.widgetAutoRefresh = true
        } else {
            self.widgetAutoRefresh = UserDefaults.standard.bool(forKey: widgetAutoRefreshKey)
        }
        let savedTheme = UserDefaults.standard.string(forKey: widgetThemeKey) ?? WidgetTheme.auto.rawValue
        self.widgetTheme = WidgetTheme(rawValue: savedTheme) ?? .auto

        let savedSecret = KeychainStore.readString(account: secretKey) ?? ""
        if !savedSecret.isEmpty {
            self.clientSecret = savedSecret
        } else {
            let bundled = (Bundle.main.object(forInfoDictionaryKey: "AGClientSecret") as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            self.clientSecret = bundled
        }

        if let loaded: [AccountRecord] = KeychainStore.readCodable([AccountRecord].self, account: accountsMetaKey) {
            self.accounts = loaded
            syncWidgetSnapshot()
        }
    }

    var hasClientSecret: Bool {
        !clientSecret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var existingGroupNames: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for acc in accounts {
            let g = acc.trimmedGroupName
            if !g.isEmpty && !seen.contains(g) {
                seen.insert(g)
                result.append(g)
            }
        }
        return result
    }

    private func credentialKey(for id: String) -> String {
        "agquota.cred.\(id)"
    }

    private func persistAccounts() {
        KeychainStore.saveCodable(accounts, account: accountsMetaKey)
        syncWidgetSnapshot()
    }

    private func syncWidgetSnapshot() {
        let widgetAccounts = accounts.map { acc in
            WidgetAccountSnapshot(
                id: acc.id,
                displayName: acc.displayName,
                avatarLetter: acc.avatarLetter,
                plan: acc.plan,
                groupName: acc.trimmedGroupName,
                familyRole: acc.resolvedRole.rawValue,
                groups: (acc.quota?.groups ?? []).map { g in
                    WidgetQuotaGroup(
                        id: g.id,
                        label: g.label,
                        windows: g.windows.map { w in
                            WidgetQuotaWindow(kind: w.kind, remaining: w.remaining, resetAt: w.resetAt)
                        }
                    )
                },
                fetchedAt: acc.quota?.fetchedAt,
                hasError: acc.needsReauth || !acc.quotaError.isEmpty
            )
        }
        WidgetBridge.saveSnapshot(WidgetBundleSnapshot(
            updatedAt: Date(),
            accounts: widgetAccounts,
            autoRefreshEnabled: widgetAutoRefresh,
            theme: widgetTheme.rawValue
        ))
        syncWidgetAuthBundle()
        WidgetCenter.shared.reloadAllTimelines()
    }

    private func syncWidgetAuthBundle() {
        var creds: [String: WidgetCredentialRecord] = [:]
        if widgetAutoRefresh {
            for acc in accounts.prefix(8) {
                if let cred: StoredCredential = KeychainStore.readCodable(StoredCredential.self, account: credentialKey(for: acc.id)) {
                    creds[acc.id] = WidgetCredentialRecord(
                        accessToken: cred.accessToken,
                        refreshToken: cred.refreshToken,
                        expiry: cred.expiry
                    )
                }
            }
        }
        WidgetBridge.saveAuthBundle(WidgetAuthBundle(
            clientSecret: widgetAutoRefresh ? clientSecret.trimmingCharacters(in: .whitespacesAndNewlines) : "",
            credentials: creds,
            autoRefreshEnabled: widgetAutoRefresh
        ))
    }

    func addWithCredential(
        _ initialCred: StoredCredential,
        alias: String,
        groupName: String = "",
        familyRole: FamilyRole = .none
    ) async throws {
        var cred = initialCred
        var claims = GoogleAPIService.decodeJWTClaims(cred.idToken)

        if (claims.id.isEmpty || claims.email.isEmpty) && !cred.accessToken.isEmpty {
            let fetched = await GoogleAPIService.fetchUserInfo(accessToken: cred.accessToken)
            if !fetched.id.isEmpty { claims.id = fetched.id }
            if !fetched.email.isEmpty { claims.email = fetched.email }
            if !fetched.name.isEmpty { claims.name = fetched.name }
        }

        // If access token was missing or expired during import, try refreshing first.
        if cred.accessToken.isEmpty && !cred.refreshToken.isEmpty && hasClientSecret {
            cred = try await GoogleAPIService.refreshToken(credential: cred, clientSecret: clientSecret)
            let fetched = await GoogleAPIService.fetchUserInfo(accessToken: cred.accessToken)
            if !fetched.id.isEmpty { claims.id = fetched.id }
            if !fetched.email.isEmpty { claims.email = fetched.email }
            if !fetched.name.isEmpty { claims.name = fetched.name }
        }

        let id: String
        if !claims.id.isEmpty {
            id = claims.id
        } else {
            let seed = !claims.email.isEmpty ? claims.email : (cred.refreshToken.isEmpty ? cred.accessToken : cred.refreshToken)
            let digest = SHA256.hash(data: Data(seed.utf8)).prefix(8)
            id = "ag-" + digest.map { String(format: "%02x", $0) }.joined()
        }

        KeychainStore.saveCodable(cred, account: credentialKey(for: id))

        let trimmedAlias = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedGroup = groupName.trimmingCharacters(in: .whitespacesAndNewlines)
        if let idx = accounts.firstIndex(where: { $0.id == id }) {
            accounts[idx].email = claims.email.isEmpty ? accounts[idx].email : claims.email
            accounts[idx].name = claims.name.isEmpty ? accounts[idx].name : claims.name
            if !trimmedAlias.isEmpty { accounts[idx].alias = trimmedAlias }
            if !trimmedGroup.isEmpty { accounts[idx].groupName = trimmedGroup }
            if familyRole != .none { accounts[idx].familyRole = familyRole.rawValue }
            accounts[idx].needsReauth = false
            accounts[idx].quotaError = ""
            accounts[idx].validationURL = nil
        } else {
            accounts.append(AccountRecord(
                id: id,
                email: claims.email,
                name: claims.name,
                alias: trimmedAlias,
                groupName: trimmedGroup.isEmpty ? nil : trimmedGroup,
                familyRole: familyRole == .none ? nil : familyRole.rawValue,
                plan: "",
                needsReauth: false,
                quota: nil,
                quotaError: "",
                validationURL: nil,
                addedAt: Date()
            ))
        }
        persistAccounts()
        await refreshAccount(id: id)
    }

    func renameAccount(id: String, alias: String) {
        guard let idx = accounts.firstIndex(where: { $0.id == id }) else { return }
        accounts[idx].alias = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        persistAccounts()
    }

    func updateAccountMeta(id: String, alias: String, groupName: String, role: FamilyRole) {
        guard let idx = accounts.firstIndex(where: { $0.id == id }) else { return }
        let trimmedGroup = groupName.trimmingCharacters(in: .whitespacesAndNewlines)
        accounts[idx].alias = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        accounts[idx].groupName = trimmedGroup.isEmpty ? nil : trimmedGroup
        accounts[idx].familyRole = role == .none ? nil : role.rawValue
        persistAccounts()
    }

    func moveAccounts(from source: IndexSet, to destination: Int) {
        accounts.move(fromOffsets: source, toOffset: destination)
        persistAccounts()
    }

    func moveAccount(fromID: String, toID: String) {
        guard fromID != toID,
              let fromIndex = accounts.firstIndex(where: { $0.id == fromID }),
              let toIndex = accounts.firstIndex(where: { $0.id == toID }) else { return }
        accounts.move(
            fromOffsets: IndexSet(integer: fromIndex),
            toOffset: toIndex > fromIndex ? toIndex + 1 : toIndex
        )
        persistAccounts()
    }

    func deleteAccount(id: String) {
        accounts.removeAll { $0.id == id }
        KeychainStore.delete(account: credentialKey(for: id))
        persistAccounts()
    }

    func makeBackupPayload() -> BackupPayload {
        var items: [BackupAccountItem] = []
        for rec in accounts {
            if let cred: StoredCredential = KeychainStore.readCodable(StoredCredential.self, account: credentialKey(for: rec.id)) {
                items.append(BackupAccountItem(record: rec, credential: cred))
            }
        }
        return BackupPayload(
            version: 1,
            exportedAt: Date(),
            clientSecret: clientSecret.trimmingCharacters(in: .whitespacesAndNewlines),
            accounts: items
        )
    }

    func restoreBackup(_ payload: BackupPayload, replaceExisting: Bool) -> Int {
        if !payload.clientSecret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            clientSecret = payload.clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if replaceExisting {
            for old in accounts {
                KeychainStore.delete(account: credentialKey(for: old.id))
            }
            accounts = []
        }

        var restoredCount = 0
        for item in payload.accounts {
            let rec = item.record
            KeychainStore.saveCodable(item.credential, account: credentialKey(for: rec.id))
            if let idx = accounts.firstIndex(where: { $0.id == rec.id }) {
                accounts[idx] = rec
            } else {
                accounts.append(rec)
            }
            restoredCount += 1
        }
        persistAccounts()
        return restoredCount
    }

    func refreshAll() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        globalError = nil
        let ids = accounts.map(\.id)
        let total = ids.count
        for (idx, id) in ids.enumerated() {
            refreshProgressText = "正在刷新 \(idx + 1)/\(total)"
            await refreshAccount(id: id)
        }
        refreshProgressText = ""
        isRefreshing = false
    }

    func refreshAccount(id: String) async {
        guard let idx = accounts.firstIndex(where: { $0.id == id }) else { return }
        guard var cred: StoredCredential = KeychainStore.readCodable(StoredCredential.self, account: credentialKey(for: id)) else {
            accounts[idx].needsReauth = true
            accounts[idx].quotaError = "本地凭据丢失，请重新添加"
            persistAccounts()
            return
        }

        // Refresh access token proactively if expiring within 5 minutes.
        let needsRefresh: Bool = {
            if cred.accessToken.isEmpty { return true }
            if let expiry = cred.expiry {
                return expiry.timeIntervalSinceNow < 300
            }
            return false
        }()

        if needsRefresh && !cred.refreshToken.isEmpty {
            if hasClientSecret {
                do {
                    cred = try await GoogleAPIService.refreshToken(credential: cred, clientSecret: clientSecret)
                    KeychainStore.saveCodable(cred, account: credentialKey(for: id))
                } catch GoogleAPIError.reauthRequired(let msg) {
                    accounts[idx].needsReauth = true
                    accounts[idx].quotaError = msg
                    persistAccounts()
                    return
                } catch {
                    accounts[idx].quotaError = error.localizedDescription
                }
            }
        }

        let result = (try? await GoogleAPIService.fetchQuota(accessToken: cred.accessToken)) ?? (nil, "", GoogleAPIError.httpError(0, "网络请求失败"))
        if let curIdx = accounts.firstIndex(where: { $0.id == id }), !result.plan.isEmpty {
            accounts[curIdx].plan = result.plan
        }

        if let quota = result.quota {
            guard let curIdx = accounts.firstIndex(where: { $0.id == id }) else { return }
            accounts[curIdx].quota = quota
            accounts[curIdx].needsReauth = false
            accounts[curIdx].quotaError = ""
            accounts[curIdx].validationURL = nil
            persistAccounts()
            return
        }

        if let err = result.error {
            switch err {
            case GoogleAPIError.validationRequired(let msg, let url):
                guard let curIdx = accounts.firstIndex(where: { $0.id == id }) else { return }
                accounts[curIdx].needsReauth = false
                accounts[curIdx].quotaError = msg
                accounts[curIdx].validationURL = url
                persistAccounts()
            case GoogleAPIError.reauthRequired(let msg):
                if !cred.refreshToken.isEmpty && hasClientSecret {
                    do {
                        cred = try await GoogleAPIService.refreshToken(credential: cred, clientSecret: clientSecret)
                        KeychainStore.saveCodable(cred, account: credentialKey(for: id))
                        let retry = try await GoogleAPIService.fetchQuota(accessToken: cred.accessToken)
                        guard let curIdx = accounts.firstIndex(where: { $0.id == id }) else { return }
                        if !retry.plan.isEmpty { accounts[curIdx].plan = retry.plan }
                        if let quota = retry.quota {
                            accounts[curIdx].quota = quota
                            accounts[curIdx].needsReauth = false
                            accounts[curIdx].quotaError = ""
                            accounts[curIdx].validationURL = nil
                        } else if let rErr = retry.error {
                            switch rErr {
                            case GoogleAPIError.validationRequired(let vMsg, let vURL):
                                accounts[curIdx].needsReauth = false
                                accounts[curIdx].quotaError = vMsg
                                accounts[curIdx].validationURL = vURL
                            case GoogleAPIError.reauthRequired(let reMsg):
                                accounts[curIdx].needsReauth = true
                                accounts[curIdx].quotaError = reMsg
                                accounts[curIdx].validationURL = nil
                            default:
                                accounts[curIdx].quotaError = rErr.localizedDescription
                                accounts[curIdx].validationURL = nil
                            }
                        }
                        persistAccounts()
                        return
                    } catch GoogleAPIError.reauthRequired(let reMsg) {
                        guard let curIdx = accounts.firstIndex(where: { $0.id == id }) else { return }
                        accounts[curIdx].needsReauth = true
                        accounts[curIdx].quotaError = reMsg
                        accounts[curIdx].validationURL = nil
                        persistAccounts()
                        return
                    } catch {
                        guard let curIdx = accounts.firstIndex(where: { $0.id == id }) else { return }
                        accounts[curIdx].quotaError = error.localizedDescription
                        accounts[curIdx].validationURL = nil
                        persistAccounts()
                        return
                    }
                }
                guard let curIdx = accounts.firstIndex(where: { $0.id == id }) else { return }
                accounts[curIdx].needsReauth = true
                accounts[curIdx].quotaError = hasClientSecret ? msg : "Token 已过期，请在设置中填写 client_secret 或重新导入"
                accounts[curIdx].validationURL = nil
                persistAccounts()
            default:
                guard let curIdx = accounts.firstIndex(where: { $0.id == id }) else { return }
                accounts[curIdx].quotaError = err.localizedDescription
                accounts[curIdx].validationURL = nil
                persistAccounts()
            }
        }
    }
}
