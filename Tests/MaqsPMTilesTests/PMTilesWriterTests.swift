import Foundation
import MaqsTestSupport
import Testing

/// The test-support writer: a wrong tile must fail its own test, not trap and end the run.
@Suite struct PMTilesWriterTests {
    @Test func aTileOutsideItsZoomThrows() throws {
        let directory = try TemporaryDirectory()
        let url = directory.url.appending(path: "invalid.pmtiles")
        #expect(throws: PMTilesWriter.InvalidTile(z: 1, x: 2, y: 0)) {
            try PMTilesWriter.write(tiles: [(z: 1, x: 2, y: 0, data: Data([1]))], to: url)
        }
    }
}
