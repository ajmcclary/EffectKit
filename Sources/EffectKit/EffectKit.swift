import ComposableArchitecture
import Foundation

// MARK: - Delayed Dismiss Effect

/// Creates a cancellable effect that sleeps for a duration, then sends an action.
///
/// Use it for a banner or toast that dismisses itself. Returning it again with the same `cancelID` before the
/// delay ends drops the pending action and starts a full new delay. Cancelling it sends nothing.
///
/// Use this overload when the delay is already a `Duration`. ``delayedDismissEffect(_:after:id:clock:)`` behaves
/// the same and takes the delay in seconds.
///
/// - Parameters:
///   - duration: How long to wait before sending `action`.
///   - clock: The clock that measures the delay. Pass a `TestClock` in tests.
///   - cancelID: Identifies the pending delay, for replacement and for `Effect.cancel(id:)`. The Composable
///     Architecture matches IDs by type and value within the current navigation destination, so any other effect
///     with an equal ID there is replaced too, whichever function created it.
///   - action: The action to send after the delay.
/// - Returns: An effect that sends `action` at most once.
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
///
/// The fetch starts as soon as the effect runs and is tried once. For repeated requests or backoff, use
/// ``pollingEffect(id:interval:clock:poll:isTerminal:onUpdate:onError:cancelID:maxConsecutiveFailures:onExhausted:)``.
///
/// Cancelling the effect, or replacing it by returning another with the same `cancelID`, sends neither action.
/// Cancellation is cooperative: a `fetch` that ignores it keeps running, but its result is dropped.
///
/// - Parameters:
///   - fetch: The work to perform. If it throws while the effect has not been cancelled, `onFailure` is called,
///     even when the error is a `CancellationError`.
///   - onSuccess: Maps the fetched value into an action.
///   - onFailure: Maps the thrown error's `localizedDescription` into an action. To branch on the error itself,
///     catch it in `fetch` and return it as part of `Value`.
///   - cancelID: Identifies the fetch, for replacement and for `Effect.cancel(id:)`. The Composable Architecture
///     matches IDs by type and value within the current navigation destination, so give fetches that may overlap
///     different IDs.
/// - Returns: An effect that sends one success or failure action, or nothing if it is cancelled.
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
///
/// The effect waits before every poll, including the first, so nothing is requested until one `interval` has
/// passed. To show a value sooner, fetch it separately. Each wait starts after the previous poll finishes, so the
/// time a poll takes is added to the interval. A poll has no timeout of its own.
///
/// ### Backoff
///
/// The first failure is retried after the plain `interval`. Each further failure in a row doubles the wait, up to
/// 32 times `interval` and never past 60 seconds. An `interval` longer than 60 seconds is used as it is, without
/// growing. Any successful poll resets both the wait and the failure count. For example, with a 2-second
/// interval, failures at 2 and 4 seconds put the next poll at 8 seconds. If that one succeeds, the poll after it
/// is at 10 seconds.
///
/// ### Stopping
///
/// Polling ends when one of these happens:
///
/// - `isTerminal` returns `true`. The terminal value is still sent through `onUpdate` first.
/// - `maxConsecutiveFailures` polls fail in a row. The last failure sends one action, from `onExhausted` if there
///   is one and from `onError` otherwise.
/// - The effect is cancelled, or replaced by another with the same `cancelID`. Nothing more is sent. A replacement
///   starts over with a full `interval` and no recorded failures, even if the old effect was backing off.
///
/// - Parameters:
///   - id: The value passed to every `poll` call, such as the ID of a remote job. It plays no part in
///     cancellation; that is `cancelID`.
///   - interval: The wait before the first poll and after each success. With zero or less the effect never polls
///     and sends nothing, but it still replaces a running effect with the same `cancelID`.
///   - clock: The clock that measures every wait. Pass a `TestClock` in tests.
///   - poll: Fetches the current value. Any error it throws while the effect has not been cancelled counts as a
///     failure, including a `CancellationError`.
///   - isTerminal: Whether a value is final and polling should stop.
///   - onUpdate: Maps each successfully polled value into an action. Equal values in a row are all sent.
///   - onError: Maps the `localizedDescription` of a failure that will be retried into an action. Without
///     `onExhausted` it also receives the final failure, which the reducer then cannot tell from a retried one.
///   - cancelID: Identifies the polling loop, for replacement and for `Effect.cancel(id:)`. The Composable
///     Architecture matches IDs by type and value within the current navigation destination. To poll several jobs
///     at once from the same feature, include the job's ID in this value.
///   - maxConsecutiveFailures: How many failures in a row end the polling. The default is 10. With 1 or less, the
///     first failure ends it.
///   - onExhausted: Maps the final failure into an action. It receives a summary written by EffectKit, not the last
///     error's description. The default is `nil`, which sends that summary through `onError`.
/// - Returns: An effect that sends an action for each poll until it stops.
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

/// Creates a cancellable effect that sends an action after a delay given in seconds.
///
/// This is shorthand for ``delayedDismissEffect(duration:clock:cancelID:action:)``, with the same replacement and
/// cancellation behavior. Use that overload when the delay is already a `Duration`.
///
/// - Parameters:
///   - action: The action to send after the delay.
///   - seconds: How long to wait, in seconds. Fractions are allowed.
///   - id: The cancellation ID, called `cancelID` in the other overload.
///   - clock: The clock that measures the delay. Pass a `TestClock` in tests.
/// - Returns: An effect that sends `action` at most once.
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
