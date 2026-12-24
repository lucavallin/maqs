import Foundation

/// What a still picture got to and when, for the log line of one that failed. One that waited in a single place while
/// everything before it was quick hangs there; one that was slow all along met a slow machine.
@MainActor final class SnapshotStages {
    /// What MapLibre reported, by domain and code: its message may name a file or a tile, which says where the picture looks.
    var error: String?
    /// Whether MapLibre is drawing, so that ``SnapshotTiles`` counts for this picture.
    var asksForTiles = false
    private let start = ContinuousClock.now
    private let deadline: ContinuousClock.Instant
    private var passed: [String] = []

    init(deadline: ContinuousClock.Instant) {
        self.deadline = deadline
    }

    /// Notes that the picture got to `stage`.
    func pass(_ stage: StaticString) {
        passed.append("\(stage) \(seconds(.now))")
    }

    /// Why the picture failed and how far it got.
    func failure(isCancelled: Bool, requests: SnapshotRequests) -> String {
        // The timeout cancels the task too, so the clock comes first.
        let reason = error.map { "MapLibre \($0)" }
            ?? (ContinuousClock.now >= deadline ? "out of time" : isCancelled ? "cancelled" : "not drawn")
        return "\(reason) after \(progress(requests))"
    }

    /// How far the picture got, with `requests` of the tiles and glyphs it asked for. Without a URL or a place.
    func progress(_ requests: SnapshotRequests) -> String {
        var parts = passed
        if asksForTiles { parts.append("answers \(requests.answered)/\(requests.asked)") }
        if asksForTiles, let last = requests.lastAnswer { parts.append("last answer \(seconds(last))") }
        return "\(seconds(.now)) s: " + parts.joined(separator: ", ")
    }

    private func seconds(_ instant: ContinuousClock.Instant) -> String {
        String(format: "%.2f", (instant - start) / .seconds(1))
    }
}
