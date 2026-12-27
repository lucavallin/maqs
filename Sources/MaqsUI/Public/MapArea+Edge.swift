import SwiftUI

extension MapArea {
    /// A line along the outline of an area, its holes included.
    ///
    /// It lies on the outline, half of it inside the area and half outside, above every area's fill and under the roads
    /// and all that lies above those. A tap goes by the outline, not by the line.
    ///
    /// Where two areas share a border their edges lie on each other: the wider one covers the thinner one, a dashed one a
    /// solid one of the same width, and of two alike the later area's in ``MaqsMap/areas`` covers the other. So a wide
    /// edge marks one area among its neighbours wherever it is in the array.
    ///
    /// The edge gives way to the shape. It is never wider than a 24th of the area on the screen, by the side of a square as
    /// large as the area's largest polygon, and an area less than 8 points across has none. A shape of 5 km is about 12
    /// points across at zoom 7, and its edge half a point wide; at 48 points across an edge of 2 points has its full width.
    /// Without this a country's areas would be nothing but edges from afar.
    public struct Edge: Sendable, Equatable {
        /// The colour of the edge; nil for the area's own colour, or the map's accent where the area has none, at full
        /// strength whatever ``MapArea/opacity`` says. A colour with a light and a dark variant follows the style, and its
        /// own opacity counts. One with no sRGB value, such as a pattern, counts as nil.
        public let color: Color?
        /// The width in points of an edge the shape has room for, kept within 0.25…20. A width that is not finite counts
        /// as 1.
        public let width: Double
        /// The lengths of the dashes and the gaps between them in points, in turn and over again, at the full ``width``;
        /// empty for a solid edge. A thinner edge has shorter ones. An odd number of lengths is gone through twice, so that
        /// `[4]` is `[4, 4]`. Lengths of which one is negative or not finite, or that are all 0, count as none.
        public let dash: [Double]

        /// Creates an edge.
        ///
        /// Each different pair of a width and a dash among the map's areas is a layer of the map, so use a few of them and
        /// tell the areas apart by colour, of which there can be any number.
        ///
        /// - Parameters:
        ///   - color: The colour; nil for the area's own.
        ///   - width: The width in points, kept within 0.25…20.
        ///   - dash: The lengths of the dashes and gaps in points, in turn; empty for a solid edge.
        public init(color: Color? = nil, width: Double = 1, dash: [Double] = []) {
            self.color = color
            self.width = width.isFinite ? min(max(width, 0.25), 20) : 1
            let isUsable = dash.allSatisfy { $0.isFinite && $0 >= 0 } && dash.contains { $0 > 0 }
            self.dash = !isUsable ? [] : dash.count.isMultiple(of: 2) ? dash : dash + dash
        }
    }
}
