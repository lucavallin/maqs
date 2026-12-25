#if canImport(MapLibre)
import UIKit

@testable import MaqsUI

/// An artwork whose alignment rect is not its whole image, and where it is red and where green once it stands on a
/// coordinate: the same places on a live map and in a still picture.
enum ArtworkPlaces {
    /// A red image inside a green edge: the edge is outside its alignment rect, as a shadow or a glow would be. 70 × 98
    /// points, with the alignment rect of 40 × 40 at (30, 20).
    @MainActor static func image() -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 70, height: 98)).image { context in
            UIColor.green.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 70, height: 98))
            UIColor.red.setFill()
            context.fill(CGRect(x: 30, y: 20, width: 40, height: 40))
        }.withAlignmentRectInsets(UIEdgeInsets(top: 20, left: 30, bottom: 38, right: 0))
    }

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
