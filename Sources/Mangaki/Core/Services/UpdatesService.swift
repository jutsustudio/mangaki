import Foundation
import os.log

/// Refreshes the chapter list for every manga currently in the library and
/// reports how many genuinely new chapters appeared. New = chapter id not seen
/// locally before this pass.
actor UpdatesService {
    private static let log = Logger.mangaki("updates")
    /// Titles refreshed at once. Sources share a global `RateLimiter`, so
    /// launching every library title in parallel just parks hundreds of tasks
    /// in the limiter and keeps every chapter list in memory until the slowest
    /// one finishes; on a 800-title library that read as a "forever" refresh.
    private static let maxConcurrentFetches = 6
    /// Titles per DB write when draining the fetched chapter lists, so the
    /// result set is released progressively instead of being held whole.
    private static let writeChunkSize = 16

    private let mangaRepository: MangaRepository
    private let chapterRepository: ChapterRepository
    private let sourceRegistry: SourceRegistry

    /// Automatic refreshes (opening Updates, background task) skip a manga
    /// polled within this window. A user-initiated refresh passes `force`:
    /// the automatic pass on opening the tab stamps every title, so honouring
    /// the window there made Refresh a no-op for the next 15 minutes.
    private let cooldown: TimeInterval = 15 * 60

    /// Titles whose rating was tried during this process. `rating == nil`
    /// alone can't remember a failed attempt, so the same first `limit`
    /// titles were re-queried on every Library appearance and the rest never
    /// got a chance. Persisting `rating_attempted_at` handles the same problem
    /// across launches; this set keeps repeated Library appearances within one
    /// session from re-querying a library smaller than `limit`. Bounded by the
    /// library size.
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
        /// Titles that were due but did not refresh (network / write error,
        /// cancellation).
        let failed: Int
        /// Titles that could not be attempted (cooldown, no installed source).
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

        // Resolve sources up front — a main-actor dictionary lookup — so a
        // title without an installed source is reported as skipped instead of
        // being counted as "checked".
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

        // Parallelise the NETWORK only, in a bounded window. Fetched lists are
        // written in chunks as they arrive: holding every title until the
        // whole library was done meant a long refresh showed nothing new until
        // the end, and a cancelled one (tab left, background task expired)
        // threw away every chapter it had already downloaded.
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
                    // Aborted by the caller (screen dismissed). Not a source
                    // failure, but the title was not refreshed either.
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

    /// Write one chunk of fetched chapter lists and stamp those titles as
    /// checked. Only titles whose chapters actually landed get stamped —
    /// otherwise a failed write leaves the user with "3 new chapters", an
    /// empty list, and a cooldown before the next attempt.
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

    /// Walk every library title with `rating == nil` and try to fill it from
    /// the source (subject to the source's own rate-limits). Bounded by
    /// `limit` so we don't hammer the API on big libraries.
    ///
    /// Designed to be called once per session in the background from
    /// LibraryView; safe to call again (idempotent — already-rated titles
    /// are skipped, and so are titles this process already tried).
    func backfillRatings(limit: Int = 200) async {
        guard !Task.isCancelled else { return }
        let candidates: [MangaRecord]
        do {
            // The DB orders by `rating_attempted_at NULLS FIRST`: never-tried
            // titles first, then the attempts that waited longest.
            let ordered = try await mangaRepository.unratedForBackfill(limit: limit)
            candidates = Array(ordered.filter { !attemptedRatingIDs.contains($0.id) }.prefix(limit))
        } catch {
            Self.log.error("rating backfill: candidate read failed: \(error.localizedDescription, privacy: .public)")
            return
        }
        guard !candidates.isEmpty else { return }
        for record in candidates { attemptedRatingIDs.insert(record.id) }

        // Process in parallel windows — sources have their own rate limiters
        // so going up to 4 concurrent is safe and dramatically shortens the
        // wall-clock time over a serial 200-item loop. Results land in one
        // batch write at the end instead of 200 separate transactions.
        var ratings: [(id: String, rating: Double)] = []
        await withTaskGroup(of: (String, Double)?.self) { group in
            let maxConcurrent = 4
            var iterator = candidates.makeIterator()
            // Prime the pipe.
            for _ in 0..<maxConcurrent {
                guard let record = iterator.next() else { break }
                self.scheduleScoreFetch(record: record, in: &group)
            }
            // Drain & refill — keeps `maxConcurrent` tasks in flight.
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

        // Record the attempt whether or not the source had a score: a title
        // that keeps failing must move behind the ones never tried, instead of
        // being the first candidate again after the next relaunch.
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
