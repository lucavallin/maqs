#if canImport(MapLibre)
import CoreGraphics

@testable import MaqsUI

/// Where the test image of an artwork, 70 × 98 points and green with a red alignment rect of 40 × 40 at (30, 20), is
/// red and where it is green once it stands on a coordinate: the same places on a live map and in a still picture.
enum ArtworkPlaces {
    /// Points right of and below the coordinate, two points inside and two outside each edge of the red part, and
    /// whether each is red.
    static func of(_ anchor: MarkerArtwork.Anchor) -> [(right: CGFloat, down: CGFloat, isRed: Bool)] {
        let middle: CGFloat = anchor == .bottom ? -20 : 0
        return [
            (0, middle, true), (0, middle - 18, true), (0, middle + 18, true), (-18, middle, true), (18, middle, true),
            (0, middle - 22, false), (0, middle + 22, false), (-22, middle, false),
            // The ends of the green edge.
            (0, middle - 38, false), (0, middle + 56, false), (-48, middle, false),
        ]
    }
}
#endif
