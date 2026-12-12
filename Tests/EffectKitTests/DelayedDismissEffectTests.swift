import Clocks
import ComposableArchitecture
import EffectKit
import Testing

@Suite("delayedDismissEffect")
@MainActor
struct DelayedDismissEffectTests {
    @Reducer
    struct Harness {
        @ObservableState
        struct State: Equatable {
            var didDismiss = false
        }

        enum Action {
            case dismissLater
            case dismissLaterShorthand
            case dismissed
        }

        enum CancelID {
            case dismiss
        }

        let clock: TestClock<Duration>

        var body: some Reducer<State, Action> {
            Reduce { state, action in
                switch action {
                case .dismissLater:
                    return delayedDismissEffect(
                        duration: .seconds(1),
                        clock: clock,
                        cancelID: CancelID.dismiss,
                        action: Action.dismissed
                    )

                case .dismissLaterShorthand:
                    return delayedDismissEffect(
                        .dismissed,
                        after: 1,
                        id: CancelID.dismiss,
                        clock: clock
                    )

                case .dismissed:
                    state.didDismiss = true
                    return .none
                }
            }
        }
    }

    private enum CancelID {
        case dismiss
    }

    @Test func sendsActionAfterDuration() async {
        let clock = TestClock()
        let store = TestStore(initialState: Harness.State()) {
            Harness(clock: clock)
        }

        await store.send(.dismissLater)

        await clock.advance(by: .milliseconds(999))
        #expect(store.state.didDismiss == false)

        await clock.advance(by: .milliseconds(1))
        await store.receive(.dismissed) {
            $0.didDismiss = true
        }
    }

    @Test func shorthandUsesSameDelaySemantics() async {
        let clock = TestClock()
        let store = TestStore(initialState: Harness.State()) {
            Harness(clock: clock)
        }

        await store.send(.dismissLaterShorthand)
        await clock.advance(by: .seconds(1))
        await store.receive(.dismissed) {
            $0.didDismiss = true
        }
    }
}
