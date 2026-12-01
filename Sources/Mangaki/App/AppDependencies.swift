import Foundation
import GRDB
import Combine
import BackgroundTasks
import os.log

@MainActor
final class AppDependencies: ObservableObject {
    static let shared = AppDependencies()
    private var cancellables: Set<AnyCancellable> = []

    let database: DatabaseManager
    let sourceRegistry: SourceRegistry
    let imageLoader: ImageLoader
    let downloadCoordinator: DownloadCoordinator
    let mangaRepository: MangaRepository
    let chapterRepository: ChapterRepository
    let pageRepository: PageRepository
    let readingRepository: ReadingRepository
    let sourcesRepository: SourcesRepository
    let settingsService: SettingsService
    let updatesService: UpdatesService
    let personalServerStore: PersonalServerStore

    @Published var isBootstrapped = false
    @Published var bootstrapError: String?
    /// `bootstrap()` suspends at every `await`; without this a second scene or retry
    /// tap interleaves and registers/resumes everything twice.
    private var isBootstrapping = false

    private init() {
        self.database = DatabaseManager()
        self.imageLoader = ImageLoader()
        self.sourceRegistry = SourceRegistry()
        self.mangaRepository = MangaRepository(database: database)
        self.chapterRepository = ChapterRepository(database: database)
        self.pageRepository = PageRepository(database: database)
        self.readingRepository = ReadingRepository(database: database)
        self.sourcesRepository = SourcesRepository(database: database)
        self.settingsService = SettingsService(database: database)
        self.downloadCoordinator = DownloadCoordinator(
            database: database,
            sourceRegistry: sourceRegistry
        )
        self.updatesService = UpdatesService(
            mangaRepository: mangaRepository,
            chapterRepository: chapterRepository,
            sourceRegistry: sourceRegistry
        )
        self.personalServerStore = PersonalServerStore()

        // Nested ObservableObject changes don't propagate to views observing AppDependencies.
        sourceRegistry.objectWillChange
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }

    func bootstrap() async {
        guard !isBootstrapped, !isBootstrapping else { return }
        isBootstrapping = true
        bootstrapError = nil
        defer { isBootstrapping = false }

        let log = Logger.mangaki("bootstrap")
        // Personal-server descriptors, seeded after the built-ins: `upsertDescriptor` only
        // honours `enabledByDefault` on insert.
        var runtimeDescriptors: [SourceDescriptor] = []

        do {
            try await database.open()

            let localSource = LocalSource()
            sourceRegistry.register(localSource)

            let serverConfigs = await personalServerStore.all()
            for config in serverConfigs {
                let password = personalServerStore.password(for: config.id)
                switch config.kind {
                case .komga:
                    let source = KomgaSource(config: config, password: password)
                    source.registerImageHeaders()
                    sourceRegistry.register(source)
                }
                runtimeDescriptors.append(SourceDescriptor(
                    id: config.sourceID,
                    name: config.name,
                    baseURL: config.baseURL.absoluteString,
                    iconURL: nil,
                    description: String(
                        localized: "Personal \(config.kind.displayName) server",
                        bundle: AppSettings.localizationBundle,
                        locale: AppSettings.effectiveLocale
                    ),
                    language: "any",
                    nsfw: false,
                    enabledByDefault: false
                ))
            }

            // `manga.source_id` is a foreign key onto `source`: a source without a row here
            // fails every insert. One transaction for the whole list; failures are logged
            // (subsystem `app.mangaki.ios`) so the cause shows up on TestFlight.
            do {
                try await sourcesRepository.upsertDescriptors(BuiltInSources.all + runtimeDescriptors)
            } catch {
                log.error("upsertDescriptor failed: \(error.localizedDescription, privacy: .public)")
            }

            // No default on read failure: enabling only `local` looks like "the user turned
            // everything off". Failing bootstrap shows the retryable error screen instead.
            let enabled = try await sourcesRepository.enabledIDs()
            sourceRegistry.applyEnabled(enabled)

            if let order = try? await sourcesRepository.orderMap() {
                sourceRegistry.applyDisplayOrder(order)
            }

            // The database is backed up, page images are not: reset "downloaded" flags whose
            // files are missing before the queue starts so those chapters re-download.
            do {
                let reset = try await chapterRepository.reconcileDownloadedFiles()
                if reset > 0 {
                    log.info("reset \(reset) downloaded chapter(s) with missing files")
                }
            } catch {
                log.error("download reconcile failed: \(error.localizedDescription, privacy: .public)")
            }

            do {
                let kept = try await mangaRepository.pruneOutsideLibrary(sourceID: localSource.id)
                localSource.removeImports(keeping: kept)
            } catch {
                log.error("local import cleanup failed: \(error.localizedDescription, privacy: .public)")
            }

            await downloadCoordinator.resume()
            isBootstrapped = true
        } catch {
            bootstrapError = error.localizedDescription
        }
    }

    // MARK: - Background tasks

    private static let cleanupTaskID = "app.mangaki.cleanup"
    private static let refreshTaskID = "app.mangaki.refresh"
    private static let backgroundLog = Logger.mangaki("background")

    private var didRegisterBackgroundTasks = false

    /// Called from `AppDelegate` before launch completes: registering later is an error
    /// and registering an identifier twice kills the app.
    func registerBackgroundTasks() {
        guard !didRegisterBackgroundTasks else { return }
        didRegisterBackgroundTasks = true

        let scheduler = BGTaskScheduler.shared
        // The handler runs on any queue with a non-`Sendable` `BGTask`; only the
        // `@unchecked Sendable` wrapper crosses to the main actor.
        let cleanupRegistered = scheduler.register(
            forTaskWithIdentifier: Self.cleanupTaskID, using: nil
        ) { task in
            let completion = BackgroundTaskCompletion(task: task)
            Task { @MainActor in
                AppDependencies.shared.beginCleanupTask(completion)
            }
        }
        let refreshRegistered = scheduler.register(
            forTaskWithIdentifier: Self.refreshTaskID, using: nil
        ) { task in
            let completion = BackgroundTaskCompletion(task: task)
            Task { @MainActor in
                AppDependencies.shared.beginRefreshTask(completion)
            }
        }
        if !cleanupRegistered || !refreshRegistered {
            // Identifier missing from BGTaskSchedulerPermittedIdentifiers.
            Self.backgroundLog.error("BGTask registration rejected by the scheduler")
        }
    }

    /// iOS does not repeat a request after it fired, so this runs at launch and at the
    /// start of every handler.
    func scheduleBackgroundTasks() {
        let refresh = BGAppRefreshTaskRequest(identifier: Self.refreshTaskID)
        refresh.earliestBeginDate = Date(timeIntervalSinceNow: 4 * 60 * 60)
        submit(refresh)

        // Power is not required; the network is, because this drains the download queue.
        let cleanup = BGProcessingTaskRequest(identifier: Self.cleanupTaskID)
        cleanup.earliestBeginDate = Date(timeIntervalSinceNow: 6 * 60 * 60)
        cleanup.requiresExternalPower = false
        cleanup.requiresNetworkConnectivity = true
        submit(cleanup)
    }

    private func submit(_ request: BGTaskRequest) {
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            // Simulator, background refresh disabled in Settings, or a request already pending.
            Self.backgroundLog.error(
                "BGTask submit \(request.identifier, privacy: .public) failed: \(error.localizedDescription, privacy: .public)"
            )
        }
    }

    private func beginCleanupTask(_ completion: BackgroundTaskCompletion) {
        let task = completion.rawTask
        scheduleBackgroundTasks()
        let work = Task { [weak self] in
            guard let self else {
                completion.complete(success: false)
                return
            }
            await self.runCleanupTask(completion)
        }
        let coordinator = downloadCoordinator
        task.expirationHandler = {
            // Runs on an arbitrary queue with about a second of budget: report unfinished,
            // stop the queue at the next page boundary, cancel the wait loop. Written pages
            // are kept; `requeueInterrupted()` requeues the row next pass.
            completion.complete(success: false)
            work.cancel()
            Task { await coordinator.stopForBackgroundExpiration() }
        }
    }

    private func runCleanupTask(_ completion: BackgroundTaskCompletion) async {
        // A background launch has no scene, so nothing has opened the database or
        // registered sources yet.
        await bootstrap()
        guard isBootstrapped else {
            completion.complete(success: false)
            return
        }
        let drained = await downloadCoordinator.drainQueue()
        completion.complete(success: drained)
    }

    private func beginRefreshTask(_ completion: BackgroundTaskCompletion) {
        let task = completion.rawTask
        scheduleBackgroundTasks()
        let work = Task { [weak self] in
            guard let self else {
                completion.complete(success: false)
                return
            }
            await self.runRefreshTask(completion)
        }
        task.expirationHandler = {
            // `refreshLibrary` stops at the next await; the completion gate makes a late result harmless.
            completion.complete(success: false)
            work.cancel()
        }
    }

    private func runRefreshTask(_ completion: BackgroundTaskCompletion) async {
        await bootstrap()
        guard isBootstrapped else {
            completion.complete(success: false)
            return
        }
        var success = false
        do {
            _ = try await updatesService.refreshLibrary()
            success = true
        } catch {
            Self.backgroundLog.error(
                "background refresh failed: \(error.localizedDescription, privacy: .public)"
            )
        }
        completion.complete(success: success && !Task.isCancelled)
    }
}

/// Descriptors for sources bundled in the binary, upserted into the `source` table at bootstrap.
enum BuiltInSources {
    /// Computed so names follow the in-app language.
    static var all: [SourceDescriptor] { [
        SourceDescriptor(
            id: SourceID.localRawValue,
            name: String(localized: "Local files", bundle: AppSettings.localizationBundle, locale: AppSettings.effectiveLocale),
            baseURL: nil,
            iconURL: nil,
            description: String(localized: "CBZ / EPUB / PDF imported from Files", bundle: AppSettings.localizationBundle, locale: AppSettings.effectiveLocale),
            language: "any",
            nsfw: false,
            enabledByDefault: true
        ),
    ] }
}
