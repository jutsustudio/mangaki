import SwiftUI

struct RootView: View {
    @EnvironmentObject private var deps: AppDependencies
    @Environment(\.scenePhase) private var scenePhase
    @State private var selection: Tab = .library
    @AppStorage(OnboardingFlag.key) private var didFinishOnboarding: Bool = false
    /// A server from a `mangaki://add-server` link, waiting to be confirmed.
    @State private var pendingServer: ServerLink?

    enum Tab: Hashable {
        case library, browse, updates, more
    }

    var body: some View {
        Group {
            if deps.isBootstrapped && !didFinishOnboarding {
                OnboardingView()
            } else if deps.isBootstrapped {
                TabView(selection: $selection) {
                    NavigationStack { LibraryView() }
                        .tabItem { Label("Library", systemImage: "books.vertical") }
                        .tag(Tab.library)

                    NavigationStack { BrowseView() }
                        .tabItem { Label("Browse", systemImage: "square.grid.2x2") }
                        .tag(Tab.browse)

                    NavigationStack { UpdatesView() }
                        .tabItem { Label("Updates", systemImage: "arrow.clockwise.circle") }
                        .tag(Tab.updates)

                    NavigationStack { SettingsView() }
                        .tabItem { Label("More", systemImage: "ellipsis.circle") }
                        .tag(Tab.more)
                }
                .tint(DesignColors.accent)
                .background { tabShortcuts }
            } else if let error = deps.bootstrapError {
                ErrorView(message: error)
            } else {
                LoadingView()
            }
        }
        .onOpenURL { url in
            if url.isFileURL {
                // "Open in Mangaki" from Files or the share sheet.
                Task { _ = await LocalFileImport.run([url], deps: deps) }
            } else if let link = ServerLink(url) {
                pendingServer = link
            }
        }
        .sheet(item: $pendingServer) { link in
            AddPersonalServerSheet(prefill: link)
        }
        .onChange(of: scenePhase) { _, phase in
            // The queue is process-local: while the app is suspended iOS stops
            // the download task, and `isRunning` stays `true` in memory. Kick it
            // again whenever we come back to the foreground — `resume()` is
            // idempotent, so the common case costs one actor hop.
            guard phase == .active else { return }
            Task { @MainActor in
                guard deps.isBootstrapped else { return }
                await deps.downloadCoordinator.resume()
            }
        }
    }

    /// Cmd+1…4 switch tabs on a hardware keyboard. Hidden buttons carry the
    /// shortcuts: a tab item ignores `keyboardShortcut`.
    private var tabShortcuts: some View {
        ForEach(Array(Self.tabTitles.enumerated()), id: \.offset) { index, item in
            Button(item.title) { selection = item.tab }
                .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")))
        }
        .opacity(0)
        .accessibilityHidden(true)
    }

    private static let tabTitles: [(tab: Tab, title: LocalizedStringKey)] = [
        (.library, "Library"), (.browse, "Browse"), (.updates, "Updates"), (.more, "More")
    ]
}

private struct LoadingView: View {
    var body: some View {
        ZStack {
            DesignColors.bgPrimary.ignoresSafeArea()
            ProgressView().tint(DesignColors.accent)
        }
    }
}

private struct ErrorView: View {
    @EnvironmentObject private var deps: AppDependencies
    let message: String

    var body: some View {
        ZStack {
            DesignColors.bgPrimary.ignoresSafeArea()
            ErrorStateView(title: String(localized: "Startup error"), message: message) {
                // A one-off failure (temporary lock, no disk space at launch)
                // used to be a permanent error screen until the app was
                // force-quit. `bootstrap()` clears the error itself.
                Task { @MainActor in await deps.bootstrap() }
            }
        }
    }
}
