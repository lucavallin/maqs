#if canImport(UIKit)
import UIKit

/// An image of the app's that the map draws as it is: the variant for the map's scheme, at the image's own size up to
/// ``maxSide``.
struct AppImage {
    /// The longest side the map draws, in points: a photo given by mistake must not become a texture of its full size.
    static let maxSide: CGFloat = 256

    private let picture: UIImage
    private let traits: UITraitCollection
    /// The size it is drawn at, in points.
    let size: CGSize
    /// The part that is no shadow or glow, by the image's `alignmentRectInsets`, in the drawn size; the whole image
    /// when it has none.
    let alignmentRect: CGRect

    /// `image` as a map in the dark or light scheme draws it, whatever the app's current traits are; nil when it has no
    /// size.
    init?(_ image: UIImage, dark: Bool) {
        // Over the image's own traits, so that its other ones, such as the display scale, still pick the variant.
        traits = (image.configuration?.traitCollection ?? UITraitCollection()).modifyingTraits {
            $0.userInterfaceStyle = dark ? .dark : .light
        }
        picture = image.withConfiguration(
            image.configuration?.withTraitCollection(traits) ?? UIImage.Configuration(traitCollection: traits))
        let own = picture.size
        guard own.width > 0, own.height > 0, own.width.isFinite, own.height.isFinite else { return nil }
        let scale = min(1, Self.maxSide / max(own.width, own.height))
        // At least a point, so that a thin strip scaled down keeps a row of pixels.
        size = CGSize(width: max(own.width * scale, min(own.width, 1)), height: max(own.height * scale, min(own.height, 1)))
        let given = picture.alignmentRectInsets
        let insets = (given.left + given.right).isFinite && (given.top + given.bottom).isFinite ? given : .zero
        alignmentRect = CGRect(
            x: insets.left * scale, y: insets.top * scale,
            width: max(size.width - (insets.left + insets.right) * scale, 0),
            height: max(size.height - (insets.top + insets.bottom) * scale, 0))
    }

    /// Whether a part of the image is shadow or glow.
    var hasInsets: Bool { alignmentRect != CGRect(origin: .zero, size: size) }

    /// The image at its drawn size and the screen's scale.
    func drawn(opacity: CGFloat = 1) -> UIImage {
        UIGraphicsImageRenderer(size: size, format: .preferred()).image { _ in draw(opacity: opacity) }
    }

    /// Draws it into UIKit's current context, from the top left. A colour of the image that follows the scheme is
    /// resolved only here.
    func draw(opacity: CGFloat = 1) {
        traits.performAsCurrent {
            picture.draw(in: CGRect(origin: .zero, size: size), blendMode: .normal, alpha: opacity)
        }
    }
}

/// The app's images of one pass over its markers, each resolved once for a scheme however many markers share it. Only for
/// as long as those markers keep the images alive: it knows them by identity.
final class AppImages {
    private struct Key: Hashable {
        var image: ObjectIdentifier
        var dark: Bool
    }

    private var known: [Key: AppImage?] = [:]

    /// `image` for the dark or light scheme; nil when it has no size.
    func image(_ image: UIImage, dark: Bool) -> AppImage? {
        let key = Key(image: ObjectIdentifier(image), dark: dark)
        if let resolved = known[key] { return resolved }
        let resolved = AppImage(image, dark: dark)
        known[key] = .some(resolved)
        return resolved
    }
}
#endif
