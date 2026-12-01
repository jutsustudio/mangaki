import Foundation
import os.log

/// Refreshes the chapter list of every library manga. A chapter is new when its id
/// was not known locally before the pass.
actor UpdatesService {
    private static let log = Logger.mangaki("updates")
    /// Titles refreshed at once. Sources share a global `RateLimiter`, so launching the
    /// whole library parks hundreds of tasks in it and holds every chapter list in memory.
    private static let maxConcurrentFetches = 6
    /// Titles per DB write, so fetched lists are released progressively.
    private static let writeChunkSize = 16

    private let mangaRepository: MangaRepository
    private let chapterRepository: ChapterRepository
    private let sourceRegistry: SourceRegistry

    /// Automatic refreshes skip a manga polled within this window. A user-initiated
    /// refresh passes `force`: the automatic pass on opening the tab stamps every title,
    /// so honouring the window would make Refresh a no-op.
    private let cooldown: TimeInterval = 15 * 60

    /// Titles whose rating was tried in this process. `rating == nil` can't remember a
    /// failed attempt; `rating_attempted_at` covers launches, this set covers repeated
    /// Library appearances within a session. Bounded by the library size.
    private var attemptedRatingIDs: Set<String> = []

    init(mangaRepository: MangaRepository,
         chapterRepository: ChapterRepository,
         sourceRegistry: SourceRegistry) {
        self.mangaRepository = mangaRepository
        self.chapterRepository = chapterRepository
        self.sourceRegistry = sourceRegistry
    }

    struct Summary: Sendable {
        /// Titles fetched from the source *and* written to the DB.
        let checked: Int
        let newChapters: Int
        /// Due titles that did not refresh (network/write error, cancellation).
        let failed: Int
        /// Titles not attempted (cooldown, no installed source).
        let skipped: Int

        init(checked: Int, newChapters: Int, failed: Int = 0, skipped: Int = 0) {
            self.checked = checked
            self.newChapters = newChapters
            self.failed = failed
            self.skipped = skipped
        }
    }

    private struct Fetch: Sendable {
        let mangaID: String
        let chapters: [ChapterDTO]
        let newCount: Int
    }

    private enum FetchOutcome: Sendable {
        case fetched(Fetch)
        case failed(mangaID: String, reason: String)
        case cancelled
    }

    @discardableResult
    func refreshLibrary(force: Bool = false) async throws -> Summary {
        let library = try await mangaRepository.library()
        let now = Date()
        let toCheck = force
            ? library
            : library.filter { record in
                guard let last = record.lastChapterCheckAt else { return true }
                return now.timeIntervalSince(last) > cooldown
            }

        // Resolve sources up front so a title without one counts as skipped, not checked.
        var skipped = library.count - toCheck.count
        var jobs: [(manga: MangaRecord, source: MangaSource)] = []
        for manga in toCheck {
            if Task.isCancelled { break }
            guard let source = await self.source(forCompositeID: manga.id) else {
                skipped += 1
                continue
            }
            jobs.append((manga, source))
        }
        guard !jobs.isEmpty, !Task.isCancelled else {
            return Summary(checked: 0, newChapters: 0, skipped: skipped)
        }

        let snapshot = try await chapterRepository.knownChapterIDs(forMangaIDs: jobs.map { $0.manga.id })

        // Only the network is parallel, in a bounded window. Lists are written in chunks as
        // they arrive so a long refresh shows progress and a cancelled one (tab left,
        // background task expired) keeps what it already downloaded.
        var checked = 0
        var newChapters = 0
        var failed = 0
        var buffer: [Fetch] = []
        await withTaskGroup(of: FetchOutcome.self) { group in
            var pending = jobs.makeIterator()
            for _ in 0..<Self.maxConcurrentFetches {
                guard let job = pending.next() else { break }
                self.scheduleFetch(job, existing: snapshot[job.manga.id] ?? [], in: &group)
            }
            while let outcome = await group.next() {
                switch outcome {
                case .fetched(let fetch):
                    buffer.append(fetch)
                case .failed(let mangaID, let reason):
                    failed += 1
                    Self.log.error("refresh \(mangaID, privacy: .public) failed: \(reason, privacy: .public)")
                case .cancelled:
                    // Not a source failure, but the title was not refreshed either.
                    failed += 1
                }
                if buffer.count >= Self.writeChunkSize {
                    let result = await self.persist(buffer, checkedAt: now)
                    checked += result.checked
                    newChapters += result.newChapters
                    failed += result.failed
                    buffer.removeAll(keepingCapacity: true)
                }
                guard !Task.isCancelled else { break }
                if let job = pending.next() {
                    self.scheduleFetch(job, existing: snapshot[job.manga.id] ?? [], in: &group)
                }
            }
            if Task.isCancelled { group.cancelAll() }
        }
        if !buffer.isEmpty {
            let result = await persist(buffer, checkedAt: now)
            checked += result.checked
            newChapters += result.newChapters
            failed += result.failed
        }

        return Summary(
            checked: checked,
            newChapters: newChapters,
            failed: failed,
            skipped: skipped
        )
    }

    /// Writes one chunk and stamps its titles as checked, only after the chapters landed:
    /// a failed write must not leave "3 new chapters", an empty list and a cooldown.
    private func persist(_ chunk: [Fetch], checkedAt now: Date) async -> (checked: Int, newChapters: Int, failed: Int) {
        do {
            try await chapterRepository.upsert(chunk.flatMap(\.chapters))
        } catch {
            Self.log.error(
                "refresh: chapter write failed for \(chunk.count) title(s): \(error.localizedDescription, privacy: .public)"
            )
            return (0, 0, chunk.count)
        }
        do {
            try await mangaRepository.markChapterCheckCompletedMany(chunk.map(\.mangaID), at: now)
        } catch {
            Self.log.error(
                "refresh: stamping \(chunk.count) title(s) failed: \(error.localizedDescription, privacy: .public)"
            )
        }
        return (chunk.count, chunk.reduce(0) { $0 + $1.newCount }, 0)
    }

    private func scheduleFetch(
        _ job: (manga: MangaRecord, source: MangaSource),
        existing: Set<String>,
        in group: inout TaskGroup<FetchOutcome>
    ) {
        let mangaID = job.manga.id
        let source = job.source
        group.addTask {
            if Task.isCancelled { return .cancelled }
            do {
                let fetched = try await source.chapters(mangaID: mangaID)
                let delta = fetched.reduce(0) { $0 + (existing.contains($1.id) ? 0 : 1) }
                return .fetched(Fetch(mangaID: mangaID, chapters: fetched, newCount: delta))
            } catch is CancellationError {
                return .cancelled
            } catch {
                return .failed(mangaID: mangaID, reason: error.localizedDescription)
            }
        }
    }

    private func source(forCompositeID id: String) async -> MangaSource? {
        await MainActor.run { sourceRegistry.source(forCompositeID: id) }
    }

    /// Fills `rating == nil` library titles from their source, at most `limit` per call.
    /// Meant to run once per session from LibraryView; safe to repeat, since rated
    /// titles and titles already tried in this process are skipped.
    func backfillRatings(limit: Int = 200) async {
        guard !Task.isCancelled else { return }
        let candidates: [MangaRecord]
        do {
            // `rating_attempted_at NULLS FIRST`: never-tried titles, then the longest-waiting.
            let ordered = try await mangaRepository.unratedForBackfill(limit: limit)
            candidates = Array(ordered.filter { !attemptedRatingIDs.contains($0.id) }.prefix(limit))
        } catch {
            Self.log.error("rating backfill: candidate read failed: \(error.localizedDescription, privacy: .public)")
            return
        }
        guard !candidates.isEmpty else { return }
        for record in candidates { attemptedRatingIDs.insert(record.id) }

        // Sources have their own rate limiters, so 4 concurrent is safe. One batch write
        // at the end instead of a transaction per title.
        var ratings: [(id: String, rating: Double)] = []
        await withTaskGroup(of: (String, Double)?.self) { group in
            let maxConcurrent = 4
            var iterator = candidates.makeIterator()
            for _ in 0..<maxConcurrent {
                guard let record = iterator.next() else { break }
                self.scheduleScoreFetch(record: record, in: &group)
            }
            // Refill as results drain to keep `maxConcurrent` in flight.
            while let result = await group.next() {
                if let result { ratings.append((id: result.0, rating: result.1)) }
                guard !Task.isCancelled else { break }
                if let record = iterator.next() {
                    self.scheduleScoreFetch(record: record, in: &group)
                }
            }
            if Task.isCancelled { group.cancelAll() }
        }
        if !ratings.isEmpty {
            do {
                try await mangaRepository.setRatings(ratings)
            } catch {
                Self.log.error(
                    "rating backfill: writing \(ratings.count) rating(s) failed: \(error.localizedDescription, privacy: .public)"
                )
                // Let a later pass retry the titles whose rating never landed.
                for entry in ratings { attemptedRatingIDs.remove(entry.id) }
            }
        }

        // Recorded even without a score: a failing title must move behind never-tried ones.
        do {
            try await mangaRepository.markRatingsAttempted(candidates.map(\.id))
        } catch {
            Self.log.error(
                "rating backfill: stamping \(candidates.count) attempt(s) failed: \(error.localizedDescription, privacy: .public)"
            )
        }
    }

    private func scheduleScoreFetch(
        record: MangaRecord,
        in group: inout TaskGroup<(String, Double)?>
    ) {
        guard let slug = record.slug else { return }
        let id = record.id
        group.addTask { [self] in
            if Task.isCancelled { return nil }
            guard let source = await self.source(forCompositeID: id),
                  let score = try? await source.score(slug: slug) else { return nil }
            return (id, score)
        }
    }
}
