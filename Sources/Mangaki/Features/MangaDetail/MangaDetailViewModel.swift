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
    /// Transient failure from a user action; `error` is the full-screen state when no cached title exists.
    @Published var actionError: String?

    private var deps: AppDependencies?
    private var mangaID: String = ""
    private let pollingTask = PollingTask()
    private var readingObserver: AnyCancellable?
    private static let log = Logger.mangaki("manga-detail")

    @Published private(set) var progress: ProgressRecord?

    /// Where Read/Continue lands: the bookmarked chapter if unfinished, else the one after it.
    /// Without a bookmark: the earliest unread chapter. Paid chapters are skipped.
    /// Chapters are sorted by number, descending.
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

        // Every assignment below re-checks `self.mangaID`: a stale fetch must not write another manga's data onto a fresh view.
        let requestedID = mangaID
        Self.log.info("load() requested \(requestedID, privacy: .public)")

        // `.task(id:)` fires on every appearance, including returning from the reader: once loaded,
        // re-entry is a cache read. An empty chapter list still retries so a failed first fetch isn't a blank screen.
        if !force, manga != nil, !chapters.isEmpty {
            await reloadFromCache(mangaID: requestedID, deps: deps)
            return
        }

        // Only overwrite on success: a failed read must not wipe the header of a loaded title.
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

        startPollingIfNeeded()
    }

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
            // Only after the write landed.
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
                // `enqueue` is idempotent per chapter and requeues a paused or failed row in place.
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
            // Retry the existing `download_item` row to keep already-written pages, rather than
            // creating a sibling queued row. The point lookup avoids building the whole downloads feed.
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
        // Polling fires every 1.5s; without the guard SwiftUI re-diffs hundreds of rows for nothing.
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
