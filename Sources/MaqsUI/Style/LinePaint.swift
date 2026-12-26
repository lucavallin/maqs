import Foundation
#if canImport(UIKit)
import SwiftUI
import UIKit
#endif

/// How the map draws an app's lines besides what the app sets (``MapLineLook``): the values `StyleAssembler` writes into
/// the `maqs-lines-*` layers, and the ones ``MaqsMap/strokes(of:active:dark:)`` gives an app, so that a legend draws what
/// the map draws.
enum LinePaint {
    /// The width of the active line without a width of its own, in points.
    static let activeWidth = 5
    /// The width of any other solid line without a width of its own, in points; what lies under a line goes by it too.
    static let width = 4
    /// A hidden line's dashes, in widths of the line (`line-dasharray`).
    static let hiddenDash = [1.333, 1.667]
}

#if canImport(UIKit)
extension LinePaint {
    /// `line` as a map with `look` draws it in the light or dark style, bottom first. A hidden line is one dashed stroke.
    /// A solid one is its glow (dark style, a glowing line) or the edge under its casing (light style, a cased line), its
    /// casing, and the line, in its own colour or else `accent` when `active` and grey otherwise.
    ///
    /// The colours are resolved as the style writes them: opaque sRGB, a line's own colour with no sRGB value counting as
    /// none and an accent with none as black.
    static func strokes(of line: MapLine, active: Bool, dark: Bool, accent: Color, look: MapLineLook) -> [MapLine.Stroke] {
        let palette = MapPalette.scheme(dark: dark)
        guard line.style == .solid else {
            let width = look.hiddenWidth
            return [stroke(palette.text, opacity: look.hiddenOpacity, width: width, dash: hiddenDash.map { $0 * width })]
        }
        let accent = accent.resolved(dark: dark).sRGBValue ?? 0
        let own = line.color?.resolved(dark: dark).sRGBValue
        let base = line.width ?? Double(width)
        var strokes: [MapLine.Stroke] = []
        if dark, line.glows {
            strokes.append(stroke(own ?? accent, opacity: look.glowOpacity, width: base + look.glowMargin, blur: look.glowBlur))
        }
        if line.hasCasing {
            if !dark { strokes.append(stroke(palette.text, opacity: look.edgeOpacity, width: base + look.edgeMargin)) }
            strokes.append(stroke(palette.casing, width: base + look.casingMargin))
        }
        let lineWidth = line.width ?? Double(active ? activeWidth : width)
        strokes.append(stroke(own ?? (active ? accent : palette.grey), width: lineWidth))
        return strokes
    }

    private static func stroke(
        _ rgb: UInt32, opacity: Double = 1, width: Double, blur: Double = 0, dash: [Double] = []
    ) -> MapLine.Stroke {
        MapLine.Stroke(color: Color(uiColor: UIColor(hex: rgb)), opacity: opacity, width: width, blur: blur, dash: dash)
    }
}
#endif
