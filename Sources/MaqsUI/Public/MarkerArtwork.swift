#if canImport(UIKit)
import UIKit

/// A marker the app draws itself: a finished image, which the map puts on the marker's coordinate as it is.
///
/// The map draws it at the image's own size in points, with no ring, shadow or halo of the package's. A side longer
/// than 256 points is scaled down to that, keeping the image's shape. An image with a light and a dark variant follows
/// the map's scheme. An image of no size is not drawn, and neither is its marker.
///
/// The image's `alignmentRectInsets` say which part of it is only a shadow or a glow. The rest is what stands on the
/// coordinate, by its centre or its bottom edge, and what a tap touches. So a pin with 8 points of shadow under it
/// stands on its tip once it has a bottom inset of 8 (`withAlignmentRectInsets(_:)`).
///
/// The copy that method makes of an image with a light and a dark variant no longer follows the scheme. So set the
/// insets of such an image in the asset catalog, as its alignment, or give them to each variant before registering it in
/// a `UIImageAsset`.
public struct MarkerArtwork: Sendable {
    /// The part of the image that is on the marker's coordinate.
    public enum Anchor: Sendable, Equatable {
        /// The middle of the image, for a round marker.
        case center
        /// The middle of its bottom edge, for a pin.
        case bottom
    }

    /// What the marker looks like.
    public let image: UIImage
    /// Drawn instead while the marker is selected; nil draws ``image``.
    public let selectedImage: UIImage?
    /// The part of the image that is on the marker's coordinate.
    public let anchor: Anchor

    /// Creates an artwork.
    ///
    /// - Parameters:
    ///   - image: What the marker looks like. Use one `UIImage` for all the markers that look the same: the map decodes
    ///     each instance once, on the main actor.
    ///   - selectedImage: Drawn instead while the marker is selected; nil draws `image`.
    ///   - anchor: The part of the image that is on the marker's coordinate.
    public init(image: UIImage, selectedImage: UIImage? = nil, anchor: Anchor = .center) {
        self.image = image
        self.selectedImage = selectedImage
        self.anchor = anchor
    }

    /// The image of the marker, selected or not.
    func image(selected: Bool) -> UIImage {
        selected ? selectedImage ?? image : image
    }
}
#endif
