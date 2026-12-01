import Foundation

/// Sliding-window rate limiter. Callers `try await rateLimiter.wait()` before
/// issuing a request; the actor blocks just long enough to keep at most
/// `maxRequestsPerInterval` calls within any rolling `intervalSeconds` window.
actor RateLimiter {
    private struct Reservation {
        let id: UInt64
        let at: Date
    }

    /// Sorted ascending by `at`. Entries older than `interval` are dropped on
    /// every call, so the array only holds the live window plus the queue that
    /// is waiting on it.
    private var reservations: [Reservation] = []
    private var nextID: UInt64 = 0
    private let maxRequests: Int
    private let interval: TimeInterval

    init(maxRequestsPerInterval: Int, intervalSeconds: TimeInterval) {
        self.maxRequests = max(1, maxRequestsPerInterval)
        self.interval = max(0, intervalSeconds)
    }

    /// Wait for a slot.
    ///
    /// Throws `CancellationError` when the calling task is cancelled while
    /// queued: a reader swipe-away or a removed download must not fire its
    /// request seconds later, and must not keep a slot reserved (the old
    /// `try?` swallowed the sleep error and the request went out anyway).
    func wait() async throws {
        try Task.checkCancellation()

        let now = Date()
        reservations.removeAll { now.timeIntervalSince($0.at) >= interval }

        // Reserve the slot we are going to use. Without this, actor
        // reentrancy on `Task.sleep` lets later callers see the stale window
        // and slip through the limit — bursts of N+1 requests escape.
        //
        // The N-th caller past the limit queues behind the
        // `count - maxRequests`-th reservation: `reservations[idx].at +
        // interval`. Reserving from `reservations[0]` instead (the old
        // behaviour) handed the same instant to every waiter, so 10 calls
        // against a 3/s limit released 7 of them at once.
        let reservationAt: Date
        if reservations.count >= maxRequests {
            let slotIndex = reservations.count - maxRequests
            reservationAt = max(now, reservations[slotIndex].at.addingTimeInterval(interval))
        } else {
            reservationAt = now
        }

        nextID &+= 1
        let reservation = Reservation(id: nextID, at: reservationAt)
        let insertIndex = reservations.firstIndex { $0.at > reservation.at } ?? reservations.endIndex
        reservations.insert(reservation, at: insertIndex)

        let delay = reservationAt.timeIntervalSince(now)
        guard delay > 0 else { return }
        do {
            try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        } catch {
            // Cancelled while queued: drop our slot instead of throttling the
            // next caller for the rest of the window.
            reservations.removeAll { $0.id == reservation.id }
            throw error
        }
    }
}
