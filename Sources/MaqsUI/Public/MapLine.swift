import CoreLocation
import SwiftUI

/// A line the app asks the map to draw, for example a route or a track, in one run of points or in several separate
/// runs drawn as one line: the stretches of a sight line that are in view, say, all drawn as the one active line.
///
/// Coordinates are WGS 84. Points with a non-finite or out-of-range value are dropped when the line is drawn, a run
/// left with fewer than two points is not drawn, and a line with no run left is not drawn at all. Lines with the same
/// `id` replace each other: the last one wins.
public struct MapLine: Identifiable, Sendable, Equatable {
    /// How a line is drawn.
    public enum Style: Sendable, Equatable {
        /// A solid line, on a casing unless ``MapLine/hasCasing`` says otherwise.
        case solid
        /// A thin dashed grey line, for a line that is not part of the current choice. It has no casing, and a colour
        /// and width of the line's own do not change it; how wide and how strong it is, the map says for all of them
        /// (``MapLineLook``).
        case hidden
    }

    /// The app's own identifier for the line.
    public let id: String
    /// The runs of the line, each one's points in order.
    public let segments: [[CLLocationCoordinate2D]]
    /// How the line is drawn.
    public let style: Style
    /// Whether a solid line gets a glow on the dark style, in the line's colour and wider than the line, by
    /// ``MapLineLook/glowMargin``.
    public let glows: Bool
    /// The colour of a solid line, whether or not it is the active one; nil for the map's own, the accent when the line
    /// is ``MaqsMap/activeLineID`` and grey otherwise. A colour with a light and a dark variant follows the style. It is
    /// drawn opaque, whatever its opacity, and one with no sRGB value, such as a pattern, counts as nil.
    public let color: Color?
    /// The width of a solid line in points, kept within 1…20; nil for the map's own, 5 for the active line and 4 for the
    /// others. A width that is not finite counts as nil.
    public let width: Double?
    /// Whether a solid line lies on a casing, which sets it off from the map. The casing is wider than the
    /// line by ``MapLineLook/casingMargin``, 4 points unless the app says otherwise; a line without a ``width`` of its own
    /// counts 4 points for it, the active one too.
    public let hasCasing: Bool

    /// Creates a line.
    ///
    /// - Parameters:
    ///   - id: The app's own identifier.
    ///   - coordinates: The points of the line, in order.
    ///   - style: How the line is drawn.
    ///   - glows: Whether a solid line glows on the dark style.
    ///   - color: The colour of a solid line; nil for the accent when it is active and grey otherwise.
    ///   - width: The width of a solid line in points, kept within 1…20; nil for the map's own.
    ///   - hasCasing: Whether a solid line lies on a casing.
    public init(
        id: String, coordinates: [CLLocationCoordinate2D], style: Style = .solid, glows: Bool = false,
        color: Color? = nil, width: Double? = nil, hasCasing: Bool = true
    ) {
        self.init(id: id, segments: [coordinates], style: style, glows: glows, color: color, width: width,
                  hasCasing: hasCasing)
    }

    /// Creates a line drawn in several separate runs, which share its id and its look: a tap on any of them hits the
    /// line, and it is the active line as a whole.
    ///
    /// - Parameters:
    ///   - id: The app's own identifier.
    ///   - segments: The runs, each one's points in order.
    ///   - style: How the line is drawn.
    ///   - glows: Whether a solid line glows on the dark style.
    ///   - color: The colour of a solid line; nil for the accent when it is active and grey otherwise.
    ///   - width: The width of a solid line in points, kept within 1…20; nil for the map's own.
    ///   - hasCasing: Whether a solid line lies on a casing.
    public init(
        id: String, segments: [[CLLocationCoordinate2D]], style: Style = .solid, glows: Bool = false,
        color: Color? = nil, width: Double? = nil, hasCasing: Bool = true
    ) {
        self.id = id
        self.segments = segments
        self.style = style
        self.glows = glows
        self.color = color
        self.width = Self.usableWidth(width)
        self.hasCasing = hasCasing
    }

    /// A width as the map draws it: kept within 1…20 points, and nil for one that is not finite.
    static func usableWidth(_ width: Double?) -> Double? {
        guard let width, width.isFinite else { return nil }
        return min(max(width, 1), 20)
    }

    /// Every point of the line, run after run.
    public var coordinates: [CLLocationCoordinate2D] {
        segments.flatMap(\.self)
    }

    /// Two lines are equal when their id and everything about their look are equal and so is every point of every run, by
    /// latitude and longitude.
    public static func == (lhs: MapLine, rhs: MapLine) -> Bool {
        lhs.id == rhs.id && lhs.style == rhs.style && lhs.glows == rhs.glows
            && lhs.color == rhs.color && lhs.width == rhs.width && lhs.hasCasing == rhs.hasCasing
            && lhs.segments.count == rhs.segments.count
            && zip(lhs.segments, rhs.segments).allSatisfy { left, right in
                left.count == right.count && zip(left, right).allSatisfy {
                    $0.latitude == $1.latitude && $0.longitude == $1.longitude
                }
            }
    }
}
