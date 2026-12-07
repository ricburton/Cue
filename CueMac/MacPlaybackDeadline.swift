import Foundation

/// A missing framework callback must not hold the player loading forever. An
/// unstructured operation lets the caller return even if cancellation is ignored.
@MainActor
enum MacPlaybackDeadline {
    static func value<Value: Sendable>(
        timeout: TimeInterval,
        shouldContinue: @escaping @MainActor () -> Bool,
        operation: @escaping @MainActor () async -> Value?
    ) async -> Value? {
        guard timeout.isFinite, timeout > 0, !Task.isCancelled, shouldContinue() else { return nil }
        let pending = Pending<Value>()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard pending.install(continuation) else { return }
                pending.work = Task {
                    guard !Task.isCancelled, shouldContinue() else { pending.finish(nil); return }
                    let result = await operation()
                    pending.finish(shouldContinue() ? result : nil)
                }
                pending.watchdog = Task {
                    let clock = ContinuousClock()
                    let deadline = clock.now.advanced(by: .seconds(timeout))
                    while !Task.isCancelled {
                        guard shouldContinue(), clock.now < deadline else {
                            pending.finish(nil)
                            return
                        }
                        do { try await Task.sleep(until: min(deadline, clock.now.advanced(by: .milliseconds(100))), clock: clock) }
                        catch { return }
                    }
                }
            }
        } onCancel: {
            Task { @MainActor in pending.finish(nil) }
        }
    }

    private final class Pending<Value: Sendable> {
        var work: Task<Void, Never>?
        var watchdog: Task<Void, Never>?
        private var continuation: CheckedContinuation<Value?, Never>?
        private var finished = false

        func install(_ continuation: CheckedContinuation<Value?, Never>) -> Bool {
            guard !finished else { continuation.resume(returning: nil); return false }
            self.continuation = continuation
            return true
        }

        func finish(_ value: Value?) {
            guard !finished else { return }
            finished = true
            let continuation = self.continuation
            self.continuation = nil
            work?.cancel()
            watchdog?.cancel()
            work = nil
            watchdog = nil
            continuation?.resume(returning: value)
        }
    }
}
