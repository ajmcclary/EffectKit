import ComposableArchitecture
import Foundation

// MARK: - Delayed Dismiss Effect

/// Creates a cancellable effect that sleeps for a duration, then sends an action.
public nonisolated func delayedDismissEffect<Action: Sendable>(
    duration: Duration,
    clock: any Clock<Duration>,
    cancelID: some Hashable & Sendable,
    action: Action
) -> Effect<Action> {
    .run { send in
        try await clock.sleep(for: duration)
        await send(action)
    }
    .cancellable(id: cancelID, cancelInFlight: true)
}

// MARK: - Loading Effect

/// Wraps a cancellable async fetch and maps its result into feature actions.
public nonisolated func loadingEffect<Action: Sendable, Value: Sendable>(
    fetch: @escaping @Sendable () async throws -> Value,
    onSuccess: @escaping @Sendable (Value) -> Action,
    onFailure: @escaping @Sendable (String) -> Action,
    cancelID: some Hashable & Sendable
) -> Effect<Action> {
    .run { send in
        do {
            let value = try await fetch()
            await send(onSuccess(value))
        } catch {
            await send(onFailure(error.localizedDescription))
        }
    }
    .cancellable(id: cancelID, cancelInFlight: true)
}

// MARK: - Polling Effect

/// Polls at a fixed interval, applying bounded exponential backoff after failures.
public nonisolated func pollingEffect<Value: Sendable, Action: Sendable>(
    id: UUID,
    interval: Duration,
    clock: any Clock<Duration>,
    poll: @escaping @Sendable (UUID) async throws -> Value,
    isTerminal: @escaping @Sendable (Value) -> Bool,
    onUpdate: @escaping @Sendable (Value) -> Action,
    onError: @escaping @Sendable (String) -> Action,
    cancelID: some Hashable & Sendable,
    maxConsecutiveFailures: Int = 10,
    onExhausted: (@Sendable (String) -> Action)? = nil
) -> Effect<Action> {
    .run { send in
        var consecutiveFailures = 0
        var currentInterval = interval

        guard interval > .zero else {
            return
        }
        while !Task.isCancelled {
            try await clock.sleep(for: currentInterval)
            try Task.checkCancellation()

            do {
                let value = try await poll(id)
                consecutiveFailures = 0
                currentInterval = interval
                await send(onUpdate(value))
                if isTerminal(value) {
                    break
                }
            } catch {
                try Task.checkCancellation()
                consecutiveFailures += 1
                if consecutiveFailures >= maxConsecutiveFailures {
                    await send((onExhausted ?? onError)("Server unreachable after \(consecutiveFailures) attempts"))
                    break
                }
                let multiplier = 1 << min(consecutiveFailures - 1, 5)
                currentInterval = max(interval, min(min(interval, .seconds(60)) * multiplier, .seconds(60)))
                await send(onError(error.localizedDescription))
            }
        }
    }
    .cancellable(id: cancelID, cancelInFlight: true)
}

/// Convenience overload that accepts a delay in seconds.
public nonisolated func delayedDismissEffect<Action: Sendable>(
    _ action: Action,
    after seconds: Double,
    id: some Hashable & Sendable,
    clock: any Clock<Duration>
) -> Effect<Action> {
    delayedDismissEffect(
        duration: .seconds(seconds),
        clock: clock,
        cancelID: id,
        action: action
    )
}
