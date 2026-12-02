extension Maqs {
    /// Decides which progress values reach ``MaqsState``: never one smaller than already seen (concurrent downloads
    /// report slightly out of order), and at most one per 256 KiB and per 100 ms, except a value that reaches the total.
    struct ProgressThrottle {
        static let step: Int64 = 262_144
        static let interval: Duration = .milliseconds(100)
        private var highest: Int64 = 0
        private var publishedBytes: Int64 = 0
        private var publishedAt: ContinuousClock.Instant?

        /// `progress` when it should be published, `nil` when it should be dropped. `now` is a parameter so tests
        /// can pass their own instants.
        mutating func accept(_ progress: DownloadProgress, at now: ContinuousClock.Instant) -> DownloadProgress? {
            guard progress.bytesReceived > highest else { return nil }
            highest = progress.bytesReceived
            let complete = progress.bytesReceived >= progress.totalBytes
            if !complete {
                guard progress.bytesReceived - publishedBytes >= Self.step else { return nil }
                if let publishedAt, publishedAt.duration(to: now) < Self.interval { return nil }
            }
            publishedBytes = progress.bytesReceived
            publishedAt = now
            return progress
        }
    }
}
