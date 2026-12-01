import SwiftUI

/// Reader settings sheet. Mode, direction and page width are per manga
/// (`viewModel`); everything else is global in `AppSettings` and the reader
/// picks it up live through `UserDefaults`. `onChange` tells the parent to
/// persist the per-manga overrides.
struct ReaderSettingsSheet: View {
    @ObservedObject var viewModel: ReaderViewModel
    let onChange: () -> Void

    @AppStorage(AppSettings.readerBrightness) private var brightness: Double = 1.0
    @AppStorage(AppSettings.readerNovelFont) private var novelFontRaw: String = NovelFontSize.medium.rawValue
    @AppStorage(AppSettings.readerTapZones) private var tapZonesRaw: String = ReaderTapZones.edges.rawValue
    @AppStorage(AppSettings.readerBackground) private var backgroundRaw: String = ReaderBackground.black.rawValue
    @AppStorage(AppSettings.readerWebtoonGap) private var webtoonGap: Double = 0
    @AppStorage(AppSettings.readerPageNumber) private var showPageNumber = false
    @AppStorage(AppSettings.readingKeepScreen) private var keepScreenOn = true

    private var novelFontBinding: Binding<NovelFontSize> {
        Binding(
            get: { NovelFontSize(rawValue: novelFontRaw) ?? .medium },
            set: { novelFontRaw = $0.rawValue }
        )
    }

    private var isWebtoon: Bool { viewModel.resolvedMode == .webtoon }

    var body: some View {
        NavigationStack {
            Form {
                if viewModel.isNovelMode {
                    fontSection
                } else {
                    modeSection
                    displaySection
                    controlsSection
                }
                brightnessSection
                if viewModel.isNovelMode {
                    Section { Toggle(String(localized: "Keep screen on"), isOn: $keepScreenOn) }
                }
            }
            .tint(DesignColors.accent)
            .navigationTitle(String(localized: "Reader settings"))
            .navigationBarTitleDisplayMode(.inline)
        }
        .preferredColorScheme(.dark)
    }

    @ViewBuilder private var modeSection: some View {
        Section(String(localized: "Reading mode")) {
            Picker("", selection: $viewModel.readingMode) {
                Text(String(localized: "Auto")).tag(ReadingMode.auto)
                Text(String(localized: "Paged")).tag(ReadingMode.paged)
                Text(String(localized: "Webtoon")).tag(ReadingMode.webtoon)
            }
            .pickerStyle(.segmented)
            .onChange(of: viewModel.readingMode) { _, _ in onChange() }

            // Direction only matters when pages are turned sideways.
            if !isWebtoon {
                Picker(String(localized: "Direction"), selection: $viewModel.direction) {
                    Text(String(localized: "Auto")).tag(ReadingDirection.auto)
                    Text(String(localized: "Left to right")).tag(ReadingDirection.ltr)
                    Text(String(localized: "Right to left")).tag(ReadingDirection.rtl)
                }
                .onChange(of: viewModel.direction) { _, _ in onChange() }
            }
        }
    }

    @ViewBuilder private var displaySection: some View {
        Section {
            Picker(String(localized: "Background"), selection: $backgroundRaw) {
                Text(String(localized: "Black")).tag(ReaderBackground.black.rawValue)
                Text(String(localized: "Gray")).tag(ReaderBackground.gray.rawValue)
                Text(String(localized: "White")).tag(ReaderBackground.white.rawValue)
            }
            .pickerStyle(.segmented)

            labeledSlider(
                String(localized: "Page width"),
                value: Double(viewModel.contentWidthScale).formatted(.percent.precision(.fractionLength(0)).locale(AppSettings.effectiveLocale)),
                binding: Binding(
                    get: { Double(viewModel.contentWidthScale) },
                    set: { viewModel.contentWidthScale = Float($0); viewModel.persistContentWidth() }
                ),
                range: 0.5...1.0, step: 0.05
            )

            if isWebtoon {
                labeledSlider(
                    String(localized: "Gap between pages"),
                    value: webtoonGap == 0 ? String(localized: "None") : "\(Int(webtoonGap)) pt",
                    binding: $webtoonGap,
                    range: 0...32, step: 4
                )
            }

            Toggle(String(localized: "Show page number"), isOn: $showPageNumber)
        } header: {
            Text(String(localized: "Display"))
        } footer: {
            Text(String(localized: "Narrow the page width on tablets so pages don't stretch to the screen edges."))
        }
    }

    @ViewBuilder private var controlsSection: some View {
        Section {
            // Webtoon mode only reacts to a centre tap.
            if !isWebtoon {
                Picker(String(localized: "Edge taps"), selection: $tapZonesRaw) {
                    Text(String(localized: "Off")).tag(ReaderTapZones.off.rawValue)
                    Text(String(localized: "Turn pages")).tag(ReaderTapZones.edges.rawValue)
                    Text(String(localized: "Inverted")).tag(ReaderTapZones.inverted.rawValue)
                }
            }
            Toggle(String(localized: "Keep screen on"), isOn: $keepScreenOn)
        } header: {
            Text(String(localized: "Controls"))
        } footer: {
            Text(String(localized: "A tap in the middle of the screen opens the menu. In webtoon mode edge taps do nothing."))
        }
    }

    @ViewBuilder private var brightnessSection: some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: "sun.min")
                    .foregroundStyle(.secondary)
                Slider(value: $brightness, in: 0.2...1.0)
                Image(systemName: "sun.max")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text(String(localized: "Brightness"))
        } footer: {
            Text(String(localized: "In-app dim only — your system brightness isn't touched."))
        }
    }

    @ViewBuilder private var fontSection: some View {
        Section {
            Picker("", selection: novelFontBinding) {
                ForEach(NovelFontSize.allCases) { size in
                    Text(size.displayLabel).tag(size)
                }
            }
            .pickerStyle(.segmented)
        } header: {
            Text(String(localized: "Font size"))
        }
    }

    private func labeledSlider(_ title: String, value: String, binding: Binding<Double>,
                               range: ClosedRange<Double>, step: Double) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Text(value)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Slider(value: binding, in: range, step: step)
        }
    }
}
