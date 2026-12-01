import Foundation

/// A self-stopping polling loop. Calls `tick` every `interval` seconds and
/// stops when `tick` returns `false` or the task is cancelled.
///
/// Owners hold one of these and call `start(...)` to (re)arm. Calling `start`
/// while already running is a no-op. `stop()` cancels the loop.
@MainActor
final class PollingTask {
    private var task: Task<Void, Never>?

    var isRunning: Bool { task != nil && task?.isCancelled == false }

    /// (Re)start the loop. `tick` should return `true` to keep polling,
    /// `false` to stop. The first tick fires after `interval`, not immediately.
    func start(interval: TimeInterval, tick: @escaping @MainActor () async -> Bool) {
        if isRunning { return }
        task = Task { [weak self] in
            let nanos = UInt64(interval * 1_000_000_000)
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: nanos)
                if Task.isCancelled { return }
                let shouldContinue = await tick()
                if !shouldContinue {
                    self?.task = nil
                    return
                }
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }
}
