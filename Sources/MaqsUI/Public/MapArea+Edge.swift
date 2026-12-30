import SwiftUI

extension MapArea {
    /// A line along the outline of an area, its holes included.
    ///
    /// It lies on the outline, half of it inside the area and half outside, above every area's fill and under the roads
    /// and all that lies above those. A tap goes by the outline, not by the line: on the outer half of an edge it is on
    /// what lies there, the neighbour or nothing, because a border is shared.
    ///
    /// Where two areas share a border their edges lie on each other: the wider one covers the thinner one, a dashed one a
    /// solid one of the same width, and of two alike the later area's in ``MaqsMap/areas`` covers the other. So a wide
    /// edge marks one area among its neighbours wherever it is in the array. Two dashed edges on one border can fill each
    /// other's gaps, so that it looks solid: dash the edge of one area among others, not of all.
    ///
    /// The edge gives way to the shape. It is never wider than a 24th of the area on the screen, by the side of a square as
    /// large as the area's largest polygon: a shape of 5 km is about 12 points across at zoom 7, and its edge half a point
    /// wide; from about 48 points across an edge of 2 points has its full width. At a whole zoom an area less than 8 points
    /// across has no edge at all, and on the way to the next zoom the edge fades in, so there is none under 4 points and
    /// all of it from 16. Without this a country's areas would be nothing but edges from afar.
    public struct Edge: Sendable, Equatable {
        /// The colour of the edge; nil for the area's own colour, or the map's accent where the area has none, at full
        /// strength whatever ``MapArea/opacity`` says. A colour with a light and a dark variant follows the style, and its
        /// own opacity counts. One with no sRGB value, such as a pattern, counts as nil.
        public let color: Color?
        /// The width in points of an edge the shape has room for, kept within 0.25…20 and to a quarter of a point. A width
        /// that is not finite counts as 1.
        public let width: Double
        /// The lengths of the dashes and the gaps between them in points, in turn and over again, at the full ``width``;
        /// empty for a solid edge. A thinner edge has shorter ones. An odd number of lengths is gone through twice, so that
        /// `[4]` is `[4, 4]`. Each is kept within 0…100 and to a quarter of a point, and the first eight count. Lengths of
        /// which one is negative or not finite, or that are all 0, count as none.
        public let dash: [Double]

        /// Creates an edge.
        ///
        /// Each different pair of a width and a dash among the map's areas is a layer of the map, and there are 16 at most:
        /// the first 16 pairs in ``MaqsMap/areas`` are drawn as they are, an edge with any other as the nearest of them, a
        /// dashed one dashed and a solid one solid if there is such a pair, and then by the width. So use a few of them and
        /// tell the areas apart by colour, of which there can be any number.
        ///
        /// - Parameters:
        ///   - color: The colour; nil for the area's own.
        ///   - width: The width in points, kept within 0.25…20 and to a quarter of a point.
        ///   - dash: The lengths of the dashes and gaps in points, in turn; empty for a solid edge.
        public init(color: Color? = nil, width: Double = 1, dash: [Double] = []) {
            self.color = color
            self.width = width.isFinite ? Self.quarters(min(max(width, 0.25), 20)) : 1
            let isUsable = dash.allSatisfy { $0.isFinite && $0 >= 0 }
            let lengths = isUsable ? dash.prefix(8).map { Self.quarters(min($0, 100)) } : []
            self.dash = !lengths.contains { $0 > 0 } ? [] : lengths.count.isMultiple(of: 2) ? lengths : lengths + lengths
        }

        /// The nearest quarter of a point. Adding 0 makes a negative zero, which equals 0 and is written another way, 0.
        private static func quarters(_ points: Double) -> Double {
            (points * 4).rounded() / 4 + 0
        }
    }
}
