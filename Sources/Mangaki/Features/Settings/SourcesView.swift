import SwiftUI

struct SourcesView: View {
    @EnvironmentObject private var deps: AppDependencies
    @StateObject private var viewModel = SourcesViewModel()
    @State private var showAddServer = false
    @State private var editMode: EditMode = .inactive
    @State private var activeAlert: SourcesAlert?
    @State private var openServer: PersonalServerConfig?

    private enum SourcesAlert: Identifiable {
        case remove(SourceRecord)
        case error(String)

        var id: String {
            switch self {
            case .remove(let source): return "remove:\(source.id)"
            case .error(let message): return "error:\(message)"
            }
        }
    }

    var body: some View {
        ZStack {
            DesignColors.bgPrimary.ignoresSafeArea()
            List {
                Section {
                    ForEach(viewModel.sources) { source in
                        SourceRow(
                            source: source,
                            isEnabled: viewModel.isEnabled(source.id),
                            serverStatus: viewModel.servers[source.id] == nil ? nil : viewModel.serverStatus[source.id] ?? .checking
                        ) { enabled in
                            Task { await viewModel.toggle(source.id, enabled: enabled) }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if let server = viewModel.servers[source.id] { openServer = server }
                        }
                        .listRowBackground(DesignColors.bgSecondary)
                        .swipeActions(edge: .trailing) {
                            if viewModel.isRemovable(source.id) {
                                Button(role: .destructive) {
                                    activeAlert = .remove(source)
                                } label: {
                                    Label(String(localized: "Remove"), systemImage: "trash")
                                }
                            }
                        }
                    }
                    .onMove { from, to in
                        Task { await viewModel.move(from: from, to: to) }
                    }
                } footer: {
                    Text(String(localized: "Drag rows to set the order they appear in Browse search and source pickers. Local files always tops the list."))
                }

                Section {
                    Button {
                        showAddServer = true
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Label(String(localized: "Add personal server"), systemImage: "server.rack")
                                .foregroundStyle(DesignColors.accent)
                            Text(String(localized: "Connect to your own Komga server"))
                                .font(.caption)
                                .foregroundStyle(DesignColors.textSecondary)
                        }
                    }
                } header: {
                    Text(String(localized: "Add source"))
                }
                .listRowBackground(DesignColors.bgSecondary)
            }
            .scrollContentBackground(.hidden)
            .readableListWidth()
            .listStyle(.insetGrouped)
            .environment(\.editMode, $editMode)
        }
        .navigationTitle(String(localized: "Sources"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(editMode.isEditing
                       ? String(localized: "Done")
                       : String(localized: "Reorder")) {
                    withAnimation { editMode = editMode.isEditing ? .inactive : .active }
                }
            }
        }
        .task { await viewModel.start(deps: deps) }
        .sheet(isPresented: $showAddServer, onDismiss: {
            Task { await viewModel.refresh() }
        }) {
            AddPersonalServerSheet()
        }
        .sheet(item: $openServer) { server in
            PersonalServerDetailSheet(
                server: server,
                status: viewModel.serverStatus[server.sourceID] ?? .checking,
                onCheck: { Task { await viewModel.checkServers() } },
                onRemove: {
                    openServer = nil
                    Task { await viewModel.uninstall(server.sourceID) }
                }
            )
        }
        .onChange(of: viewModel.errorMessage) { _, message in
            guard let message else { return }
            activeAlert = .error(message)
            viewModel.errorMessage = nil
        }
        .alert(item: $activeAlert) { alert in
            switch alert {
            case .remove(let source):
                return Alert(
                    title: Text(String(localized: "Remove server?")),
                    message: Text(String(localized: "The app forgets \(source.name), its password and its downloaded chapters. Nothing on the server is deleted.")),
                    primaryButton: .destructive(Text(String(localized: "Remove"))) {
                        Task { await viewModel.uninstall(source.id) }
                    },
                    secondaryButton: .cancel(Text(String(localized: "Cancel")))
                )
            case .error(let message):
                return Alert(
                    title: Text(String(localized: "Error")),
                    message: Text(message),
                    dismissButton: .default(Text(String(localized: "OK")))
                )
            }
        }
    }
}

/// Small uppercase language tag shown after a source name in Settings and in
/// the onboarding picker. One look for every place that lists sources.
struct SourceLanguageBadge: View {
    let language: String?

    var body: some View {
        if let language, language != "any" {
            Text(language.uppercased())
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(DesignColors.textTertiary)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .overlay(
                    RoundedRectangle(cornerRadius: 3)
                        .strokeBorder(DesignColors.borderPrimary, lineWidth: 0.5)
                )
        }
    }
}

private struct SourceRow: View {
    let source: SourceRecord
    let isEnabled: Bool
    /// Set for personal servers only: whether the server answers right now.
    var serverStatus: PersonalServerStatus?
    let onToggle: (Bool) -> Void

    /// Local is always available — toggling it off would break file imports.
    private var canToggle: Bool { source.id != SourceID.localRawValue }

    var body: some View {
        HStack(spacing: DesignSpacing.md) {
            sourceIcon
                .frame(width: 32, height: 32)
                .clipShape(RoundedRectangle(cornerRadius: 6))

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(source.name)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(DesignColors.textPrimary)
                    SourceLanguageBadge(language: source.language)
                }
                if let desc = source.description {
                    Text(desc)
                        .font(.caption)
                        .foregroundStyle(DesignColors.textSecondary)
                        .lineLimit(2)
                }
                if let serverStatus {
                    PersonalServerStatusLabel(status: serverStatus)
                }
            }
            Spacer()
            Toggle("", isOn: Binding(
                get: { isEnabled },
                set: { onToggle($0) }
            ))
            .labelsHidden()
            .disabled(!canToggle)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private var sourceIcon: some View {
        if let url = source.iconURL.flatMap(URL.init(string:)) {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFill()
                default:
                    fallbackIcon
                }
            }
        } else {
            fallbackIcon
        }
    }

    private var fallbackIcon: some View {
        ZStack {
            Rectangle().fill(DesignColors.bgTertiary)
            Text(source.name.prefix(1))
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(DesignColors.textPrimary)
        }
    }
}

@MainActor
final class SourcesViewModel: ObservableObject {
    @Published private(set) var sources: [SourceRecord] = []
    @Published var errorMessage: String?
    /// Personal servers by source ID, and whether each one answers.
    @Published private(set) var servers: [String: PersonalServerConfig] = [:]
    @Published private(set) var serverStatus: [String: PersonalServerStatus] = [:]
    private weak var deps: AppDependencies?

    func start(deps: AppDependencies) async {
        self.deps = deps
        await refresh()
    }

    func isEnabled(_ sourceID: String) -> Bool {
        deps?.sourceRegistry.isEnabled(sourceID) ?? false
    }

    func isRemovable(_ sourceID: String) -> Bool {
        servers[sourceID] != nil
    }

    /// Asks every personal server for its library, all at once.
    func checkServers() async {
        guard let deps else { return }
        for id in servers.keys { serverStatus[id] = .checking }
        await withTaskGroup(of: (String, PersonalServerStatus).self) { group in
            for server in servers.values {
                let password = deps.personalServerStore.password(for: server.id)
                group.addTask {
                    await (server.sourceID, PersonalServerStatus.check(server, password: password))
                }
            }
            for await (id, status) in group { serverStatus[id] = status }
        }
    }

    func toggle(_ sourceID: String, enabled: Bool) async {
        guard let deps else { return }
        do {
            // Persist first so a failed write can't leave the UI claiming a
            // state that reverts on next launch. The lazy upsert recovers a
            // runtime-added source whose row bootstrap never seeded —
            // otherwise the UPDATE below would no-op.
            if let source = sources.first(where: { $0.id == sourceID }) {
                try await deps.sourcesRepository.upsertDescriptor(SourceCatalog.descriptor(for: source))
            }
            try await deps.sourcesRepository.setEnabled(sourceID, enabled: enabled)
            deps.sourceRegistry.setEnabled(sourceID, enabled: enabled)
        } catch {
            errorMessage = error.localizedDescription
        }
        await refresh()
    }

    /// Forget a personal server: its downloads, config and password go away,
    /// the runtime instance is dropped from the registry, and the `source`
    /// row is deleted together with its cached titles. Nothing survives until the next launch, so
    /// there is no "restart required" step.
    func uninstall(_ sourceID: String) async {
        guard let deps, let server = servers[sourceID] else { return }
        do {
            try await deps.downloadCoordinator.removeAll(sourceID: sourceID)
            try await deps.personalServerStore.remove(server.id)
            (deps.sourceRegistry.source(id: sourceID) as? KomgaSource)?.unregisterImageHeaders()
            deps.sourceRegistry.unregister(id: sourceID)
            try await deps.sourcesRepository.delete(id: sourceID)
            await refresh()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Persist the user's drag-reordered list. Local is pinned at index 0
    /// so dragging another row above it has no effect — file imports must
    /// always be the first option.
    func move(from offsets: IndexSet, to destination: Int) async {
        guard let deps else { return }
        var current = sources
        current.move(fromOffsets: offsets, toOffset: destination)
        // Pin Local at position 0.
        if let localIdx = current.firstIndex(where: { $0.id == SourceID.localRawValue }),
           localIdx != 0 {
            let local = current.remove(at: localIdx)
            current.insert(local, at: 0)
        }
        sources = current
        let orderedIDs = current.map(\.id)
        do {
            try await deps.sourcesRepository.setOrder(orderedIDs)
        } catch {
            errorMessage = error.localizedDescription
        }
        deps.sourceRegistry.applyDisplayOrder(
            Dictionary(uniqueKeysWithValues: orderedIDs.enumerated().map { ($1, $0) })
        )
    }

    /// Rebuild the visible list from authoritative runtime state: Local plus
    /// the user's personal servers.
    func refresh() async {
        guard let deps else { return }

        let configs = await deps.personalServerStore.all()
        let previous = Set(servers.keys)
        servers = Dictionary(uniqueKeysWithValues: configs.map { ($0.sourceID, $0) })
        let checkNeeded = Set(servers.keys) != previous

        let records = await SourceCatalog.load(
            personalServers: deps.personalServerStore,
            registry: deps.sourceRegistry,
            builtIns: [Self.localDescriptor]
        )

        // Make sure every visible source has a row in the DB so subsequent
        // setOrder / setEnabled UPDATEs aren't silent no-ops. The catalog
        // shifts at runtime (new servers) and we don't want a freshly added
        // source to disappear after a drag.
        // One transaction for the whole list instead of N write locks.
        try? await deps.sourcesRepository.upsertDescriptors(
            records.map(SourceCatalog.descriptor(for:))
        )

        // Apply the persisted user order. Rows not yet in the DB (e.g. a
        // freshly added server) fall through to alphabetical at the
        // end so they still show up while their row is being seeded.
        let order = (try? await deps.sourcesRepository.orderMap()) ?? [:]
        sources = SourceCatalog.sortByDisplayOrder(records, order: order)
        if checkNeeded { await checkServers() }
    }

    /// Local is always present and always pinned to the top. It isn't taken
    /// from `BuiltInSources`: this screen lists what the device actually has
    /// (Local + personal servers), not what the binary
    /// could ship.
    private static let localDescriptor = SourceDescriptor(
        id: SourceID.localRawValue,
        name: String(localized: "Local files"),
        baseURL: nil,
        iconURL: nil,
        description: String(localized: "CBZ / EPUB / PDF imported from Files"),
        language: "any",
        nsfw: false,
        enabledByDefault: true
    )
}
