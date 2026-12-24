import Clocks
import ComposableArchitecture
import EffectKit
import Foundation
import Testing

// MARK: - JobMonitor

/// The reducer from the README's polling example. Keep the two in step.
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

// MARK: - PollingTimelineTests

@Suite("pollingEffect timeline")
@MainActor
struct PollingTimelineTests {
    private struct Offline: LocalizedError {
        var errorDescription: String? { "Offline" }
    }

    private let clock = TestClock()
    private let pollCount = LockIsolated(0)

    /// Makes a store whose polls follow `script`. A `nil` entry, or running past the end, is a failure.
    private func makeStore(script: [JobMonitor.Status?]) -> TestStoreOf<JobMonitor> {
        let jobID = UUID()
        return TestStore(initialState: JobMonitor.State(jobID: jobID)) {
            JobMonitor(clock: clock) { [pollCount] id in
                #expect(id == jobID)
                let index = pollCount.withValue { count in
                    defer { count += 1 }
                    return count
                }
                guard script.indices.contains(index), let status = script[index] else {
                    throw Offline()
                }
                return status
            }
        }
    }

    /// Advances by `seconds` and checks that the next poll happens at the end of that time and not before.
    private func expectNextPoll(after seconds: Int, sourceLocation: SourceLocation = #_sourceLocation) async {
        let previous = pollCount.value
        await clock.advance(by: .seconds(seconds) - .milliseconds(1))
        #expect(pollCount.value == previous, "polled early", sourceLocation: sourceLocation)
        await clock.advance(by: .milliseconds(1))
        #expect(pollCount.value == previous + 1, "did not poll on time", sourceLocation: sourceLocation)
    }

    @Test func successResetsBackoffAndFailureCount() async throws {
        let store = makeStore(script: [nil, nil, .running])
        await store.send(.start)

        await expectNextPoll(after: 2)
        await store.receive(\.failed, "Offline") { $0.errorMessage = "Offline" }
        await expectNextPoll(after: 2)
        await store.receive(\.failed, "Offline")
        await expectNextPoll(after: 4)
        await store.receive(\.updated, .running) {
            $0.status = .running
            $0.errorMessage = nil
        }

        // With a limit of 3, this failure would end the polling if the success had not cleared the count.
        await expectNextPoll(after: 2)
        await store.receive(\.failed, "Offline") { $0.errorMessage = "Offline" }
        await expectNextPoll(after: 2)
        await store.receive(\.failed, "Offline")
        await expectNextPoll(after: 4)
        await store.receive(\.exhausted) { $0.gaveUp = true }

        await store.finish()
        try await clock.checkSuspension()
    }

    @Test func replacementDuringBackoffStartsOver() async throws {
        let store = makeStore(script: [nil, nil, nil, .running])
        await store.send(.start)
        await expectNextPoll(after: 2)
        await store.receive(\.failed, "Offline") { $0.errorMessage = "Offline" }
        await expectNextPoll(after: 2)
        await store.receive(\.failed, "Offline")

        // The first loop would poll again at 8 seconds. Replace it at 5 seconds.
        await clock.advance(by: .seconds(1))
        await store.send(.start)

        // The third failure overall is the replacement's first, so it is retried instead of ending the polling.
        await expectNextPoll(after: 2)
        await store.receive(\.failed, "Offline")

        // The replacement polls at 9 seconds. A poll at 8 seconds would mean the first loop was still running.
        await expectNextPoll(after: 2)
        await store.receive(\.updated, .running) {
            $0.status = .running
            $0.errorMessage = nil
        }

        await store.send(.stop)
        await store.finish()
        try await clock.checkSuspension()
        #expect(pollCount.value == 4)
    }
}
