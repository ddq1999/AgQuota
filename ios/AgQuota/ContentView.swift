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

private struct AccountGroupSection: Identifiable {
    let id: String
    let title: String
    let isUngrouped: Bool
    let accounts: [AccountRecord]
}

struct ContentView: View {
    @ObservedObject var store: QuotaStore
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var showAddAccount = false
    @State private var showSettings = false
    @State private var showReorderSheet = false
    @State private var reauthAlias = ""
    @State private var editTarget: AccountRecord?
    @State private var deleteTarget: AccountRecord?
    @State private var searchText = ""
    @FocusState private var isSearchFocused: Bool
    @State private var sortMode: AccountSortMode = .custom
    @State private var filterMode: AccountFilterMode = .all
    @State private var selectedGroupFilter: String = ""
    @State private var groupByFamily = true
    @State private var collapsedGroups: Set<String> = []
    @State private var draggingAccountID: String?

    private static let ungroupedKey = "__UNGROUPED__"

    private var isRegularWidth: Bool {
        horizontalSizeClass == .regular
    }

    private var horizontalPadding: CGFloat {
        isRegularWidth ? 24 : 16
    }

    private var hasAnyGroup: Bool {
        !store.existingGroupNames.isEmpty
    }

    private var isShowingGroupedSections: Bool {
        groupByFamily && hasAnyGroup && selectedGroupFilter.isEmpty
    }

    private var canDirectDragReorder: Bool {
        sortMode == .custom
            && filterMode == .all
            && selectedGroupFilter.isEmpty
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

            if !selectedGroupFilter.isEmpty {
                if selectedGroupFilter == Self.ungroupedKey {
                    if !acc.trimmedGroupName.isEmpty { return false }
                } else if acc.trimmedGroupName != selectedGroupFilter {
                    return false
                }
            }

            if q.isEmpty { return true }
            return acc.displayName.lowercased().contains(q)
                || acc.email.lowercased().contains(q)
                || acc.alias.lowercased().contains(q)
                || acc.plan.lowercased().contains(q)
                || acc.trimmedGroupName.lowercased().contains(q)
                || acc.resolvedRole.rawValue.lowercased().contains(q)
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

    private var groupedSections: [AccountGroupSection] {
        var order: [String] = []
        var map: [String: [AccountRecord]] = [:]
        var ungrouped: [AccountRecord] = []

        for acc in filteredAccounts {
            let g = acc.trimmedGroupName
            if g.isEmpty {
                ungrouped.append(acc)
            } else {
                if map[g] == nil {
                    order.append(g)
                    map[g] = []
                }
                map[g]?.append(acc)
            }
        }

        var sections = order.map { name in
            AccountGroupSection(
                id: name,
                title: name,
                isUngrouped: false,
                accounts: map[name] ?? []
            )
        }
        if !ungrouped.isEmpty {
            sections.append(AccountGroupSection(
                id: Self.ungroupedKey,
                title: "未分组",
                isUngrouped: true,
                accounts: ungrouped
            ))
        }
        return sections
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

    private func columnCount(for itemCount: Int, width: CGFloat) -> Int {
        if width < 700 || itemCount <= 1 { return 1 }
        if itemCount == 2 || itemCount == 4 { return 2 }
        return width >= 1080 ? 3 : 2
    }

    var body: some View {
        GeometryReader { geo in
            let viewportWidth = geo.size.width
            ZStack {
                Color(uiColor: .systemGroupedBackground)
                    .ignoresSafeArea()
                    .onTapGesture {
                        isSearchFocused = false
                    }

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if !store.hasClientSecret {
                            missingSecretBanner
                        }

                        if store.accounts.count >= 2 || hasAnyGroup {
                            controlsBar
                        }

                        if store.accounts.isEmpty {
                            emptyState
                        } else if filteredAccounts.isEmpty {
                            Text("没有符合筛选条件的账号。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 36)
                                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        } else if isShowingGroupedSections {
                            VStack(alignment: .leading, spacing: 20) {
                                ForEach(groupedSections) { section in
                                    groupSectionView(section, viewportWidth: viewportWidth)
                                }
                            }
                        } else {
                            accountsCollection(filteredAccounts, showGroupBadge: true, viewportWidth: viewportWidth)
                        }

                        bottomFooter
                    }
                    .padding(.horizontal, horizontalPadding)
                    .padding(.top, 14)
                    .padding(.bottom, 28)
                    .frame(maxWidth: 1320)
                    .frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
                .refreshable {
                    await store.refreshAll()
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                stickyHeaderBar
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("完成") {
                    isSearchFocused = false
                }
                .fontWeight(.semibold)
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
        .sheet(item: $editTarget) { target in
            EditAccountMetaView(store: store, account: target)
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
        .onChange(of: store.existingGroupNames) { names in
            if !selectedGroupFilter.isEmpty && selectedGroupFilter != Self.ungroupedKey && !names.contains(selectedGroupFilter) {
                selectedGroupFilter = ""
            }
        }
    }

    // MARK: - Native Frosted Sticky Top Bar

    private var stickyHeaderBar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image("BrandIcon")
                    .resizable()
                    .scaledToFill()
                    .frame(width: 34, height: 34)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .shadow(color: .black.opacity(0.08), radius: 2, x: 0, y: 1)

                VStack(alignment: .leading, spacing: 1) {
                    Text("AgQuota")
                        .font(.headline.weight(.bold))
                    HStack(spacing: 6) {
                        Circle()
                            .fill(store.accounts.isEmpty ? Color.gray.opacity(0.5) : Color.green)
                            .frame(width: 6, height: 6)
                        Text(statusSubtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if reauthCount > 0 {
                            Text("· \(reauthCount) 个需注意")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.orange)
                        }
                    }
                }

                Spacer()

                HStack(spacing: 6) {
                    Button {
                        reauthAlias = ""
                        showAddAccount = true
                    } label: {
                        if isRegularWidth {
                            Label("添加账号", systemImage: "plus")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(Color.accentColor.opacity(0.14), in: Capsule())
                                .foregroundStyle(Color.accentColor)
                        } else {
                            Image(systemName: "plus")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 34, height: 34)
                                .background(Color.accentColor.opacity(0.12), in: Circle())
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("添加账号")

                    Button {
                        Task { await store.refreshAll() }
                    } label: {
                        if store.isRefreshing {
                            ProgressView()
                                .frame(width: 34, height: 34)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(.primary)
                                .frame(width: 34, height: 34)
                                .background(Color(uiColor: .secondarySystemGroupedBackground).opacity(0.85), in: Circle())
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isRefreshing || store.accounts.isEmpty)

                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(.primary)
                            .frame(width: 34, height: 34)
                            .background(Color(uiColor: .secondarySystemGroupedBackground).opacity(0.85), in: Circle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, 10)
            .frame(maxWidth: 1320)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .onTapGesture {
                if isSearchFocused { isSearchFocused = false }
            }

            Divider()
                .opacity(0.55)
        }
        .background(.ultraThinMaterial)
    }

    private var missingSecretBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "key.fill")
                .foregroundStyle(.orange)
            Text("尚未填写 OAuth client_secret（GOCSPX-...），登录和自动刷新 token 需要先在设置中填入。")
                .font(.footnote)
                .foregroundStyle(.primary)
            Spacer()
            Button("去设置") { showSettings = true }
                .font(.footnote.weight(.semibold))
        }
        .padding(14)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - Group Section & Adaptive Grid

    @ViewBuilder
    private func groupSectionView(_ section: AccountGroupSection, viewportWidth: CGFloat) -> some View {
        let isCollapsed = collapsedGroups.contains(section.id)
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    if isCollapsed {
                        collapsedGroups.remove(section.id)
                    } else {
                        collapsedGroups.insert(section.id)
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: section.isUngrouped ? "person.crop.circle" : "person.2.fill")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(section.isUngrouped ? Color.secondary : Color.indigo)

                    Text(section.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)

                    Text("\(section.accounts.count)")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            (section.isUngrouped ? Color.gray : Color.indigo).opacity(0.14),
                            in: Capsule()
                        )
                        .foregroundStyle(section.isUngrouped ? Color.secondary : Color.indigo)

                    Spacer()

                    Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if !isCollapsed {
                accountsCollection(section.accounts, showGroupBadge: false, viewportWidth: viewportWidth)
            }
        }
    }

    @ViewBuilder
    private func accountsCollection(_ list: [AccountRecord], showGroupBadge: Bool, viewportWidth: CGFloat) -> some View {
        let colsCount = columnCount(for: list.count, width: viewportWidth)
        if colsCount > 1 {
            let columns = Array(
                repeating: GridItem(.flexible(), spacing: 14, alignment: .top),
                count: colsCount
            )
            LazyVGrid(columns: columns, spacing: 14) {
                ForEach(list) { account in
                    draggableAccountCard(account, showGroupBadge: showGroupBadge)
                }
            }
        } else {
            LazyVStack(spacing: 12) {
                ForEach(list) { account in
                    draggableAccountCard(account, showGroupBadge: showGroupBadge)
                }
            }
        }
    }

    // MARK: - Search & Filter Controls

    private var controlsBar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    TextField("搜索备注、邮箱、家庭组或套餐...", text: $searchText)
                        .font(.subheadline)
                        .focused($isSearchFocused)
                        .submitLabel(.search)
                        .onSubmit {
                            isSearchFocused = false
                        }
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                if isSearchFocused {
                    Button("取消") {
                        searchText = ""
                        isSearchFocused = false
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.accentColor)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.18), value: isSearchFocused)

            HStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(AccountFilterMode.allCases) { mode in
                            Button {
                                filterMode = mode
                            } label: {
                                Text(mode.rawValue)
                                    .font(.caption.weight(.medium))
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 6)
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
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
                        .foregroundStyle(.primary)
                }

                if store.accounts.count >= 2 {
                    Button {
                        showReorderSheet = true
                    } label: {
                        Image(systemName: "line.3.horizontal")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
                            .foregroundStyle(.primary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("拖动排序")
                }
            }

            if hasAnyGroup {
                HStack(spacing: 6) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            groupFilterChip(title: "全部组", value: "")
                            ForEach(store.existingGroupNames, id: \.self) { g in
                                groupFilterChip(title: g, value: g)
                            }
                            if store.accounts.contains(where: { $0.trimmedGroupName.isEmpty }) {
                                groupFilterChip(title: "未分组", value: Self.ungroupedKey)
                            }
                        }
                    }

                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            groupByFamily.toggle()
                        }
                    } label: {
                        Label("分区", systemImage: "rectangle.3.group")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                groupByFamily ? Color.indigo.opacity(0.16) : Color(uiColor: .secondarySystemGroupedBackground),
                                in: Capsule()
                            )
                            .foregroundStyle(groupByFamily ? Color.indigo : .secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func groupFilterChip(title: String, value: String) -> some View {
        let active = selectedGroupFilter == value
        return Button {
            selectedGroupFilter = value
        } label: {
            Text(title)
                .font(.caption2.weight(.medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    active ? Color.indigo.opacity(0.16) : Color(uiColor: .secondarySystemGroupedBackground),
                    in: Capsule()
                )
                .foregroundStyle(active ? Color.indigo : .secondary)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func draggableAccountCard(_ account: AccountRecord, showGroupBadge: Bool) -> some View {
        let card = accountCard(account, showGroupBadge: showGroupBadge)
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

    private func accountCard(_ account: AccountRecord, showGroupBadge: Bool) -> some View {
        AccountQuotaCard(
            account: account,
            isBusy: store.isRefreshing,
            canReorder: store.accounts.count >= 2,
            showGroupBadge: showGroupBadge,
            onRefresh: {
                Task { await store.refreshAccount(id: account.id) }
            },
            onEditMeta: {
                editTarget = account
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

    private var statusSubtitle: String {
        if store.isRefreshing && !store.refreshProgressText.isEmpty {
            return store.refreshProgressText
        }
        if store.accounts.isEmpty {
            return "尚未添加账号"
        }
        if hasAnyGroup {
            return "\(store.accounts.count) 个账号 · \(store.existingGroupNames.count) 个分组"
        }
        return "\(store.accounts.count) 个账号"
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "person.crop.circle.badge.plus")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text("还没有添加反重力账号")
                .font(.headline)
            Text("点右上角「+」通过 Google 登录或粘贴 Token JSON，即可直接查看 Gemini / Claude 剩余额度，支持无限添加与家庭组管理。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
            Button {
                reauthAlias = ""
                showAddAccount = true
            } label: {
                Label("添加第一个账号", systemImage: "plus")
                    .font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.borderedProminent)
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var bottomFooter: some View {
        HStack {
            if !store.accounts.isEmpty {
                Button {
                    reauthAlias = ""
                    showAddAccount = true
                } label: {
                    Label("添加账号", systemImage: "plus.circle.fill")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color(red: 0.16, green: 0.62, blue: 0.34))
                }
                .buttonStyle(.plain)
            }

            Spacer()

            Text(canDirectDragReorder ? "下拉刷新 · 长按卡片或点 ≡ 排序" : "下拉页面可刷新全部额度")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 4)
        .padding(.top, 4)
    }
}

private struct EditAccountMetaView: View {
    @ObservedObject var store: QuotaStore
    let account: AccountRecord
    @Environment(\.dismiss) private var dismiss

    @State private var alias = ""
    @State private var groupName = ""
    @State private var role: FamilyRole = .none

    private var suggestedGroups: [String] {
        var list = store.existingGroupNames
        for preset in ["家庭组 1", "家庭组 2", "独享号"] where !list.contains(preset) {
            list.append(preset)
        }
        return list
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("账号信息") {
                    LabeledContent("邮箱", value: account.email.isEmpty ? account.id : account.email)
                    TextField("备注名称（留空则显示原昵称）", text: $alias)
                }

                Section {
                    HStack {
                        TextField("例如：家庭组 A / 独享号", text: $groupName)
                        if !groupName.isEmpty {
                            Button {
                                groupName = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(suggestedGroups, id: \.self) { g in
                                Button {
                                    groupName = g
                                } label: {
                                    Text(g)
                                        .font(.caption)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(
                                            groupName == g ? Color.indigo.opacity(0.18) : Color.gray.opacity(0.14),
                                            in: Capsule()
                                        )
                                        .foregroundStyle(groupName == g ? Color.indigo : .primary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    Text("所属家庭组 / 分组")
                } footer: {
                    Text("相同分组名的账号会自动归在同一个家庭组分区下，并随加密备份保存。")
                }

                Section("家庭角色标记（可选）") {
                    Picker("角色", selection: $role) {
                        ForEach(FamilyRole.allCases) { r in
                            Text(r.label).tag(r)
                        }
                    }
                    .pickerStyle(.segmented)
                }
            }
            .navigationTitle("备注与家庭组")
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        store.updateAccountMeta(
                            id: account.id,
                            alias: alias,
                            groupName: groupName,
                            role: role
                        )
                        dismiss()
                    }
                }
            }
            .onAppear {
                alias = account.alias
                groupName = account.trimmedGroupName
                role = account.resolvedRole
            }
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
                                HStack(spacing: 5) {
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
                                    if !account.trimmedGroupName.isEmpty {
                                        Text(account.trimmedGroupName)
                                            .font(.caption2.weight(.semibold))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1)
                                            .background(Color.indigo.opacity(0.14), in: Capsule())
                                            .foregroundStyle(.indigo)
                                    }
                                    if account.resolvedRole != .none {
                                        Text(account.resolvedRole.rawValue)
                                            .font(.caption2.weight(.semibold))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1)
                                            .background(
                                                (account.resolvedRole == .owner ? Color.orange : Color.teal).opacity(0.15),
                                                in: Capsule()
                                            )
                                            .foregroundStyle(account.resolvedRole == .owner ? .orange : .teal)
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
    let showGroupBadge: Bool
    let onRefresh: () -> Void
    let onEditMeta: () -> Void
    let onReauth: () -> Void
    let onReorder: () -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Circle()
                    .fill(Color(red: 0.25, green: 0.56, blue: 0.72))
                    .frame(width: 42, height: 42)
                    .overlay(
                        Text(account.avatarLetter)
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(.white)
                    )

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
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

                        if account.resolvedRole != .none {
                            Text(account.resolvedRole.rawValue)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    (account.resolvedRole == .owner ? Color.orange : Color.teal).opacity(0.16),
                                    in: Capsule()
                                )
                                .foregroundStyle(account.resolvedRole == .owner ? .orange : .teal)
                        }

                        if showGroupBadge && !account.trimmedGroupName.isEmpty {
                            Text(account.trimmedGroupName)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.indigo.opacity(0.14), in: Capsule())
                                .foregroundStyle(.indigo)
                                .lineLimit(1)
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
                            onEditMeta()
                        } label: {
                            Label("备注与家庭组", systemImage: "person.2")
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
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.03), radius: 6, x: 0, y: 2)
    }
}

private struct QuotaGroupRow: View {
    let group: QuotaGroup

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text(group.label)
                .font(.subheadline.weight(.medium))
                .frame(width: 54, alignment: .leading)
                .padding(.top, 1)

            let cols = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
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
            HStack(spacing: 5) {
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
