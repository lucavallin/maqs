import CoreLocation

/// One position from a receiver, for ``RoadMatcher/update(_:)``: where, how sure, when, and how it was moving.
public struct PositionFix: Sendable {
    /// Where the receiver was.
    public var coordinate: CLLocationCoordinate2D
    /// How far off the coordinate can be, in metres (`CLLocation.horizontalAccuracy`); a negative one marks a fix that
    /// is not valid. A fix worse than 50 m is not used.
    public var accuracy: Double
    /// When the receiver was there.
    public var time: Date
    /// The direction of travel in degrees clockwise from north; nil when unknown. A negative value counts as unknown,
    /// as `CLLocation.course` has it.
    public var course: Double?
    /// Metres per second; nil when unknown. A negative value counts as unknown, as `CLLocation.speed` has it.
    public var speed: Double?

    /// Creates a fix from its parts.
    public init(
        coordinate: CLLocationCoordinate2D, accuracy: Double, time: Date, course: Double? = nil, speed: Double? = nil
    ) {
        self.coordinate = coordinate
        self.accuracy = accuracy
        self.time = time
        self.course = course
        self.speed = speed
    }
}
