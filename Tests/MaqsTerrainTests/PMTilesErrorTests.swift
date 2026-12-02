import MaqsPMTiles
import Testing
@testable import MaqsTerrain

@Suite struct PMTilesErrorTests {
    static let pairs: [(PMTilesReadError, PMTilesError)] = [
        (.notPMTiles, .notPMTiles),
        (.unsupportedVersion(4), .unsupportedVersion(4)),
        (.unsupportedCompression(3), .unsupportedCompression(3)),
        (.truncated, .truncated),
        (.corruptDirectory("count"), .corruptDirectory("count")),
        (.corruptCompressedData("crc"), .corruptCompressedData("crc")),
        (.sectionTooLarge, .sectionTooLarge),
        (.nestedLeafDirectory, .nestedLeafDirectory),
        (.unreadableFile, .unreadableFile),
    ]

    @Test(arguments: pairs)
    func eachReadErrorMapsToThePublicCaseOfTheSameName(readError: PMTilesReadError, expected: PMTilesError) {
        #expect(PMTilesError(readError) == expected)
    }
}
