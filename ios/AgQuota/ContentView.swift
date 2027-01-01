import SwiftUI
import UIKit
import UniformTypeIdentifiers

private enum AccountSortMode: String, CaseIterable, Identifiable {
    case custom = "自定义顺序"
    case gemini5h = "Gemini 5h 优先"
    case claude5h = "Claude 5h 优先"
    case needsAttention = "异常/需重登优先"

    var id: String { rawValue }
}

private enum AccountFilterMode: String, CaseIterable, Identifiable {
    case all = "全部"
    case ultra = "ULTRA"
    case pro = "PRO"
    case free = "FREE"
    case reauth = "需重登"

    var id: String { rawValue }
}

struct ContentView: View {
    @ObservedObject var store: QuotaStore
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var showAddAccount = false
    @State private var showSettings = false
    @State private var showReorderSheet = false
    @State private var reauthAlias = ""
    @State private var renameTarget: AccountRecord?
    @State private var renameDraft = ""
    @State private var deleteTarget: AccountRecord?
    @State private var searchText = ""
    @State private var sortMode: AccountSortMode = .custom
    @State private var filterMode: AccountFilterMode = .all
    @State private var draggingAccountID: String?

    private var canDirectDragReorder: Bool {
        sortMode == .custom
            && filterMode == .all
            && searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && store.accounts.count >= 2
    }

    private var filteredAccounts: [AccountRecord] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base = store.accounts.filter { acc in
            switch filterMode {
            case .all:
                break
            case .ultra:
                if acc.plan != "ULTRA" { return false }
            case .pro:
                if acc.plan != "PRO" { return false }
            case .free:
                if acc.plan != "FREE" { return false }
            case .reauth:
                if !acc.needsReauth && acc.quotaError.isEmpty { return false }
            }
            if q.isEmpty { return true }
            return acc.displayName.lowercased().contains(q)
                || acc.email.lowercased().contains(q)
                || acc.alias.lowercased().contains(q)
                || acc.plan.lowercased().contains(q)
        }

        switch sortMode {
        case .custom:
            return base
        case .gemini5h:
            return base.sorted { remainingFraction($0, groupID: "gemini", kind: "5h") > remainingFraction($1, groupID: "gemini", kind: "5h") }
        case .claude5h:
            return base.sorted { remainingFraction($0, groupID: "claude", kind: "5h") > remainingFraction($1, groupID: "claude", kind: "5h") }
        case .needsAttention:
            return base.sorted { attentionScore($0) > attentionScore($1) }
        }
    }

    private var reauthCount: Int {
        store.accounts.filter { $0.needsReauth || !$0.quotaError.isEmpty }.count
    }

    private func remainingFraction(_ acc: AccountRecord, groupID: String, kind: String) -> Double {
        guard let g = acc.quota?.groups.first(where: { $0.id == groupID }),
              let w = g.windows.first(where: { $0.kind == kind }) else {
            return -1
        }
        return w.remaining
    }

    private func attentionScore(_ acc: AccountRecord) -> Int {
        if acc.needsReauth { return 2 }
        if !acc.quotaError.isEmpty { return 1 }
        return 0
    }

    private var useTwoColumns: Bool {
        horizontalSizeClass == .regular && filteredAccounts.count > 1
    }

    var body: some View {
        ZStack {
            Color(uiColor: .systemGroupedBackground)
                .ignoresSafeArea()

            ScrollView {
                VStack(spacing: 16) {
                    panelCard
                }
                .frame(maxWidth: useTwoColumns ? 1080 : 680)
                .padding(.horizontal, 16)
                .padding(.vertical, 20)
                .frame(maxWidth: .infinity)
            }
            .refreshable {
                await store.refreshAll()
            }
        }
        .sheet(isPresented: $showSettings) {
            SettingsView(store: store)
        }
        .sheet(isPresented: $showAddAccount) {
            AddAccountView(store: store, initialAlias: reauthAlias)
        }
        .sheet(isPresented: $showReorderSheet) {
            ReorderAccountsView(store: store) {
                sortMode = .custom
            }
        }
        .alert("修改备注名称", isPresented: Binding(
            get: { renameTarget != nil },
            set: { if !$0 { renameTarget = nil } }
        )) {
            TextField("例如：主力号", text: $renameDraft)
            Button("取消", role: .cancel) { renameTarget = nil }
            Button("保存") {
                if let target = renameTarget {
                    store.renameAccount(id: target.id, alias: renameDraft)
                }
                renameTarget = nil
            }
        }
        .alert("删除此账号？", isPresented: Binding(
            get: { deleteTarget != nil },
            set: { if !$0 { deleteTarget = nil } }
        )) {
            Button("取消", role: .cancel) { deleteTarget = nil }
            Button("删除", role: .destructive) {
                if let target = deleteTarget {
                    store.deleteAccount(id: target.id)
                }
                deleteTarget = nil
            }
        } message: {
            Text("只会移除本地 Keychain 中保存的「\(deleteTarget?.displayName ?? "")」凭据，不会注销你的 Google 账号。")
        }
        .task {
            if !store.accounts.isEmpty {
                await store.refreshAll()
            }
        }
    }

    private var panelCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerRow

            HStack {
                Text("Antigravity 订阅 · 剩余额度")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                if reauthCount > 0 {
                    Text("\(reauthCount) 个需注意")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.orange)
                }
            }
            .padding(.top, 2)

            if !store.hasClientSecret {
                HStack(spacing: 8) {
                    Image(systemName: "key.fill")
                        .foregroundStyle(.orange)
                    Text("尚未填写 OAuth client_secret（GOCSPX-...），登录和自动刷新 token 需要先在设置中填入。")
                        .font(.footnote)
                        .foregroundStyle(.primary)
                    Spacer()
                    Button("去设置") { showSettings = true }
                        .font(.footnote.weight(.semibold))
                }
                .padding(12)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
            }

            if store.accounts.count >= 2 {
                controlsBar
            }

            if store.accounts.isEmpty {
                emptyState
            } else if filteredAccounts.isEmpty {
                Text("没有符合筛选条件的账号。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
            } else if useTwoColumns {
                let columns = [GridItem(.flexible(), spacing: 12, alignment: .top), GridItem(.flexible(), spacing: 12, alignment: .top)]
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(filteredAccounts) { account in
                        draggableAccountCard(account)
                    }
                }
            } else {
                VStack(spacing: 12) {
                    ForEach(filteredAccounts) { account in
                        draggableAccountCard(account)
                    }
                }
            }

            Divider()
                .padding(.top, 4)

            footerRow
        }
        .padding(18)
        .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 22))
        .shadow(color: .black.opacity(0.06), radius: 14, x: 0, y: 4)
    }

    private var controlsBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("搜索备注、邮箱或套餐...", text: $searchText)
                    .font(.footnote)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))

            HStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(AccountFilterMode.allCases) { mode in
                            Button {
                                filterMode = mode
                            } label: {
                                Text(mode.rawValue)
                                    .font(.caption.weight(.medium))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(
                                        filterMode == mode ? Color.accentColor.opacity(0.16) : Color(uiColor: .secondarySystemGroupedBackground),
                                        in: Capsule()
                                    )
                                    .foregroundStyle(filterMode == mode ? Color.accentColor : .secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Menu {
                    ForEach(AccountSortMode.allCases) { mode in
                        Button {
                            sortMode = mode
                        } label: {
                            HStack {
                                Text(mode.rawValue)
                                if sortMode == mode {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                    Divider()
                    Button {
                        showReorderSheet = true
                    } label: {
                        Label("拖动调整顺序...", systemImage: "line.3.horizontal")
                    }
                } label: {
                    Label(sortMode.rawValue, systemImage: "arrow.up.arrow.down")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
                        .foregroundStyle(.primary)
                }

                Button {
                    showReorderSheet = true
                } label: {
                    Image(systemName: "line.3.horizontal")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
                        .foregroundStyle(.primary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("拖动排序")
            }
        }
    }

    @ViewBuilder
    private func draggableAccountCard(_ account: AccountRecord) -> some View {
        let card = accountCard(account)
        if canDirectDragReorder {
            card
                .opacity(draggingAccountID == account.id ? 0.55 : 1.0)
                .onDrag {
                    draggingAccountID = account.id
                    return NSItemProvider(object: account.id as NSString)
                }
                .onDrop(
                    of: [UTType.plainText],
                    delegate: AccountDropDelegate(
                        targetID: account.id,
                        draggingID: $draggingAccountID,
                        store: store
                    )
                )
        } else {
            card
        }
    }

    private func accountCard(_ account: AccountRecord) -> some View {
        AccountQuotaCard(
            account: account,
            isBusy: store.isRefreshing,
            canReorder: store.accounts.count >= 2,
            onRefresh: {
                Task { await store.refreshAccount(id: account.id) }
            },
            onRename: {
                renameDraft = account.alias
                renameTarget = account
            },
            onReauth: {
                reauthAlias = account.alias
                showAddAccount = true
            },
            onReorder: {
                showReorderSheet = true
            },
            onDelete: {
                deleteTarget = account
            }
        )
    }

    private var headerRow: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.accentColor)
                    .frame(width: 36, height: 36)
                Image(systemName: "chart.bar.fill")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("AgQuota")
                    .font(.headline)
                HStack(spacing: 6) {
                    Circle()
                        .fill(store.accounts.isEmpty ? Color.gray.opacity(0.5) : Color.green)
                        .frame(width: 7, height: 7)
                    Text(statusSubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            Button {
                Task { await store.refreshAll() }
            } label: {
                if store.isRefreshing {
                    ProgressView()
                        .frame(width: 32, height: 32)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 15, weight: .medium))
                        .frame(width: 32, height: 32)
                }
            }
            .buttonStyle(.plain)
            .disabled(store.isRefreshing || store.accounts.isEmpty)

            Button {
                showSettings = true
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(.plain)
        }
    }

    private var statusSubtitle: String {
        if store.isRefreshing && !store.refreshProgressText.isEmpty {
            return store.refreshProgressText
        }
        if store.accounts.isEmpty {
            return "尚未添加账号"
        }
        return "已添加 \(store.accounts.count) 个账号"
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "person.crop.circle.badge.plus")
                .font(.system(size: 36))
                .foregroundStyle(.secondary)
            Text("还没有添加反重力账号")
                .font(.headline)
            Text("点左下角「+ 添加账号」，通过 Google 登录或粘贴 Token JSON 即可直接查看 Gemini / Claude 剩余额度，支持无限添加多个账号。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private var footerRow: some View {
        HStack {
            Button {
                reauthAlias = ""
                showAddAccount = true
            } label: {
                Label("添加账号", systemImage: "plus")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color(red: 0.16, green: 0.62, blue: 0.34))
            }
            .buttonStyle(.plain)

            Spacer()

            Text(canDirectDragReorder ? "长按卡片或点 ≡ 可上下拖动排序" : "下拉页面可刷新全部额度")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

private struct AccountDropDelegate: DropDelegate {
    let targetID: String
    @Binding var draggingID: String?
    let store: QuotaStore

    func dropEntered(info: DropInfo) {
        guard let sourceID = draggingID, sourceID != targetID else { return }
        withAnimation(.easeInOut(duration: 0.2)) {
            store.moveAccount(fromID: sourceID, toID: targetID)
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        draggingID = nil
        return true
    }
}

private struct ReorderAccountsView: View {
    @ObservedObject var store: QuotaStore
    let onReordered: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(store.accounts) { account in
                        HStack(spacing: 12) {
                            Circle()
                                .fill(Color(red: 0.25, green: 0.56, blue: 0.72))
                                .frame(width: 34, height: 34)
                                .overlay(
                                    Text(account.avatarLetter)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.white)
                                )

                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(account.displayName)
                                        .font(.subheadline.weight(.medium))
                                        .lineLimit(1)
                                    if !account.plan.isEmpty {
                                        Text(account.plan)
                                            .font(.caption2.weight(.semibold))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1)
                                            .background(Color.gray.opacity(0.14), in: Capsule())
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                if !account.email.isEmpty && account.email != account.displayName {
                                    Text(account.email)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer()
                        }
                        .padding(.vertical, 2)
                        .deleteDisabled(true)
                    }
                    .onMove { source, destination in
                        store.moveAccounts(from: source, to: destination)
                        onReordered()
                    }
                } header: {
                    Text("按住右侧三条杠 ≡ 上下拖动即可调整顺序")
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("调整账号顺序")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

private struct AccountQuotaCard: View {
    @Environment(\.openURL) private var openURL
    let account: AccountRecord
    let isBusy: Bool
    let canReorder: Bool
    let onRefresh: () -> Void
    let onRename: () -> Void
    let onReauth: () -> Void
    let onReorder: () -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Circle()
                    .fill(Color(red: 0.25, green: 0.56, blue: 0.72))
                    .frame(width: 44, height: 44)
                    .overlay(
                        Text(account.avatarLetter)
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(.white)
                    )

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(account.displayName)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)

                        if !account.plan.isEmpty {
                            Text(account.plan)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.gray.opacity(0.14), in: Capsule())
                                .foregroundStyle(.secondary)
                        }
                    }

                    if !account.email.isEmpty && account.email != account.displayName {
                        Text(account.email)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 4) {
                    Text(AppDateFormat.relativeUpdated(from: account.quota?.fetchedAt))
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    Menu {
                        Button {
                            onRefresh()
                        } label: {
                            Label("刷新此账号", systemImage: "arrow.clockwise")
                        }
                        Button {
                            onRename()
                        } label: {
                            Label("修改备注", systemImage: "pencil")
                        }
                        if canReorder {
                            Button {
                                onReorder()
                            } label: {
                                Label("拖动调整顺序", systemImage: "line.3.horizontal")
                            }
                        }
                        Button {
                            onReauth()
                        } label: {
                            Label("重新授权", systemImage: "key")
                        }
                        if !account.quotaError.isEmpty {
                            Button {
                                UIPasteboard.general.string = [account.quotaError, account.validationURL ?? ""].filter { !$0.isEmpty }.joined(separator: "\n")
                            } label: {
                                Label("复制报错详情", systemImage: "doc.on.doc")
                            }
                        }
                        Divider()
                        Button(role: .destructive) {
                            onDelete()
                        } label: {
                            Label("删除账号", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(width: 28, height: 22)
                    }
                    .disabled(isBusy)
                }
            }

            if account.needsReauth {
                Text(account.quotaError.isEmpty ? "登录已过期，请点击右上角「...」重新授权。" : account.quotaError)
                    .font(.caption)
                    .foregroundStyle(.red)
            } else if !account.quotaError.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(account.quotaError)
                        .font(.caption)
                        .foregroundStyle(.orange)
                    if let vURL = account.validationURL, let url = URL(string: vURL) {
                        Button {
                            openURL(url)
                        } label: {
                            Label("前往验证账号", systemImage: "arrow.up.right.square")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
            }

            if let groups = account.quota?.groups, !groups.isEmpty {
                VStack(spacing: 12) {
                    ForEach(groups) { group in
                        QuotaGroupRow(group: group)
                    }
                }
            } else {
                Text("暂无额度数据，点右上角刷新按钮重试。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(Color.primary.opacity(0.06), lineWidth: 1)
        )
    }
}

private struct QuotaGroupRow: View {
    let group: QuotaGroup

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text(group.label)
                .font(.subheadline.weight(.medium))
                .frame(width: 62, alignment: .leading)
                .padding(.top, 1)

            let cols = [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]
            LazyVGrid(columns: cols, alignment: .leading, spacing: 8) {
                ForEach(group.windows) { win in
                    QuotaWindowBar(window: win)
                }
            }
        }
    }
}

private struct QuotaWindowBar: View {
    let window: QuotaWindow

    private var barColor: Color {
        if window.remaining <= 0.10 { return .red }
        if window.remaining <= 0.30 { return .orange }
        return Color(red: 0.20, green: 0.68, blue: 0.36)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(window.title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize()

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.gray.opacity(0.20))
                        Capsule()
                            .fill(barColor)
                            .frame(width: max(0, min(1, window.remaining)) * geo.size.width)
                    }
                }
                .frame(height: 6)

                Text(window.percentText)
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(.primary)
                    .fixedSize()
            }

            if let reset = AppDateFormat.resetCountdown(to: window.resetAt) {
                Text(reset)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
