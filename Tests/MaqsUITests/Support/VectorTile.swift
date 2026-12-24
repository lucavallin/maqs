import Foundation
import MaqsTestSupport

/// A vector tile that says who made it: one polygon over the whole tile in the basemap's `ocean` layer, which the style
/// draws at every zoom, with the attribute `from`.
func vectorTile(from maker: String) -> Data {
    func field(_ number: UInt64, _ bytes: [UInt8]) -> [UInt8] {
        PMTilesWriter.varint(number << 3 | 2) + PMTilesWriter.varint(UInt64(bytes.count)) + bytes
    }
    func field(_ number: UInt64, _ value: UInt64) -> [UInt8] {
        PMTilesWriter.varint(number << 3) + PMTilesWriter.varint(value)
    }
    // Move to 0,0, then a line right, down and left by 4,096, then close, as zigzag deltas.
    let square = [9, 0, 0, 26, 8192, 0, 0, 8192, 8191, 0, 15].flatMap { PMTilesWriter.varint($0) }
    let feature = field(2, [0, 0]) + field(3, 3) + field(4, square)
    let layer = field(15, 2) + field(1, Array("ocean".utf8)) + field(2, feature) + field(3, Array("from".utf8))
        + field(4, field(1, Array(maker.utf8))) + field(5, 4096)
    return Data(field(3, layer))
}
