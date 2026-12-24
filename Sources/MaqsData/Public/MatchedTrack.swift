/// The roads a recorded track followed, from ``Roads/match(_:)``.
///
/// The three lengths add up to about the length of the track. Where the road is known, it is measured along the road;
/// everywhere else in straight lines between fixes, as ``offRoadLength`` says. None of them says how much road is
/// covered, because a road travelled twice counts twice here: ``Areas/coveredRoads(by:)`` counts it once.
public struct MatchedTrack: Sendable {
    /// The stretches of road travelled, in the order travelled. A road travelled again, or back again, comes again.
    ///
    /// Where the track passes a junction there can be a small hole: see ``unsureLength``.
    public let stretches: [RoadStretch]
    /// Metres on known roads: the length of ``stretches`` together.
    public let matchedLength: Double
    /// Metres on none of the roads in the files, such as residential streets and unpaved roads.
    ///
    /// An estimate, in straight lines between fixes that are further apart than their errors explain: 2.5 times their
    /// accuracies together, which is 50 m for two fixes of 10 m. On made-up trips over real roads it came out 3 % too
    /// long at an error of 5 m, 6 % at 10 m, 10 % when that error drifts, and 36 % at 15 m, where some road counts here
    /// too. On tight bends it is too short, because what lies closer together than that distance is cut off: hairpins 20 m
    /// apart can lose a third or more of their length at 10 m. It relies on the stated accuracies: when they are better than
    /// the fixes are, the errors add up and the length comes out far too long.
    public let offRoadLength: Double
    /// Metres of which the track doesn't say where they were travelled:
    /// - the gaps that no road plainly bridges, and places where the roads on both sides don't connect in the files.
    ///   They are measured like ``offRoadLength``. Over a gap that is one straight line, so the way there was as long or
    ///   longer;
    /// - ways of less than 100 metres at a junction, between two other roads, that the fixes fit hardly better than
    ///   another way past them, measured along the road. On made-up trips half of that length wasn't travelled, and most
    ///   of the rest is road that another stretch covers.
    public let unsureLength: Double
    /// The day of the map data the track was matched against, as `YYYY-MM-DD`: that of the oldest file with a road near
    /// a fix or on the way over a gap. Without any such road it is that of the oldest open file, and empty when no file
    /// was open. An app that stores it can match the track again when newer data is installed.
    public let dataDate: String
}
