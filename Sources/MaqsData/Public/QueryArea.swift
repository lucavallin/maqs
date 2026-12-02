import CoreLocation
import Foundation

/// A longitude/latitude box in degrees (WGS 84), for area queries.
public struct QueryArea: Sendable, Equatable {
    /// The western edge, in -180...180.
    public let minLongitude: Double
    /// The southern edge, in -90...90.
    public let minLatitude: Double
    /// The eastern edge, greater than ``minLongitude``.
    public let maxLongitude: Double
    /// The northern edge, greater than ``minLatitude``.
    public let maxLatitude: Double

    /// Creates a box that does not cross the antimeridian.
    ///
    /// - Throws: ``QueryError/invalidInput(_:)`` when a bound is not finite or out of range, or a minimum is not
    ///   below its maximum.
    public init(minLongitude: Double, minLatitude: Double, maxLongitude: Double, maxLatitude: Double) throws(QueryError) {
        let longitudes = -180.0...180.0
        let latitudes = -90.0...90.0
        guard longitudes.contains(minLongitude), longitudes.contains(maxLongitude),
              latitudes.contains(minLatitude), latitudes.contains(maxLatitude) else {
            throw .invalidInput("area bounds must be finite, longitude within -180...180 and latitude within -90...90")
        }
        guard minLongitude < maxLongitude, minLatitude < maxLatitude else {
            throw .invalidInput("area minimum bounds must be below the maximum bounds")
        }
        self.minLongitude = minLongitude
        self.minLatitude = minLatitude
        self.maxLongitude = maxLongitude
        self.maxLatitude = maxLatitude
    }

    /// A box as a file stores it, where a one-point trail has equal minimum and maximum.
    init(stored minLongitude: Double, _ minLatitude: Double, _ maxLongitude: Double, _ maxLatitude: Double) {
        self.minLongitude = minLongitude
        self.minLatitude = minLatitude
        self.maxLongitude = maxLongitude
        self.maxLatitude = maxLatitude
    }
}

// MARK: R*Tree queries

extension QueryArea {
    /// Slack for the R*Tree's float32 rounding of its boxes, in degrees (about a metre).
    static let rtreeMargin = 1e-5

    /// The condition that the R*Tree row `r` meets the box that ``bind(to:)`` binds to parameters 1...4.
    static let rtreeCondition = "r.min_lon <= ?1 AND r.max_lon >= ?2 AND r.min_lat <= ?3 AND r.max_lat >= ?4"

    /// The bounding box of the circle of `radius` metres around `centre`, on the sphere the module measures with,
    /// widened by ``rtreeMargin``.
    ///
    /// Latitude is clamped to ±90. The whole longitude range is used when the box would cross ±180, when the circle
    /// holds a pole, or when `cos(latitude)` is under 0.01, where longitude degrees are too short to bound with
    /// any precision.
    init(around centre: CLLocationCoordinate2D, reaching radius: Double) {
        let angular = radius / Geodesy.radius
        let degrees = angular * 180 / .pi + Self.rtreeMargin
        let minLatitude = max(-90, centre.latitude - degrees)
        let maxLatitude = min(90, centre.latitude + degrees)
        let cosine = cos(centre.latitude * .pi / 180)
        guard cosine >= 0.01, sin(angular) < cosine else {
            self.init(stored: -180, minLatitude, 180, maxLatitude)
            return
        }
        // The widest the circle reaches east and west of the centre, on the sphere.
        let span = asin(sin(angular) / cosine) * 180 / .pi + Self.rtreeMargin
        guard centre.longitude - span >= -180, centre.longitude + span <= 180 else {
            self.init(stored: -180, minLatitude, 180, maxLatitude)
            return
        }
        self.init(stored: centre.longitude - span, minLatitude, centre.longitude + span, maxLatitude)
    }

    /// Binds the box to parameters 1...4 of ``rtreeCondition``.
    func bind(to statement: Statement) throws(QueryError) {
        try statement.bind(maxLongitude, at: 1)
        try statement.bind(minLongitude, at: 2)
        try statement.bind(maxLatitude, at: 3)
        try statement.bind(minLatitude, at: 4)
    }
}
