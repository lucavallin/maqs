import MaqsData
import Testing

@Suite struct QueryErrorTests {
    /// One row per case, with the payloads the throw sites pass: a file's last path component, a layer, a version, a
    /// table or column name, a region id, a detail written by the module, a way id.
    static let messages: [(QueryError, String)] = [
        (.cannotOpen(file: "veneto-trails.v1.sqlite"),
         "veneto-trails.v1.sqlite could not be opened. Check that the region is installed, and install it again if it is."),
        (.wrongLayer(file: "veneto-places.v1.sqlite", expected: "trails", found: "places"),
         "veneto-places.v1.sqlite holds places data, not trails. Pass each reader only the files of its own layer."),
        (.unsupportedSchemaVersion(file: "veneto-trails.v1.sqlite", version: 2),
         "veneto-trails.v1.sqlite uses data format version 2, which this app cannot read. Update the app, or install the region again."),
        (.incompatibleFile(file: "veneto-trails.v1.sqlite", missing: "trails.ref_rei"),
         "veneto-trails.v1.sqlite lacks trails.ref_rei, which this app reads. Install the region again from the current data release."),
        (.duplicateRegion("veneto"), "Two files hold the region veneto. Pass each region's file once."),
        (.corruptData(file: "veneto-curvature.v1.sqlite", detail: "segment 7 has no valid length"),
         "veneto-curvature.v1.sqlite is damaged (segment 7 has no valid length). Remove the region and install it again."),
        (.unreadable(file: "veneto-places.v1.sqlite"),
         "veneto-places.v1.sqlite could not be read. Try again in a moment. The device may be locked, which blocks protected files until it is unlocked, or the region may have just been updated or removed. If it keeps failing, install the region again."),
        (.invalidInput("limit must be within 1...500"),
         "The query was rejected (limit must be within 1...500). Adjust the input and try again."),
        (.unknownSegment(123_456_789),
         "Road segment 123456789 is in none of the installed regions. Look up the road again near the current position."),
        (.cancelled, "The query was stopped before it finished. Start it again to get an answer."),
    ]

    @Test("every message says what went wrong, then what to do", arguments: messages)
    func message(_ error: QueryError, _ expected: String) {
        #expect(error.errorDescription == expected)
    }

    /// Every case of `QueryError`, as the oracle below names it.
    enum Case: CaseIterable {
        case cannotOpen, wrongLayer, unsupportedSchemaVersion, incompatibleFile, duplicateRegion, corruptData,
             unreadable, invalidInput, unknownSegment, cancelled
    }

    /// The oracle: it switches over every case with no `default`, so a case added to `QueryError` does not compile here
    /// until it is mapped to a new `Case`, which then needs a row in `messages`.
    static func `case`(of error: QueryError) -> Case {
        switch error {
        case .cannotOpen: .cannotOpen
        case .wrongLayer: .wrongLayer
        case .unsupportedSchemaVersion: .unsupportedSchemaVersion
        case .incompatibleFile: .incompatibleFile
        case .duplicateRegion: .duplicateRegion
        case .corruptData: .corruptData
        case .unreadable: .unreadable
        case .invalidInput: .invalidInput
        case .unknownSegment: .unknownSegment
        case .cancelled: .cancelled
        }
    }

    @Test("the message table covers every case")
    func everyCase() {
        #expect(Set(Self.messages.map { Self.case(of: $0.0) }) == Set(Case.allCases))
    }
}
