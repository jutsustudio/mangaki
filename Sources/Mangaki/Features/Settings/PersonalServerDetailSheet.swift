import SwiftUI

/// Whether a personal server answers right now, as shown in Sources.
enum PersonalServerStatus: Equatable, Sendable {
    case checking
    case online(titles: Int)
    case offline(String)

    /// Asks the server for one page of its library, like "Test connection" does.
    static func check(_ server: PersonalServerConfig, password: String?) async -> PersonalServerStatus {
        let source: MangaSource
        switch server.kind {
        case .komga: source = KomgaSource(config: server, password: password)
        }
        do {
            let page = try await source.mangaList(filter: .default, cursor: nil)
            return .online(titles: page.totalCount ?? page.items.count)
        } catch {
            return .offline(error.localizedDescription)
        }
    }
}

/// A coloured dot and one line: connected with N titles, checking, or the error.
struct PersonalServerStatusLabel: View {
    let status: PersonalServerStatus

    var body: some View {
        HStack(spacing: 5) {
            if case .checking = status {
                ProgressView().controlSize(.mini)
            } else {
                Circle().fill(color).frame(width: 7, height: 7)
            }
            Text(text)
                .font(.caption)
                .foregroundStyle(color)
                .lineLimit(1)
        }
    }

    private var color: Color {
        switch status {
        case .checking: DesignColors.textTertiary
        case .online: DesignColors.success
        case .offline: DesignColors.error
        }
    }

    private var text: String {
        switch status {
        case .checking: String(localized: "Checking…")
        case .online(let titles): String(localized: "Connected · \(titles) titles")
        case .offline: String(localized: "Not reachable")
        }
    }
}

/// What the app knows about one personal server, with a re-check and removal.
struct PersonalServerDetailSheet: View {
    let server: PersonalServerConfig
    let status: PersonalServerStatus
    let onCheck: () -> Void
    let onRemove: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var confirmRemove = false

    var body: some View {
        NavigationStack {
            ZStack {
                DesignColors.bgPrimary.ignoresSafeArea()
                List {
                    Section {
                        PersonalServerStatusLabel(status: status)
                        if case .offline(let message) = status {
                            Text(message)
                                .font(.caption)
                                .foregroundStyle(DesignColors.textSecondary)
                        }
                        Button {
                            onCheck()
                        } label: {
                            Label(String(localized: "Check again"), systemImage: "arrow.clockwise")
                        }
                        .disabled(status == .checking)
                    } header: {
                        Text(String(localized: "Status"))
                    } footer: {
                        if case .online(0) = status {
                            Text(String(localized: "Connected. The library is empty for now: titles appear here once the server has them."))
                        }
                    }
                    .listRowBackground(DesignColors.bgSecondary)

                    Section(String(localized: "Connection")) {
                        LabeledContent(String(localized: "Type"), value: server.kind.displayName)
                        LabeledContent(String(localized: "Address"), value: server.baseURL.absoluteString)
                        LabeledContent(String(localized: "Username"), value: server.username ?? "—")
                    }
                    .listRowBackground(DesignColors.bgSecondary)

                    Section {
                        Button(role: .destructive) {
                            confirmRemove = true
                        } label: {
                            Label(String(localized: "Remove server"), systemImage: "trash")
                        }
                    }
                    .listRowBackground(DesignColors.bgSecondary)
                }
                .scrollContentBackground(.hidden)
                .listStyle(.insetGrouped)
            }
            .navigationTitle(server.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(String(localized: "Close")) { dismiss() }
                }
            }
            .confirmationDialog(
                String(localized: "Remove server?"),
                isPresented: $confirmRemove,
                titleVisibility: .visible
            ) {
                Button(String(localized: "Remove"), role: .destructive, action: onRemove)
            } message: {
                Text(String(localized: "The app forgets \(server.name), its password and its downloaded chapters. Nothing on the server is deleted."))
            }
        }
        .preferredColorScheme(.dark)
    }
}

extension URL {
    /// `192.168.0.5:25600`: the part of a server address people recognise.
    var hostWithPort: String {
        guard let host else { return absoluteString }
        return port.map { "\(host):\($0)" } ?? host
    }
}
