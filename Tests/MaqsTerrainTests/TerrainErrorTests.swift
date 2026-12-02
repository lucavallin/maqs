import Foundation
import MaqsTerrain
import Testing

/// Every public error's message says what went wrong, then what the user can do, and shows no file path.
@Suite struct TerrainErrorTests {
    /// One error, the advice its message ends with, and the case's name for the test report.
    struct Example: Sendable, CustomTestStringConvertible {
        let error: any LocalizedError
        let advice: String
        let testDescription: String

        init(_ error: TerrainError) {
            self.init(error, advice: TerrainErrorTests.advice(for: error), type: "TerrainError")
        }

        init(_ error: PMTilesError) {
            self.init(error, advice: TerrainErrorTests.advice(for: error), type: "PMTilesError")
        }

        private init(_ error: any LocalizedError, advice: String, type: String) {
            self.error = error
            self.advice = advice
            // The case without its payload, which for notTerrain is a path.
            testDescription = "\(type).\(String(describing: error).prefix { $0 != "(" })"
        }
    }

    /// Where an installed archive lives on a device: inside the app's container, which no message may show.
    private static let installedArchive = URL(
        filePath: "/private/var/mobile/Containers/Data/Application/0A1B2C3D/Library/Application Support/maqs/veneto-terrain.v1.pmtiles")

    /// One example of every case. The text payloads hold no slash, so a slash in a message comes from the message
    /// itself. notTerrain carries a full path because its public payload is the archive's URL; a message that showed
    /// it would fail the path check below.
    static let examples: [Example] = [
        Example(TerrainError.invalidConfiguration("an online source needs an app User-Agent")),
        Example(TerrainError.notTerrain(installedArchive)),
        Example(TerrainError.undecodableTile),
        Example(TerrainError.invalidArea),
        Example(TerrainError.invalidInput("a grid has 1 to 1024 columns and rows, not 0 by 4")),
        Example(PMTilesError.notPMTiles),
        Example(PMTilesError.unsupportedVersion(4)),
        Example(PMTilesError.unsupportedCompression(3)),
        Example(PMTilesError.truncated),
        Example(PMTilesError.corruptDirectory("entry count above the cap")),
        Example(PMTilesError.corruptCompressedData("CRC mismatch")),
        Example(PMTilesError.sectionTooLarge),
        Example(PMTilesError.nestedLeafDirectory),
        Example(PMTilesError.unreadableFile),
    ]

    /// The advice a case's message ends with. Neither enum is `CaseIterable` and these switches have no default, so a
    /// new case does not compile until it has advice here; give it an example in `examples` at the same time.
    static func advice(for error: TerrainError) -> String {
        switch error {
        case .invalidConfiguration: "Check the configuration passed to the app's terrain setup."
        case .notTerrain, .undecodableTile: "Remove the region and install it again."
        case .invalidArea:
            "Choose an area inside the world, at most two degrees on a side, with its south-west corner south and west of its north-east corner."
        case .invalidInput: "Adjust the input and try again."
        }
    }

    static func advice(for error: PMTilesError) -> String {
        switch error {
        case .unsupportedVersion, .unsupportedCompression: "Update the app."
        case .unreadableFile: "Check that the region is still installed, or install it again."
        case .notPMTiles, .truncated, .corruptDirectory, .corruptCompressedData, .sectionTooLarge, .nestedLeafDirectory:
            "Remove the region and install it again."
        }
    }

    @Test(arguments: examples)
    func eachMessageSaysWhatWentWrongThenWhatToDo(_ example: Example) throws {
        let message = try #require(example.error.errorDescription)
        #expect(message.hasSuffix(". " + example.advice), "the advice is a sentence of its own, last")
        #expect(message.count > example.advice.count + 2, "a sentence before the advice says what went wrong")
    }

    @Test(arguments: examples)
    func noMessageShowsAFilePath(_ example: Example) throws {
        let message = try #require(example.error.errorDescription)
        #expect(!message.contains("/"))
        #expect(!message.contains("file:"))
    }
}
