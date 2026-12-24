#if canImport(UIKit)
import SwiftUI
import Testing
import UIKit

@testable import MaqsUI

/// On the main actor, as the map names its marker images there.
///
/// UIKit only: runs on the iOS Simulator leg, because `MarkerImages` and `ImageDigests` use UIKit and do not exist on
/// macOS.
@MainActor @Suite struct MarkerImagesTests {
    private static let accent = UIColor(red: 0.1, green: 0.4, blue: 0.9, alpha: 1)

    private func swatch(_ color: UIColor) -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
    }

    private func contents() -> [MarkerContent] {
        [.dot, .count(7), .image(swatch(.green)), .symbol(swatch(.white), fill: .orange), .plate("12")]
    }

    private func render(_ content: MarkerContent, hidden: Bool = false, selected: Bool = false, dark: Bool = false) -> UIImage {
        MarkerImages.image(for: content, hidden: hidden, selected: selected, accent: Self.accent, dark: dark)
    }

    /// RGBA of the pixel at a point (in points) of the image.
    private func pixel(_ image: UIImage, x: CGFloat, y: CGFloat) throws -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        let cg = try #require(image.cgImage)
        let width = cg.width, height = cg.height
        var data = [UInt8](repeating: 0, count: width * height * 4)
        let space = CGColorSpaceCreateDeviceRGB()
        try data.withUnsafeMutableBytes { buffer in
            let context = try #require(CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        let px = Int(x * image.scale), py = Int(y * image.scale)
        let offset = (py * width + px) * 4
        return (data[offset], data[offset + 1], data[offset + 2], data[offset + 3])
    }

    @Test func everyContentIsTheCanvasSizeAtTheScreenScale() {
        for content in contents() {
            let image = render(content)
            #expect(image.size == CGSize(width: MarkerImages.canvasSide, height: MarkerImages.canvasSide))
            #expect(image.scale == UIGraphicsImageRendererFormat.preferred().scale)
            #expect(MarkerImages.canvasSide > MarkerImages.circleDiameter)
        }
    }

    @Test func theRingIsWhite() throws {
        let center = MarkerImages.canvasSide / 2
        // Halfway through the 2 pt ring of the 30 pt circle.
        let ringX = center + MarkerImages.circleDiameter / 2 - MarkerImages.ringWidth / 2
        for content in contents() {
            let p = try pixel(render(content), x: ringX, y: center)
            #expect(p.r > 250 && p.g > 250 && p.b > 250 && p.a == 255)
        }
    }

    @Test func selectedIsLargerByQuarterWithAnAccentHalo() throws {
        let center = MarkerImages.canvasSide / 2
        let radius = MarkerImages.circleDiameter * MarkerImages.selectedScale / 2
        let plain = render(.dot)
        let selected = render(.dot, selected: true)
        // A point between the two radii: transparent-ish shadow area when plain, white ring when selected.
        let x = center + radius - MarkerImages.ringWidth / 2
        let ring = try pixel(selected, x: x, y: center)
        #expect(ring.r > 250 && ring.g > 250 && ring.b > 250)
        let outsidePlain = try pixel(plain, x: x, y: center)
        #expect(!(outsidePlain.r > 250 && outsidePlain.g > 250 && outsidePlain.b > 250 && outsidePlain.a == 255))
        // The halo lies just outside the circle and is the accent at about 35 %.
        let halo = try pixel(selected, x: center + radius + MarkerImages.haloWidth / 2, y: center)
        #expect(halo.a > 60 && halo.a < 120)
        #expect(halo.b > halo.r)
    }

    private func close(_ p: (r: UInt8, g: UInt8, b: UInt8, a: UInt8), _ r: Int, _ g: Int, _ b: Int) -> Bool {
        abs(Int(p.r) - r) <= 3 && abs(Int(p.g) - g) <= 3 && abs(Int(p.b) - b) <= 3 && p.a == 255
    }

    @Test(arguments: [false, true])
    func hiddenMarkersReadGreyAndDifferFromNormal(dark: Bool) throws {
        let center = MarkerImages.canvasSide / 2
        // Inside the disc, clear of the centred glyph.
        let x = center + MarkerImages.circleDiameter / 2 - MarkerImages.ringWidth - 3
        let grey = dark ? (115, 121, 128) : (138, 143, 150)
        let all: [MarkerContent] = [.dot, .count(3), .symbol(swatch(.white), fill: .orange), .plate("12")]
        for content in all {
            let hidden = try pixel(render(content, hidden: true, dark: dark), x: x, y: center)
            #expect(close(hidden, grey.0, grey.1, grey.2))
            let normal = try pixel(render(content, dark: dark), x: x, y: center)
            let distance = abs(Int(hidden.r) - Int(normal.r)) + abs(Int(hidden.g) - Int(normal.g)) + abs(Int(hidden.b) - Int(normal.b))
            #expect(distance > 40)
        }
    }

    @Test func hiddenGlyphsAreWhiteOnTheGreyAndPlateTextIsDark() throws {
        let center = MarkerImages.canvasSide / 2
        let dot = try pixel(render(.dot, hidden: true), x: center, y: center)
        #expect(dot.r > 240 && dot.g > 240 && dot.b > 240)
        let plate = render(.plate("88"), hidden: true)
        var darkest = 255
        for dx in stride(from: -6.0, through: 6.0, by: 1) {
            for dy in stride(from: -5.0, through: 5.0, by: 1) {
                darkest = min(darkest, Int(try pixel(plate, x: center + dx, y: center + dy).r))
            }
        }
        #expect(darkest < 80)
    }

    @Test func hiddenPhotoIsDesaturatedOverTheGrey() throws {
        let center = MarkerImages.canvasSide / 2
        let p = try pixel(render(.image(swatch(.red)), hidden: true), x: center, y: center)
        #expect(abs(Int(p.r) - Int(p.g)) < 40 && abs(Int(p.g) - Int(p.b)) < 40)
    }

    /// An app can hand the map a colour computed from bad input: the marker is still named and drawn, and the name still
    /// tells the colours apart.
    @Test(arguments: [CGFloat.nan, .infinity, -.infinity, 1e300])
    func aColourWithAnUnusableComponentStillNamesAndDrawsItsMarker(component: CGFloat) {
        let odd = UIColor(red: component, green: 0.4, blue: 0.9, alpha: 1)
        let symbol = MarkerContent.symbol(swatch(.white), fill: Color(uiColor: odd))
        let plain = MarkerContent.symbol(swatch(.white), fill: Color(uiColor: Self.accent))

        let byAccent = MarkerImages.name(for: .dot, hidden: false, selected: true, accent: odd, dark: false)
        let byFill = MarkerImages.name(for: symbol, hidden: false, selected: false, accent: Self.accent, dark: false)

        #expect(byAccent != MarkerImages.name(for: .dot, hidden: false, selected: true, accent: Self.accent, dark: false))
        #expect(byFill != MarkerImages.name(for: plain, hidden: false, selected: false, accent: Self.accent, dark: false))
        #expect(MarkerImages.image(for: .dot, hidden: false, selected: true, accent: odd, dark: false).cgImage != nil)
        #expect(render(symbol).cgImage != nil)
    }

    @Test func namesAreStableAndDistinct() {
        let again = contents()
        var seen = Set<String>()
        for (index, content) in contents().enumerated() {
            for hidden in [false, true] {
                for selected in [false, true] {
                    for dark in [false, true] {
                        let name = MarkerImages.name(for: content, hidden: hidden, selected: selected, accent: Self.accent, dark: dark)
                        #expect(name.hasPrefix("maqs-marker-"))
                        #expect(name == MarkerImages.name(for: again[index], hidden: hidden, selected: selected, accent: Self.accent, dark: dark))
                        seen.insert(name)
                    }
                }
            }
        }
        #expect(seen.count == 40)
    }

    /// A count is drawn, named and read as the locale writes numbers: its digits and its grouping.
    @Test func countsAreWrittenAsTheLocaleWritesNumbers() {
        #expect(MarkerImages.countText(1234, locale: Locale(identifier: "en_US")) == "1,234")
        #expect(MarkerImages.countText(1234, locale: Locale(identifier: "de_DE")) == "1.234")
        #expect(MarkerImages.countText(1234, locale: Locale(identifier: "ar_EG")) == "١٬٢٣٤")
        #expect(MarkerImages.countText(7, locale: Locale(identifier: "ar_EG")) == "٧")
        #expect(MarkerImages.countText(1234) == 1234.formatted())
    }

    @Test func theAccentChangesTheName() {
        let other = UIColor(red: 1, green: 0.33, blue: 0, alpha: 1)
        #expect(MarkerImages.name(for: .dot, hidden: false, selected: false, accent: Self.accent, dark: false)
            != MarkerImages.name(for: .dot, hidden: false, selected: false, accent: other, dark: false))
    }

    @Test func imagesWithDifferentPixelsGetDifferentNames() {
        let green = MarkerImages.name(for: .image(swatch(.green)), hidden: false, selected: false, accent: Self.accent, dark: false)
        let red = MarkerImages.name(for: .image(swatch(.red)), hidden: false, selected: false, accent: Self.accent, dark: false)
        #expect(green != red)
    }

    /// A picture with no size, such as `UIImage()`, which has no PNG data either, draws nothing to hash, so each
    /// instance gets a name of its own: two such pictures never share one name, where the second would draw the first's
    /// pixels.
    @Test func picturesWithNoPNGDataGetANameOfTheirOwn() throws {
        let first = UIImage(), second = UIImage()
        try #require(first !== second)
        try #require(first.pngData() == nil && second.pngData() == nil)
        try #require(first.size == .zero && second.size == .zero)
        func name(_ content: MarkerContent) -> String {
            MarkerImages.name(for: content, hidden: false, selected: false, accent: Self.accent, dark: false)
        }
        #expect(name(.image(first)) != name(.image(second)))
        #expect(name(.symbol(first, fill: .orange)) != name(.symbol(second, fill: .orange)))
        #expect(name(.image(first)) == name(.image(first)))
    }

    /// A digest draws the picture, which decodes it, and the map names its markers on every change of `markers` and of
    /// the selection: each instance is drawn once per placement, and the tables hold it weakly.
    @Test func eachPictureIsEncodedOncePerInstance() {
        var drawn = 0
        let digests = ImageDigests { image, placement in
            drawn += 1
            return MarkerImages.digestPixels(of: image, placement: placement)
        }
        let green = swatch(.green), alsoGreen = swatch(.green)
        let first = digests.digest(of: green, placement: .fill)
        #expect(digests.digest(of: green, placement: .fill) == first)
        #expect(drawn == 1)
        #expect(digests.digest(of: alsoGreen, placement: .fill) == first)
        #expect(drawn == 2)
        let fitted = digests.digest(of: green, placement: .fit)
        #expect(digests.digest(of: green, placement: .fit) == fitted)
        #expect(drawn == 3)
        weak var gone: UIImage?
        autoreleasepool {
            let red = swatch(.red)
            gone = red
            _ = digests.digest(of: red, placement: .fill)
            _ = digests.digest(of: red, placement: .fit)
        }
        #expect(gone == nil)
    }

    /// A camera photo's PNG data held the main actor for about a second: a digest hashes the picture drawn on a
    /// marker-sized square instead, so its bytes do not grow with the picture.
    @Test(arguments: [MarkerImages.Placement.fill, .fit])
    func digestPixelsAreMarkerSizedWhateverThePicture(placement: MarkerImages.Placement) throws {
        let side = Int((MarkerImages.canvasSide * UIGraphicsImageRendererFormat.preferred().scale).rounded(.up))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        for size in [CGSize(width: 8, height: 8), CGSize(width: 1200, height: 800)] {
            let picture = UIGraphicsImageRenderer(size: size, format: format).image { context in
                UIColor.green.setFill()
                context.fill(CGRect(origin: .zero, size: size))
            }
            let pixels = try #require(MarkerImages.digestPixels(of: picture, placement: placement))
            #expect(pixels.count == side * side * 4, "\(size)")
        }
    }

    /// A photo fills its disc and loses what overflows it, where a symbol shows whole: two wide pictures that differ
    /// only at their ends draw the same photo marker and share its name, but never a symbol's, whose second marker would
    /// show the first's ends.
    @Test func photosCountByWhatTheMarkerShowsAndSymbolsByTheWhole() {
        func banner(ends: UIColor) -> UIImage {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            return UIGraphicsImageRenderer(size: CGSize(width: 400, height: 100), format: format).image { context in
                ends.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 400, height: 100))
                UIColor.green.setFill()
                context.fill(CGRect(x: 100, y: 0, width: 200, height: 100))
            }
        }
        let red = banner(ends: .red), blue = banner(ends: .blue)
        func name(_ content: MarkerContent) -> String {
            MarkerImages.name(for: content, hidden: false, selected: false, accent: Self.accent, dark: false)
        }
        #expect(render(.image(red)).pngData() == render(.image(blue)).pngData())
        #expect(name(.image(red)) == name(.image(blue)))
        #expect(render(.symbol(red, fill: .orange)).pngData() != render(.symbol(blue, fill: .orange)).pngData())
        #expect(name(.symbol(red, fill: .orange)) != name(.symbol(blue, fill: .orange)))
    }

    @Test func placeKindsHaveImagesAndUnknownKindsFallBack() {
        for kind in MarkerImages.placeKinds {
            #expect(MarkerImages.placeKindName(kind, dark: false) == "maqs-place-\(kind)-light")
            #expect(MarkerImages.placeKindName(kind, dark: true) == "maqs-place-\(kind)-dark")
            #expect(MarkerImages.placeKindImage(kind, dark: false).size.width > 0)
        }
        #expect(MarkerImages.placeKindName("spaceport", dark: true) == "maqs-place-other-dark")
        #expect(MarkerImages.plateName(dark: false) == "maqs-plate-light")
        #expect(MarkerImages.plateName(dark: true) == "maqs-plate-dark")
    }

    /// Peaks, passes, huts and shelters: a small disc in the scheme's fill inside the 2 pt white ring, on a canvas whose
    /// corners stay clear. Settlements have no image: the style draws them as a name.
    @Test(arguments: [false, true])
    func placeKindsAreSmallRoundMarkersWithAWhiteRing(dark: Bool) throws {
        let side = MarkerImages.placeCanvasSide
        let center = side / 2
        let fill = dark ? (0x2E, 0x34, 0x3E) : (0x10, 0x16, 0x20)
        #expect(MarkerImages.placeDiameter < MarkerImages.circleDiameter)
        #expect(Set(MarkerImages.placeKinds) == ["peak", "volcano", "saddle", "pass", "alpine_hut", "wilderness_hut", "shelter"])
        for kind in MarkerImages.placeKinds + ["spaceport"] {
            let image = MarkerImages.placeKindImage(kind, dark: dark)
            #expect(image.size == CGSize(width: side, height: side), "\(kind)")
            let ring = try pixel(image, x: center + MarkerImages.placeDiameter / 2 - MarkerImages.ringWidth / 2, y: center)
            #expect(ring.r > 250 && ring.g > 250 && ring.b > 250 && ring.a == 255, "\(kind) ring")
            // Inside the disc, clear of the centred pictogram.
            let disc = try pixel(image, x: center + MarkerImages.placeDiameter / 2 - MarkerImages.ringWidth - 1, y: center)
            #expect(close(disc, fill.0, fill.1, fill.2), "\(kind) fill")
            for (x, y) in [(0.5, 0.5), (side - 0.5, 0.5), (0.5, side - 0.5), (side - 0.5, side - 0.5)] {
                #expect(try pixel(image, x: x, y: y).a == 0, "\(kind) corner")
            }
        }
    }

    @Test func plateIsStretchableRedWhiteRed() throws {
        let plate = MarkerImages.plateImage()
        #expect(plate.resizingMode == .stretch)
        #expect(plate.capInsets == MarkerImages.plateCaps)
        let top = try pixel(plate, x: 12, y: 1)
        let middle = try pixel(plate, x: 12, y: 8)
        #expect(top.r > 200 && top.g < 40)
        #expect(middle.r > 250 && middle.g > 250 && middle.b > 250)
    }
}
#endif
