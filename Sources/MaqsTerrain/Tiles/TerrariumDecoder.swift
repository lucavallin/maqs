internal import CoreGraphics
import Foundation
internal import ImageIO

/// Turns a terrarium image into an `ElevationTile` through ImageIO. Only PNG and WebP bytes reach an ImageIO decoder:
/// tiles come from the network and from downloaded archives, and every other format ImageIO reads is one more parser
/// of untrusted bytes, while a lossy one such as JPEG or HEIC would decode to wrong heights. A lossy WebP still decodes.
enum TerrariumDecoder {
    /// Decodes tile bytes; a tile that is not PNG or WebP, not square or not `expectedSize` pixels on a side is
    /// `TerrainError.undecodableTile`.
    ///
    /// A decode holds about 3 MiB at once for a 512 px tile, 0.75 MiB for a 256 px one: ImageIO's pixels, the RGBA copy
    /// and the `Float` elevations, of which the tile keeps only the last. A call decodes several tiles of a batch at once.
    static func decode(_ data: Data, expectedSize: Int) throws(TerrainError) -> ElevationTile {
        // The signature picks the type before ImageIO sees the bytes; ImageIO's own detection must then agree, so
        // neither a gap in the signature check nor a change in ImageIO's sniffing lets another decoder run.
        guard let type = signatureType(of: data),
            let source = CGImageSourceCreateWithData(
                data as CFData, [kCGImageSourceTypeIdentifierHint: type] as CFDictionary),
            CGImageSourceGetType(source) as String? == type,
            CGImageSourceGetCount(source) > 0,
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
            image.width == image.height, image.width > 0, image.width == expectedSize,
            let rgba = providerBytes(of: image) ?? redrawnBytes(of: image)
        else {
            throw .undecodableTile
        }
        let size = image.width
        var elevations = [Float](repeating: 0, count: size * size)
        for index in 0..<size * size {
            let offset = index * 4
            elevations[index] = Float(Terrarium.elevation(red: rgba[offset], green: rgba[offset + 1], blue: rgba[offset + 2]))
        }
        return try ElevationTile(size: size, elevations: elevations)
    }

    /// The type identifier the bytes' signature names: PNG's eight bytes, or a RIFF container of type WEBP; nil for
    /// anything else.
    private static func signatureType(of data: Data) -> String? {
        let png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        if data.starts(with: png) { return "public.png" }
        let isWebP = data.count >= 12 && data.prefix(4).elementsEqual("RIFF".utf8)
            && data.dropFirst(8).prefix(4).elementsEqual("WEBP".utf8)
        return isWebP ? "org.webmproject.webp" : nil
    }

    /// The provider's own bytes, repacked to four per pixel, when the layout is plain 8-bit RGB(A).
    /// The layout may differ between images and platforms (only macOS was probed, ADR 0015), so it is checked, not assumed.
    private static func providerBytes(of image: CGImage) -> [UInt8]? {
        let bitsPerPixel = image.bitsPerPixel
        let byteOrder = image.bitmapInfo.intersection(.byteOrderMask)
        let alphaIsPlain: Bool
        switch image.alphaInfo {
        case .none: alphaIsPlain = true
        case .noneSkipLast, .last, .premultipliedLast: alphaIsPlain = bitsPerPixel == 32
        default: alphaIsPlain = false
        }
        guard image.bitsPerComponent == 8, bitsPerPixel == 24 || bitsPerPixel == 32,
            image.colorSpace?.model == .rgb,
            !image.bitmapInfo.contains(.floatComponents),
            byteOrder == [] || byteOrder == .byteOrder32Big,
            alphaIsPlain,
            let data = image.dataProvider?.data
        else { return nil }
        let bytesPerPixel = bitsPerPixel / 8
        let rowBytes = image.bytesPerRow
        let size = image.width
        guard image.height == size, rowBytes >= size * bytesPerPixel,
            CFDataGetLength(data) >= rowBytes * (size - 1) + size * bytesPerPixel,
            let base = CFDataGetBytePtr(data)
        else { return nil }
        var output = [UInt8](repeating: 255, count: size * size * 4)
        for row in 0..<size {
            for column in 0..<size {
                let source = row * rowBytes + column * bytesPerPixel
                let target = (row * size + column) * 4
                output[target] = base[source]
                output[target + 1] = base[source + 1]
                output[target + 2] = base[source + 2]
            }
        }
        return output
    }

    /// Draws into an RGBA8 context in the image's own colour space, so no colour conversion alters the encoded values.
    private static func redrawnBytes(of image: CGImage) -> [UInt8]? {
        guard let space = image.colorSpace, space.model == .rgb else { return nil }
        let size = image.width
        var output = [UInt8](repeating: 0, count: size * size * 4)
        let drawn = output.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) else { return false }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
            return true
        }
        return drawn ? output : nil
    }
}
