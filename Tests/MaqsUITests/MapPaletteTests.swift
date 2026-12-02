import Testing

@testable import MaqsUI

#if canImport(UIKit)
import UIKit
#endif

@Suite struct MapPaletteTests {
    @Test func coloursAreWrittenAsTheStyleSpecificationWritesThem() {
        #expect(MapPalette.hex(0x0A0B0C) == "#0A0B0C")
        #expect(MapPalette.hex(MapPalette.dark.text) == "#E6EDF3")
        #expect(MapPalette.rgba(MapPalette.light.text, alpha: 0.5) == "rgba(16,22,32,0.5)")
        #expect(MapPalette.rgba(MapPalette.dark.text, alpha: 0.5) == "rgba(230,237,243,0.5)")
    }

    /// One spelling for colours and digests: two uppercase digits per byte, leading zeros kept.
    @Test func bytesAreTwoUppercaseHexDigitsEach() {
        #expect([UInt8]([0x00, 0x0F, 0xAB, 0xFF]).hexDigits == "000FABFF")
        #expect([UInt8]().hexDigits == "")
    }

    @Test func eachSchemeHasItsOwnColours() {
        #expect(MapPalette.scheme(dark: false) == .light)
        #expect(MapPalette.scheme(dark: true) == .dark)
        #expect(MapPalette.light != MapPalette.dark)
    }

    #if canImport(UIKit)
    @Test func aPaletteColourSurvivesTheTripThroughUIColor() {
        for rgb: UInt32 in [0x000000, 0xFFFFFF, MapPalette.light.grey, MapPalette.dark.placeFill, MapPalette.plateRed] {
            #expect(UIColor(hex: rgb).sRGBValue == rgb, "\(MapPalette.hex(rgb))")
        }
    }

    /// The style writes sRGB only, so a wide-gamut component is clamped, as the accent's hex always was.
    @Test func aWideGamutColourIsClampedToSRGB() {
        #expect(UIColor(red: 1.2, green: -0.1, blue: 0.5, alpha: 1).sRGBValue == 0xFF0080)
    }
    #endif
}
