import Foundation

/// Sliding-window rate limiter: at most `maxRequestsPerInterval` calls in any rolling
/// `intervalSeconds` window.
actor RateLimiter {
    private struct Reservation {
        let id: UInt64
        let at: Date
    }

    /// Sorted ascending by `at`; the live window plus the queue waiting on it.
    private var reservations: [Reservation] = []
    private var nextID: UInt64 = 0
    private let maxRequests: Int
    private let interval: TimeInterval

    init(maxRequestsPerInterval: Int, intervalSeconds: TimeInterval) {
        self.maxRequests = max(1, maxRequestsPerInterval)
        self.interval = max(0, intervalSeconds)
    }

    /// Throws `CancellationError` if cancelled while queued: a swiped-away reader or
    /// removed download must not fire its request later or keep a slot reserved.
    func wait() async throws {
        try Task.checkCancellation()

        let now = Date()
        reservations.removeAll { now.timeIntervalSince($0.at) >= interval }

        // Reserve before sleeping: actor reentrancy on `Task.sleep` would otherwise let
        // later callers see the stale window and exceed the limit.
        //
        // The N-th caller past the limit queues behind reservation `count - maxRequests`
        // (`at + interval`); basing it on `reservations[0]` would release every waiter
        // at the same instant.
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
            // Drop our slot so it doesn't throttle the next caller for the rest of the window.
            reservations.removeAll { $0.id == reservation.id }
            throw error
        }
    }
}
