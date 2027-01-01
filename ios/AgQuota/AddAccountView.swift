import SwiftUI

struct AddAccountView: View {
    @ObservedObject var store: QuotaStore
    let initialAlias: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var mode = 0
    @State private var alias = ""
    @State private var groupName = ""
    @State private var familyRole: FamilyRole = .none
    @State private var session: OAuthSession?
    @State private var callbackInput = ""
    @State private var jsonInput = ""
    @State private var isBusy = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Picker("添加方式", selection: $mode) {
                    Text("Google 登录").tag(0)
                    Text("粘贴 Token JSON").tag(1)
                }
                .pickerStyle(.segmented)

                Section("备注与家庭组（可选）") {
                    TextField("备注名称，例如：主力号 / 备用号 2", text: $alias)
                    TextField("家庭组名称，例如：家庭组 A / 独享号", text: $groupName)

                    if !store.existingGroupNames.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(store.existingGroupNames, id: \.self) { g in
                                    Button {
                                        groupName = g
                                    } label: {
                                        Text(g)
                                            .font(.caption)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 4)
                                            .background(
                                                groupName == g ? Color.accentColor.opacity(0.18) : Color.gray.opacity(0.14),
                                                in: Capsule()
                                            )
                                            .foregroundStyle(groupName == g ? Color.accentColor : .primary)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }

                    Picker("家庭角色", selection: $familyRole) {
                        ForEach(FamilyRole.allCases) { role in
                            Text(role.label).tag(role)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                if mode == 0 {
                    if !store.hasClientSecret {
                        Section {
                            Text("请先关闭本页，在右上角「设置」里填写 OAuth client_secret（GOCSPX-...），才能使用 Google 登录。")
                                .font(.footnote)
                                .foregroundStyle(.orange)
                        }
                    }

                    Section("第一步：打开 Google 授权页") {
                        Button {
                            startLogin()
                        } label: {
                            Text(session == nil ? "打开 Safari 登录 Google" : "重新打开授权页")
                        }
                        .disabled(!store.hasClientSecret || isBusy)

                        if session != nil {
                            Text("授权完成后浏览器跳到 http://127.0.0.1:51121 会提示“无法打开页面”，这是正常的。请长按地址栏拷贝完整链接，粘贴到下面。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Section("第二步：粘贴回调链接") {
                        TextField("http://127.0.0.1:51121/oauth-callback?code=...", text: $callbackInput, axis: .vertical)
                            .lineLimit(3...6)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()

                        Button {
                            Task { await completeLogin() }
                        } label: {
                            if isBusy {
                                ProgressView()
                            } else {
                                Text("完成添加并查额度")
                            }
                        }
                        .disabled(isBusy || session == nil || callbackInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                } else {
                    Section("粘贴 Antigravity 凭据 JSON") {
                        Text("直接粘贴 ~/.gemini/jetski-standalone-oauth-token 的 JSON 内容（或 go-keyring-base64:... 字符串）。")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        TextEditor(text: $jsonInput)
                            .frame(minHeight: 160)
                            .font(.caption.monospaced())
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()

                        Button {
                            Task { await importJSON() }
                        } label: {
                            if isBusy {
                                ProgressView()
                            } else {
                                Text("导入并查额度")
                            }
                        }
                        .disabled(isBusy || jsonInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                if let errorMessage = errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("添加账号")
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear {
                if alias.isEmpty {
                    alias = initialAlias
                }
            }
        }
    }

    private func startLogin() {
        errorMessage = nil
        do {
            let newSession = try GoogleAPIService.makeOAuthSession()
            session = newSession
            openURL(newSession.authURL)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func completeLogin() async {
        guard let session = session else { return }
        isBusy = true
        errorMessage = nil
        do {
            let code = try GoogleAPIService.extractAuthCode(from: callbackInput, expectedState: session.state)
            let cred = try await GoogleAPIService.exchangeCode(
                code: code,
                session: session,
                clientSecret: store.clientSecret
            )
            try await store.addWithCredential(
                cred,
                alias: alias,
                groupName: groupName,
                familyRole: familyRole
            )
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
        isBusy = false
    }

    private func importJSON() async {
        isBusy = true
        errorMessage = nil
        do {
            let cred = try GoogleAPIService.parseImportedCredential(jsonInput)
            try await store.addWithCredential(
                cred,
                alias: alias,
                groupName: groupName,
                familyRole: familyRole
            )
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
        isBusy = false
    }
}
