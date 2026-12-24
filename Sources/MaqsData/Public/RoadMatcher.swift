/// Finds the road a user is on, one position after another.
///
/// It weighs the fixes together, not only the last one, so it doesn't jump to a parallel road, and it follows a turn
/// or a U-turn within a few fixes. When the user leaves the roads the curvature layer knows it says so, and when the
/// fixes fit several answers it is ``RoadMatch/unsure``.
///
/// ```swift
/// let matcher = RoadMatcher(roads: roads)
/// if case .road(let position) = try await matcher.update(fix) {
///     let ahead = try await roads.cornersAhead(from: position)
/// }
/// ```
///
/// One matcher follows one user. Several can share a ``Roads``, and each keeps following when
/// ``Roads/setFiles(_:)`` replaces the files. It makes no request, and it neither stores nor logs a position.
public actor RoadMatcher {
    private let roads: Roads
    private var state: MatchState?
    private var lastMatch = RoadMatch.unsure

    /// Creates a matcher over the files of `roads`.
    public init(roads: Roads) {
        self.roads = roads
    }

    /// The matcher runs on the executor of its reader. An update then reads without suspending, so two overlapping
    /// calls can't both continue from the same state.
    public nonisolated var unownedExecutor: UnownedSerialExecutor { roads.unownedExecutor }

    /// Takes the next fix and says which road the user is on.
    ///
    /// Give it every fix, about one a second, each with a later date than the one before. After a gap of more than 30
    /// seconds, or a jump faster than 100 metres a second, it starts afresh with this fix.
    ///
    /// A fix that is not usable changes nothing: a coordinate that is not real, an accuracy that is negative, not a
    /// number or worse than 50 m. The last answer is then repeated for up to 30 seconds after the last usable fix;
    /// after that, and before the first one, the answer is ``RoadMatch/unsure``. A fix whose date is not a real one
    /// changes nothing either, and is always answered with ``RoadMatch/unsure``, as it can't show how old the last
    /// answer is.
    ///
    /// A fix that is not after the last one used, one with the same date included, came late: it is ignored and the last
    /// answer repeated. When it is more than 30 seconds before it, the clock was set back or that fix had a wrong date,
    /// and the matcher starts afresh. A wrong date in the future so holds the answer for 30 seconds at most.
    ///
    /// While the user stands still (a speed below 1 m/s) the answer stays as it was; without a speed the matcher
    /// can't tell, and after a long stop it may lose the road.
    ///
    /// - Returns: The road and the position on it, ``RoadMatch/offKnownRoads`` when the user is on none of them, or
    ///   ``RoadMatch/unsure``. The position's segment is the one the files held when the answer
    ///   was worked out: a repeated answer can be from before a ``Roads/setFiles(_:)``, for up to 30 seconds.
    /// - Throws: ``QueryError/corruptData(file:detail:)`` for a stored value that cannot be decoded or is longer than
    ///   16 MiB, a file SQLite finds damaged, or one with far more roads at one place than a real map has;
    ///   ``QueryError/unreadable(file:)`` when SQLite cannot read a file. The fix is then not counted, and the next one
    ///   continues from the state before it.
    public func update(_ fix: PositionFix) async throws(QueryError) -> RoadMatch {
        guard fix.time.timeIntervalSinceReferenceDate.isFinite else { return .unsure }
        let seconds = state.map { fix.time.timeIntervalSince($0.fix.time) }
        guard Geodesy.isValid(fix.coordinate), fix.accuracy >= 0, !MatchModel.isTooCoarse(fix) else {
            guard let seconds, abs(seconds) <= MatchModel.maximumGap else { return .unsure }
            return lastMatch
        }
        if let seconds, seconds <= 0, seconds >= -MatchModel.maximumGap { return lastMatch }
        let (next, match) = try step(fix)
        state = next
        lastMatch = match
        return match
    }

    /// One step on the reader, without a suspension: this actor runs on its executor.
    private func step(_ fix: PositionFix) throws(QueryError) -> (state: MatchState, match: RoadMatch) {
        try roads.assumeIsolated { [state] roads in
            Result { () throws(QueryError) in try roads.match(fix, after: state) }
        }.get()
    }

    /// Forgets the fixes so far, for a new trip.
    public func reset() {
        state = nil
        lastMatch = .unsure
    }
}
