#if canImport(UIKit)
import Foundation
import SwiftUI
import Testing
import UIKit

@testable import MaqsUI

/// A legend's strokes against the layers that draw the line on the map: each stroke is the paint of one layer that the
/// line's feature passes, in the style's order.
///
/// UIKit only: runs on the iOS Simulator leg, because the strokes' colours resolve through UIKit.
extension StyleAssemblerTests {
    /// The `maqs-lines-*` layers that draw `line`, bottom first: the filters in the assembler, read as a line passes them.
    private func layerIDs(of line: MapLine, active: Bool, dark: Bool) -> [String] {
        guard line.style == .solid else { return ["maqs-lines-hidden"] }
        var ids: [String] = []
        if dark, line.glows { ids.append("maqs-lines-glow") }
        if line.hasCasing { ids += dark ? ["maqs-lines-casing"] : ["maqs-lines-casing-edge", "maqs-lines-casing"] }
        return ids + [active ? "maqs-lines-active" : "maqs-lines-solid"]
    }

    /// The value of a paint property for a feature with `properties`: a literal, or the `get`, `coalesce` and `+`
    /// expressions the line layers use.
    private func evaluate(_ value: Any?, _ properties: JSON) -> Any? {
        guard let list = value as? [Any], let operation = list.first as? String else { return value }
        let operands = list.dropFirst()
        switch operation {
        case "get": return (operands.first as? String).flatMap { properties[$0] }
        case "coalesce": return operands.lazy.compactMap { evaluate($0, properties) }.first
        case "+": return operands.reduce(0.0) { $0 + ((evaluate($1, properties) as? NSNumber)?.doubleValue ?? .nan) }
        default: return nil
        }
    }

    /// A style colour, `#RRGGBB` or `rgba(r,g,b,a)`, as `(#RRGGBB, alpha)`.
    private func color(_ value: Any?) -> (hex: String, alpha: Double)? {
        guard let text = value as? String else { return nil }
        if text.hasPrefix("#") { return (text, 1) }
        let parts = text.dropFirst("rgba(".count).dropLast().split(separator: ",").compactMap { Double($0) }
        guard parts.count == 4 else { return nil }
        return (MapPalette.hex(parts.prefix(3).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }), parts[3])
    }

    private static let lines = [
        MapLine(id: "l", coordinates: [], glows: true),
        MapLine(id: "l", coordinates: []),
        MapLine(id: "l", coordinates: [], glows: true, color: Color(red: 0, green: 128.0 / 255, blue: 1), width: 7),
        MapLine(id: "l", coordinates: [], glows: true, hasCasing: false),
        MapLine(id: "l", coordinates: [], style: .hidden, width: 9),
    ]

    @Test(arguments: [false, true], [false, true])
    func aLegendsStrokesAreThePaintOfTheLayersThatDrawTheLine(dark: Bool, active: Bool) throws {
        try expectStrokesAsDrawn(MapLineLook(), dark: dark, active: active)
    }

    /// The look with one value unlike its default, for every value, and the look with all of them.
    @Test(arguments: [false, true])
    func aLegendsStrokesFollowEveryValueOfTheLook(dark: Bool) throws {
        // The light style has no glow and the dark one no edge, so there those values change nothing.
        let both: [WritableKeyPath<MapLineLook, Double>] = [\.casingMargin, \.hiddenWidth, \.hiddenOpacity]
        let light: [WritableKeyPath<MapLineLook, Double>] = [\.edgeMargin, \.edgeOpacity]
        let glow: [WritableKeyPath<MapLineLook, Double>] = [\.glowMargin, \.glowOpacity, \.glowBlur]
        let drawn = both + (dark ? glow : light)
        func strokes(_ look: MapLineLook) -> [[MapLine.Stroke]] {
            Self.lines.map { LinePaint.strokes(of: $0, active: true, dark: dark, accent: LinePaintTests.accent, look: look) }
        }
        for value in both + light + glow {
            var look = MapLineLook()
            look[keyPath: value] = Self.otherLook[keyPath: value]
            try expectStrokesAsDrawn(look, dark: dark, active: true)
            #expect((strokes(look) != strokes(MapLineLook())) == drawn.contains(value), "\(value)")
        }
        try expectStrokesAsDrawn(Self.otherLook, dark: dark, active: true)
        #expect(strokes(MapLineLook(liesUnderLabels: true)) == strokes(MapLineLook()))
    }

    private func expectStrokesAsDrawn(_ look: MapLineLook, dark: Bool, active: Bool) throws {
        // The inputs' accent is #FF5500, the strokes' too.
        let style = try bundled(dark: dark, Self.inputs(dark: dark, look: look))
        for line in Self.lines {
            var properties: JSON = [:]
            properties["maqs_color"] = LineFeatures.colors(of: [line], dark: dark)[line.id]
            properties["maqs_width"] = line.width
            let strokes = LinePaint.strokes(of: line, active: active, dark: dark, accent: LinePaintTests.accent,
                                             look: look)
            let ids = layerIDs(of: line, active: active, dark: dark)
            try #require(strokes.count == ids.count)
            for (stroke, id) in zip(strokes, ids) {
                let paint = try #require(try layer(style, id)["paint"] as? JSON)
                let drawn = try #require(color(evaluate(paint["line-color"], properties)))
                let opacity = (paint["line-opacity"] as? NSNumber)?.doubleValue ?? 1
                let width = try #require((evaluate(paint["line-width"], properties) as? NSNumber)?.doubleValue)
                let dashes = (paint["line-dasharray"] as? [NSNumber])?.map { $0.doubleValue * width } ?? []
                #expect(UIColor(stroke.color).sRGBValue.map(MapPalette.hex) == drawn.hex, "\(id)")
                #expect(stroke.opacity == opacity * drawn.alpha, "\(id)")
                #expect(stroke.width == width, "\(id)")
                #expect(stroke.blur == (paint["line-blur"] as? NSNumber)?.doubleValue ?? 0, "\(id)")
                #expect(stroke.dash == dashes, "\(id)")
            }
        }
    }
}
#endif
