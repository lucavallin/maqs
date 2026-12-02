import CoreGraphics
import Foundation
import ImageIO
import MaqsPMTiles
import MaqsTestSupport
import Testing
import UniformTypeIdentifiers
@testable import MaqsTerrain

@Suite struct TerrariumDecoderTests {
    @Test func theFixtureTileDecodesLikePillow() throws {
        let archive = try PMTilesArchive(url: Fixtures.url("test/test-terrain.v1.pmtiles"))
        let data = try #require(try archive.tile(z: 12, x: 2187, y: 1455))
        let tile = try TerrariumDecoder.decode(data, expectedSize: 512)
        #expect(tile.size == 512)
        let expected: [(Int, Int, Double)] = [(0, 0, 334.0), (100, 200, 438.5), (255, 255, 907.0), (511, 511, 1468.5), (300, 17, 584.0)]
        for (x, y, metres) in expected {
            #expect(tile.elevation(pixelX: Double(x) + 0.5, pixelY: Double(y) + 0.5) == metres)
        }
    }

    /// RGB for pixel (x, y) of the test images.
    private func rgb(_ x: Int, _ y: Int) -> (UInt8, UInt8, UInt8) {
        (UInt8(120 + x), UInt8(10 + y * 40 + x), UInt8(255 - x * 50 - y))
    }

    /// The test image written by ImageIO as `type`.
    private func encoded(as type: UTType = .png, width: Int = 4, height: Int = 4, bitsPerComponent: Int,
                         sourceLocation: SourceLocation = #_sourceLocation) throws -> Data {
        let bytesPerComponent = bitsPerComponent / 8
        var pixels = [UInt8](repeating: 0, count: width * height * 4 * bytesPerComponent)
        for y in 0..<height {
            for x in 0..<width {
                let (r, g, b) = rgb(x, y)
                let base = (y * width + x) * 4 * bytesPerComponent
                for (channel, value) in [r, g, b, 255].enumerated() {
                    for part in 0..<bytesPerComponent { pixels[base + channel * bytesPerComponent + part] = value }
                }
            }
        }
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB), sourceLocation: sourceLocation)
        let info = bitsPerComponent == 16
            ? CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder16Big.rawValue
            : CGImageAlphaInfo.noneSkipLast.rawValue
        let image = try pixels.withUnsafeMutableBytes { buffer -> CGImage in
            let context = try #require(CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: bitsPerComponent,
                bytesPerRow: width * 4 * bytesPerComponent, space: space, bitmapInfo: info), sourceLocation: sourceLocation)
            return try #require(context.makeImage(), sourceLocation: sourceLocation)
        }
        return try written(image, as: type, sourceLocation: sourceLocation)
    }

    /// `image` written by ImageIO as `type`.
    private func written(_ image: CGImage, as type: UTType, sourceLocation: SourceLocation = #_sourceLocation) throws -> Data {
        let output = NSMutableData()
        let destination = try #require(
            CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil), sourceLocation: sourceLocation)
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination), sourceLocation: sourceLocation)
        return output as Data
    }

    private func expectValues(_ tile: ElevationTile, sourceLocation: SourceLocation = #_sourceLocation) {
        for y in 0..<4 {
            for x in 0..<4 {
                let (r, g, b) = rgb(x, y)
                #expect(tile.elevation(pixelX: Double(x) + 0.5, pixelY: Double(y) + 0.5) == Terrarium.elevation(red: r, green: g, blue: b),
                        "pixel (\(x), \(y))", sourceLocation: sourceLocation)
            }
        }
    }

    @Test func an8BitPNGDecodesThroughTheProviderBytes() throws {
        expectValues(try TerrariumDecoder.decode(try encoded(bitsPerComponent: 8), expectedSize: 4))
    }

    @Test func a16BitPNGDecodesThroughTheRedrawToTheSameValues() throws {
        expectValues(try TerrariumDecoder.decode(try encoded(bitsPerComponent: 16), expectedSize: 4))
    }

    @Test func aNonSquareImageIsUndecodable() throws {
        #expect(throws: TerrainError.undecodableTile) { try TerrariumDecoder.decode(try encoded(width: 4, height: 2, bitsPerComponent: 8), expectedSize: 4) }
    }

    @Test func aSizeOtherThanExpectedIsUndecodable() throws {
        #expect(throws: TerrainError.undecodableTile) { try TerrariumDecoder.decode(try encoded(bitsPerComponent: 8), expectedSize: 512) }
    }

    @Test func garbageIsUndecodable() {
        #expect(throws: TerrainError.undecodableTile) { try TerrariumDecoder.decode(Data("not an image".utf8), expectedSize: 4) }
        #expect(throws: TerrainError.undecodableTile) { try TerrariumDecoder.decode(Data(), expectedSize: 4) }
    }

    /// Formats ImageIO decodes too; JPEG is lossy, so it would also give wrong heights.
    static let otherFormats: [UTType] = [.tiff, .jpeg]

    @Test(arguments: otherFormats)
    func anImageInAnotherFormatIsUndecodableAtTheExpectedSize(_ type: UTType) throws {
        let data = try encoded(as: type, bitsPerComponent: 8)
        #expect(throws: TerrainError.undecodableTile) { try TerrariumDecoder.decode(data, expectedSize: 4) }
    }

    /// Whether ImageIO on this platform can write `type`, so a test image in it can be made.
    static func canWrite(_ type: UTType) -> Bool {
        (CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []).contains(type.identifier)
    }

    @Test(.enabled(if: canWrite(.heic), "ImageIO cannot write HEIC here, so no HEIC tile can be made"))
    func aHEICImageIsUndecodableAtTheExpectedSize() throws {
        let data = try encoded(as: .heic, bitsPerComponent: 8)
        #expect(throws: TerrainError.undecodableTile) { try TerrariumDecoder.decode(data, expectedSize: 4) }
    }

    /// A grey PNG has no red, green and blue to read heights from, so neither the provider bytes nor a redraw take it.
    @Test func aGreyPNGIsUndecodable() throws {
        let side = 4
        var pixels = [UInt8](repeating: 128, count: side * side)
        let image = try pixels.withUnsafeMutableBytes { buffer -> CGImage in
            let context = try #require(CGContext(
                data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
            return try #require(context.makeImage())
        }
        let data = try written(image, as: .png)
        #expect(throws: TerrainError.undecodableTile) { try TerrariumDecoder.decode(data, expectedSize: side) }
    }

    /// The signature is read without trapping on bytes too short to hold it.
    @Test func aSignatureCutShortIsUndecodable() {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A])
        let webp = Data("RIFF".utf8) + Data([0, 0, 0, 0]) + Data("WEB".utf8)
        #expect(throws: TerrainError.undecodableTile) { try TerrariumDecoder.decode(png, expectedSize: 4) }
        #expect(throws: TerrainError.undecodableTile) { try TerrariumDecoder.decode(webp, expectedSize: 4) }
    }
}
