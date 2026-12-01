import SwiftUI

/// Form to add a personal manga server (Komga). On save the
/// app stores the non-secret config to disk and the password to Keychain,
/// then a restart picks up the new source. A "Test connection" round-trip
/// catches typos before saving — uses the same `KomgaSource` path so a
/// successful test guarantees the real source will also work.
struct AddPersonalServerSheet: View {
    @EnvironmentObject private var deps: AppDependencies
    @Environment(\.dismiss) private var dismiss

    @State private var kind: PersonalServerKind = .komga
    @State private var name: String = ""
    @State private var urlString: String = ""
    @State private var username: String = ""
    @State private var password: String = ""

    @State private var testState: TestState = .idle
    @State private var saveError: String?

    /// Fields filled in advance from a `mangaki://add-server` link or QR code.
    private let prefill: ServerLink?

    init(prefill: ServerLink? = nil) {
        self.prefill = prefill
    }

    enum TestState: Equatable {
        case idle
        case running
        case success(String)
        case failure(String)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                DesignColors.bgPrimary.ignoresSafeArea()
                Form {
                    Section(String(localized: "Server type")) {
                        Picker(String(localized: "Type"), selection: $kind) {
                            ForEach(PersonalServerKind.allCases) { k in
                                Text(k.displayName).tag(k)
                            }
                        }
                    }

                    Section {
                        TextField(String(localized: "Name (optional)"), text: $name)
                            .textInputAutocapitalization(.words)
                        TextField(String(localized: "URL (e.g. http://192.168.1.5:25600)"), text: $urlString)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .onChange(of: urlString) { _, text in
                                // A pasted `http://user:password@host` or `mangaki://` link fills every field.
                                if let link = ServerLink(pasted: text) { apply(link) }
                            }
                    } header: {
                        Text(String(localized: "Connection"))
                    } footer: {
                        Text(String(localized: "The app talks to your server's REST API. For Komga the default port is 25600. HTTPS is recommended on public networks."))
                    }

                    Section {
                        TextField(String(localized: "Username"), text: $username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        SecureField(String(localized: "Password"), text: $password)
                    } header: {
                        Text(String(localized: "Authentication (optional)"))
                    } footer: {
                        Text(String(localized: "Leave blank for servers that allow anonymous access. Credentials are stored in iOS Keychain."))
                    }

                    Section {
                        Button {
                            runTest()
                        } label: {
                            HStack {
                                Label(String(localized: "Test connection"), systemImage: "wifi")
                                Spacer()
                                if case .running = testState { ProgressView() }
                            }
                        }
                        .disabled(!canTest)
                        testResultRow
                    }

                    Section {
                        Button {
                            save()
                        } label: {
                            Label(String(localized: "Save"), systemImage: "checkmark")
                                .foregroundStyle(DesignColors.accent)
                        }
                        .disabled(!canSave)
                    }
                }
                .scrollContentBackground(.hidden)
            }
            .navigationTitle(String(localized: "Add personal server"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(String(localized: "Close")) { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
        .errorAlert($saveError)
        .onAppear {
            guard let prefill, urlString.isEmpty else { return }
            // No automatic test: a link must not make the app contact a
            // host before the user has looked at it.
            apply(prefill)
        }
    }

    private func apply(_ link: ServerLink) {
        urlString = link.url.absoluteString
        if let user = link.username { username = user }
        if let pwd = link.password { password = pwd }
        if let n = link.name, name.isEmpty { name = n }
    }

    /// The name the server is saved under; the host when the field is left empty.
    private var effectiveName: String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty { return trimmed }
        return validatedURL.map(ServerLink.defaultName(for:)) ?? "Komga"
    }

    @ViewBuilder private var testResultRow: some View {
        switch testState {
        case .idle, .running:
            EmptyView()
        case .success(let msg):
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(DesignColors.success)
                Text(msg)
                    .font(.caption)
                    .foregroundStyle(DesignColors.textSecondary)
            }
        case .failure(let msg):
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(DesignColors.error)
                Text(msg)
                    .font(.caption)
                    .foregroundStyle(DesignColors.error)
            }
        }
    }

    private var canTest: Bool {
        validatedURL != nil
    }

    private var canSave: Bool {
        canTest
    }

    /// `URL(string:)` accepts almost anything ("192.168.1.5" parses as a
    /// relative URL without a host), so validate scheme + host before letting
    /// the user fire a meaningless network probe.
    private var validatedURL: URL? {
        let trimmed = urlString.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host?.isEmpty == false else { return nil }
        return url
    }

    // MARK: - Actions

    private func runTest() {
        guard let url = validatedURL else {
            testState = .failure(String(localized: "Enter a full http(s) URL, e.g. http://192.168.1.5:25600"))
            return
        }
        testState = .running
        let config = PersonalServerConfig(
            kind: kind, name: effectiveName,
            baseURL: url,
            username: username.isEmpty ? nil : username
        )
        let pwd: String? = password.isEmpty ? nil : password
        Task {
            do {
                // Build a one-off source instance — round-trips a tiny
                // page (size=1) just to validate URL + auth.
                let probe: MangaSource
                switch kind {
                case .komga: probe = KomgaSource(config: config, password: pwd)
                }
                let result = try await probe.mangaList(filter: .default, cursor: nil)
                await MainActor.run {
                    let count = result.totalCount ?? result.items.count
                    let msg = count == 0
                        ? String(localized: "Connected. The library is empty for now: titles appear here once the server has them.")
                        : String(localized: "OK — server returned \(count) titles.")
                    testState = .success(msg)
                }
            } catch {
                await MainActor.run {
                    testState = .failure(error.localizedDescription)
                }
            }
        }
    }

    private func save() {
        guard let url = validatedURL else {
            saveError = String(localized: "Enter a full http(s) URL, e.g. http://192.168.1.5:25600")
            return
        }
        let config = PersonalServerConfig(
            kind: kind,
            name: effectiveName,
            baseURL: url,
            username: username.isEmpty ? nil : username
        )
        let pwd: String? = password.isEmpty ? nil : password
        Task {
            do {
                try await deps.personalServerStore.save(config, password: pwd)
                // Register immediately so the source is usable without an
                // app restart.
                switch kind {
                case .komga:
                    let source = KomgaSource(config: config, password: pwd)
                    source.registerImageHeaders()
                    deps.sourceRegistry.register(source)
                }
                // Persist enabled-state so the Sources screen keeps it toggled on.
                _ = try? await deps.sourcesRepository.upsertDescriptor(SourceDescriptor(
                    id: config.sourceID,
                    name: config.name,
                    baseURL: config.baseURL.absoluteString,
                    iconURL: nil,
                    description: String(localized: "Personal \(kind.displayName) server"),
                    language: "any",
                    nsfw: false,
                    enabledByDefault: true
                ))
                try? await deps.sourcesRepository.setEnabled(config.sourceID, enabled: true)
                deps.sourceRegistry.setEnabled(config.sourceID, enabled: true)
                await MainActor.run { dismiss() }
            } catch {
                await MainActor.run { saveError = error.localizedDescription }
            }
        }
    }
}
