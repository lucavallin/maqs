/// How much road a set of stretches covers in each area, from ``Areas/coveredRoads(by:)``.
public struct CoveredRoads: Sendable {
    /// Metres covered, by area and then by `highway` class: for every area a stretch lies in and for the areas above it.
    /// An area or a class without any is missing.
    ///
    /// No length is above the one ``Areas/roadLengths(in:)`` gives for the area and class. For a class covered whole the
    /// two can differ in the last digits, so round a share before showing it or comparing it with 1.
    public let lengths: [Area.ID: [String: Double]]
    /// The ways that are in none of the open files, so an app can tell the user or match the track again: the way was
    /// deleted or replaced in OpenStreetMap since, or its region isn't installed.
    ///
    /// A way that lies in no area is among them too, such as a causeway over a lagoon's mouth or a road just outside
    /// the installed regions: the boundaries files hold only the roads of their areas.
    public let unknownWays: Set<RoadSegment.ID>
}
