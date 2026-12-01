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
    /// Re-entrancy guard. `bootstrap()` is `@MainActor` but suspends at every
    /// `await`, so a second scene (or a retry tap) could otherwise interleave
    /// with the first call and register/resume everything twice.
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

        // Forward nested ObservableObject changes so EnvironmentObject views
        // re-render when source toggles change. Without this, `deps.sourceRegistry`
        // updates wouldn't propagate to views that observe AppDependencies.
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
        // Descriptors for sources that aren't in `BuiltInSources` (personal
        // servers). Collected while registering and seeded
        // after the built-ins, because `upsertDescriptor` only honours
        // `enabledByDefault` on insert.
        var runtimeDescriptors: [SourceDescriptor] = []

        do {
            try await database.open()

            // Local is always present — it's the file-import path.
            let localSource = LocalSource()
            sourceRegistry.register(localSource)

            // Personal manga servers (Komga) configured by the
            // user: clients for their own self-hosted libraries.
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

            // Seed/refresh source descriptors in the DB so the Sources screen
            // *can* persist enabled-state. Built-ins first (they carry the
            // `enabledByDefault` for Local), then everything registered at
            // runtime — `manga.source_id` has a foreign key onto `source`, so a
            // source without a row here loses every insert to
            // `FOREIGN KEY constraint failed` the moment it is cached or
            // imported. One transaction for the whole list. Log failures
            // instead of `try?` so the root cause shows up on TestFlight:
            // filter Console.app by subsystem `app.mangaki.ios`.
            do {
                try await sourcesRepository.upsertDescriptors(BuiltInSources.all + runtimeDescriptors)
            } catch {
                log.error("upsertDescriptor failed: \(error.localizedDescription, privacy: .public)")
            }

            // The enabled set is the user's choice, so a read failure must not
            // be papered over with a default: silently enabling only `local`
            // looks exactly like "the user turned everything off" and the app
            // presents an empty Browse/Library-import with no explanation.
            // Failing bootstrap surfaces the retryable error screen instead.
            let enabled = try await sourcesRepository.enabledIDs()
            sourceRegistry.applyEnabled(enabled)

            // Apply persisted user-defined source order so Browse search
            // sections and any source picker honour the user's preference.
            if let order = try? await sourcesRepository.orderMap() {
                sourceRegistry.applyDisplayOrder(order)
            }

            // The database is backed up, the page images are not. Reset the
            // "downloaded" flags whose files are missing before the queue
            // starts, so those chapters can be fetched again instead of opening
            // as blank pages forever.
            do {
                let reset = try await chapterRepository.reconcileDownloadedFiles()
                if reset > 0 {
                    log.info("reset \(reset) downloaded chapter(s) with missing files")
                }
            } catch {
                log.error("download reconcile failed: \(error.localizedDescription, privacy: .public)")
            }

            // Imported files of titles removed from the library.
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

    /// Register the handlers for the identifiers declared in `Info.plist`.
    ///
    /// Called from `AppDelegate` before launch completes: registering later is
    /// an error, and registering the same identifier twice kills the app.
    func registerBackgroundTasks() {
        guard !didRegisterBackgroundTasks else { return }
        didRegisterBackgroundTasks = true

        let scheduler = BGTaskScheduler.shared
        // The launch handler may run on any queue and hands over a
        // non-`Sendable` `BGTask`; only the `@unchecked Sendable` wrapper
        // crosses into the main actor, where the dependency graph lives.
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
            // The identifier is missing from BGTaskSchedulerPermittedIdentifiers
            // — background work stays dormant, nothing else breaks.
            Self.backgroundLog.error("BGTask registration rejected by the scheduler")
        }
    }

    /// Ask the system for the next pass of each task. iOS does not repeat a
    /// request after it fired, so this runs at launch and at the start of every
    /// handler.
    func scheduleBackgroundTasks() {
        let refresh = BGAppRefreshTaskRequest(identifier: Self.refreshTaskID)
        refresh.earliestBeginDate = Date(timeIntervalSinceNow: 4 * 60 * 60)
        submit(refresh)

        // Long-running work with the app in the background. Power is not
        // required so a phone on a charger overnight and one on battery both
        // qualify; the network is, because this drains the download queue.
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
            // Simulator, background refresh disabled in Settings, or a request
            // already pending. Background work is an optimisation here; the
            // app stays fully usable without it.
            Self.backgroundLog.error(
                "BGTask submit \(request.identifier, privacy: .public) failed: \(error.localizedDescription, privacy: .public)"
            )
        }
    }

    /// Drain the download queue while iOS keeps the process alive.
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
            // Arbitrary queue, roughly a second of budget: report the task as
            // unfinished immediately, ask the queue to stop at the next page
            // boundary, and cancel the wait loop. Pages already written are
            // kept and the row is requeued by `requeueInterrupted()` next pass.
            completion.complete(success: false)
            work.cancel()
            Task { await coordinator.stopForBackgroundExpiration() }
        }
    }

    private func runCleanupTask(_ completion: BackgroundTaskCompletion) async {
        // A background launch can be the first thing this process does: there
        // is no scene, so nothing has opened the database or registered the
        // sources the queue needs yet.
        await bootstrap()
        guard isBootstrapped else {
            completion.complete(success: false)
            return
        }
        let drained = await downloadCoordinator.drainQueue()
        completion.complete(success: drained)
    }

    /// Poll the library for new chapters.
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
            // `refreshLibrary` is cancellation-aware and stops at the next
            // await point; the completion gate makes the late result harmless.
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

/// Static descriptors for sources whose code is bundled in the app binary.
/// At bootstrap these get upserted into the `source` table so the Sources
/// screen can show them as available, regardless of network availability.
enum BuiltInSources {
    /// Only `Local` ships in the binary; every other source is added at
    /// runtime (a personal server the user adds).
    /// Computed so the name follows the language the user picked in-app.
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
