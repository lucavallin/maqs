import CoreLocation

/// A bend of the road ahead of a user, measured along the path of a ``Lookahead``.
///
/// It is found on the line of the whole path, so a bend that lies across the end of an OSM way is one, and its radius is
/// that of its tight part, however long the straights beside it are. The line is the road as OpenStreetMap draws it,
/// which can differ from the road itself. A radius says nothing about the road's surface, its width, its camber or how
/// far one can see.
public struct UpcomingBend: Sendable, Equatable {
    /// What a bend belongs to, as far as the data tells.
    ///
    /// A later version can add a case, also a minor one: give a `switch` over it a `default`.
    public enum Setting: Sendable, Equatable {
        /// The road itself.
        case road
        /// A junction with more than one way on, where half the turn or more is made at one point.
        ///
        /// Mostly that is a turn onto another road. It is also a road that itself turns there and is drawn with a single
        /// point, such as a main road where a side road leaves, so leaving these out can leave out a real bend.
        case junction
        /// A roundabout, on which the tightest part lies.
        case roundabout
    }

    /// Which way the bend turns in the direction of travel.
    public let turn: Turn
    /// Degrees from the start of the bend to its end, less what small turns the other way within it take back. It can
    /// exceed 360, as on a ramp that winds round.
    public let angle: Double
    /// The radius in metres over the tightest stretch that turns 45°, or over the whole bend when it turns less.
    public let radius: Double
    /// Metres ahead of the position to where the bend begins; negative while the user is in the bend.
    ///
    /// The line does not say where a straight ends and a curve begins. This is a few metres early on a tight bend and up to
    /// about 15 on a wide one drawn with few points, and ``exit`` is as much late; a bend that a single point draws with a
    /// small turn can be longer still.
    public let entry: Double
    /// Metres ahead of the position to the middle of the tightest stretch; negative once the user is past it.
    public let tightest: Double
    /// Metres ahead of the position to where the bend ends, above 0.
    public let exit: Double
    /// The middle of the tightest stretch.
    public let coordinate: CLLocationCoordinate2D
    /// The OSM way id of the segment with the middle of the tightest stretch.
    public let segment: RoadSegment.ID
    /// How many points of the line draw the bend. With one or two, the radius is only as good as their placing.
    public let vertexCount: Int
    /// Whether the road bends, or the path turns at a junction or on a roundabout.
    public let setting: Setting
    /// Whether the bend depends on a branch the walk guessed: the middle of its tightest stretch lies past a fork, or it is
    /// the turn made at one.
    public let afterFork: Bool

    /// Two bends are equal when every field is equal, the coordinate by latitude and longitude.
    public static func == (lhs: UpcomingBend, rhs: UpcomingBend) -> Bool {
        lhs.turn == rhs.turn && lhs.angle == rhs.angle && lhs.radius == rhs.radius
            && lhs.entry == rhs.entry && lhs.tightest == rhs.tightest && lhs.exit == rhs.exit
            && lhs.coordinate.latitude == rhs.coordinate.latitude
            && lhs.coordinate.longitude == rhs.coordinate.longitude
            && lhs.segment == rhs.segment && lhs.vertexCount == rhs.vertexCount
            && lhs.setting == rhs.setting && lhs.afterFork == rhs.afterFork
    }
}
