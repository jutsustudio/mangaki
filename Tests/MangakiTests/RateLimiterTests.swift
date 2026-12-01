import XCTest
@testable import Mangaki

/// `RateLimiter` protects every remote source. Queued callers need distinct release
/// instants (10 calls against a 3-per-window limit must not leave the gate 7-wide),
/// and `CancellationError` must propagate so a cancelled download or an abandoned
/// reader never hits the API later.
///
/// These tests exercise the limiter the way the sources do: concurrent callers
/// and a cancelled waiter.
final class RateLimiterTests: XCTestCase {
    /// What a `wait()` returned, carried across the task boundary. `Result`
    /// with an `Error` payload is not `Sendable`, and the point of the
    /// cancellation test is precisely which case was taken.
    private enum WaitOutcome: Equatable, Sendable {
        case admitted
        case cancelled
        case failed
    }

    // MARK: - Concurrency limit

    func testTenParallelWaitsNeverExceedLimitPerWindow() async {
        let limit = 3
        let interval: TimeInterval = 0.3
        let limiter = RateLimiter(maxRequestsPerInterval: limit, intervalSeconds: interval)

        let admissions = await withTaskGroup(of: Date.self) { group -> [Date] in
            for _ in 0..<10 {
                group.addTask {
                    do {
                        try await limiter.wait()
                    } catch {
                        XCTFail("wait() unexpectedly threw: \(error)")
                    }
                    return Date()
                }
            }
            var stamps: [Date] = []
            for await stamp in group { stamps.append(stamp) }
            return stamps.sorted()
        }

        XCTAssertEqual(admissions.count, 10)

        // Sliding window: the (i + limit)-th admission must not arrive before
        // the i-th one's window closed. `Task.sleep` only ever oversleeps, but
        // the actor hop costs a few milliseconds and CI machines are loaded, so
        // allow 50 ms of measurement slack. A limiter that lets the queue out at
        // once produces spans of ~0 s and fails here.
        let slack: TimeInterval = 0.05
        for start in 0...(admissions.count - limit - 1) {
            let span = admissions[start + limit].timeIntervalSince(admissions[start])
            XCTAssertGreaterThanOrEqual(
                span, interval - slack,
                "admissions \(start)…\(start + limit) landed \(span)s apart — more than \(limit) calls inside one \(interval)s window"
            )
        }
    }

    // MARK: - Cancellation

    func testCancellingAQueuedWaitThrowsCancellationError() async throws {
        // The only slot is held, so the second caller parks for a minute.
        let limiter = RateLimiter(maxRequestsPerInterval: 1, intervalSeconds: 60)
        try await limiter.wait()

        let queued = Task<WaitOutcome, Never> {
            do {
                try await limiter.wait()
                return .admitted
            } catch is CancellationError {
                return .cancelled
            } catch {
                return .failed
            }
        }

        // Let the task reach `wait()` and queue behind the reservation; if it
        // is cancelled before it starts, the entry `checkCancellation()` throws
        // the same error, so the assertion holds either way.
        try await Task.sleep(nanoseconds: 100_000_000)
        queued.cancel()

        let outcome = await queued.value
        XCTAssertEqual(
            outcome, .cancelled,
            "a cancelled waiter must not be admitted — the request would go out anyway"
        )
    }
}
