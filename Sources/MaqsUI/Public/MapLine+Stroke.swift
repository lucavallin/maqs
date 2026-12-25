import SwiftUI

extension MapLine {
    /// One layer of a line as the map draws it, for an app that draws the line again outside the map, in a legend say
    /// (``MaqsMap/strokes(of:active:dark:)``). A line is a few of them, bottom first, each along the middle of the line,
    /// with round caps and joins.
    ///
    /// A later version can give a stroke another property, or a line more or fewer strokes: an app that draws every
    /// stroke it gets, by every property it knows, draws what the map draws.
    public struct Stroke: Sendable, Equatable {
        /// The colour, opaque, as the light or dark style draws it.
        public let color: Color
        /// How opaque the stroke is, from 0 to 1.
        public let opacity: Double
        /// The width in points.
        public let width: Double
        /// How far the edge is blurred, in points; 0 for a sharp edge.
        public let blur: Double
        /// The lengths of the dashes and the gaps between them, in turn, in points; empty for a solid stroke. They are the
        /// style's `line-dasharray` scaled by the width, as the style specification has it, and the map draws each dash
        /// with round caps.
        public let dash: [Double]
    }
}
