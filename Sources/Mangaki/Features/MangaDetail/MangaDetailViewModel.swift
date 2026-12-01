import Foundation
import SwiftUI
import Combine
import os.log

@MainActor
final class MangaDetailViewModel: ObservableObject {
    @Published private(set) var manga: MangaRecord?
    @Published private(set) var chapters: [ChapterRecord] = []
    @Published private(set) var isLoading: Bool = false
    @Published var error: String?
    /// Transient failure from a user action (status change, enqueue, retry).
    /// Kept separate from `error`, which only drives the full-screen failure
    /// state when there is no cached title to show.
    @Published var actionError: String?

    private var deps: AppDependencies?
    private var mangaID: String = ""
    private let pollingTask = PollingTask()
    private var readingObserver: AnyCancellable?
    private static let log = Logger.mangaki("manga-detail")

    /// The reader's bookmark for this title: the chapter last open, its page
    /// and whether it was finished.
    @Published private(set) var progress: ProgressRecord?

    /// Where Read/Continue lands. The bookmark wins: the chapter left
    /// unfinished, or the one after a finished chapter. The old rule — the
    /// earliest unread chapter — sent a reader who started at ch. 50 back to
    /// ch. 1. Without a bookmark: the earliest unread chapter. Paid chapters
    /// are skipped. Chapters are sorted by number, descending.
    var nextChapterToRead: ChapterRecord? {
        let readable = chapters.filter { !$0.isPaid }
        if let chapterID = progress?.chapterID,
           let current = chapters.first(where: { $0.id == chapterID }) {
            guard progress?.completed == true else { return current }
            return readable.last(where: { $0.number > current.number }) ?? current
        }
        return readable.last(where: { !$0.read }) ?? readable.last
    }

    var nextChapterButtonTitle: String {
        guard let chapter = nextChapterToRead else { return String(localized: "Read") }
        let num = ChapterLabel.number(chapter.number)
        if progress?.chapterID != nil || chapters.contains(where: \.read) {
            return String(localized: "Continue · ch. \(num)")
        }
        return String(localized: "Read · ch. \(num)")
    }

    private var hasActiveDownloads: Bool {
        chapters.contains { $0.downloadStatus == .queued || $0.downloadStatus == .downloading }
    }

    func load(mangaID: String, deps: AppDependencies) async {
        await load(mangaID: mangaID, deps: deps, force: false)
    }

    private func load(mangaID: String, deps: AppDependencies, force: Bool) async {
        self.deps = deps
        observeReadingChanges()
        if self.mangaID != mangaID {
            // Same view model can outlive a navigation in theory — never let
            // the previous title's cache leak into the new one.
            self.mangaID = mangaID
            manga = nil
            chapters = []
            progress = nil
        }
        self.error = nil
        self.isLoading = true
        defer { if self.mangaID == mangaID { self.isLoading = false } }

        // Snapshot — every assignment below re-checks `self.mangaID` to make
        // sure the user hasn't navigated to a different manga while this
        // load was in flight. Without the guard a stale fetch can write the
        // wrong manga's `chapters`/`manga` onto a fresh detail view.
        let requestedID = mangaID
        Self.log.info("load() requested \(requestedID, privacy: .public)")

        // `.task(id:)` fires on every appearance, including returning from
        // the reader. Once this title is loaded, re-entry is a cheap cache
        // read — the network is only touched by the explicit Refresh action.
        // An empty chapter list still retries, otherwise a failed first fetch
        // would leave the screen blank until the user finds the menu.
        if !force, manga != nil, !chapters.isEmpty {
            await reloadFromCache(mangaID: requestedID, deps: deps)
            return
        }

        // `try?` here used to assign `nil` on a read failure and wipe the
        // header of an already-loaded title. Only overwrite on success.
        if let initialManga = try? await deps.mangaRepository.fetch(id: requestedID) {
            guard self.mangaID == requestedID else { return }
            manga = initialManga
        }
        if let initialChapters = try? await deps.chapterRepository.chapters(mangaID: requestedID) {
            guard self.mangaID == requestedID else { return }
            chapters = initialChapters
        }
        await refreshProgress()
        Self.log.info("cache: manga=\(self.manga != nil) chapters=\(self.chapters.count)")

        guard let source = deps.sourceRegistry.source(forCompositeID: requestedID) else {
            Self.log.error("no source registered for \(requestedID, privacy: .public)")
            if manga == nil {
                error = String(localized: "Source for this title is no longer available")
            }
            startPollingIfNeeded()
            return
        }

        if let slug = resolveSlug(for: requestedID) {
            do {
                let details = try await source.mangaDetails(slug: slug)
                guard self.mangaID == requestedID else { return }
                try await deps.mangaRepository.upsertDetails(details)
                if let refreshed = try? await deps.mangaRepository.fetch(id: requestedID) {
                    guard self.mangaID == requestedID else { return }
                    manga = refreshed
                }
                Self.log.info("details ok")
            } catch let err as SourceError {
                guard self.mangaID == requestedID else { return }
                Self.log.error("mangaDetails(\(slug, privacy: .public)) failed: \(err.localizedDescription, privacy: .public)")
                if manga == nil { error = err.localizedDescription }
            } catch {
                guard self.mangaID == requestedID else { return }
                Self.log.error("mangaDetails failed (other): \(error.localizedDescription, privacy: .public)")
                if manga == nil { self.error = error.localizedDescription }
            }
        }

        do {
            let fetched = try await source.chapters(mangaID: requestedID)
            guard self.mangaID == requestedID else { return }
            try await deps.chapterRepository.upsert(fetched)
            let reloaded = try await deps.chapterRepository.chapters(mangaID: requestedID)
            guard self.mangaID == requestedID else { return }
            if chapters != reloaded { chapters = reloaded }
            Self.log.info("chapters ok count=\(reloaded.count)")
        } catch let err as SourceError {
            guard self.mangaID == requestedID else { return }
            Self.log.error("chapters() failed: \(err.localizedDescription, privacy: .public)")
            if chapters.isEmpty && manga == nil { error = err.localizedDescription }
        } catch {
            guard self.mangaID == requestedID else { return }
            Self.log.error("chapters() failed (other): \(error.localizedDescription, privacy: .public)")
            if chapters.isEmpty && manga == nil { self.error = error.localizedDescription }
        }

        await resolveImportedProgressIfNeeded(deps: deps)
        guard self.mangaID == requestedID else { return }

        // If there were leftover queued/downloading from previous session — resume polling
        startPollingIfNeeded()
    }

    /// Cheap path for `.task(id:)` re-entry: re-read what's already persisted
    /// and keep download polling alive, without touching the network.
    private func reloadFromCache(mangaID: String, deps: AppDependencies) async {
        if let refreshed = try? await deps.mangaRepository.fetch(id: mangaID) {
            guard self.mangaID == mangaID else { return }
            manga = refreshed
        }
        await refreshChapters()
        startPollingIfNeeded()
    }

    func retry() async {
        guard let deps, !mangaID.isEmpty else { return }
        await load(mangaID: mangaID, deps: deps, force: true)
    }

    /// If a tracker import left a pending chapter number on this manga, try to
    /// match it to a real chapter now that chapters are loaded — write a
    /// `progress` row, mark all earlier chapters as read, and clear the marker.
    private func resolveImportedProgressIfNeeded(deps: AppDependencies) async {
        guard let manga, let chapterNumberStr = manga.importedProgressChapter else { return }
        guard let chapterNumber = Double(chapterNumberStr) else {
            try? await deps.mangaRepository.clearImportedProgressChapter(manga.id)
            return
        }
        // Don't overwrite local progress if the user has already started reading.
        if let existing = try? await deps.readingRepository.progress(mangaID: manga.id), existing.pageIndex > 0 || existing.completed {
            try? await deps.mangaRepository.clearImportedProgressChapter(manga.id)
            return
        }
        // Find best matching chapter (closest number <= target).
        let candidate = chapters.first { $0.number == chapterNumber }
            ?? chapters.filter { $0.number <= chapterNumber }.max(by: { $0.number < $1.number })
        guard let chapter = candidate else { return }
        try? await deps.readingRepository.saveProgress(
            mangaID: manga.id, chapterID: chapter.id,
            pageIndex: 0, completed: true
        )
        try? await deps.readingRepository.markReadUpTo(mangaID: manga.id, chapterNumber: chapter.number)
        try? await deps.mangaRepository.clearImportedProgressChapter(manga.id)
        chapters = (try? await deps.chapterRepository.chapters(mangaID: manga.id)) ?? chapters
        await reloadManga(deps: deps)
    }

    func toggleLibrary() async {
        guard let deps, let manga else { return }
        do {
            try await deps.mangaRepository.setInLibrary(manga.id, inLibrary: !manga.inLibrary)
            await reloadManga(deps: deps)
        } catch {
            actionError = error.localizedDescription
        }
    }

    func setLibraryStatus(_ status: LibraryStatus?) async {
        guard let deps, let manga else { return }
        do {
            try await deps.mangaRepository.setLibraryStatus(manga.id, status: status)
            await reloadManga(deps: deps)
            // Only after the write landed — the old order celebrated a status
            // change that could have failed and been lost on next launch.
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func reloadManga(deps: AppDependencies) async {
        guard let refreshed = try? await deps.mangaRepository.fetch(id: mangaID) else { return }
        guard self.mangaID == refreshed.id else { return }
        manga = refreshed
    }

    func downloadChapter(_ chapter: ChapterRecord) async {
        guard let deps else { return }
        do {
            switch chapter.downloadStatus {
            case .queued, .downloading, .completed:
                // Double taps must not enqueue the same chapter twice.
                return
            case .none, .failed, .paused:
                // `enqueue` is idempotent per chapter and requeues a paused
                // or failed row in place, so no duplicate `download_item` can
                // appear behind the button.
                try await deps.downloadCoordinator.enqueue(chapter: chapter)
            }
        } catch {
            actionError = error.localizedDescription
        }
        await refreshChapters()
        startPollingIfNeeded()
    }

    /// Bulk download from the chapter selection. Paid chapters and ones
    /// already queued, downloading or downloaded are skipped; the rest are
    /// queued oldest first so the reading order downloads first.
    func downloadChapters(ids: Set<String>) async {
        guard let deps else { return }
        let toQueue = chapters
            .filter { ids.contains($0.id) && !$0.isPaid }
            .filter { [.none, .failed, .paused].contains($0.downloadStatus) }
            .sorted { $0.number < $1.number }
        var failures = 0
        var lastError: Error?
        for chapter in toQueue {
            do {
                try await deps.downloadCoordinator.enqueue(chapter: chapter)
            } catch {
                failures += 1
                lastError = error
            }
        }
        if let lastError {
            actionError = failures == 1
                ? lastError.localizedDescription
                : String(localized: "\(failures) chapters couldn't be queued: \(lastError.localizedDescription)")
        }
        await refreshChapters()
        startPollingIfNeeded()
    }

    func setRead(chapterIDs: Set<String>, read: Bool) async {
        guard let deps, !chapterIDs.isEmpty else { return }
        do {
            try await deps.readingRepository.setRead(chapterIDs: Array(chapterIDs), read: read, mangaID: mangaID)
        } catch {
            actionError = error.localizedDescription
        }
    }

    func retryFailedDownload(_ chapter: ChapterRecord) async {
        guard let deps else { return }
        do {
            // Prefer retrying the existing `download_item` row: it flips that
            // exact row back to queued (preserving already-written pages),
            // instead of creating a sibling queued row for the same chapter.
            // A point lookup by chapter is enough — no need to build the
            // whole downloads feed.
            if let failedItemID = await deps.downloadCoordinator.itemID(
                forChapterID: chapter.id, status: .failed
            ) {
                try await deps.downloadCoordinator.retry(itemID: failedItemID)
            } else {
                try await deps.downloadCoordinator.enqueue(chapter: chapter)
            }
        } catch {
            actionError = error.localizedDescription
        }
        await refreshChapters()
        startPollingIfNeeded()
    }

    /// Bulk action from the overflow menu — flip every chapter's read flag.
    /// The list refreshes through `ReadingRepository.didChange`.
    func markAllChapters(read: Bool) async {
        guard let deps, !mangaID.isEmpty else { return }
        do {
            try await deps.readingRepository.setAllRead(mangaID: mangaID, read: read)
        } catch {
            actionError = error.localizedDescription
        }
    }

    func setRead(_ chapter: ChapterRecord, read: Bool) async {
        guard let deps else { return }
        do {
            try await deps.readingRepository.setRead(chapterIDs: [chapter.id], read: read, mangaID: chapter.mangaID)
        } catch {
            actionError = error.localizedDescription
        }
    }

    /// Mark this chapter and every earlier one as read — catching up on a
    /// series read elsewhere.
    func markReadUpTo(_ chapter: ChapterRecord) async {
        guard let deps else { return }
        do {
            try await deps.readingRepository.markReadUpTo(mangaID: chapter.mangaID, chapterNumber: chapter.number)
        } catch {
            actionError = error.localizedDescription
        }
    }

    /// Reading happens in the full-screen reader on top of this screen, which
    /// stays alive underneath and gets no appear event when the cover closes.
    /// Listen for reading writes instead, so read marks show up immediately.
    private func observeReadingChanges() {
        guard readingObserver == nil else { return }
        readingObserver = NotificationCenter.default.publisher(for: ReadingRepository.didChange)
            .compactMap { $0.userInfo?["mangaID"] as? String }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] changedID in
                guard let self, changedID == self.mangaID else { return }
                Task { await self.refreshChapters() }
            }
    }

    private func startPollingIfNeeded() {
        guard hasActiveDownloads else { return }
        pollingTask.start(interval: 1.5) { [weak self] in
            guard let self else { return false }
            await self.refreshChapters()
            return self.hasActiveDownloads
        }
    }

    private func refreshProgress() async {
        guard let deps else { return }
        let requestedID = mangaID
        let saved = try? await deps.readingRepository.progress(mangaID: requestedID)
        guard mangaID == requestedID else { return }
        if progress?.chapterID != saved?.chapterID
            || progress?.completed != saved?.completed
            || progress?.pageIndex != saved?.pageIndex {
            progress = saved
        }
    }

    private func refreshChapters() async {
        guard let deps else { return }
        await refreshProgress()
        let updated = (try? await deps.chapterRepository.chapters(mangaID: mangaID)) ?? chapters
        // Polling fires every 1.5s — without a diff guard SwiftUI re-diffs
        // hundreds of chapter rows even when nothing changed.
        if chapters != updated { chapters = updated }
    }

    private func resolveSlug(for mangaID: String) -> String? {
        if let parts = MangaSummary.decompose(mangaID) {
            return parts.remoteID
        }
        return nil
    }

    func stopPolling() { pollingTask.stop() }
}
