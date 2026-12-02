import Foundation
import MaqsTestSupport
import Testing
@testable import MaqsPMTiles

@Suite struct GzipTests {
    private let payload = Data(String(repeating: "terrain tile bytes ", count: 200).utf8)

    @Test func crc32OfCheckString() {
        #expect(CRC32.checksum(Data("123456789".utf8)) == 0xCBF4_3926)
    }

    @Test func inflatesAPlainMember() throws {
        #expect(try Gzip.inflate(GzipMember.make(payload), limit: 1 << 20) == payload)
    }

    @Test func inflatesAnEmptyPayload() throws {
        #expect(try Gzip.inflate(GzipMember.make(Data()), limit: 10).isEmpty)
    }

    @Test func skipsAnExtraField() throws {
        let member = GzipMember.make(payload, extra: Data([1, 2, 3, 4, 5]))
        #expect(try Gzip.inflate(member, limit: 1 << 20) == payload)
    }

    @Test func skipsAName() throws {
        #expect(try Gzip.inflate(GzipMember.make(payload, name: "tile.bin"), limit: 1 << 20) == payload)
    }

    @Test func skipsAComment() throws {
        #expect(try Gzip.inflate(GzipMember.make(payload, comment: "made by a test"), limit: 1 << 20) == payload)
    }

    @Test func acceptsAValidHeaderCRC() throws {
        let member = GzipMember.make(payload, extra: Data([9]), name: "n", comment: "c", headerCRC: true)
        #expect(try Gzip.inflate(member, limit: 1 << 20) == payload)
    }

    @Test func rejectsAWrongHeaderCRC() {
        var member = GzipMember.make(payload, name: "n", headerCRC: true)
        member[12] ^= 0xFF  // 10 fixed bytes, "n" and its terminator, then the CRC
        #expect(throws: PMTilesReadError.corruptCompressedData("gzip header checksum mismatch")) {
            try Gzip.inflate(member, limit: 1 << 20)
        }
    }

    @Test func ignoresBytesAfterTheTrailer() throws {
        var member = GzipMember.make(payload)
        member.append(Data(repeating: 0xAB, count: 20))
        #expect(try Gzip.inflate(member, limit: 1 << 20) == payload)
    }

    @Test func rejectsABadMagic() {
        var member = GzipMember.make(payload)
        member[0] = 0x00
        #expect(throws: PMTilesReadError.corruptCompressedData("not a gzip stream")) {
            try Gzip.inflate(member, limit: 1 << 20)
        }
    }

    @Test func rejectsAMethodOtherThanDeflate() {
        var member = GzipMember.make(payload)
        member[2] = 7
        #expect(throws: PMTilesReadError.corruptCompressedData("gzip method is not deflate")) {
            try Gzip.inflate(member, limit: 1 << 20)
        }
    }

    @Test func rejectsReservedFlagBits() {
        var member = GzipMember.make(payload)
        member[3] |= 0x20
        #expect(throws: PMTilesReadError.corruptCompressedData("gzip reserved flags are set")) {
            try Gzip.inflate(member, limit: 1 << 20)
        }
    }

    // MARK: Truncated headers, one test per bounds check

    /// Two bytes are the magic alone.
    @Test(arguments: [2, 6]) func rejectsAHeaderShorterThanTenBytes(length: Int) {
        #expect(throws: PMTilesReadError.corruptCompressedData("gzip header is truncated")) {
            try Gzip.inflate(GzipMember.make(payload).prefix(length), limit: 1 << 20)
        }
    }

    @Test func rejectsAnExtraFieldCutInItsLength() {
        let member = GzipMember.make(payload, extra: Data([1])).prefix(11)
        #expect(throws: PMTilesReadError.corruptCompressedData("gzip header is truncated")) {
            try Gzip.inflate(member, limit: 1 << 20)
        }
    }

    @Test func rejectsAnExtraFieldCutInItsBody() {
        let member = GzipMember.make(payload, extra: Data(repeating: 0, count: 50)).prefix(20)
        #expect(throws: PMTilesReadError.corruptCompressedData("gzip header is truncated")) {
            try Gzip.inflate(member, limit: 1 << 20)
        }
        // With a name after the extra field, the search for its terminator would start past the end.
        let named = GzipMember.make(payload, extra: Data(repeating: 0, count: 50), name: "n").prefix(20)
        #expect(throws: PMTilesReadError.corruptCompressedData("gzip header is truncated")) {
            try Gzip.inflate(named, limit: 1 << 20)
        }
    }

    @Test func rejectsANameWithoutItsTerminator() {
        let member = GzipMember.make(payload, name: "never ends").prefix(14)
        #expect(throws: PMTilesReadError.corruptCompressedData("gzip header is truncated")) {
            try Gzip.inflate(member, limit: 1 << 20)
        }
    }

    @Test func rejectsAHeaderCRCCutShort() {
        let member = GzipMember.make(payload, headerCRC: true).prefix(11)
        #expect(throws: PMTilesReadError.corruptCompressedData("gzip header is truncated")) {
            try Gzip.inflate(member, limit: 1 << 20)
        }
    }

    // MARK: Body and trailer

    @Test func rejectsABadCRC() {
        var member = GzipMember.make(payload)
        member[member.count - 8] ^= 0xFF
        #expect(throws: PMTilesReadError.corruptCompressedData("gzip trailer is missing or does not match the data")) {
            try Gzip.inflate(member, limit: 1 << 20)
        }
    }

    @Test func rejectsAWrongLength() {
        var member = GzipMember.make(payload)
        member[member.count - 1] ^= 0x01
        #expect(throws: PMTilesReadError.corruptCompressedData("gzip trailer is missing or does not match the data")) {
            try Gzip.inflate(member, limit: 1 << 20)
        }
    }

    @Test func rejectsAHeaderWithNoBody() {
        #expect(throws: PMTilesReadError.corruptCompressedData("gzip body is truncated")) {
            try Gzip.inflate(GzipMember.make(payload).prefix(10), limit: 1 << 20)
        }
    }

    @Test func rejectsATruncatedBody() {
        #expect(throws: PMTilesReadError.corruptCompressedData("gzip body is truncated")) {
            try Gzip.inflate(GzipMember.make(payload).prefix(20), limit: 1 << 20)
        }
    }

    @Test func rejectsInvalidDeflateData() {
        var member = GzipMember.make(payload)
        member[10] |= 0x06  // the first block's type bits: 3, which DEFLATE reserves
        #expect(throws: PMTilesReadError.corruptCompressedData("gzip body is not valid deflate data")) {
            try Gzip.inflate(member, limit: 1 << 20)
        }
    }

    @Test func rejectsAMissingTrailer() {
        let member = GzipMember.make(payload)
        #expect(throws: PMTilesReadError.corruptCompressedData("gzip trailer is missing or does not match the data")) {
            try Gzip.inflate(member.prefix(member.count - 4), limit: 1 << 20)
        }
    }

    /// The trailer lies after the header, so a check of the member's last 8 bytes must not reach back into it.
    @Test func rejectsATrailerThatReachesIntoTheHeader() {
        // A 2-byte extra field holding the low half of the output's CRC-32 (0x2B933D30), then six bytes: the
        // fixed-Huffman stream of 0x1E 0x72 (93 2B 02 00) and two zeros. The last 8 bytes spell that CRC and the
        // length 2, but only 6 bytes follow the header, so there is no trailer.
        let member = Data([0x1F, 0x8B, 0x08, 0x04, 0, 0, 0, 0, 0, 0xFF, 0x02, 0x00, 0x30, 0x3D,
                           0x93, 0x2B, 0x02, 0x00, 0x00, 0x00])
        #expect(throws: PMTilesReadError.corruptCompressedData("gzip trailer is missing or does not match the data")) {
            try Gzip.inflate(member, limit: 1 << 20)
        }
    }

    @Test func stopsAtTheLimit() {
        let bomb = GzipMember.make(Data(count: 1 << 20))
        #expect(throws: PMTilesReadError.sectionTooLarge) { try Gzip.inflate(bomb, limit: 1000) }
    }

    @Test func allowsOutputExactlyAtTheLimit() throws {
        #expect(try Gzip.inflate(GzipMember.make(payload), limit: payload.count) == payload)
    }

    @Test func inflatesTheTerrainFixturesRootDirectory() throws {
        let file = try Data(contentsOf: Fixtures.url("test/test-terrain.v1.pmtiles"))
        let header = try PMTilesHeader.parse(file.prefix(127), fileSize: UInt64(file.count))
        let start = Int(header.rootOffset)
        let root = file[start..<start + Int(header.rootLength)]
        let entries = try Directory.decode(Gzip.inflate(root, limit: 16 << 20))
        #expect(entries.count == 14)
    }
}
