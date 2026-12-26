/// What lies ahead of a user along the road: the bends, the corners the files hold, the path the walk took to find them,
/// and where it had to guess.
public struct Lookahead: Sendable, Equatable {
    /// The corners whose apex lies ahead within the distance asked for, nearest first.
    ///
    /// To know how tight the road gets, use ``bends``: ``UpcomingCorner/minRadius`` does not say it.
    public let corners: [UpcomingCorner]
    /// The bends that begin within the distance asked for and end ahead of the user, nearest first.
    ///
    /// They are measured on the line of the whole path, with a ``UpcomingBend/radius`` that says how tight the road gets,
    /// and are found in every file published so far. Bends and corners follow different rules and don't pair up.
    ///
    /// The next answer has the same bends again, a little nearer. A bend is one of the last answer's when it turns the
    /// same way and the two stretches from ``UpcomingBend/entry`` to ``UpcomingBend/exit``, less the metres travelled in
    /// between, overlap by more than half. Its numbers can change as more of the road comes into view, and once the user
    /// is in it, only about the last 80 m behind the user still count.
    public let bends: [UpcomingBend]
    /// The segments walked, starting with the user's own. Going straight on along a segment past a junction stays
    /// in its step; a segment comes again only where the walk enters it anew, as across a ring's closing node or
    /// back onto a road it left.
    public let path: [PathStep]
    /// The junctions where the walk chose among several branches, nearest first.
    public let forks: [Fork]
    /// Why the walk stopped.
    public let end: End

    /// Why a walk stopped.
    ///
    /// A later version can add a case, also a minor one: give a `switch` over it a `default`.
    public enum End: Sendable, Equatable {
        /// The path reached the distance asked for.
        case reachedDistance
        /// The road ends at a node, this many metres ahead, with no way on in the open files: a dead end, a road
        /// that leaves the region, a one-way road the walk may not enter, or a road the curvature layer leaves out
        /// (residential or unpaved). The walk also stops where every way on is already on its path, at the end of a
        /// loop.
        case noContinuation(at: Double)
    }
}
