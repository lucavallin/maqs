import Foundation
import Testing

@testable import MaqsUI

/// The log line of a still picture that failed: why, and how far it got.
@MainActor struct SnapshotStagesTests {
    private func failure(_ stages: SnapshotStages, isCancelled: Bool, _ requests: SnapshotRequests = SnapshotRequests()) -> String {
        stages.failure(isCancelled: isCancelled, requests: requests).replacing(/[0-9]+\.[0-9]{2}/, with: "T")
    }

    /// The timeout ends a picture by cancelling its task, so only the clock tells it from the app's own cancelling.
    @Test func aTimeoutIsToldFromACancelledTaskAndFromMapLibresError() {
        let late = SnapshotStages(deadline: .now)
        #expect(failure(late, isCancelled: true) == "out of time after T s: ")
        let early = SnapshotStages(deadline: .now + .seconds(3600))
        #expect(failure(early, isCancelled: true) == "cancelled after T s: ")
        #expect(failure(early, isCancelled: false) == "not drawn after T s: ")
        #expect(early.isGivenUp(isCancelled: true) && !early.isGivenUp(isCancelled: false))
        #expect(!late.isGivenUp(isCancelled: true))
        late.error = "MLNErrorDomain 5"
        early.error = "MLNErrorDomain 5"
        #expect(!early.isGivenUp(isCancelled: true))
        #expect(failure(late, isCancelled: true) == "MapLibre MLNErrorDomain 5 after T s: ")
    }

    @Test func theLineSaysHowFarThePictureGotAndHowManyAnswersCame() {
        let stages = SnapshotStages(deadline: .now)
        stages.pass("turn")
        stages.pass("style")
        // Before MapLibre draws, the counts are another picture's.
        var requests = SnapshotRequests(asked: 12, answered: 11, lastAnswer: .now)
        #expect(failure(stages, isCancelled: true, requests) == "out of time after T s: turn T, style T")
        stages.asksForTiles = true
        #expect(failure(stages, isCancelled: true, requests)
            == "out of time after T s: turn T, style T, answers 11/12, last answer T")
        requests = SnapshotRequests()
        #expect(failure(stages, isCancelled: true, requests) == "out of time after T s: turn T, style T, answers 0/0")
        stages.rendered.time.withLock { $0 = .now }
        #expect(failure(stages, isCancelled: true, requests)
            == "out of time after T s: turn T, style T, answers 0/0, rendered T")
    }
}
