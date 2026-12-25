import Foundation
#if canImport(UIKit)
import SwiftUI
import UIKit
#endif

/// How the map draws an app's lines: the values `StyleAssembler` writes into the `maqs-lines-*` layers, and the ones
/// ``MaqsMap/strokes(of:active:dark:)`` gives an app, so that a legend draws what the map draws.
enum LinePaint {
    /// The width of the active line without a width of its own, in points.
    static let activeWidth = 5
    /// The width of any other solid line without a width of its own, in points; what lies under a line goes by it too.
    static let width = 4
    /// How much wider than the line its casing is.
    static let casingMargin = 4
    /// How much wider than the line the edge under its casing is, on the light style.
    static let edgeMargin = 5
    static let edgeOpacity = 0.25
    /// How much wider than the line its glow is, on the dark style.
    static let glowMargin = 8
    static let glowOpacity = 0.6
    /// The glow's blur, in points.
    static let glowBlur = 6
    /// A hidden line's width in points, its opacity in the text colour, and its dashes in widths
    /// (`line-dasharray`).
    static let hiddenWidth = 3
    static let hiddenOpacity = 0.5
    static let hiddenDash = [1.333, 1.667]
}

#if canImport(UIKit)
extension LinePaint {
    /// `line` as the map draws it in the light or dark style, bottom first. A hidden line is one dashed stroke. A solid
    /// one is its glow (dark style, a glowing line) or the edge under its casing (light style, a cased line), its casing,
    /// and the line, in its own colour or else `accent` when `active` and grey otherwise.
    ///
    /// The colours are resolved as the style writes them: opaque sRGB, a line's own colour with no sRGB value counting as
    /// none and an accent with none as black.
    static func strokes(of line: MapLine, active: Bool, dark: Bool, accent: Color) -> [MapLine.Stroke] {
        let palette = MapPalette.scheme(dark: dark)
        guard line.style == .solid else {
            let width = Double(hiddenWidth)
            return [stroke(palette.text, opacity: hiddenOpacity, width: width, dash: hiddenDash.map { $0 * width })]
        }
        let accent = accent.resolved(dark: dark).sRGBValue ?? 0
        let own = line.color?.resolved(dark: dark).sRGBValue
        let base = line.width ?? Double(width)
        var strokes: [MapLine.Stroke] = []
        if dark, line.glows {
            strokes.append(stroke(own ?? accent, opacity: glowOpacity, width: base + Double(glowMargin), blur: Double(glowBlur)))
        }
        if line.hasCasing {
            if !dark { strokes.append(stroke(palette.text, opacity: edgeOpacity, width: base + Double(edgeMargin))) }
            strokes.append(stroke(palette.casing, width: base + Double(casingMargin)))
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
