#if canImport(UIKit)
import Foundation
import SwiftUI
import UIKit

/// Draws the images the map's symbol layers refer to, and names them.
///
/// Names come from SHA-256 over a description of the content, never `hashValue`, so they are stable across launches
/// on one device; a picture counts by its pixels at the screen's scale (``digestPixels(of:placement:)``).
enum MarkerImages {
    static let circleDiameter: CGFloat = 30
    static let ringWidth: CGFloat = 2
    static let selectedScale: CGFloat = 1.25
    static let haloWidth: CGFloat = 4
    private static let shadowMargin: CGFloat = 3
    /// Every marker image but an artwork has this size in points, so a selected marker grows around the same centre.
    static let canvasSide: CGFloat = ceil(circleDiameter * selectedScale + 2 * haloWidth + 2 * shadowMargin)

    /// A place marker's disc, ring included: smaller than the app's markers, so the overlay stays quieter than them.
    static let placeDiameter: CGFloat = 20
    /// A place marker image's side in points: the disc and room for its shadow.
    static let placeCanvasSide: CGFloat = placeDiameter + 2 * shadowMargin

    private static let plateRed = UIColor(hex: MapPalette.plateRed)
    static let plateCaps = UIEdgeInsets(top: 4, left: 2, bottom: 4, right: 2)

    /// The kinds with a place-kind image; `maqs-place-other` covers every other kind. Settlements (`city`, `town`,
    /// `village`, `hamlet`, `isolated_dwelling`) have none: the style draws them as a name only.
    static let placeKinds = ["peak", "volcano", "saddle", "pass", "alpine_hut", "wilderness_hut", "shelter"]

    // MARK: Names

    /// The name carries everything that changes the pixels: the content, the variant, the scheme and the accent. A
    /// picture counts by what its marker shows of it, drawn and hashed once per instance (``ImageDigests``). Of an
    /// artwork only its own pixels and size and whether it is muted count, because the package draws nothing else.
    ///
    /// Empty for an artwork of no size: it has no image, and ``MarkerFeatures`` leaves its marker out. A caller with
    /// many markers passes the same `images` for all of them.
    @MainActor
    static func name(
        for content: MarkerContent, hidden: Bool, selected: Bool, accent: UIColor, dark: Bool, images: AppImages = AppImages()
    ) -> String {
        let shown: String
        switch content {
        case .dot: shown = "dot"
        case .count(let number): shown = "count:" + countText(number)
        case .plate(let text): shown = "plate:\(text)"
        case .image(let image): shown = "image:" + ImageDigests.shared.digest(of: image, placement: .fill)
        case .symbol(let image, let fill):
            shown = "symbol:" + ImageDigests.shared.digest(of: image, placement: .fit) + ":" + rgba(UIColor(fill))
        case .artwork(let artwork):
            let picture = artwork.image(selected: selected)
            guard let size = images.image(picture, dark: dark)?.size else { return "" }
            let digest = ImageDigests.shared.digest(of: picture, placement: .whole(dark: dark))
            return name(describing: "artwork:\(digest):\(size.width)x\(size.height)|hidden=\(hidden)")
        }
        return name(describing: "\(shown)|hidden=\(hidden)|selected=\(selected)|dark=\(dark)|accent=\(rgba(accent))")
    }

    private static func name(describing appearance: String) -> String {
        "maqs-marker-" + ImageDigests.hexPrefix(of: Data(appearance.utf8))
    }

    /// A count as its marker draws it, in `locale`'s digits and grouping; the image name and VoiceOver carry the same
    /// text, so a change of locale draws the count again.
    static func countText(_ number: Int, locale: Locale = .autoupdatingCurrent) -> String {
        number.formatted(.number.locale(locale))
    }

    static func placeKindName(_ kind: String, dark: Bool) -> String {
        "maqs-place-\(placeKinds.contains(kind) ? kind : "other")-\(dark ? "dark" : "light")"
    }

    static func plateName(dark: Bool) -> String { "maqs-plate-\(dark ? "dark" : "light")" }

    /// How a marker places a picture: an `.image` fills the disc and loses what overflows it, a `.symbol` fits whole
    /// in its box, an `.artwork` is the whole marker, as a map in the dark or light scheme draws it. A digest draws the
    /// picture the same way, so two pictures share a name only when the marker cannot tell them apart.
    enum Placement: Hashable {
        case fill, fit
        case whole(dark: Bool)
    }

    /// The bytes a picture's digest hashes: the picture placed on a canvas-sized square at the screen's scale, as rows
    /// of 8-bit premultiplied RGBA with no padding (MapLibre keeps style images as 8-bit RGBA too), about 95 KB at 3x
    /// whatever the picture's size. A whole marker is placed on its own size instead, 2.4 MB at most. Drawing decodes
    /// the picture, a decode the marker's own drawing of the same instance usually reuses. Nil for a picture with no
    /// size, which draws nothing.
    static func digestPixels(of picture: UIImage, placement: Placement) -> Data? {
        let size: CGSize
        let draw: () -> Void
        switch placement {
        case .fill, .fit:
            guard picture.size.width > 0, picture.size.height > 0 else { return nil }
            size = CGSize(width: canvasSide, height: canvasSide)
            let canvas = CGRect(origin: .zero, size: size)
            let frame = placement == .fill ? aspectFill(picture.size, in: canvas) : aspectFit(picture.size, in: canvas)
            draw = { picture.draw(in: frame) }
        case .whole(let dark):
            guard let image = AppImage(picture, dark: dark) else { return nil }
            size = image.size
            draw = { image.draw() }
        }
        let scale = UIGraphicsImageRendererFormat.preferred().scale
        let (width, height) = (Int((size.width * scale).rounded(.up)), Int((size.height * scale).rounded(.up)))
        var pixels = Data(count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            // UIKit draws in points from the top left; the bitmap counts pixels from the bottom left.
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: scale, y: -scale)
            UIGraphicsPushContext(context)
            defer { UIGraphicsPopContext() }
            draw()
            return true
        }
        return drawn ? pixels : nil
    }

    /// A colour as a name describes it: its components in 255ths, not clamped, so two wide-gamut colours that draw
    /// differently never share a name. A component with no such whole number, not finite or far too large, is written as
    /// it is: `Int(_:)` would trap on it.
    private static func rgba(_ color: UIColor) -> String {
        var (red, green, blue, alpha): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return [red, green, blue, alpha].map { component in
            Int(exactly: (component * 255).rounded()).map(String.init) ?? "\(component)"
        }.joined(separator: ",")
    }

    // MARK: Images

    /// The image ``name(for:hidden:selected:accent:dark:images:)`` names: the content inside the package's circle, or an
    /// artwork alone, muted at half its opacity.
    static func image(
        for content: MarkerContent, hidden: Bool, selected: Bool, accent: UIColor, dark: Bool, images: AppImages = AppImages()
    ) -> UIImage {
        if case .artwork(let artwork) = content {
            let picture = artwork.image(selected: selected)
            return images.image(picture, dark: dark)?.drawn(opacity: hidden ? 0.5 : 1) ?? picture
        }
        let diameter = circleDiameter * (selected ? selectedScale : 1)
        let center = CGPoint(x: canvasSide / 2, y: canvasSide / 2)
        let circle = CGRect(x: center.x - diameter / 2, y: center.y - diameter / 2, width: diameter, height: diameter)
        let inner = circle.insetBy(dx: ringWidth, dy: ringWidth)
        let palette = MapPalette.scheme(dark: dark)
        // Hidden markers read grey in both schemes: the inactive-line grey, opaque, with white glyphs.
        let grey = UIColor(hex: palette.grey)
        let ink = UIColor(hex: palette.countInk)
        let plateInk = UIColor(hex: MapPalette.plateText)
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: canvasSide, height: canvasSide), format: .preferred())
        return renderer.image { context in
            let cg = context.cgContext
            if selected {
                accent.withAlphaComponent(0.35).setFill()
                UIBezierPath(ovalIn: circle.insetBy(dx: -haloWidth, dy: -haloWidth)).fill()
            }
            drawRing(circle, in: cg)

            let disc = UIBezierPath(ovalIn: inner)
            if hidden {
                grey.setFill()
                disc.fill()
            }
            switch content {
            case .dot:
                (hidden ? UIColor.white : accent).setFill()
                UIBezierPath(ovalIn: inner.insetBy(dx: inner.width * 0.3, dy: inner.height * 0.3)).fill()
            case .count(let number):
                if !hidden { accent.setFill(); disc.fill() }
                draw(countText(number), in: inner, color: hidden ? .white : ink, size: inner.height * 0.55)
            case .plate(let text):
                if !hidden { plateRed.setFill(); disc.fill() }
                draw(text, in: inner, color: hidden ? plateInk : .white, size: inner.height * 0.45)
            case .image(let picture):
                cg.saveGState()
                disc.addClip()
                let frame = aspectFill(picture.size, in: inner)
                if hidden {
                    desaturated(picture, size: frame.size).draw(in: frame, blendMode: .normal, alpha: 0.5)
                } else {
                    picture.draw(in: frame)
                }
                cg.restoreGState()
            case .symbol(let picture, let color):
                if !hidden { UIColor(color).setFill(); disc.fill() }
                let side = inner.width * 0.6
                let box = CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side)
                let glyph = hidden ? picture.withTintColor(.white, renderingMode: .alwaysOriginal) : picture
                glyph.draw(in: aspectFit(glyph.size, in: box))
            case .artwork: break // Drawn above, without the circle.
            }
        }
    }

    /// The picture scaled to `size` and stripped of colour.
    private static func desaturated(_ picture: UIImage, size: CGSize) -> UIImage {
        UIGraphicsImageRenderer(size: size, format: .preferred()).image { context in
            let rect = CGRect(origin: .zero, size: size)
            picture.draw(in: rect)
            UIColor.gray.setFill()
            context.cgContext.setBlendMode(.color)
            context.fill(rect)
        }
    }

    /// A place of the overlay: its kind's pictogram on a small disc inside the white ring, in the palette's place fill
    /// and ink (``MapPalette/placeFill``, ``MapPalette/placeInk``).
    static func placeKindImage(_ kind: String, dark: Bool) -> UIImage {
        let symbol = switch kind {
        case "peak", "volcano": "mountain.2.fill"
        case "saddle", "pass": "arrow.left.and.right"
        case "alpine_hut", "wilderness_hut": "house.fill"
        case "shelter": "tent.fill"
        default: "mappin"
        }
        let palette = MapPalette.scheme(dark: dark)
        let fill = UIColor(hex: palette.placeFill)
        let ink = UIColor(hex: palette.placeInk)
        let circle = CGRect(x: shadowMargin, y: shadowMargin, width: placeDiameter, height: placeDiameter)
        let inner = circle.insetBy(dx: ringWidth, dy: ringWidth)
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: placeCanvasSide, height: placeCanvasSide), format: .preferred())
        let configuration = UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
        return renderer.image { context in
            drawRing(circle, in: context.cgContext)
            fill.setFill()
            UIBezierPath(ovalIn: inner).fill()
            let box = inner.insetBy(dx: inner.width * 0.2, dy: inner.height * 0.2)
            if let picture = UIImage(systemName: symbol, withConfiguration: configuration)?.withTintColor(ink, renderingMode: .alwaysOriginal) {
                picture.draw(in: aspectFit(picture.size, in: box))
            }
        }
    }

    /// A red-white-red plate whose middle stretches, for `icon-text-fit`.
    static func plateImage() -> UIImage {
        let size = CGSize(width: 24, height: 16)
        let renderer = UIGraphicsImageRenderer(size: size, format: .preferred())
        let plate = renderer.image { context in
            let outline = UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 3)
            outline.addClip()
            plateRed.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: plateCaps.top, width: size.width, height: size.height - plateCaps.top - plateCaps.bottom))
        }
        return plate.resizableImage(withCapInsets: plateCaps, resizingMode: .stretch)
    }

    // MARK: Drawing helpers

    /// The white disc of a round marker with its shadow, 0 1 3 at 25 % black; the content is drawn over the disc
    /// inside the ring.
    private static func drawRing(_ circle: CGRect, in cg: CGContext) {
        cg.saveGState()
        cg.setShadow(offset: CGSize(width: 0, height: 1), blur: 3, color: UIColor.black.withAlphaComponent(0.25).cgColor)
        UIColor.white.setFill()
        UIBezierPath(ovalIn: circle).fill()
        cg.restoreGState()
    }

    private static func draw(_ text: String, in rect: CGRect, color: UIColor, size: CGFloat) {
        let attributes: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: size, weight: .bold), .foregroundColor: color]
        let string = NSAttributedString(string: text, attributes: attributes)
        let bounds = string.boundingRect(with: rect.size, options: [.usesLineFragmentOrigin], context: nil)
        string.draw(in: CGRect(x: rect.midX - bounds.width / 2, y: rect.midY - bounds.height / 2, width: bounds.width, height: bounds.height))
    }

    private static func aspectFill(_ size: CGSize, in rect: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0 else { return rect }
        let scale = max(rect.width / size.width, rect.height / size.height)
        return CGRect(x: rect.midX - size.width * scale / 2, y: rect.midY - size.height * scale / 2, width: size.width * scale, height: size.height * scale)
    }

    private static func aspectFit(_ size: CGSize, in rect: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0 else { return rect }
        let scale = min(rect.width / size.width, rect.height / size.height)
        return CGRect(x: rect.midX - size.width * scale / 2, y: rect.midY - size.height * scale / 2, width: size.width * scale, height: size.height * scale)
    }
}
#endif
