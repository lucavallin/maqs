/// What a ``RoadMatcher`` makes of the fixes so far.
///
/// A later version can add a case, also a minor one: give a `switch` over it a `default`.
public enum RoadMatch: Sendable {
    /// On this road, at this place, travelling this way. ``Roads/cornersAhead(from:distance:)`` takes the position.
    case road(RoadPosition)
    /// The fixes fit more than one answer: two roads that haven't parted yet, a road and a street beside it, or either
    /// direction of one road before the first metres of a trip. The next fixes usually settle it.
    case unsure
    /// On none of the roads in the open files. The curvature layer leaves out residential streets, service roads and
    /// unpaved roads, so this is an ordinary answer inside an installed region, and the only one outside of them.
    case offKnownRoads
}
