import Foundation
#if canImport(UIKit)
import SwiftUI
import UIKit
#endif

/// The colours the package draws with besides the app's accent, light and dark, as `0xRRGGBB`. The style's lines and
/// labels and the marker images both take them from here, so the two agree; `docs/architecture.md` lists them with
/// what each is for.
struct MapPalette: Sendable, Equatable {
    /// Labels; hidden lines, at half opacity unless the app's ``MapLineLook`` says otherwise; in light, the edge under the
    /// casing.
    let text: UInt32
    /// Under solid lines and grey trails, and the halo of labels.
    let casing: UInt32
    /// Solid lines that are not active, grey trails and hidden markers.
    let grey: UInt32
    /// A place marker's disc.
    let placeFill: UInt32
    /// A place marker's pictogram.
    let placeInk: UInt32
    /// A count on the accent.
    let countInk: UInt32

    static let light = MapPalette(
        text: 0x101620, casing: 0xFFFFFF, grey: 0x8A8F96, placeFill: 0x101620, placeInk: 0xFFFFFF, countInk: 0xFFFFFF)
    static let dark = MapPalette(
        text: 0xE6EDF3, casing: 0x191F28, grey: 0x737980, placeFill: 0x2E343E, placeInk: 0xE6EDF3, countInk: 0x101620)

    /// The red of a trail plate, in both schemes.
    static let plateRed: UInt32 = 0xE2001A
    /// A plate's text, dark on its white band in both schemes, and on a hidden marker's grey.
    static let plateText: UInt32 = light.text

    static func scheme(dark: Bool) -> MapPalette { dark ? .dark : .light }

    /// `rgb` as the style specification writes a colour, `#RRGGBB`.
    static func hex(_ rgb: UInt32) -> String {
        "#" + bytes(rgb).hexDigits
    }

    /// `rgb` at `alpha`, as `rgba(r,g,b,alpha)`.
    static func rgba(_ rgb: UInt32, alpha: Double) -> String {
        "rgba(" + bytes(rgb).map(String.init).joined(separator: ",") + ",\(alpha))"
    }

    private static func bytes(_ rgb: UInt32) -> [UInt8] {
        [UInt8(rgb >> 16 & 0xFF), UInt8(rgb >> 8 & 0xFF), UInt8(rgb & 0xFF)]
    }
}

extension Sequence where Element == UInt8 {
    /// Two uppercase hex digits per byte: the one spelling of colours (``MapPalette/hex(_:)``) and of digests.
    var hexDigits: String {
        map { String(format: "%02X", $0) }.joined()
    }
}

#if canImport(UIKit)
extension UIColor {
    /// The opaque colour `rgb`, `0xRRGGBB` in sRGB: a ``MapPalette`` colour for the marker images.
    convenience init(hex rgb: UInt32) {
        self.init(red: CGFloat(rgb >> 16 & 0xFF) / 255, green: CGFloat(rgb >> 8 & 0xFF) / 255,
                  blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }

    /// The colour as `0xRRGGBB` in sRGB, alpha left out. A wide-gamut component outside 0…1 is clamped, as the style
    /// can only write sRGB. Nil for a colour with no such value: a pattern, or a component that is not a number.
    var sRGBValue: UInt32? {
        var (red, green, blue, alpha): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        guard getRed(&red, green: &green, blue: &blue, alpha: &alpha),
              ![red, green, blue].contains(where: \.isNaN) else { return nil }
        return [red, green, blue].reduce(0) { value, component in
            value << 8 | UInt32((min(max(component, 0), 1) * 255).rounded())
        }
    }
}

extension Color {
    /// The colour as the light or the dark scheme shows it.
    func resolved(dark: Bool) -> UIColor {
        UIColor(self).resolvedColor(with: UITraitCollection(userInterfaceStyle: dark ? .dark : .light))
    }

    /// The colour as the light or the dark style writes it, `#RRGGBB`; nil when it has no sRGB value.
    func hex(dark: Bool) -> String? {
        resolved(dark: dark).sRGBValue.map(MapPalette.hex)
    }
}
#endif
