import SwiftUI

struct SettingsView: View {
    @ObservedObject var store: QuotaStore
    @Environment(\.dismiss) private var dismiss
    @State private var secretDraft = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Google OAuth 配置") {
                    SecureField("client_secret (GOCSPX-...)", text: $secretDraft)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                Section {
                    Text("只保存在你本机的 iOS Keychain 中，不会上传到任何第三方服务器。也可在 Codemagic 环境变量 AG_CLIENT_SECRET 中打包时注入。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text("在光帆 Linux 上提取提示：可在 Antigravity 安装目录的二进制中搜索 GOCSPX-。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("关于") {
                    LabeledContent("功能", value: "仅查看多账号剩余额度")
                    LabeledContent("凭据存储", value: "iOS Keychain（本机）")
                    LabeledContent("OAuth Client ID", value: "Antigravity Desktop")
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        store.clientSecret = secretDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                        dismiss()
                    }
                }
            }
            .onAppear {
                secretDraft = store.clientSecret
            }
        }
    }
}
