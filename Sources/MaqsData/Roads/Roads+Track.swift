extension Roads {
    /// The roads a recorded track followed: which stretches of which ways, and how much of the track was on none.
    ///
    /// It looks at the whole track at once, so a later fix can settle an earlier doubt, and it names a road where
    /// ``RoadMatcher``, which has to answer at once, is still unsure. It expects about one fix a second, in the order
    /// recorded.
    ///
    /// **Gaps.** After more than 30 seconds without a fix, or a jump faster than 100 metres a second, the track starts
    /// afresh. The road between counts as travelled when it is the plain connection, as through a tunnel: both ends are
    /// on known roads, the shortest way between them along the roads is at most 20 % longer than the straight line, and
    /// travelling it in that time takes less than 70 metres a second. The line can be up to 25 km long, a little more
    /// than the longest road tunnel. Any other gap is in ``MatchedTrack/unsureLength``, whatever lies on either side, and
    /// so is one with more roads in between than the limit on a call allows.
    ///
    /// **Short ways at a junction.** At a junction the error of a few fixes can lead over the short way beside the one
    /// travelled. So a stretch of less than 100 metres between two other roads counts only when the fixes need it: when
    /// every other way fits them clearly worse, or 30 of them or more lie on it. Those are fixes while moving: one that
    /// repeats the last, below 1 metre a second, isn't used. Otherwise it is in ``MatchedTrack/unsureLength``.
    ///
    /// **Fixes left out.** The fixes on both sides connect as if these weren't there:
    /// - a coordinate that is not real, a date that is not a real one, or an accuracy that is negative, not a number or
    ///   worse than 50 m: so vague a fix says nothing about roads;
    /// - a fix that isn't later than the last one used, by 30 seconds or less: it came late;
    /// - a single fix with a wrong date, in the future or in the past, between fixes that go on as before.
    ///
    /// When the dates go back by more than 30 seconds and stay there, the clock was set back. That is a gap no road can
    /// bridge, and the track goes on from there. The rules are those of ``RoadMatcher/update(_:)``, except that a later
    /// fix can show here that a date was wrong. There, one in the future holds the answer for up to 30 seconds.
    ///
    /// The work is done in pieces of about 10 milliseconds, with other calls to this reader in between, so a
    /// ``RoadMatcher`` on the same ``Roads`` keeps up. When ``setFiles(_:)`` replaces the files in the meantime, the
    /// match starts again with the new ones: an answer never mixes two releases.
    ///
    /// - Parameter track: The fixes of one track. A track without fixes gives an answer without stretches.
    /// - Throws: ``QueryError/incompatibleFile(file:missing:)`` for a file that doesn't say how old its data is, before
    ///   any work; ``QueryError/cancelled`` when the task is cancelled, within about a piece;
    ///   ``QueryError/corruptData(file:detail:)`` for a stored value that cannot be decoded or is longer than 16 MiB, a
    ///   file SQLite finds damaged, or one with far more roads at one place than a real map has;
    ///   ``QueryError/unreadable(file:)`` when SQLite cannot read a file, also one that was replaced before
    ///   ``setFiles(_:)`` was called.
    public func match(_ track: [PositionFix]) async throws(QueryError) -> MatchedTrack {
        try await match(track, piece: .milliseconds(10)) { await Task.yield() }
    }

    /// ``match(_:)`` in pieces of `piece`, with `pause` between them. A piece is at least one step of the work, so
    /// tests get a pause after every step with a `piece` of zero.
    func match(
        _ track: [PositionFix], piece: Duration, pause: @Sendable () async -> Void
    ) async throws(QueryError) -> MatchedTrack {
        let clock = ContinuousClock()
        while true {
            let version = filesVersion
            var matcher = try TrackMatcher(track, files: files)
            while version == filesVersion {
                if Task.isCancelled { throw .cancelled }
                let end = clock.now + piece
                repeat {
                    guard try matcher.advance() else { return matcher.result() }
                } while clock.now < end
                await pause()
            }
        }
    }
}
