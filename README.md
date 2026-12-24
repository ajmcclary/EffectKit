# EffectKit

Effect helpers for reducers built with the
[Composable Architecture](https://github.com/pointfreeco/swift-composable-architecture). Each one is a free
function that returns a cancellable `Effect`, so the same three patterns do not get rewritten in every feature.

- **`delayedDismissEffect`** sleeps on a clock, then sends one action. Use it for a banner or toast that
  dismisses itself. Starting it again with the same cancel ID restarts the wait.
- **`loadingEffect`** runs an async fetch and maps the result into a success action or a failure action that
  carries the error's `localizedDescription`.
- **`pollingEffect`** polls at a fixed interval until a value is terminal. After a failure it backs off
  exponentially, up to 32 times the interval and never past 60 seconds (an interval longer than that is kept as
  it is), and returns to the base interval on the next success. After
  `maxConsecutiveFailures` failures in a row (10 by default) it sends `onExhausted`, or `onError` when there is no
  `onExhausted`, and stops. With an interval of zero or less it never polls.

Every effect is `.cancellable(id:cancelInFlight: true)`: a second effect with the same ID cancels the first.
The two that wait take the clock as a parameter, so a test drives them with a `TestClock`.

## Requirements

- Swift 6.3+ (Swift 6 language mode)
- macOS 15+, iOS 18+, visionOS 2+, tvOS 18+, watchOS 11+

## Installation

```swift
dependencies: [
    .package(url: "https://github.com/ajmcclary/EffectKit.git", from: "1.0.0"),
],
targets: [
    .target(
        name: "MyFeature",
        dependencies: [
            .product(name: "EffectKit", package: "EffectKit"),
        ]
    ),
]
```

## Usage

```swift
import ComposableArchitecture
import EffectKit

@Reducer
struct Banner {
    @ObservableState
    struct State: Equatable {
        var didDismiss = false
    }

    enum Action {
        case dismissLater
        case dismissed
    }

    enum CancelID {
        case dismiss
    }

    let clock: any Clock<Duration>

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

            case .dismissed:
                state.didDismiss = true
                return .none
            }
        }
    }
}
```

There is a shorthand that takes seconds:

```swift
return delayedDismissEffect(.dismissed, after: 1, id: CancelID.dismiss, clock: clock)
```

### Polling

```swift
import ComposableArchitecture
import EffectKit
import Foundation

@Reducer
struct JobMonitor {
    enum Status: Equatable, Sendable {
        case running
        case finished
    }

    @ObservableState
    struct State: Equatable {
        let jobID: UUID
        var status: Status?
        var errorMessage: String?
        var gaveUp = false
    }

    enum Action {
        case start
        case stop
        case updated(Status)
        case failed(String)
        case exhausted(String)
    }

    enum CancelID {
        case poll
    }

    let clock: any Clock<Duration>
    let fetchStatus: @Sendable (UUID) async throws -> Status

    var body: some Reducer<State, Action> {
        Reduce { state, action in
            switch action {
            case .start:
                return pollingEffect(
                    id: state.jobID,
                    interval: .seconds(2),
                    clock: clock,
                    poll: fetchStatus,
                    isTerminal: { $0 == .finished },
                    onUpdate: Action.updated,
                    onError: Action.failed,
                    cancelID: CancelID.poll,
                    maxConsecutiveFailures: 3,
                    onExhausted: Action.exhausted
                )

            case .stop:
                return .cancel(id: CancelID.poll)

            case let .updated(status):
                state.status = status
                state.errorMessage = nil
                return .none

            case let .failed(message):
                state.errorMessage = message
                return .none

            case .exhausted:
                state.gaveUp = true
                return .none
            }
        }
    }
}
```

If the server fails twice, answers once, then goes down, the reducer receives these actions after `.start`:

| Time | Poll result | Action | Next wait |
| --- | --- | --- | --- |
| 2 s | failure | `.failed` | 2 s |
| 4 s | failure | `.failed` | 4 s |
| 8 s | `.running` | `.updated(.running)` | 2 s, reset by the success |
| 10 s | failure | `.failed` | 2 s |
| 12 s | failure | `.failed` | 4 s |
| 16 s | failure | `.exhausted` | none, polling has stopped |

Sending `.start` again at any point replaces the loop: the next poll is 2 seconds later, with no failures counted.
`.stop` ends it without another action.

## Testing

```bash
swift test
```

## License

MIT. See [LICENSE](LICENSE).
