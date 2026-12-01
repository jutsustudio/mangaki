import Foundation
import os.log

private let trackerLog = Logger.mangaki("reading-tracker")

/// Where the reader is inside the open chapter.
enum ReadingPosition: Equatable {
    /// Image chapter: `index` of `count` pages.
    case page(index: Int, count: Int)
    /// Text chapter: scroll fraction 0…1.
    case scroll(Float)

    /// Novel chapters count as finished a little before the very bottom —
    /// the last lines often sit above trailing whitespace or a footer.
    static let textCompletionThreshold: Float = 0.95

    var isAtEnd: Bool {
        switch self {
        case let .page(index, count): return count > 0 && index >= count - 1
        case let .scroll(ratio): return ratio >= Self.textCompletionThreshold
        }
    }

    /// Value stored in `progress.page_index`: the page, or the scroll
    /// position as a 0…100 percentage for text.
    var storedIndex: Int {
        switch self {
        case let .page(index, _): return index
        case let .scroll(ratio): return Int((max(0, min(1, ratio)) * 100).rounded())
        }
    }

    var isText: Bool {
        if case .scroll = self { return true }
        return false
    }
}

/// Records one reader's activity: the bookmark, the read flag and the
/// session log. The reader reports *what happened* (position changed, left
/// the chapter, closed); the rules for *what that means* live here:
///
/// - reaching the last page (or 95 % of a text chapter) marks the chapter
///   read right away, not after a debounce;
/// - moving on to the next chapter marks the one being left read, even if
///   the last page never registered (a webtoon's final panel rarely reaches
///   the middle of the screen);
/// - going back to a previous chapter keeps the current one's real position;
/// - closing the reader or sending the app to the background writes the
///   bookmark and the session immediately.
///
/// Writes run one after another in submission order, each stamped with the
/// time of its event, so a late save for the chapter just left can never roll
/// the bookmark back.
@MainActor
final class ReadingTracker {
    private let mangaID: String
    private let repository: ReadingRepository
    private static let debounce: Duration = .milliseconds(500)

    private(set) var chapterID: String
    private var position: ReadingPosition?
    private var sessionStartedAt = Date()
    /// The chapter reached its end during this visit.
    private var reachedEnd = false
    /// Last bookmark handed to the writer, to skip identical re-saves when
    /// the user flips back and forth on the last page.
    private var lastSaved: (chapterID: String, index: Int, completed: Bool)?

    private var debounceTask: Task<Void, Never>?
    private var writeChain: Task<Void, Never>?

    init(mangaID: String, chapterID: String, repository: ReadingRepository) {
        self.mangaID = mangaID
        self.chapterID = chapterID
        self.repository = repository
    }

    /// The reader moved inside the current chapter.
    func update(_ newPosition: ReadingPosition) {
        guard newPosition != position else { return }
        position = newPosition
        debounceTask?.cancel()
        if newPosition.isAtEnd {
            reachedEnd = true
            save(newPosition, completed: true)
            return
        }
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: Self.debounce)
            guard !Task.isCancelled, let self else { return }
            self.save(newPosition, completed: false)
        }
    }

    /// The reader switches to `newChapterID`. `forward` is true when it is
    /// the next chapter in reading order.
    func switchChapter(to newChapterID: String, forward: Bool) {
        guard newChapterID != chapterID else { return }
        commit(finished: forward)
        chapterID = newChapterID
        position = nil
        reachedEnd = false
        sessionStartedAt = Date()
    }

    /// Write everything now — the reader is closing or going to background.
    /// The session restarts, so coming back from background counts as a new
    /// visit instead of one session spanning the time away.
    func flush() {
        commit(finished: false)
        sessionStartedAt = Date()
    }

    // MARK: - Writing

    private func commit(finished: Bool) {
        debounceTask?.cancel()
        debounceTask = nil
        let completed = finished || reachedEnd
        if let position {
            save(position, completed: completed || position.isAtEnd)
        } else if finished {
            // Left before any position was reported (pages never loaded).
            // Moving on still means the user is done with it.
            save(.page(index: 0, count: 0), completed: true)
        }
        logSession(completed: completed)
    }

    private func save(_ position: ReadingPosition, completed: Bool) {
        let key = (chapterID, position.storedIndex, completed)
        if let lastSaved, lastSaved == key { return }
        lastSaved = key

        let stamp = Date()
        let previous = writeChain
        let (mangaID, chapterID, repository) = (mangaID, chapterID, repository)
        writeChain = Task {
            _ = await previous?.value
            do {
                try await repository.saveProgress(
                    mangaID: mangaID, chapterID: chapterID,
                    pageIndex: position.storedIndex, completed: completed,
                    isText: position.isText, updatedAt: stamp
                )
            } catch {
                trackerLog.error("saveProgress failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func logSession(completed: Bool) {
        let record = ReadingSessionRecord(
            id: UUID().uuidString,
            mangaID: mangaID, chapterID: chapterID,
            sourceID: MangaSummary.decompose(mangaID)?.sourceID,
            startedAt: sessionStartedAt,
            endedAt: Date(),
            completed: completed
        )
        Task { [repository] in
            do { try await repository.logSession(record) }
            catch { trackerLog.error("session log failed: \(error.localizedDescription, privacy: .public)") }
        }
    }
}
