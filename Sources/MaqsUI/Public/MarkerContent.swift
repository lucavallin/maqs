#if canImport(UIKit)
import SwiftUI
import UIKit

/// What a marker shows: something inside the package's circle, which has no fill of its own, or, as ``artwork(_:)``, an
/// image of the app's with no circle around it.
public enum MarkerContent: Sendable {
    /// A small filled circle in the accent colour.
    case dot
    /// A number, written as the device's locale writes numbers, in its digits and grouping.
    case count(Int)
    /// A picture, scaled to fill a circle and clipped to it. The map draws it at marker size and decodes it on the main
    /// actor the first time it shows each `UIImage` instance, so a picture already scaled down costs less than a
    /// full-size photo.
    case image(UIImage)
    /// An image drawn on a fill colour.
    case symbol(UIImage, fill: Color)
    /// A red-white-red plate with a short text, for example a trail number.
    case plate(String)
    /// The app's own drawing of the whole marker, at its own size and shape.
    case artwork(MarkerArtwork)
}
#endif
