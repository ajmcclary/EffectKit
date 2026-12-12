import Clocks
import ComposableArchitecture
import EffectKit
import Foundation
import Testing

// MARK: - LoadingAndPollingEffectTests

@Suite("loadingEffect and pollingEffect")
@MainActor
struct LoadingAndPollingEffectTests {
    @Reducer
    struct LoadingHarness {
        @ObservableState
        struct State: Equatable {
            var value: Int?
        }

        enum Action {
            case load
            case loaded(Int)
            case failed(String)
        }

        enum CancelID { case load }

        var body: some Reducer<State, Action> {
            Reduce { state, action in
                switch action {
                case .load:
                    return loadingEffect(
                        fetch: { 42 },
                        onSuccess: Action.loaded,
                        onFailure: Action.failed,
                        cancelID: CancelID.load
                    )
                case let .loaded(value):
                    state.value = value
                    return .none
                case .failed:
                    return .none
                }
            }
        }
    }

    @Reducer
    struct PollingHarness {
        @ObservableState
        struct State: Equatable {
            var value: Int?
        }

        enum Action {
            case start
            case exhausted
            case updated(Int)
            case failed(String)
        }

        enum CancelID { case poll }

        let clock: TestClock<Duration>
        var interval: Duration = .seconds(1)
        var limit: Int = 10
        var poll: @Sendable (UUID) async throws -> Int = { _ in 7 }

        var body: some Reducer<State, Action> {
            Reduce { state, action in
                switch action {
                case .start:
                    return pollingEffect(
                        id: UUID(0),
                        interval: interval,
                        clock: clock,
                        poll: poll,
                        isTerminal: { _ in true },
                        onUpdate: Action.updated,
                        onError: Action.failed,
                        cancelID: CancelID.poll,
                        maxConsecutiveFailures: limit
                    ) { _ in .exhausted }
                case .exhausted: return .none
                case let .updated(value):
                    state.value = value
                    return .none
                case .failed:
                    return .none
                }
            }
        }
    }

    @Test func exhaustsOnceAfterTransientErrors() async {
        let clock = TestClock<Duration>()
        let store = TestStore(initialState: PollingHarness.State()) {
            PollingHarness(clock: clock, limit: 3) { _ in throw URLError(.timedOut) }
        }
        await store.send(.start)
        for seconds in [1, 1] {
            await clock.advance(by: .seconds(seconds))
            await store.receive(\.failed)
        }
        await clock.advance(by: .seconds(2))
        await store.receive(\.exhausted)
        await store.finish()
    }

    @Test func loadingMapsSuccess() async {
        let store = TestStore(initialState: LoadingHarness.State()) {
            LoadingHarness()
        }

        await store.send(.load)
        await store.receive(\.loaded) {
            $0.value = 42
        }
    }

    @Test func fractionalPollingBacksOffAfterRepeatedFailures() async {
        let clock = TestClock<Duration>()
        let attempts = LockIsolated(0)
        let store = TestStore(initialState: PollingHarness.State()) {
            PollingHarness(clock: clock, interval: .milliseconds(500)) { _ in
                let count = attempts.withValue { $0 += 1; return $0 }
                guard count > 2 else {
                    throw CancellationError()
                }
                return 7
            }
        }
        await store.send(.start)
        for _ in 0 ..< 2 {
            await clock.advance(by: .milliseconds(500))
            await store.receive(\.failed)
        }
        await clock.advance(by: .milliseconds(999))
        #expect(attempts.value == 2)
        await clock.advance(by: .milliseconds(1))
        await store.receive(\.updated) { $0.value = 7 }
    }

    @Test func pollingStopsAfterTerminalValue() async {
        let clock = TestClock()
        let store = TestStore(initialState: PollingHarness.State()) {
            PollingHarness(clock: clock)
        }

        await store.send(.start)
        await clock.advance(by: .seconds(1))
        await store.receive(\.updated) {
            $0.value = 7
        }
    }
}

private extension UUID {
    init(_ value: UInt8) {
        self.init(uuid: (
            0, 0, 0, 0, 0, 0, 0, 0,
            0, 0, 0, 0, 0, 0, 0, value
        ))
    }
}
