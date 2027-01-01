import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject var store: QuotaStore
    @Environment(\.dismiss) private var dismiss
    @State private var secretDraft = ""
    @State private var statusBanner: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Google OAuth 配置") {
                    SecureField("client_secret (GOCSPX-...)", text: $secretDraft)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                Section {
                    Picker("小组件外观风格", selection: $store.widgetTheme) {
                        ForEach(WidgetTheme.allCases) { theme in
                            Text(theme.label).tag(theme)
                        }
                    }
                    Toggle("桌面小组件定时自动刷新", isOn: $store.widgetAutoRefresh)
                } header: {
                    Text("桌面小组件")
                } footer: {
                    Text("iOS 不允许第三方小组件直接读取壁纸像素；若使用暗色/星空壁纸，推荐选「深邃星空」或「暗夜磨砂」即可与壁纸融为一体，选后立即刷新生效。定时刷新约每 25 分钟在后台拉取前 8 个账号最新额度。")
                }

                Section {
                    NavigationLink {
                        ExportBackupView(store: store) { msg in
                            statusBanner = msg
                        }
                    } label: {
                        Label("导出加密备份", systemImage: "square.and.arrow.up")
                    }
                    .disabled(store.accounts.isEmpty && secretDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    NavigationLink {
                        ImportBackupView(store: store) { msg in
                            secretDraft = store.clientSecret
                            statusBanner = msg
                        }
                    } label: {
                        Label("导入加密备份", systemImage: "square.and.arrow.down")
                    }
                } header: {
                    Text("备份与迁移（换全能签证书必用）")
                } footer: {
                    Text("换新 .p12 证书时 Team ID 会变化导致系统清空 Keychain。更换前先导出加密备份，装好新包后导入即可无损恢复全部账号、备注、家庭组、排序和 client_secret。")
                }

                if let statusBanner = statusBanner {
                    Section {
                        Text(statusBanner)
                            .font(.footnote)
                            .foregroundStyle(.green)
                    }
                }

                Section {
                    Text("所有凭据仅保存在本机 iOS Keychain 中，备份使用 AES-256-GCM + 口令本地加密，不上传任何服务器。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("关于") {
                    LabeledContent("已保存账号", value: "\(store.accounts.count) 个")
                    LabeledContent("凭据存储", value: "iOS Keychain（本机）")
                    LabeledContent("OAuth Client ID", value: "Antigravity Desktop")
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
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

private struct ExportBackupView: View {
    @ObservedObject var store: QuotaStore
    let onCompleted: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var password = ""
    @State private var confirmPassword = ""
    @State private var isWorking = false
    @State private var errorMessage: String?
    @State private var exportDocument: BackupTextDocument?
    @State private var showFileExporter = false
    @State private var defaultFilename = "AgQuota-Backup.txt"

    var body: some View {
        Form {
            Section("设置备份加密口令") {
                SecureField("输入加密口令（至少 4 位）", text: $password)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("再次输入确认口令", text: $confirmPassword)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }

            Section {
                Button {
                    Task { await prepareExport(asFile: true) }
                } label: {
                    HStack {
                        Label("保存到「文件」App", systemImage: "folder")
                        Spacer()
                        if isWorking { ProgressView() }
                    }
                }
                .disabled(isWorking)

                Button {
                    Task { await prepareExport(asFile: false) }
                } label: {
                    Label("复制加密备份文本", systemImage: "doc.on.doc")
                }
                .disabled(isWorking)
            } footer: {
                Text("⚠️ 保存文件时，请勿存到「我的 iPad/iPhone → AgQuota」应用专属文件夹（卸载旧版时系统会连带清空该文件夹）。请存到「iCloud 云盘」「下载项」或自建独立文件夹，或直接复制密文存到「备忘录」。")
            }

            if let errorMessage = errorMessage {
                Section {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
        }
        .navigationTitle("导出加密备份")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .fileExporter(
            isPresented: $showFileExporter,
            document: exportDocument ?? BackupTextDocument(),
            contentType: .plainText,
            defaultFilename: defaultFilename
        ) { result in
            switch result {
            case .success:
                onCompleted("已导出加密备份文件（含 \(store.accounts.count) 个账号）")
                dismiss()
            case .failure(let err):
                errorMessage = "保存文件失败：\(err.localizedDescription)"
            }
        }
    }

    private func prepareExport(asFile: Bool) async {
        errorMessage = nil
        let pwd = password.trimmingCharacters(in: .whitespacesAndNewlines)
        let confirm = confirmPassword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard pwd.count >= 4 else {
            errorMessage = "口令至少需要 4 个字符"
            return
        }
        guard pwd == confirm else {
            errorMessage = "两次输入的口令不一致"
            return
        }

        isWorking = true
        let payload = store.makeBackupPayload()
        do {
            let encrypted: String = try await Task.detached(priority: .userInitiated) {
                try BackupCrypto.encrypt(payload: payload, password: pwd)
            }.value

            if asFile {
                let df = DateFormatter()
                df.dateFormat = "yyyyMMdd-HHmm"
                defaultFilename = "AgQuota-Backup-\(df.string(from: Date())).txt"
                exportDocument = BackupTextDocument(text: encrypted)
                showFileExporter = true
            } else {
                UIPasteboard.general.string = encrypted
                onCompleted("已复制加密备份文本到剪贴板（含 \(payload.accounts.count) 个账号）")
                dismiss()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        isWorking = false
    }
}

private struct ImportBackupView: View {
    @ObservedObject var store: QuotaStore
    let onCompleted: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var backupText = ""
    @State private var loadedSourceLabel = ""
    @State private var showManualInput = false
    @State private var password = ""
    @State private var replaceExisting = false
    @State private var isWorking = false
    @State private var errorMessage: String?
    @State private var showFileImporter = false

    private var hasBackupLoaded: Bool {
        !backupText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        Form {
            Section("第一步：载入加密备份") {
                Button {
                    showFileImporter = true
                } label: {
                    Label("从「文件」App 选择备份文件", systemImage: "doc.badge.plus")
                }

                Button {
                    if let clip = UIPasteboard.general.string, !clip.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        let cleaned = clip.trimmingCharacters(in: .whitespacesAndNewlines)
                        backupText = cleaned
                        loadedSourceLabel = "剪贴板备份（\(cleaned.count) 字符）"
                        showManualInput = false
                        errorMessage = nil
                    } else {
                        errorMessage = "剪贴板为空"
                    }
                } label: {
                    Label("从剪贴板粘贴备份文本", systemImage: "doc.on.clipboard")
                }

                if hasBackupLoaded && !showManualInput {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text(loadedSourceLabel.isEmpty ? "已载入备份数据" : loadedSourceLabel)
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button {
                            backupText = ""
                            loadedSourceLabel = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.vertical, 2)
                }

                if showManualInput {
                    TextEditor(text: $backupText)
                        .frame(minHeight: 80)
                        .font(.caption.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } else if !hasBackupLoaded {
                    Button {
                        showManualInput = true
                    } label: {
                        Text("手动输入 / 粘贴密文")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section("第二步：输入口令并恢复") {
                SecureField("输入导出时设置的口令", text: $password)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                if !store.accounts.isEmpty {
                    Picker("恢复模式", selection: $replaceExisting) {
                        Text("合并到现有列表").tag(false)
                        Text("完全覆盖（还原备份顺序）").tag(true)
                    }
                }

                Button {
                    Task { await runImport() }
                } label: {
                    HStack {
                        Text("解密并恢复")
                        Spacer()
                        if isWorking { ProgressView() }
                    }
                }
                .disabled(isWorking || !hasBackupLoaded || password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if let errorMessage = errorMessage {
                Section {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
        }
        .navigationTitle("导入加密备份")
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.interactively)
        .sheet(isPresented: $showFileImporter) {
            AnyFileDocumentPicker { result in
                switch result {
                case .success(let picked):
                    backupText = picked.content
                    loadedSourceLabel = picked.filename
                    showManualInput = false
                    errorMessage = nil
                case .failure(let err):
                    errorMessage = "读取文件失败：\(err.localizedDescription)"
                }
            }
        }
        .onAppear {
            replaceExisting = store.accounts.isEmpty
        }
    }

    private func runImport() async {
        errorMessage = nil
        let raw = backupText
        let pwd = password
        isWorking = true
        do {
            let payload: BackupPayload = try await Task.detached(priority: .userInitiated) {
                try BackupCrypto.decrypt(text: raw, password: pwd)
            }.value
            let count = store.restoreBackup(payload, replaceExisting: replaceExisting)
            onCompleted("已恢复 \(count) 个账号\(payload.clientSecret.isEmpty ? "" : "及 client_secret")")
            dismiss()
            Task { await store.refreshAll() }
        } catch {
            errorMessage = error.localizedDescription
        }
        isWorking = false
    }
}

private struct PickedBackupFile {
    let filename: String
    let content: String
}

private struct AnyFileDocumentPicker: UIViewControllerRepresentable {
    let onPick: (Result<PickedBackupFile, Error>) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        // Using UTType.item with asCopy: true allows selecting any file (even without .txt extension)
        // and hands us a readable temporary copy without security-scope permission issues.
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (Result<PickedBackupFile, Error>) -> Void

        init(onPick: @escaping (Result<PickedBackupFile, Error>) -> Void) {
            self.onPick = onPick
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first else { return }
            do {
                let data = try Data(contentsOf: url)
                guard let text = String(data: data, encoding: .utf8) else {
                    throw BackupError.invalidFormat
                }
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                onPick(.success(PickedBackupFile(filename: url.lastPathComponent, content: trimmed)))
            } catch {
                onPick(.failure(error))
            }
        }
    }
}
