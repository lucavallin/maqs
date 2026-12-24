/// The roads a recorded track followed, from ``Roads/match(_:)``.
///
/// The three lengths add up to the length of the track. Each part is measured as well as it is known: along the road
/// where the road is known, and in a straight line from one fix to the next everywhere else, which the error of the
/// fixes makes a little longer. None of them says how much road is covered, because a road travelled twice counts twice
/// here: ``Areas/coveredRoads(by:)`` counts it once.
public struct MatchedTrack: Sendable {
    /// The stretches of road travelled, in the order travelled. A road travelled again, or back again, comes again.
    public let stretches: [RoadStretch]
    /// Metres on known roads: the length of ``stretches`` together.
    public let matchedLength: Double
    /// Metres on none of the roads in the files, such as residential streets and unpaved roads.
    public let offRoadLength: Double
    /// Metres of which the track doesn't say where they were travelled: the gaps that no road plainly bridges, and
    /// places where the roads on both sides don't connect in the files.
    public let unsureLength: Double
    /// The day of the map data the track was matched against, as `YYYY-MM-DD`: that of the oldest open file. An app that
    /// stores it can match the track again when newer data is installed. Empty when no file was open.
    public let dataDate: String
}
