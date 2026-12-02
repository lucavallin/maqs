import Foundation
import MaqsTestSupport
import Testing
@testable import MaqsPMTiles

@Suite struct PMTilesArchiveTests {
    private static let fixtureNames = [
        "test-basemap.v1.pmtiles", "test-places.v1.pmtiles", "test-terrain.v1.pmtiles", "test-trails.v1.pmtiles",
    ]

    private func terrain() throws -> PMTilesArchive {
        try PMTilesArchive(url: Fixtures.url("test/test-terrain.v1.pmtiles"))
    }

    private let fiveTiles: [(z: Int, x: Int, y: Int, data: Data)] = [
        (2, 0, 0, Data("a".utf8)), (2, 1, 0, Data("bb".utf8)), (2, 2, 1, Data("ccc".utf8)),
        (3, 4, 4, Data("dddd".utf8)), (3, 7, 7, Data("eeeee".utf8)),
    ]

    /// An archive file in its own temporary directory, which is deleted when this value goes away: keep the value in
    /// scope while the archive is opened.
    private struct StoredArchive {
        let directory: TemporaryDirectory
        var url: URL { directory.url.appending(path: "archive.pmtiles") }
    }

    /// Writes `data`, after `edit`, into a fresh temporary directory.
    private func stored(_ data: Data, edit: (inout Data) -> Void = { _ in }) throws -> StoredArchive {
        let file = StoredArchive(directory: try TemporaryDirectory())
        var copy = data
        edit(&copy)
        try copy.write(to: file.url)
        return file
    }

    private func setU64(_ data: inout Data, at offset: Int, to value: UInt64) {
        for i in 0..<8 { data[offset + i] = UInt8((value >> UInt64(8 * i)) & 0xFF) }
    }

    private func writtenArchive(leafEntries: Int? = nil) throws -> Data {
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "w.pmtiles")
        try PMTilesWriter.write(tiles: fiveTiles, to: url, leafEntries: leafEntries)
        return try Data(contentsOf: url)
    }

    /// An archive whose root has one entry of length 0, for tile 0/0/0: the spec forbids it, the reference readers
    /// accept it.
    private func zeroLengthTileArchive(tileCompression: UInt8) throws -> StoredArchive {
        let id = try #require(TileID.id(z: 0, x: 0, y: 0))
        let root = PMTilesWriter.encodeDirectory([DirectoryEntry(tileID: id, offset: 0, length: 0, runLength: 1)])
        return try stored(PMTilesWriter.assemble(root: GzipMember.make(root), metadata: GzipMember.make(Data("{}".utf8)),
                                                 tileCompression: tileCompression))
    }

    // MARK: fixtures

    @Test(arguments: fixtureNames) func everyFixtureArchiveOpens(name: String) throws {
        let archive = try PMTilesArchive(url: Fixtures.url("test/\(name)"))
        #expect(archive.header.addressedTiles > 0)
    }

    @Test func theTerrainHeaderIsWhatThePipelineReads() throws {
        let archive = try terrain()
        let header = archive.header
        #expect(header.tileType == 4)
        #expect(header.minZoom == 0)
        #expect(header.maxZoom == 12)
        #expect(header.internalCompression == .gzip)
        #expect(header.tileCompression == .none)
        #expect(header.clustered)
        #expect(header.addressedTiles == 14)
        #expect(header.bounds.west < header.bounds.east)
        #expect(header.bounds.south < header.bounds.north)
        #expect(archive.tileSchema == "dem/terrarium")
        #expect(archive.tileSize == 512)
    }

    @Test func terrainTilesMatchThePipelinesBytes() throws {
        let archive = try terrain()
        let golden = try Golden.load()
        #expect(!golden.tiles.isEmpty)
        for entry in golden.tiles {
            let tile = try #require(try archive.tile(z: entry.z, x: entry.x, y: entry.y))
            #expect(SHA256Hex.hex(of: tile) == entry.sha256, "tile \(entry.z)/\(entry.x)/\(entry.y)")
            #expect(try archive.contains(z: entry.z, x: entry.x, y: entry.y))
        }
    }

    @Test func basemapTilesInflate() throws {
        let archive = try PMTilesArchive(url: Fixtures.url("test/test-basemap.v1.pmtiles"))
        #expect(archive.header.tileCompression == .gzip)
        let tile = try #require(try archive.tile(z: 0, x: 0, y: 0))
        #expect(!tile.isEmpty)
    }

    @Test func anAbsentTileIsNil() throws {
        let archive = try terrain()
        #expect(try archive.tile(z: 12, x: 0, y: 0) == nil)
        #expect(try !archive.contains(z: 12, x: 0, y: 0))
        #expect(try archive.tile(z: 3, x: 99, y: 0) == nil)
    }

    @Test func anArchiveWithoutMetadataHasNoSchemaOrTileSize() throws {
        let id = try #require(TileID.id(z: 0, x: 0, y: 0))
        let root = PMTilesWriter.encodeDirectory([DirectoryEntry(tileID: id, offset: 0, length: 1, runLength: 1)])
        let file = try stored(PMTilesWriter.assemble(root: GzipMember.make(root), tileData: Data([1]), metadata: Data()))
        let archive = try PMTilesArchive(url: file.url)
        #expect(archive.tileSchema == nil)
        #expect(!archive.declaresTileSize)
        #expect(archive.tileSize == nil)
    }

    // MARK: leaf directories

    @Test func aTileBehindALeafDirectoryReads() throws {
        let file = try stored(try writtenArchive(leafEntries: 2))
        let archive = try PMTilesArchive(url: file.url)
        for tile in fiveTiles {
            #expect(try archive.tile(z: tile.z, x: tile.x, y: tile.y) == tile.data, "tile \(tile.z)/\(tile.x)/\(tile.y)")
        }
        #expect(try archive.tile(z: 3, x: 0, y: 0) == nil)
    }

    @Test func aNestedLeafDirectoryIsRejected() throws {
        let id = try #require(TileID.id(z: 2, x: 0, y: 0))
        let inner = GzipMember.make(PMTilesWriter.encodeDirectory([DirectoryEntry(tileID: id, offset: 0, length: 5, runLength: 0)]))
        let root = GzipMember.make(PMTilesWriter.encodeDirectory([
            DirectoryEntry(tileID: id, offset: 0, length: UInt64(inner.count), runLength: 0)
        ]))
        let file = try stored(PMTilesWriter.assemble(root: root, leaves: inner, metadata: GzipMember.make(Data("{}".utf8))))
        let opened = try PMTilesArchive(url: file.url)
        #expect(throws: PMTilesReadError.nestedLeafDirectory) { try opened.tile(z: 2, x: 0, y: 0) }
    }

    @Test func theLeafCacheEvictsTheLeastRecentlyUsedLeaf() throws {
        // One leaf per tile, and one tile more than the 16 leaves the cache keeps.
        let tiles = (0..<17).map { (z: 3, x: $0 % 8, y: $0 / 8, data: Data([UInt8($0)])) }
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "leaves.pmtiles")
        try PMTilesWriter.write(tiles: tiles, to: url, leafEntries: 1)
        let archive = try PMTilesArchive(url: url)
        // In order, so the first tile's leaf is the one evicted: a stateful sequence, not independent inputs.
        for tile in tiles {
            #expect(try archive.contains(z: tile.z, x: tile.x, y: tile.y), "tile \(tile.z)/\(tile.x)/\(tile.y)")
        }
        // With the leaves cut off the file, only a cached leaf can still answer.
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: archive.header.leafOffset)
        try handle.close()
        let first = try #require(tiles.first)
        let last = try #require(tiles.last)
        #expect(throws: PMTilesReadError.truncated) { try archive.contains(z: first.z, x: first.x, y: first.y) }
        #expect(try archive.contains(z: last.z, x: last.x, y: last.y))
    }

    // MARK: corruption

    @Test func rejectsAHeaderShorterThan127Bytes() throws {
        let file = try stored(try writtenArchive()) { $0 = $0.prefix(100) }
        #expect(throws: PMTilesReadError.truncated) { try PMTilesArchive(url: file.url) }
    }

    @Test func rejectsABadMagic() throws {
        let file = try stored(try writtenArchive()) { $0[0] = 0x58 }
        #expect(throws: PMTilesReadError.notPMTiles) { try PMTilesArchive(url: file.url) }
    }

    @Test func rejectsVersionTwo() throws {
        let file = try stored(try writtenArchive()) { $0[7] = 2 }
        #expect(throws: PMTilesReadError.unsupportedVersion(2)) { try PMTilesArchive(url: file.url) }
    }

    @Test func rejectsAnUnsupportedInternalCompression() throws {
        let file = try stored(try writtenArchive()) { $0[97] = 3 }
        #expect(throws: PMTilesReadError.unsupportedCompression(3)) { try PMTilesArchive(url: file.url) }
    }

    @Test func rejectsAnUnsupportedTileCompression() throws {
        let file = try stored(try writtenArchive()) { $0[98] = 4 }
        #expect(throws: PMTilesReadError.unsupportedCompression(4)) { try PMTilesArchive(url: file.url) }
    }

    @Test func rejectsARootDirectoryPastTheEnd() throws {
        let file = try stored(try writtenArchive()) { [self] in setU64(&$0, at: 16, to: UInt64($0.count)) }
        #expect(throws: PMTilesReadError.truncated) { try PMTilesArchive(url: file.url) }
    }

    // The header's length fields: 48 is the leaf section's, 64 the tile data's. Opening reads neither section, so only
    // the header's own check can reject them.
    @Test(arguments: [48, 64]) func rejectsALeafOrTileSectionPastTheEnd(lengthField: Int) throws {
        let file = try stored(try writtenArchive()) { [self] in setU64(&$0, at: lengthField, to: UInt64($0.count)) }
        #expect(throws: PMTilesReadError.truncated) { try PMTilesArchive(url: file.url) }
    }

    @Test func rejectsASectionWhoseEndOverflows() throws {
        let file = try stored(try writtenArchive()) { [self] in
            setU64(&$0, at: 8, to: UInt64.max - 3)
            setU64(&$0, at: 16, to: 100)
        }
        #expect(throws: PMTilesReadError.truncated) { try PMTilesArchive(url: file.url) }
    }

    @Test func rejectsATileEntryPastTheTileData() throws {
        let file = try stored(try writtenArchive()) { [self] in setU64(&$0, at: 64, to: 1) }
        let archive = try PMTilesArchive(url: file.url)
        #expect(throws: PMTilesReadError.corruptDirectory("tile entry lies beyond the tile data")) {
            try archive.tile(z: 3, x: 7, y: 7)
        }
    }

    @Test func rejectsALeafPointerPastTheLeafSection() throws {
        let file = try stored(try writtenArchive(leafEntries: 2)) { [self] in setU64(&$0, at: 48, to: 1) }
        let archive = try PMTilesArchive(url: file.url)
        #expect(throws: PMTilesReadError.corruptDirectory("leaf directory lies beyond the leaf section")) {
            try archive.tile(z: 2, x: 0, y: 0)
        }
    }

    @Test func rejectsATileOver64MiB() throws {
        let id = try #require(TileID.id(z: 0, x: 0, y: 0))
        let root = PMTilesWriter.encodeDirectory([DirectoryEntry(tileID: id, offset: 0, length: 70 << 20, runLength: 1)])
        let file = try stored(PMTilesWriter.assemble(root: root, metadata: Data("{}".utf8), internalCompression: 1))
        let opened = try PMTilesArchive(url: file.url)
        #expect(throws: PMTilesReadError.sectionTooLarge) { try opened.tile(z: 0, x: 0, y: 0) }
    }

    @Test func rejectsMetadataOver8MiB() throws {
        // The file is padded so the claimed section lies inside it; only its size is under test.
        let file = try stored(try writtenArchive()) { [self] in
            $0.append(Data(count: 9 << 20))
            setU64(&$0, at: 32, to: 9 << 20)
        }
        #expect(throws: PMTilesReadError.sectionTooLarge) { try PMTilesArchive(url: file.url) }
    }

    @Test(arguments: ["[1,2]", "not json"]) func rejectsMetadataThatIsNotAJSONObject(metadata: String) throws {
        let id = try #require(TileID.id(z: 0, x: 0, y: 0))
        let root = PMTilesWriter.encodeDirectory([DirectoryEntry(tileID: id, offset: 0, length: 1, runLength: 1)])
        let file = try stored(PMTilesWriter.assemble(root: GzipMember.make(root), tileData: Data([1]),
                                                     metadata: GzipMember.make(Data(metadata.utf8))))
        #expect(throws: PMTilesReadError.corruptCompressedData("metadata is not a JSON object")) {
            try PMTilesArchive(url: file.url)
        }
    }

    @Test func aMissingFileIsUnreadable() throws {
        let directory = try TemporaryDirectory()
        #expect(throws: PMTilesReadError.unreadableFile) {
            try PMTilesArchive(url: directory.url.appending(path: "nope.pmtiles"))
        }
    }

    // MARK: Entries the spec forbids

    // The spec forbids an empty directory and a zero-length entry, and the reference readers accept both. These tests
    // pin what this reader does today, which never crashes; treating a zero-length entry as no tile would be a product
    // change.

    @Test func anEmptyRootDirectoryHoldsNoTile() throws {
        let root = GzipMember.make(PMTilesWriter.encodeDirectory([]))
        let file = try stored(PMTilesWriter.assemble(root: root, metadata: GzipMember.make(Data("{}".utf8))))
        let archive = try PMTilesArchive(url: file.url)
        #expect(try !archive.contains(z: 0, x: 0, y: 0))
        #expect(try archive.tile(z: 0, x: 0, y: 0) == nil)
    }

    @Test func aZeroLengthTileIsContainedAndEmptyWhenUncompressed() throws {
        let file = try zeroLengthTileArchive(tileCompression: 1)
        let archive = try PMTilesArchive(url: file.url)
        #expect(try archive.contains(z: 0, x: 0, y: 0))
        #expect(try archive.tile(z: 0, x: 0, y: 0) == Data())
    }

    @Test func aZeroLengthGzipTileIsContainedButCannotBeRead() throws {
        let file = try zeroLengthTileArchive(tileCompression: 2)
        let archive = try PMTilesArchive(url: file.url)
        #expect(try archive.contains(z: 0, x: 0, y: 0))
        #expect(throws: PMTilesReadError.corruptCompressedData("gzip header is truncated")) {
            try archive.tile(z: 0, x: 0, y: 0)
        }
    }

    @Test(arguments: [
        (UInt8(2), PMTilesReadError.corruptCompressedData("gzip header is truncated")),
        (UInt8(1), PMTilesReadError.corruptDirectory("truncated varint")),
    ])
    func aZeroLengthLeafPointerIsCorrupt(internalCompression: UInt8, expected: PMTilesReadError) throws {
        let id = try #require(TileID.id(z: 0, x: 0, y: 0))
        let root = PMTilesWriter.encodeDirectory([DirectoryEntry(tileID: id, offset: 0, length: 0, runLength: 0)])
        let metadata = Data("{}".utf8)
        let gzip = internalCompression == 2
        let file = try stored(PMTilesWriter.assemble(root: gzip ? GzipMember.make(root) : root,
                                                     metadata: gzip ? GzipMember.make(metadata) : metadata,
                                                     internalCompression: internalCompression))
        let archive = try PMTilesArchive(url: file.url)
        #expect(throws: expected) { try archive.contains(z: 0, x: 0, y: 0) }
    }

    // MARK: lifetime

    @Test func aRemovedFileStillReads() throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "gone.pmtiles")
        try PMTilesWriter.write(tiles: fiveTiles, to: url)
        let archive = try PMTilesArchive(url: url)
        try FileManager.default.removeItem(at: url)
        #expect(try archive.tile(z: 3, x: 4, y: 4) == Data("dddd".utf8))
    }

    @Test func aFileTruncatedAfterOpeningThrowsTruncated() throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "cut.pmtiles")
        try PMTilesWriter.write(tiles: fiveTiles, to: url)
        let archive = try PMTilesArchive(url: url)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: 127)
        try handle.close()
        #expect(throws: PMTilesReadError.truncated) { try archive.tile(z: 3, x: 7, y: 7) }
    }
}
