import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var deps: AppDependencies
    @AppStorage(AppSettings.readingKeepScreen) private var keepScreenOn: Bool = true
    @AppStorage(AppSettings.downloadsWifiOnly) private var wifiOnly: Bool = true
    @AppStorage(AppSettings.chapterNumbers) private var numberChapters: Bool = true
    @AppStorage(AppSettings.language) private var appLanguage: String = AppLanguage.system.rawValue

    /// "MARKETING_VERSION (BUNDLE_VERSION)" pulled from the running Info.plist.
    /// Beats a hardcoded string: TestFlight build numbers stay accurate in About.
    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let short = (info?["CFBundleShortVersionString"] as? String) ?? "0.0"
        let build = (info?["CFBundleVersion"] as? String) ?? "0"
        return "\(short) (\(build))"
    }

    static let supportAddress = "support@getnexis.app"

    /// Opens Mail with the app version in the subject, so reports say which build they are about.
    private var supportMail: URL? {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = Self.supportAddress
        components.queryItems = [URLQueryItem(name: "subject", value: "Mangaki \(appVersion)")]
        return components.url
    }

    var body: some View {
        ZStack {
            DesignColors.bgPrimary.ignoresSafeArea()
            Form {
                Section {
                    NavigationLink {
                        SourcesView()
                    } label: {
                        HStack {
                            Image(systemName: "books.vertical")
                                .foregroundStyle(DesignColors.accent)
                            Text(String(localized: "Sources"))
                            Spacer()
                            Text(String(localized: "\(deps.sourceRegistry.enabledIDs.count) enabled"))
                                .font(.caption)
                                .foregroundStyle(DesignColors.textTertiary)
                        }
                    }
                } footer: {
                    Text(String(localized: "Choose which sources appear in Browse and Updates."))
                }
                Section {
                    Picker(String(localized: "App language"), selection: $appLanguage) {
                        ForEach(AppLanguage.allCases) { lang in
                            Text(lang.displayName).tag(lang.rawValue)
                        }
                    }
                } header: {
                    Text(String(localized: "Language"))
                } footer: {
                    Text("Some screens switch to the new language after you restart the app.")
                }
                Section(String(localized: "Reader")) {
                    Toggle(String(localized: "Keep screen on"), isOn: $keepScreenOn)
                }
                Section {
                    Toggle(String(localized: "Number chapters"), isOn: $numberChapters)
                } footer: {
                    Text(String(localized: "Adds the chapter number to titles that don't include it, e.g. “Ch. 12 · Fried egg”."))
                }
                Section(String(localized: "Downloads")) {
                    Toggle(String(localized: "Wi-Fi only"), isOn: Binding(
                        get: { wifiOnly },
                        set: { newValue in
                            wifiOnly = newValue
                            // The queue parks itself when a metered link is
                            // the only option. Re-evaluate the path as soon
                            // as the restriction changes, otherwise the
                            // parked items wait for the next launch.
                            let coordinator = deps.downloadCoordinator
                            Task { await coordinator.resume() }
                        }
                    ))
                }
                Section(String(localized: "Storage")) {
                    Button(String(localized: "Clear image cache")) {
                        deps.imageLoader.clearCaches()
                    }
                    .foregroundStyle(DesignColors.accent)
                }
                Section {
                    NavigationLink {
                        ProfileView()
                    } label: {
                        HStack {
                            Image(systemName: "chart.bar.fill")
                                .foregroundStyle(DesignColors.accent)
                            Text(String(localized: "Profile"))
                            Spacer()
                        }
                    }
                }

                Section(String(localized: "About")) {
                    LabeledContent(String(localized: "Version"), value: appVersion)
                    if let supportMail {
                        Link(destination: supportMail) {
                            LabeledContent(String(localized: "Contact support"), value: Self.supportAddress)
                        }
                    }
                    NavigationLink {
                        AcknowledgementsView()
                    } label: {
                        Text(String(localized: "Acknowledgements"))
                    }
                    // Privacy Policy / Terms of Service links are intentionally
                    // omitted until a real hosting endpoint is ready — links to
                    // a placeholder domain are an App Store reject signal.
                }
            }
            .scrollContentBackground(.hidden)
            .readableListWidth()
        }
        .navigationTitle(String(localized: "Settings"))
    }
}
