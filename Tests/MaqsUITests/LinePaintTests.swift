#if canImport(UIKit)
import SwiftUI
import Testing
import UIKit

@testable import MaqsUI

/// The strokes of an app's line, as a legend gets them.
///
/// UIKit only: runs on the iOS Simulator leg, because the colours resolve through UIKit.
@Suite struct LinePaintTests {
    /// `#FF5500`.
    static let accent = Color(red: 1, green: 85.0 / 255, blue: 0)
    private static let own = Color(red: 0, green: 128.0 / 255, blue: 1)

    /// A stroke as `(colour as the style writes it, opacity, width, blur)`.
    private func look(_ stroke: MapLine.Stroke) -> String {
        let hex = UIColor(stroke.color).sRGBValue.map(MapPalette.hex) ?? "none"
        return "\(hex) \(stroke.opacity) \(stroke.width) \(stroke.blur)"
    }

    private func strokes(_ line: MapLine, active: Bool = true, dark: Bool) -> [MapLine.Stroke] {
        LinePaint.strokes(of: line, active: active, dark: dark, accent: Self.accent, look: MapLineLook())
    }

    @Test(arguments: [false, true])
    func aHiddenLineIsOneDashedStrokeOfTheTextAtHalfOpacityWhateverItsOwnLook(dark: Bool) throws {
        let line = MapLine(id: "l", coordinates: [], style: .hidden, glows: true, color: Self.own, width: 9)
        let strokes = strokes(line, dark: dark)
        let text = MapPalette.hex(MapPalette.scheme(dark: dark).text)
        #expect(strokes.map(look) == ["\(text) 0.5 3.0 0.0"])
        let dash = try #require(strokes.first?.dash)
        #expect(dash.count == 2)
        #expect(abs(dash[0] - 3.999) < 1e-9 && abs(dash[1] - 5.001) < 1e-9)
    }

    @Test func theActiveLineOnTheLightStyleLiesOnItsCasingAndTheCasingsEdge() {
        #expect(strokes(MapLine(id: "l", coordinates: [], glows: true), dark: false).map(look) == [
            "#101620 0.25 9.0 0.0", "#FFFFFF 1.0 8.0 0.0", "#FF5500 1.0 5.0 0.0",
        ])
    }

    @Test func aGlowingLineOnTheDarkStyleGlowsUnderItsCasingInTheAccent() {
        #expect(strokes(MapLine(id: "l", coordinates: [], glows: true), dark: true).map(look) == [
            "#FF5500 0.6 12.0 6.0", "#191F28 1.0 8.0 0.0", "#FF5500 1.0 5.0 0.0",
        ])
        #expect(strokes(MapLine(id: "l", coordinates: []), dark: true).map(look) == [
            "#191F28 1.0 8.0 0.0", "#FF5500 1.0 5.0 0.0",
        ])
    }

    @Test(arguments: [false, true])
    func aLineThatIsNotActiveIsGreyAndNarrower(dark: Bool) {
        let grey = MapPalette.hex(MapPalette.scheme(dark: dark).grey)
        #expect(strokes(MapLine(id: "l", coordinates: []), active: false, dark: dark).last.map(look) == "\(grey) 1.0 4.0 0.0")
    }

    @Test func aLineOfItsOwnColourAndWidthKeepsThemAndWhatLiesUnderItFollowsTheWidth() {
        let line = MapLine(id: "l", coordinates: [], glows: true, color: Self.own, width: 7)
        #expect(strokes(line, active: false, dark: false).map(look) == [
            "#101620 0.25 12.0 0.0", "#FFFFFF 1.0 11.0 0.0", "#0080FF 1.0 7.0 0.0",
        ])
        #expect(strokes(line, dark: true).map(look) == [
            "#0080FF 0.6 15.0 6.0", "#191F28 1.0 11.0 0.0", "#0080FF 1.0 7.0 0.0",
        ])
    }

    @Test func aLineWithoutACasingIsTheLineAloneOrUnderItsGlow() {
        let line = MapLine(id: "l", coordinates: [], glows: true, hasCasing: false)
        #expect(strokes(line, dark: false).map(look) == ["#FF5500 1.0 5.0 0.0"])
        #expect(strokes(line, dark: true).map(look) == ["#FF5500 0.6 12.0 6.0", "#FF5500 1.0 5.0 0.0"])
    }

    @Test func aSolidStrokeHasNoDashes() {
        let dashed = strokes(MapLine(id: "l", coordinates: [], glows: true), dark: true).filter { !$0.dash.isEmpty }
        #expect(dashed.isEmpty)
    }
}
#endif
