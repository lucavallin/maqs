#if canImport(UIKit)
import Testing
import UIKit

/// The pixels of an image, read once.
struct Pixels {
    struct Color: Hashable {
        var red: UInt8, green: UInt8, blue: UInt8
    }

    let width: Int
    let height: Int
    private let scale: CGFloat
    private let bytes: [UInt8]

    init(_ image: UIImage) throws {
        let cg = try #require(image.cgImage)
        let (width, height) = (cg.width, cg.height)
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try #require(CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        (self.width, self.height, self.bytes, scale) = (width, height, bytes, image.scale)
    }

    /// The pixel at `point`, in points.
    func color(at point: CGPoint) throws -> Color {
        let (x, y) = (Int(point.x * scale), Int(point.y * scale))
        try #require((0..<width).contains(x) && (0..<height).contains(y))
        let offset = (y * width + x) * 4
        return Color(red: bytes[offset], green: bytes[offset + 1], blue: bytes[offset + 2])
    }

    var colors: Set<Color> {
        Set(stride(from: 0, to: bytes.count, by: 4).map {
            Color(red: bytes[$0], green: bytes[$0 + 1], blue: bytes[$0 + 2])
        })
    }

    /// The largest difference of any channel from `other`, a picture of the same size, in the rows from the top to `row`.
    func largestDifference(from other: Pixels, aboveRow row: Int) throws -> Int {
        try #require(width == other.width && height == other.height)
        return zip(bytes, other.bytes).prefix(row * width * 4).reduce(0) { max($0, abs(Int($1.0) - Int($1.1))) }
    }

    /// The mean difference of the channels from `other`, a picture of the same size.
    func meanDifference(from other: Pixels) throws -> Double {
        try #require(width == other.width && height == other.height)
        let sum = zip(bytes, other.bytes).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
        return Double(sum) / Double(width * height * 3)
    }

    /// The mean of the three channels over the whole picture, 0 to 255.
    var brightness: Double {
        var sum = 0
        for offset in stride(from: 0, to: bytes.count, by: 4) {
            sum += Int(bytes[offset]) + Int(bytes[offset + 1]) + Int(bytes[offset + 2])
        }
        return Double(sum) / Double(width * height * 3)
    }
}
#endif
