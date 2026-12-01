import Foundation

/// Calls `tick` every `interval` seconds until it returns `false` or the task is
/// cancelled. `start` while already running is a no-op.
@MainActor
final class PollingTask {
    private var task: Task<Void, Never>?

    var isRunning: Bool { task != nil && task?.isCancelled == false }

    /// `tick` returns `true` to keep polling. The first tick fires after `interval`.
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
