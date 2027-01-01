import SlipwayKit
import SwiftUI
import UniformTypeIdentifiers

private let groupOrderType = UTType(exportedAs: "app.slipway.group-order", conformingTo: .data)

struct ServerListView: View {
    @Environment(AppModel.self) private var model
    @State private var search = ""
    @State private var favouritesOnly = false
    @State private var sortByQuality: Bool?
    @State private var showingAddSheet = false
    @State private var editingSubscription: ProfileGroup?
    @State private var editing: ServerProfile?
    @State private var sharing: ShareItem?
    @State private var expandedGroups: Set<UUID> = []
    @State private var collapsedFilteredGroups: Set<UUID> = []
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Rectangle().fill(SlipwayTheme.border).frame(height: 1)
            list
            footer
        }
        .background(SlipwayTheme.panel)
        .sheet(isPresented: $showingAddSheet) { AddServersSheet() }
        .sheet(item: $editingSubscription) { group in
            if let subscription = group.subscription {
                EditSubscriptionSheet(groupID: group.id, name: group.name, url: subscription.url)
            }
        }
        .sheet(item: $editing) { profile in EditServerSheet(profile: profile) }
        .sheet(item: $sharing) { item in ShareSheet(item: item) }
        .onChange(of: isFiltering) { collapsedFilteredGroups.removeAll() }
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            Text("Servers").font(.system(size: 16, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Text("\(model.allProfiles.count)")
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(SlipwayTheme.muted)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(.white.opacity(0.08), in: Capsule())
                .accessibilityLabel("\(model.allProfiles.count) servers")
            Spacer(minLength: 12)
            searchField
            Rectangle().fill(SlipwayTheme.border).frame(width: 1, height: 16)
            HStack(spacing: 4) {
                Button { model.importFromClipboard() } label: { Image(systemName: "clipboard") }
                    .accessibilityLabel("Import from clipboard")
                    .quickHelp("Import links or a subscription URL from the clipboard")
                Button { showingAddSheet = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Add servers")
                    .quickHelp("Paste links or a subscription URL")
                Button {
                    if model.isTesting { model.cancelTests() } else { model.testLatency(of: visibleProfiles) }
                } label: {
                    Image(systemName: model.isTesting ? "stop.circle" : "bolt")
                }
                .accessibilityLabel(model.isTesting ? "Stop testing" : "Test visible servers")
                .quickHelp(model.isTesting ? "Stop testing" : "Test the real delay of every visible server")
                .disabled(!model.isTesting && visibleProfiles.isEmpty)
                Button { model.refreshAllSubscriptions() } label: { Image(systemName: "arrow.triangle.2.circlepath") }
                    .accessibilityLabel("Update all subscriptions")
                    .quickHelp("Update all subscriptions")
                    .disabled(!model.hasSubscriptions)
                Button { setAllGroupsExpanded(false) } label: { Image(systemName: "chevron.up.2") }
                    .accessibilityLabel("Collapse all groups")
                    .quickHelp("Collapse all groups")
                    .disabled(model.groups.isEmpty)
                Button { setAllGroupsExpanded(true) } label: { Image(systemName: "chevron.down.2") }
                    .accessibilityLabel("Expand all groups")
                    .quickHelp("Expand all groups")
                    .disabled(model.groups.isEmpty)
                filters
            }
            .buttonStyle(IconButtonStyle())
        }
        .padding(.horizontal, 20)
        .frame(height: 55)
        .background(SlipwayTheme.chrome)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(SlipwayTheme.muted)
                .accessibilityHidden(true)
            TextField("Search servers…", text: $search)
                .textFieldStyle(.plain)
                .focused($searchFocused)
            if !search.isEmpty {
                Button { search = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(SlipwayTheme.muted)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
            Button { searchFocused = true } label: { ShortcutKey(title: "⌘F") }
                .buttonStyle(.plain)
                .accessibilityLabel("Focus server search")
                .keyboardShortcut("f")
        }
        .font(.system(size: 12))
        .padding(.horizontal, 9)
        .frame(height: 31)
        .frame(minWidth: 140, maxWidth: 256)
        .background(SlipwayTheme.inset, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(searchFocused ? SlipwayTheme.blue : SlipwayTheme.border))
    }

    private var filters: some View {
        Menu {
            Toggle("Favourites only", isOn: $favouritesOnly)
            Toggle("Sort by server quality", isOn: Binding(get: { rankVisibleServers }, set: { sortByQuality = $0 }))
            Divider()
            Button("Connect Best Server") { model.connectBest() }
                .disabled(model.allProfiles.isEmpty || model.connectionState == .connecting)
        } label: {
            Image(systemName: favouritesOnly ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(favouritesOnly ? SlipwayTheme.blue : SlipwayTheme.muted)
                .frame(width: 27, height: 27)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Filter and sort servers")
        .quickHelp("Filter and sort servers")
    }

    private var list: some View {
        ScrollView {
            // Keep this the only lazy stack, with one view per row. A lazy stack nested in another
            // re-estimates its height as rows load, which moves rows under the pointer; the hover
            // updates that follow can then trigger layout again without end.
            LazyVStack(spacing: 0) {
                if isFiltering && visibleProfiles.isEmpty {
                    VStack(spacing: 8) {
                        Text("No matching servers").font(.headline)
                        Button("Clear filters") {
                            search = ""
                            favouritesOnly = false
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                } else {
                    ForEach(rows) { row in
                        rowView(row)
                            .modifier(CardSegment(isFirst: row.isFirst, isLast: row.isLast))
                            .padding(.top, row.startsNewCard ? 16 : 0)
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Every group as consecutive rows: its header, then its servers or a placeholder.
    private var rows: [ListRow] {
        var rows: [ListRow] = []
        for group in model.groups {
            let profiles = filtered(group.profiles)
            if profiles.isEmpty && isFiltering { continue }
            let expanded = isFiltering ? !collapsedFilteredGroups.contains(group.id) : expandedGroups.contains(group.id)
            rows.append(ListRow(content: .header(group, count: profiles.count, isExpanded: expanded),
                                isLast: !expanded, startsNewCard: !rows.isEmpty))
            guard expanded else { continue }
            if profiles.isEmpty {
                rows.append(ListRow(content: .placeholder(group), isLast: true))
            }
            for (index, profile) in profiles.enumerated() {
                rows.append(ListRow(content: .server(profile, groupID: group.id), isLast: index == profiles.count - 1))
            }
        }
        return rows
    }

    @ViewBuilder
    private func rowView(_ row: ListRow) -> some View {
        switch row.content {
        case .header(let group, let count, let isExpanded):
            GroupHeader(
                group: group,
                count: count,
                isExpanded: isExpanded,
                toggle: { toggle(group.id) },
                editSubscription: { editingSubscription = group },
                shareSubscription: { sharing = .subscription(group) }
            )
        case .placeholder(let group):
            VStack(spacing: 0) {
                separator
                placeholder(for: group)
            }
        case .server(let profile, _):
            VStack(spacing: 0) {
                separator
                ServerRow(profile: profile, edit: { editing = profile }, share: { sharing = .server(profile) })
            }
        }
    }

    private var separator: some View {
        Rectangle().fill(SlipwayTheme.border).frame(height: 1)
    }

    @ViewBuilder
    private func placeholder(for group: ProfileGroup) -> some View {
        if group.isManual {
            HStack(spacing: 6) {
                Text("Press")
                ShortcutKey(title: "⌘V")
                Text("to add servers from copied links or subscription URLs.")
            }
            .font(.system(size: 11))
            .foregroundStyle(SlipwayTheme.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        } else {
            Text("No servers in this subscription.")
                .font(.caption)
                .foregroundStyle(SlipwayTheme.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
        }
    }

    private var footer: some View {
        let total = model.allProfiles.count
        let connected = model.connectionState == .connected
        let knownConnection = connected && model.helperStatus?.profileID.flatMap(model.profile(withID:)) != nil
        return VStack(spacing: 0) {
            Rectangle().fill(SlipwayTheme.border).frame(height: 1)
            HStack(spacing: 9) {
                if connected {
                    HStack(spacing: 5) {
                        Circle().fill(SlipwayTheme.green).frame(width: 5, height: 5)
                            .accessibilityHidden(true)
                        Text("1 connected")
                    }
                    .foregroundStyle(SlipwayTheme.green)
                    Text("·").accessibilityHidden(true)
                }
                Text("\(total - (knownConnection ? 1 : 0)) standby")
                Spacer()
                NetworkAccessToggle()
            }
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(SlipwayTheme.muted)
            .padding(.horizontal, 20)
            .frame(height: 36)
        }
        .background(SlipwayTheme.chrome)
    }

    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isFiltering: Bool { !query.isEmpty || favouritesOnly }
    private var rankVisibleServers: Bool { sortByQuality ?? model.preferences.smartSelection }

    private var visibleProfiles: [ServerProfile] {
        model.groups.flatMap { filtered($0.profiles) }
    }

    private func filtered(_ profiles: [ServerProfile]) -> [ServerProfile] {
        let query = query
        let matches = profiles.filter {
            (!favouritesOnly || model.preferences.favouriteProfileIDs.contains($0.id))
                && (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) || $0.host.localizedCaseInsensitiveContains(query))
        }
        return rankVisibleServers ? model.ranked(matches) : matches
    }

    private func toggle(_ id: UUID) {
        if isFiltering {
            if collapsedFilteredGroups.remove(id) == nil { collapsedFilteredGroups.insert(id) }
        } else {
            if expandedGroups.remove(id) == nil { expandedGroups.insert(id) }
        }
    }

    private func setAllGroupsExpanded(_ expanded: Bool) {
        if isFiltering {
            collapsedFilteredGroups = expanded ? [] : Set(model.groups.map(\.id))
        } else {
            expandedGroups = expanded ? Set(model.groups.map(\.id)) : []
        }
    }
}

private struct ListRow: Identifiable {
    enum Content {
        case header(ProfileGroup, count: Int, isExpanded: Bool)
        case placeholder(ProfileGroup)
        case server(ServerProfile, groupID: UUID)
    }

    enum ID: Hashable {
        case header(UUID)
        case placeholder(UUID)
        case server(UUID, groupID: UUID)
    }

    let content: Content
    let isLast: Bool
    var startsNewCard = false

    var id: ID {
        switch content {
        case .header(let group, _, _): .header(group.id)
        case .placeholder(let group): .placeholder(group.id)
        case .server(let profile, let groupID): .server(profile.id, groupID: groupID)
        }
    }

    var isFirst: Bool {
        if case .header = content { true } else { false }
    }
}

/// Draws one row's slice of a group card, so consecutive rows look like a single rounded card.
private struct CardSegment: ViewModifier {
    let isFirst: Bool
    let isLast: Bool

    func body(content: Content) -> some View {
        let radius: CGFloat = 12
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: isFirst ? radius : 0, bottomLeadingRadius: isLast ? radius : 0,
            bottomTrailingRadius: isLast ? radius : 0, topTrailingRadius: isFirst ? radius : 0
        )
        content
            .background(SlipwayTheme.card)
            .overlay {
                // Push the edges shared with neighbouring rows outside the clip, leaving only the sides.
                shape.strokeBorder(SlipwayTheme.border)
                    .padding(.top, isFirst ? 0 : -radius)
                    .padding(.bottom, isLast ? 0 : -radius)
                    .allowsHitTesting(false)
            }
            .clipShape(shape)
    }
}

private struct GroupHeader: View {
    @Environment(AppModel.self) private var model
    @State private var isDropTarget = false
    let group: ProfileGroup
    let count: Int
    let isExpanded: Bool
    let toggle: () -> Void
    let editSubscription: () -> Void
    let shareSubscription: () -> Void

    private var canReorder: Bool { model.groups.count > 1 }

    @ViewBuilder
    var body: some View {
        if canReorder {
            header
                .background(isDropTarget ? Color.accentColor.opacity(0.16) : .clear,
                            in: RoundedRectangle(cornerRadius: 5))
                .onDrop(of: [groupOrderType], isTargeted: $isDropTarget, perform: drop)
        } else {
            header
        }
    }

    private var header: some View {
        let refreshing = model.refreshingGroups.contains(group.id)
        let testing = group.profiles.contains { model.testing.contains($0.id) }
        return HStack(spacing: 8) {
            if canReorder {
                Image(systemName: "line.3.horizontal")
                    .foregroundStyle(SlipwayTheme.muted)
                    .frame(width: 14, height: 24)
                    .contentShape(Rectangle())
                    .quickHelp("Drag onto another group header to reorder")
                    .accessibilityLabel("Reorder \(group.name)")
                    .onDrag(dragProvider) {
                        Text(group.name).padding(8)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                    }
            }
            Button(action: toggle) {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: 12)
                        .foregroundStyle(SlipwayTheme.muted)
                    Image(systemName: group.isManual ? "briefcase" : "antenna.radiowaves.left.and.right")
                        .foregroundStyle(group.isManual ? SlipwayTheme.muted : SlipwayTheme.blue)
                    Text(group.name).lineLimit(1)
                    Text("\(count)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(isExpanded && !group.isManual ? SlipwayTheme.blue : SlipwayTheme.muted)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .background(isExpanded && !group.isManual ? SlipwayTheme.blue.opacity(0.14) : .clear,
                                    in: RoundedRectangle(cornerRadius: 3))
                        .fixedSize()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .quickHelp(isExpanded ? "Collapse" : "Expand")
            if group.subscription?.isInsecure == true {
                Image(systemName: "lock.open").foregroundStyle(.orange).quickHelp("This subscription is fetched over plain HTTP")
            }
            if let usage = group.subscription?.usage { UsageBadge(usage: usage) }
            HStack(spacing: 1) {
                Button { model.testLatency(of: group.profiles) } label: {
                    if testing { ProgressView().controlSize(.mini) } else { Image(systemName: "bolt") }
                }
                .accessibilityLabel("Test group delay")
                .quickHelp("Test the delay of every server in this group")
                .disabled(group.profiles.isEmpty || testing)
                Button { model.testSpeed(of: group.profiles) } label: { Image(systemName: "speedometer") }
                    .accessibilityLabel("Test group download speed")
                    .quickHelp("Test the download speed of every server in this group (a few MB each)")
                    .disabled(group.profiles.isEmpty || testing)
                if group.subscription != nil {
                    Button { model.refreshSubscription(group.id) } label: {
                        if refreshing { ProgressView().controlSize(.mini) } else { Image(systemName: "arrow.clockwise") }
                    }
                    .accessibilityLabel("Update subscription")
                    .quickHelp("Update this subscription")
                    .disabled(refreshing)
                }
                Menu {
                    if !group.isManual {
                        Button("Edit Subscription…", action: editSubscription)
                            .disabled(refreshing)
                        Button("Copy Subscription URL") { model.copySubscriptionURL(of: group.id) }
                        Button("Show Subscription QR Code…", action: shareSubscription)
                    }
                    Button("Copy All Server Links") { model.copyShareLinks(of: group.id) }
                        .disabled(group.profiles.isEmpty)
                    if canReorder, let index = model.groups.firstIndex(where: { $0.id == group.id }) {
                        Divider()
                        Button("Move Up") { move(to: index - 1) }
                            .disabled(index == model.groups.startIndex)
                        Button("Move Down") { move(to: index + 1) }
                            .disabled(index == model.groups.count - 1)
                    }
                    if !group.isManual {
                        Divider()
                        Button("Delete Group", role: .destructive) { model.deleteGroup(group.id) }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .foregroundStyle(SlipwayTheme.muted)
                        .frame(width: 23, height: 26)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("Group actions")
                .quickHelp("Group actions")
            }
            .buttonStyle(IconButtonStyle())
        }
        .font(.system(size: 12, weight: .semibold))
        .padding(.horizontal, 13)
        .frame(height: 43)
        .background(.white.opacity(isExpanded && !group.profiles.isEmpty ? 0.027 : 0.012))
        .contentShape(Rectangle())
    }

    private func dragProvider() -> NSItemProvider {
        let item = NSItemProvider()
        let data = Data(group.id.uuidString.utf8)
        item.registerDataRepresentation(forTypeIdentifier: groupOrderType.identifier, visibility: .ownProcess) { completion in
            completion(data, nil)
            return nil
        }
        return item
    }

    private func drop(_ items: [NSItemProvider]) -> Bool {
        guard let item = items.first else { return false }
        let model = model
        let target = group.id
        _ = item.loadDataRepresentation(forTypeIdentifier: groupOrderType.identifier) { data, _ in
            guard let data, let id = UUID(uuidString: String(decoding: data, as: UTF8.self)) else { return }
            Task { @MainActor in
                withAnimation(.snappy) { model.moveGroup(id, toPositionOf: target) }
            }
        }
        return true
    }

    private func move(to index: Int) {
        guard model.groups.indices.contains(index) else { return }
        withAnimation(.snappy) { model.moveGroup(group.id, toPositionOf: model.groups[index].id) }
    }
}

private struct UsageBadge: View {
    let usage: SubscriptionUsage

    var body: some View {
        HStack(spacing: 4) {
            if let total = usage.total {
                Text("\(Format.bytes(usage.used)) / \(Format.bytes(total))")
            } else {
                Text(Format.bytes(usage.used))
            }
            if let expiresAt = usage.expiresAt {
                Text("·")
                // `Text(_:format:)` keeps its first rendering while the date stays the same, so the
                // remaining time would freeze until relaunch. Format it on every update and every minute.
                TimelineView(.everyMinute) { _ in
                    Text(expiresAt.formatted(.relative(presentation: .named)))
                        .foregroundStyle(expiresAt < .now ? .red : .secondary)
                }
            }
        }
        .font(.system(size: 11, design: .monospaced))
        .foregroundStyle(SlipwayTheme.muted)
        .lineLimit(1)
        .truncationMode(.middle)
        .quickHelp(usage.expiresAt.map { "Expires \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "Traffic used")
    }
}

private struct ServerRow: View {
    @Environment(AppModel.self) private var model
    let profile: ServerProfile
    let edit: () -> Void
    let share: () -> Void
    @State private var hovering = false

    var body: some View {
        let isActive = model.helperStatus?.profileID == profile.id && model.connectionState.isActive
        let isSelected = model.selectedProfile?.id == profile.id

        HStack(spacing: 10) {
            Button { model.toggleFavourite(profile) } label: {
                Image(systemName: model.preferences.favouriteProfileIDs.contains(profile.id) ? "star.fill" : "star")
                    .foregroundStyle(model.preferences.favouriteProfileIDs.contains(profile.id) ? .yellow : .secondary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(model.preferences.favouriteProfileIDs.contains(profile.id) ? "Remove from favourites" : "Add to favourites")
            .quickHelp("Add or remove this server from the automatic fallback group")
            Image(systemName: isActive ? "checkmark.circle.fill" : (isSelected ? "circle.inset.filled" : "circle"))
                .foregroundStyle(isActive ? model.connectionState.tint : (isSelected ? Color.accentColor : .secondary.opacity(0.5)))
                .font(.system(size: 13))
                .accessibilityHidden(true)
            ProtocolBadge(proxyProtocol: profile.proxyProtocol)
            VStack(alignment: .leading, spacing: 4) {
                Text(profile.name).font(.system(size: 12, weight: isActive ? .semibold : .medium)).lineLimit(1)
                Text(profile.summary)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(SlipwayTheme.muted)
                    .lineLimit(1)
            }
            if let reason = profile.coreIncompatibility {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange).quickHelp(reason)
            } else if profile.hasInsecureTLS {
                Image(systemName: "exclamationmark.lock")
                    .foregroundStyle(.orange)
                    .quickHelp("This config asks to skip certificate checks. Slipway verifies certificates anyway, so a self-signed server will fail unless the link pins it (pcs).")
            }
            Spacer(minLength: 6)
            latencyLabel
                .lineLimit(1)
                .frame(maxWidth: 115, alignment: .trailing)
            Button(action: edit) { Image(systemName: "pencil") }
                .buttonStyle(IconButtonStyle())
                .accessibilityLabel("Edit \(profile.name)")
                .quickHelp("Edit this server")
        }
        .padding(.leading, 19)
        .padding(.trailing, 12)
        .frame(height: 56)
        .background(isActive ? model.connectionState.tint.opacity(0.07) : (isSelected || hovering ? .white.opacity(0.045) : .clear))
        .overlay(alignment: .leading) {
            if isActive {
                Rectangle().fill(model.connectionState.tint).frame(width: 2).allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) { model.connect(profile) }
        .onTapGesture { model.select(profile) }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityAction(named: "Select") { model.select(profile) }
        .accessibilityAction(named: "Connect") { model.connect(profile) }
        .contextMenu {
            Button("Connect") { model.connect(profile) }
            Button("Edit…", action: edit)
            Button(model.preferences.favouriteProfileIDs.contains(profile.id) ? "Remove from Favourites" : "Add to Favourites") { model.toggleFavourite(profile) }
            Button("Test Delay") { model.testLatency(of: [profile]) }
            Button("Test Download Speed") { model.testSpeed(of: [profile]) }
            Button("Copy Link") { model.copyShareLink(profile) }
            Button("Show QR Code…", action: share)
            Divider()
            Button("Delete", role: .destructive) { model.deleteProfile(profile.id) }
        }
    }

    @ViewBuilder
    private var latencyLabel: some View {
        if model.testing.contains(profile.id) {
            ProgressView().controlSize(.small)
        } else if model.latency[profile.id] != nil || model.speeds[profile.id] != nil {
            VStack(alignment: .trailing, spacing: 1) {
                if let result = model.latency[profile.id] {
                    Text(result.label)
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(result.tint)
                }
                if let speed = model.speeds[profile.id] {
                    Label(speed.label, systemImage: "arrow.down")
                        .labelStyle(.titleAndIcon)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(speed.tint)
                        .quickHelp("Download speed through this server")
                }
            }
        } else {
            Button { model.testLatency(of: [profile]) } label: {
                Image(systemName: "bolt").font(.caption)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.tertiary)
            .quickHelp("Test delay")
        }
    }
}

private struct AddServersSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    var body: some View {
        PanelSheet(title: "Add servers", symbol: "plus") {
            VStack(alignment: .leading, spacing: 12) {
                Text("Paste share links (one per line) or a subscription URL.")
                    .font(.callout)
                    .foregroundStyle(SlipwayTheme.muted)
                TextEditor(text: $text)
                    .font(.system(.callout, design: .monospaced))
                    .accessibilityLabel("Server links or subscription URL")
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .frame(height: 168)
                    .panelInset()
            }
            .padding(20)
        } actions: {
            Button("Cancel", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("Add") {
                model.importText(text)
                dismiss()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .frame(width: 540)
    }
}

private struct EditSubscriptionSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let groupID: UUID
    @State private var name: String
    @State private var urlText: String
    @State private var isSaving = false
    @State private var errorMessage: String?

    init(groupID: UUID, name: String, url: URL) {
        self.groupID = groupID
        _name = State(initialValue: name)
        _urlText = State(initialValue: url.absoluteString)
    }

    var body: some View {
        PanelSheet(title: "Edit subscription", symbol: "antenna.radiowaves.left.and.right") {
            VStack(alignment: .leading, spacing: 12) {
                Card {
                    VStack(alignment: .leading, spacing: 12) {
                        LabeledContent("Name") {
                            TextField("Subscription name", text: $name)
                        }
                        LabeledContent("URL") {
                            TextField("Subscription URL", text: $urlText)
                        }
                    }
                    .textFieldStyle(.roundedBorder)
                    .disabled(isSaving)
                }
                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.circle")
                        .font(.callout)
                        .foregroundStyle(.red)
                }
            }
            .padding(20)
        } actions: {
            if isSaving {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Updating subscription")
            }
            Button("Cancel", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
                .disabled(isSaving)
            Button("Save", action: save)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(isSaving || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .frame(width: 500)
        .interactiveDismissDisabled(isSaving)
    }

    private func save() {
        errorMessage = nil
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                try await model.updateSubscription(groupID, name: name, urlText: urlText)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

/// Lets other devices on the local network reach this Mac while Full VPN is on.
private struct NetworkAccessToggle: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let fullVPN = model.preferences.connectionMode == .fullVPN
        let allowed = model.preferences.allowInbound
        Toggle(isOn: Binding(get: { allowed }, set: { model.setNetworkAccess($0) })) {
            HStack(spacing: 5) {
                Image(systemName: allowed ? "network" : "network.slash")
                    .accessibilityHidden(true)
                Text("Network access")
            }
            .foregroundStyle(allowed && fullVPN ? SlipwayTheme.cyan : SlipwayTheme.muted)
        }
        .toggleStyle(.switch)
        .controlSize(.mini)
        .disabled(!fullVPN)
        .accessibilityLabel("Access from network")
        .quickHelp(fullVPN
            ? (allowed
                ? "Devices on your local network can connect to this Mac while the VPN is on"
                : "Devices on your local network cannot connect to this Mac while the VPN is on")
            : "Only applies in Full VPN mode; proxy mode leaves incoming connections alone")
    }
}
