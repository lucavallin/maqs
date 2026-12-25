import Foundation
import Testing
@testable import MaqsCore
import MaqsTestSupport

@Suite struct MaqsErrorTests {
    @Test("a message names a pack by its raw id, a base pack with the word base")
    func packNames() {
        #expect(MaqsError.download(.notInCatalog(.region("veneto"))).errorDescription
            == "veneto is not in the current catalog. Refresh and try again.")
        #expect(MaqsError.storage(.corruptRecord(.base("triveneto"))).errorDescription
            == "The record of base triveneto is unreadable. Reinstall the pack.")
        #expect(MaqsError.storage(.invalidPackID(.region("Veneto"))).errorDescription
            == "\"Veneto\" is not a valid pack id. Use an id from the catalog.")
    }

    // MARK: Every message

    /// One row per leaf case, plus the status-less variant of each `network` case. Payloads are what the throw sites
    /// pass: a field path, a last path component, a status code, a version, a layer or a pack id.
    static let messages: [(MaqsError, String)] = [
        (.manifest(.unsupportedVersion(2)), "This data release (manifest version 2) needs a newer app. Update the app."),
        (.manifest(.invalid("regions.[0].bbox: wrong type")),
         "The map data index could not be read (regions.[0].bbox: wrong type). Try again later."),
        (.manifest(.insecureURL("regions.[0].layers.trails.[0].url")),
         "The map data index points at a non-HTTPS address at regions.[0].layers.trails.[0].url and was rejected. Try again later."),
        (.manifest(.foreignHost("regions.[0].layers.trails.[0].url")),
         "The map data index points outside its own host at regions.[0].layers.trails.[0].url and was rejected. Try again later."),
        (.manifest(.network(statusCode: 500)),
         "The map data index could not be fetched (HTTP 500). Check the connection and try again."),
        (.manifest(.network(statusCode: nil)), "The map data index could not be fetched. Check the connection and try again."),
        (.manifest(.rateLimited), "Too many requests to the data host. Try again in a few minutes."),
        (.download(.checksumMismatch(file: "test-trails.v1.sqlite")),
         "test-trails.v1.sqlite did not match its checksum and was discarded. Try the download again."),
        (.download(.sizeMismatch(file: "test-trails.v1.sqlite")),
         "test-trails.v1.sqlite had an unexpected size and was discarded. Try the download again."),
        (.download(.network(statusCode: 404)), "The download failed (HTTP 404). Check the connection and try again."),
        (.download(.network(statusCode: nil)), "The download failed. Check the connection and try again."),
        (.download(.cancelled), "The download was cancelled. Start it again to continue."),
        (.download(.layerUnreadable(.terrainHD)), "The terrain-hd layer needs a newer app. Update the app."),
        (.download(.notInCatalog(.base("triveneto"))), "base triveneto is not in the current catalog. Refresh and try again."),
        (.download(.noCatalog), "Load the catalog before installing."),
        (.storage(.cannotCreateDirectory("Maqs")),
         "Could not create the map storage folder (Maqs). Free disk space or check permissions."),
        (.storage(.writeFailed("pack.json")), "Could not write pack.json. Free disk space and try again."),
        (.storage(.corruptRecord(.region("veneto"))), "The record of veneto is unreadable. Reinstall the pack."),
        (.storage(.fileNotFound("triveneto.v1.pmtiles")),
         "triveneto.v1.pmtiles was not found or is not a file. Check that the app bundles it."),
        (.storage(.invalidPackID(.base("Triveneto"))), "\"base Triveneto\" is not a valid pack id. Use an id from the catalog."),
        (.sources(.unsupportedVersion(2)), "The online sources file (version 2) needs a newer app. Update the app."),
        (.sources(.invalid("basemap: must not be empty")),
         "The online sources file could not be read (basemap: must not be empty). The last good copy stays in use; try again later."),
        (.sources(.network(statusCode: 500)),
         "The online sources file could not be fetched (HTTP 500). The last good copy stays in use; check the connection and try again."),
        (.sources(.network(statusCode: nil)),
         "The online sources file could not be fetched. The last good copy stays in use; check the connection and try again."),
        (.invalidConfiguration("userAgent: must not be blank"),
         "The package configuration was rejected (userAgent: must not be blank). Set an app-identifying User-Agent such as \"MyApp/1.2 (iOS)\"."),
    ]

    @Test("every message says what went wrong, then what to do, and names no URL", arguments: messages)
    func message(_ error: MaqsError, _ expected: String) {
        #expect(error.errorDescription == expected)
        #expect(error.errorDescription?.contains("://") == false)
    }

    @Test("the text of an error a log shows publicly names no file and no pack", arguments: messages.map(\.0))
    func caseDescriptionNamesNoRegion(_ error: MaqsError) {
        let text = error.caseDescription.lowercased()
        for name in ["veneto", "test-trails", "pack.json"] { #expect(!text.contains(name)) }
    }

    @Test("the text of an error a log shows publicly keeps the case, the status and the layer", arguments: [
        (MaqsError.download(.checksumMismatch(file: "test-trails.v1.sqlite")), ["download", "checksumMismatch"]),
        (.download(.network(statusCode: 404)), ["download", "network", "404"]),
        (.download(.layerUnreadable(.trails)), ["download", "layerUnreadable", "trails"]),
        (.storage(.corruptRecord(.region("veneto"))), ["storage", "corruptRecord"]),
    ])
    func caseDescriptionKeepsTheCause(_ error: MaqsError, _ parts: [String]) {
        for part in parts { #expect(error.caseDescription.contains(part)) }
    }

    /// Every leaf case of `MaqsError`, as the oracle below names it.
    enum Leaf: CaseIterable {
        case manifestUnsupportedVersion, manifestInvalid, manifestInsecureURL, manifestForeignHost, manifestNetwork,
             manifestRateLimited
        case downloadChecksumMismatch, downloadSizeMismatch, downloadNetwork, downloadCancelled, downloadLayerUnreadable,
             downloadNotInCatalog, downloadNoCatalog
        case storageCannotCreateDirectory, storageWriteFailed, storageCorruptRecord, storageFileNotFound,
             storageInvalidPackID
        case sourcesUnsupportedVersion, sourcesInvalid, sourcesNetwork
        case invalidConfiguration
    }

    /// The oracle: switches over every case with no `default`, so a case added to `MaqsError` or one of its nested
    /// enums does not compile here until it is mapped to a new `Leaf`, which then needs a row in `messages`.
    static func leaf(of error: MaqsError) -> Leaf {
        switch error {
        case .manifest(let error):
            switch error {
            case .unsupportedVersion: .manifestUnsupportedVersion
            case .invalid: .manifestInvalid
            case .insecureURL: .manifestInsecureURL
            case .foreignHost: .manifestForeignHost
            case .network: .manifestNetwork
            case .rateLimited: .manifestRateLimited
            }
        case .download(let error):
            switch error {
            case .checksumMismatch: .downloadChecksumMismatch
            case .sizeMismatch: .downloadSizeMismatch
            case .network: .downloadNetwork
            case .cancelled: .downloadCancelled
            case .layerUnreadable: .downloadLayerUnreadable
            case .notInCatalog: .downloadNotInCatalog
            case .noCatalog: .downloadNoCatalog
            }
        case .storage(let error):
            switch error {
            case .cannotCreateDirectory: .storageCannotCreateDirectory
            case .writeFailed: .storageWriteFailed
            case .corruptRecord: .storageCorruptRecord
            case .fileNotFound: .storageFileNotFound
            case .invalidPackID: .storageInvalidPackID
            }
        case .sources(let error):
            switch error {
            case .unsupportedVersion: .sourcesUnsupportedVersion
            case .invalid: .sourcesInvalid
            case .network: .sourcesNetwork
            }
        case .invalidConfiguration: .invalidConfiguration
        }
    }

    @Test("the message table covers every leaf case")
    func everyCase() {
        #expect(Set(Self.messages.map { Self.leaf(of: $0.0) }) == Set(Leaf.allCases))
    }

    // MARK: Throw sites

    @Test("a storage error names a file or folder, never a path")
    func storageErrorsNameNoPath() async throws {
        let tmp = try TemporaryDirectory()
        // Folders above the store, as in an app's container, that no message may show.
        let container = tmp.url.appending(path: "Library/Application Support", directoryHint: .isDirectory)
        let store = try PackStore(root: container.appending(path: "Maqs", directoryHint: .isDirectory))
        let blocker = container.appending(path: "blocker")
        try Data().write(to: blocker)
        let id = PackID.region("test")
        let destination = store.layout.fileURL(id, layer: .places, sha256: String(repeating: "a", count: 64),
                                               fileName: "test-places.v1.sqlite")
        let download = store.layout.downloadURL(fileName: "test-trails.v1.sqlite")
        try Data("x".utf8).write(to: download)
        // Directories where a file must be written.
        let moveBlocked = store.layout.fileURL(id, layer: .trails, sha256: String(repeating: "b", count: 64),
                                               fileName: "test-trails.v1.sqlite")
        let unwritable = PackRecord(id: .region("blocked"), release: "data-ci", files: [:])
        for url in [moveBlocked, store.layout.recordURL(unwritable.id), store.layout.manifest.dataURL] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        try Data("{".utf8).write(to: store.layout.recordURL(id))

        let failures: [(StorageError, () throws -> Void)] = [
            (.cannotCreateDirectory("Maqs"), { _ = try PackStore(root: blocker.appending(path: "Maqs")) }),
            (.writeFailed("test-places.v1.sqlite"), {
                try store.moveIntoPlace(from: store.layout.downloadURL(fileName: "missing"), to: destination)
            }),
            (.writeFailed("test-trails.v1.sqlite"), { try store.moveIntoPlace(from: download, to: moveBlocked) }),
            (.writeFailed("pack.json"), { try store.write(unwritable) }),
            (.writeFailed("manifest.json"), {
                try store.layout.manifest.write(data: Data("{}".utf8), meta: .init(etag: nil, fetchedAt: .distantPast))
            }),
            (.corruptRecord(id), { _ = try store.record(for: id) }),
        ]
        for (expected, body) in failures {
            let error = #expect(throws: StorageError.self) { try body() }
            #expect(error == expected)
            #expect(error?.errorDescription?.contains("/") == false)
        }

        var configuration = MaqsConfiguration(layers: [.basemap], userAgent: "Test/1")
        configuration.storageDirectory = store.layout.root
        configuration.onlineTiles = false
        let maqs = try await Maqs(configuration: configuration)
        let missing = container.appending(path: "Bundle/triveneto.v1.pmtiles")
        let error = await #expect(throws: MaqsError.self) { try await maqs.registerBundledBasePack(id: "triveneto", basemap: missing) }
        #expect(error == .storage(.fileNotFound("triveneto.v1.pmtiles")))
        #expect(error?.errorDescription?.contains("/") == false)
    }
}
