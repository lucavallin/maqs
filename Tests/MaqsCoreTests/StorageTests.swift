import Foundation
import Testing
@testable import MaqsCore
import MaqsTestSupport

@Suite struct StorageTests {
    func file(_ name: String, sha: Character = "a") -> RecordFile {
        RecordFile(fileName: name, role: nil, schemaVersion: 1, sha256: String(repeating: sha, count: 64), bytes: 3, dataDate: Date(timeIntervalSince1970: 0))
    }

    @Test("creating the store makes the root, packs and downloads directories and excludes the root from backup")
    func creates() throws {
        let tmp = try TemporaryDirectory()
        let store = try PackStore(root: tmp.url.appending(path: "Maqs"))
        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: store.layout.packsDirectory.path(percentEncoded: false), isDirectory: &isDirectory) && isDirectory.boolValue)
        #expect(FileManager.default.fileExists(atPath: store.layout.downloadsDirectory.path(percentEncoded: false)))
        let values = try store.layout.root.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)
    }

    @Test("an unwritable root is a typed error")
    func unwritable() throws {
        let tmp = try TemporaryDirectory()
        let blocker = tmp.url.appending(path: "blocker")
        try Data().write(to: blocker)   // a file where a directory must go
        #expect(throws: StorageError.cannotCreateDirectory("Maqs")) { try PackStore(root: blocker.appending(path: "Maqs")) }
    }

    @Test("a written record reads back and records() lists it")
    func recordRoundTrip() throws {
        let tmp = try TemporaryDirectory()
        let store = try PackStore(root: tmp.url)
        let record = PackRecord(id: .region("test"), release: "data-ci", files: [.trails: [file("test-trails.v1.sqlite")]])
        try store.write(record)
        #expect(try store.record(for: .region("test")) == record)
        #expect(store.records() == [.region("test"): record])
    }

    @Test("a missing record is nil and a corrupt one is a typed error")
    func corrupt() throws {
        let tmp = try TemporaryDirectory()
        let store = try PackStore(root: tmp.url)
        #expect(try store.record(for: .region("ghost")) == nil)
        try FileManager.default.createDirectory(at: store.layout.packDirectory(.region("bad")), withIntermediateDirectories: true)
        try Data("{".utf8).write(to: store.layout.recordURL(.region("bad")))
        #expect(throws: StorageError.corruptRecord(.region("bad"))) { try store.record(for: .region("bad")) }
        #expect(store.records().isEmpty)   // skipped, not thrown, when listing
    }

    @Test("removePack refuses an invalid id and deletes nothing outside the packs folder")
    func removeInvalid() throws {
        let tmp = try TemporaryDirectory()
        let store = try PackStore(root: tmp.url.appending(path: "root"))
        try FileManager.default.createDirectory(at: store.layout.packDirectory(.base("triveneto")), withIntermediateDirectories: true)
        let victim = tmp.url.appending(path: "victim")
        try FileManager.default.createDirectory(at: victim, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: victim.appending(path: "pack.json"))
        let id = PackID.base("triveneto/../../../victim")
        #expect(throws: StorageError.invalidPackID(id)) { try store.removePack(id) }
        #expect(FileManager.default.fileExists(atPath: victim.appending(path: "pack.json").path(percentEncoded: false)))
    }

    @Test("removing a pack deletes its directory")
    func remove() throws {
        let tmp = try TemporaryDirectory()
        let store = try PackStore(root: tmp.url)
        let record = PackRecord(id: .base("triveneto"), release: "data-ci", files: [:])
        try store.write(record)
        try store.removePack(.base("triveneto"))
        #expect(!FileManager.default.fileExists(atPath: store.layout.packDirectory(.base("triveneto")).path(percentEncoded: false)))
        #expect(try store.record(for: .base("triveneto")) == nil)
    }

    func place(_ store: PackStore, _ id: PackID, layer: Layer = .trails, name: String, sha: Character = "a", contents: String = "x") throws -> URL {
        let url = store.layout.fileURL(id, layer: layer, sha256: String(repeating: sha, count: 64), fileName: name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url)
        return url
    }

    @Test("the sweep removes files the record does not name and stray temp records, nothing else")
    func sweep() throws {
        let tmp = try TemporaryDirectory()
        let store = try PackStore(root: tmp.url)
        let id = PackID.region("test")
        try store.write(PackRecord(id: id, release: "data-ci", files: [.trails: [file("keep.v1.sqlite")]]))
        let keep = try place(store, id, name: "keep.v1.sqlite")
        let orphan = try place(store, id, name: "orphan.sqlite")
        let oldVersion = try place(store, id, name: "keep.v1.sqlite", sha: "c")
        let strayTemp = URL(filePath: store.layout.recordURL(id).path(percentEncoded: false) + ".tmp")
        try Data("{".utf8).write(to: strayTemp)
        let download = store.layout.downloadURL(fileName: "partial.bin")
        try Data("p".utf8).write(to: download)
        store.sweep()
        let fm = FileManager.default
        #expect(fm.fileExists(atPath: keep.path(percentEncoded: false)))
        #expect(!fm.fileExists(atPath: orphan.path(percentEncoded: false)))
        #expect(!fm.fileExists(atPath: oldVersion.path(percentEncoded: false)))
        #expect(!fm.fileExists(atPath: oldVersion.deletingLastPathComponent().path(percentEncoded: false)))   // emptied directory goes
        #expect(!fm.fileExists(atPath: strayTemp.path(percentEncoded: false)))
        #expect(fm.fileExists(atPath: store.layout.recordURL(id).path(percentEncoded: false)))   // pack.json survives
        #expect(fm.fileExists(atPath: download.path(percentEncoded: false)))   // downloads are kept for resume
    }

    @Test("a pack directory without pack.json is deleted")
    func sweepRemovesUnrecordedPack() throws {
        let tmp = try TemporaryDirectory()
        let store = try PackStore(root: tmp.url)
        let leftover = try place(store, .region("half"), name: "a.sqlite")
        store.sweep()
        #expect(!FileManager.default.fileExists(atPath: store.layout.packDirectory(.region("half")).path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: leftover.path(percentEncoded: false)))
    }

    @Test("a pack directory with an unreadable pack.json is kept")
    func sweepKeepsUnreadablePack() throws {
        let tmp = try TemporaryDirectory()
        let store = try PackStore(root: tmp.url)
        let id = PackID.region("locked")
        let installed = try place(store, id, name: "a.sqlite")
        try Data("{".utf8).write(to: store.layout.recordURL(id))
        store.sweep()
        #expect(FileManager.default.fileExists(atPath: installed.path(percentEncoded: false)))
    }

    @Test("a pack directory whose pack.json is in a format version this package does not read is kept whole")
    func sweepKeepsUnknownFormat() throws {
        let tmp = try TemporaryDirectory()
        let store = try PackStore(root: tmp.url)
        let id = PackID.region("newer")
        let installed = try place(store, id, name: "a.sqlite")
        // Readable in every field but its version: a newer package wrote it, so the files it names are unknown here.
        try Data(#"{"files":{},"format_version":2,"id":{"region":{"_0":"newer"}},"release":"data-ci"}"#.utf8)
            .write(to: store.layout.recordURL(id))
        store.sweep()
        #expect(FileManager.default.fileExists(atPath: installed.path(percentEncoded: false)))
    }

    @Test("sweeping one pack leaves the others alone")
    func sweepOnePack() throws {
        let tmp = try TemporaryDirectory()
        let store = try PackStore(root: tmp.url)
        let one = PackID.region("one"), two = PackID.region("two")
        for id in [one, two] { try store.write(PackRecord(id: id, release: "data-ci", files: [:])) }
        let orphanOne = try place(store, one, name: "o.sqlite")
        let orphanTwo = try place(store, two, name: "o.sqlite")
        store.sweep(one)
        #expect(!FileManager.default.fileExists(atPath: orphanOne.path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: orphanTwo.path(percentEncoded: false)))
    }

    @Test("a record naming another pack is corrupt")
    func recordIdentity() throws {
        let tmp = try TemporaryDirectory()
        let store = try PackStore(root: tmp.url)
        try store.write(PackRecord(id: .region("a"), release: "data-ci", files: [:]))
        try FileManager.default.createDirectory(at: store.layout.packDirectory(.region("b")), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: store.layout.recordURL(.region("a")), to: store.layout.recordURL(.region("b")))
        #expect(throws: StorageError.corruptRecord(.region("b"))) { try store.record(for: .region("b")) }
    }

    /// File names and digests a restored or altered `pack.json` might hold that the manifest would refuse: traversals
    /// and separators first, then a name without a schema version, then digests that are not 64 lowercase hex digits.
    static let hostileFiles: [(String, String)] = [
        ("..", String(repeating: "a", count: 64)), ("../x", String(repeating: "a", count: 64)),
        ("a/b", String(repeating: "a", count: 64)), (".", String(repeating: "a", count: 64)),
        ("", String(repeating: "a", count: 64)), ("keep.sqlite", String(repeating: "a", count: 64)),
        ("t.v1.sqlite", String(repeating: "z", count: 64)), ("t.v1.sqlite", String(repeating: "A", count: 64)),
        ("t.v1.sqlite", String(repeating: "a", count: 63)), ("t.v1.sqlite", "../" + String(repeating: "a", count: 61)),
    ]

    @Test("a record naming a file or digest the manifest would refuse is corrupt", arguments: hostileFiles)
    func hostileRecord(fileName: String, sha256: String) throws {
        let tmp = try TemporaryDirectory()
        let store = try PackStore(root: tmp.url)
        let id = PackID.region("test")
        let bad = RecordFile(fileName: fileName, role: nil, schemaVersion: 1, sha256: sha256, bytes: 3,
                             dataDate: Date(timeIntervalSince1970: 0))
        try store.write(PackRecord(id: id, release: "data-ci", files: [.trails: [file("t.v1.sqlite"), bad]]))
        #expect(throws: StorageError.corruptRecord(id)) { try store.record(for: id) }
        #expect(store.records().isEmpty)
    }

    /// The shape written today, format version 1 (ADR 0029). Every older shape keeps its golden in `PackRecordTests`.
    @Test("pack.json has a pinned shape")
    func goldenRecord() throws {
        let record = PackRecord(id: .region("test"), release: "data-ci", files: [.terrainHD: [file("t.v1.pmtiles")]])
        let json = try #require(String(data: PackStore.makeEncoder().encode(record), encoding: .utf8))
        #expect(json == #"{"files":{"terrain-hd":[{"bytes":3,"dataDate":"1970-01-01T00:00:00Z","fileName":"t.v1.pmtiles","schemaVersion":1,"sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}]},"format_version":1,"id":{"id":"test","kind":"region"},"release":"data-ci"}"#)
        #expect(try PackStore.makeDecoder().decode(PackRecord.self, from: Data(json.utf8)) == record)
    }

    @Test("a root under a path with spaces works end to end")
    func spacesInPath() throws {
        let tmp = try TemporaryDirectory()
        let store = try PackStore(root: tmp.url.appending(path: "Application Support/Maqs", directoryHint: .isDirectory))
        let id = PackID.region("test")
        let record = PackRecord(id: id, release: "data-ci", files: [.trails: [file("keep.v1.sqlite")]])
        try store.write(record)
        #expect(try store.record(for: id) == record)
        #expect(store.records() == [id: record])
        let keep = try place(store, id, name: "keep.v1.sqlite")
        let orphan = try place(store, id, name: "orphan.sqlite")
        store.sweep()
        #expect(FileManager.default.fileExists(atPath: keep.path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: orphan.path(percentEncoded: false)))
        try store.removePack(id)
        #expect(try store.record(for: id) == nil)
        #expect(!FileManager.default.fileExists(atPath: store.layout.packDirectory(id).path(percentEncoded: false)))
    }

    @Test("moveIntoPlace replaces an existing file atomically")
    func moveIntoPlace() throws {
        let tmp = try TemporaryDirectory()
        let store = try PackStore(root: tmp.url)
        let destination = store.layout.fileURL(.region("test"), layer: .places, sha256: String(repeating: "a", count: 64), fileName: "p.sqlite")
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("old".utf8).write(to: destination)
        let source = store.layout.downloadURL(fileName: "p.sqlite")
        try Data("new".utf8).write(to: source)
        try store.moveIntoPlace(from: source, to: destination)
        #expect(try String(contentsOf: destination, encoding: .utf8) == "new")
        #expect(!FileManager.default.fileExists(atPath: source.path(percentEncoded: false)))
    }

    // On the iOS Simulator the protection class read back from a file is not the one the code set (observed on the
    // simulator leg, 2026-10-27), so both tests, which read it back, run on macOS only. The macOS CI runner refuses a
    // class on a directory with EINVAL (macos-26-arm64, 2026-10-28), so they run where the probe finds one kept.
    #if os(macOS)
    /// Whether a temporary directory keeps the protection class set on it, which both tests need to start from.
    static var volumeKeepsProtectionClasses: Bool {
        guard let tmp = try? TemporaryDirectory() else { return false }
        do {
            try setProtection(.complete, at: tmp.url)
            return try protection(of: tmp.url) == .complete
        } catch {
            return false
        }
    }

    @Test("an installed file is readable after first unlock",
          .enabled(if: volumeKeepsProtectionClasses, "the volume does not keep a directory's protection class"))
    func installedFileProtection() throws {
        let tmp = try TemporaryDirectory()
        let store = try PackStore(root: tmp.url)
        // A new file takes its directory's class, as in an app whose default is Complete.
        for directory in [store.layout.root, store.layout.packsDirectory, store.layout.downloadsDirectory] {
            try Self.setProtection(.complete, at: directory)
        }
        let destination = store.layout.fileURL(.region("test"), layer: .places, sha256: String(repeating: "a", count: 64), fileName: "p.sqlite")
        let source = store.layout.downloadURL(fileName: "p.sqlite")
        try Data("new".utf8).write(to: source)
        try Self.setProtection(.complete, at: source)
        try store.moveIntoPlace(from: source, to: destination)
        #expect(try Self.protection(of: destination) == .completeUntilFirstUserAuthentication)
    }

    @Test("pack.json is readable after first unlock",
          .enabled(if: volumeKeepsProtectionClasses, "the volume does not keep a directory's protection class"))
    func recordProtection() throws {
        let tmp = try TemporaryDirectory()
        let store = try PackStore(root: tmp.url)
        let id = PackID.region("test")
        try FileManager.default.createDirectory(at: store.layout.packDirectory(id), withIntermediateDirectories: true)
        try Self.setProtection(.complete, at: store.layout.packDirectory(id))
        try store.write(PackRecord(id: id, release: "data-ci", files: [:]))
        #expect(try Self.protection(of: store.layout.recordURL(id)) == .completeUntilFirstUserAuthentication)
    }

    @Test("a cached document and its metadata are readable after first unlock, once written and once touched",
          .enabled(if: volumeKeepsProtectionClasses, "the volume does not keep a directory's protection class"))
    func cachedDocumentProtection() throws {
        let tmp = try TemporaryDirectory()
        let layout = StorageLayout(root: tmp.url)
        try Self.setProtection(.complete, at: layout.root)
        let document = layout.manifest
        try document.write(data: Data("{}".utf8), meta: .init(etag: "\"e\"", fetchedAt: Date(timeIntervalSince1970: 100)))
        #expect(try Self.protection(of: document.dataURL) == .completeUntilFirstUserAuthentication)
        #expect(try Self.protection(of: document.metaURL) == .completeUntilFirstUserAuthentication)
        // An atomic write makes a new file, which takes the folder's class unless the write names one.
        try document.touch(fetchedAt: Date(timeIntervalSince1970: 200))
        #expect(try Self.protection(of: document.metaURL) == .completeUntilFirstUserAuthentication)
    }

    @Test("resume data is readable after first unlock",
          .enabled(if: volumeKeepsProtectionClasses, "the volume does not keep a directory's protection class"))
    func resumeDataProtection() throws {
        let tmp = try TemporaryDirectory()
        let layout = StorageLayout(root: tmp.url)
        try FileManager.default.createDirectory(at: layout.downloadsDirectory, withIntermediateDirectories: true)
        try Self.setProtection(.complete, at: layout.downloadsDirectory)
        let session = DownloadSession(configuration: .ephemeral, userAgent: "T Maqs/0", layout: layout)
        let other = URLSession(configuration: .ephemeral)
        let orphan = other.downloadTask(with: URL(string: "https://github.com/dl/lost.bin")!)
        orphan.taskDescription = "lost.bin"
        let error = NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled,
                            userInfo: [NSURLSessionDownloadTaskResumeData: Data("resume".utf8)])
        session.urlSession(other, task: orphan, didCompleteWithError: error)
        #expect(try Self.protection(of: layout.resumeDataURL(fileName: "lost.bin", network: .any)) == .completeUntilFirstUserAuthentication)
        orphan.cancel()
    }

    @Test("a finished download is readable after first unlock",
          .enabled(if: volumeKeepsProtectionClasses, "the volume does not keep a directory's protection class"))
    func finishedDownloadProtection() throws {
        let tmp = try TemporaryDirectory()
        let layout = StorageLayout(root: tmp.url)
        try FileManager.default.createDirectory(at: layout.downloadsDirectory, withIntermediateDirectories: true)
        try Self.setProtection(.complete, at: layout.downloadsDirectory)
        // URLSession's temporary file in Complete: a move keeps a file's own class. The file is made in a Complete
        // folder, not raised to Complete afterwards: for some milliseconds after a file made in the default class is
        // raised, the system refuses the next change with EBUSY (macOS 27, 2026-12-25), here the one under test.
        let incoming = tmp.url.appending(path: "incoming", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: incoming, withIntermediateDirectories: true)
        try Self.setProtection(.complete, at: incoming)
        let location = incoming.appending(path: "download.tmp")
        try Data("bytes".utf8).write(to: location)
        try #require(try Self.protection(of: location) == .complete)
        let destination = layout.downloadURL(fileName: "k.bin")
        try DownloadSession.moveFinishedDownload(from: location, to: destination)
        #expect(try String(contentsOf: destination, encoding: .utf8) == "bytes")
        #expect(try Self.protection(of: destination) == .completeUntilFirstUserAuthentication)
    }

    @Test("the store sets the root, packs and downloads folders readable after first unlock",
          .enabled(if: volumeKeepsProtectionClasses, "the volume does not keep a directory's protection class"))
    func folderProtection() throws {
        let tmp = try TemporaryDirectory()
        let layout = StorageLayout(root: tmp.url.appending(path: "Maqs", directoryHint: .isDirectory))
        let folders = [layout.root, layout.packsDirectory, layout.downloadsDirectory]
        for folder in folders {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Self.setProtection(.complete, at: folder)
        }
        _ = try PackStore(root: layout.root)
        for folder in folders {
            #expect(try Self.protection(of: folder) == .completeUntilFirstUserAuthentication, "\(folder.lastPathComponent)")
        }
    }

    @Test("a folder that refuses a protection class does not stop the store")
    func refusedFolderProtection() throws {
        let tmp = try TemporaryDirectory()
        let layout = StorageLayout(root: tmp.url)
        let folders = [layout.packsDirectory, layout.downloadsDirectory]
        // An immutable folder refuses a class (EBADF, macOS 27), as CI's macOS runner refuses one on any folder.
        for folder in folders {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: folder.path(percentEncoded: false))
        }
        defer {
            for folder in folders {
                try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: folder.path(percentEncoded: false))
            }
        }
        let store = try PackStore(root: layout.root)
        #expect(store.layout.root == layout.root)
    }
    #endif

    private static func setProtection(_ type: FileProtectionType, at url: URL) throws {
        try FileManager.default.setAttributes([.protectionKey: type], ofItemAtPath: url.path(percentEncoded: false))
    }

    private static func protection(of url: URL) throws -> FileProtectionType? {
        try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))[.protectionKey] as? FileProtectionType
    }

    @Test("moveIntoPlace creates a missing destination directory")
    func moveCreatesDirectory() throws {
        let tmp = try TemporaryDirectory()
        let store = try PackStore(root: tmp.url)
        let destination = store.layout.fileURL(.region("new"), layer: .places, sha256: String(repeating: "a", count: 64), fileName: "p.sqlite")
        let source = store.layout.downloadURL(fileName: "p.sqlite")
        try Data("new".utf8).write(to: source)
        try store.moveIntoPlace(from: source, to: destination)
        #expect(try String(contentsOf: destination, encoding: .utf8) == "new")
    }

    @Test("moveIntoPlace from a missing source is a typed error")
    func moveMissingSource() throws {
        let tmp = try TemporaryDirectory()
        let store = try PackStore(root: tmp.url)
        let destination = store.layout.fileURL(.region("new"), layer: .places, sha256: String(repeating: "a", count: 64), fileName: "p.sqlite")
        #expect(throws: StorageError.writeFailed("p.sqlite")) {
            try store.moveIntoPlace(from: store.layout.downloadURL(fileName: "missing.bin"), to: destination)
        }
    }

    @Test("installedPack resolves file URLs under the pack directory")
    func installedPack() throws {
        let tmp = try TemporaryDirectory()
        let store = try PackStore(root: tmp.url)
        let record = PackRecord(id: .region("test"), release: "data-ci", files: [.places: [file("test-places.v1.sqlite"), RecordFile(fileName: "test-places.v1.pmtiles", role: "overlay", schemaVersion: 1, sha256: String(repeating: "b", count: 64), bytes: 5, dataDate: Date(timeIntervalSince1970: 0))]])
        // On disk at their recorded sizes, 3 and 5 bytes: only such files make a pack installed.
        _ = try place(store, .region("test"), layer: .places, name: "test-places.v1.sqlite", contents: "abc")
        _ = try place(store, .region("test"), layer: .places, name: "test-places.v1.pmtiles", sha: "b", contents: "abcde")
        let pack = try #require(store.installedPack(from: record))
        #expect(pack.id == .region("test"))
        #expect(pack.bundled == false)
        #expect(pack.bytes == 8)
        let overlay = try #require(pack.files[.places]?.first { $0.role == "overlay" })
        #expect(overlay.url == store.layout.fileURL(.region("test"), layer: .places, sha256: String(repeating: "b", count: 64), fileName: "test-places.v1.pmtiles"))
        #expect(overlay.sha256 == String(repeating: "b", count: 64))
    }

    @Test("a layer with a missing file or a file of another size is left out, and with no layer left nothing is installed")
    func presentLayers() throws {
        let tmp = try TemporaryDirectory()
        let store = try PackStore(root: tmp.url)
        let id = PackID.region("test")
        let record = PackRecord(id: id, release: "data-ci", files: [
            .places: [file("test-places.v1.sqlite")],
            .trails: [file("test-trails.v1.sqlite"), file("test-trails.v1.pmtiles", sha: "b")],
            .curvature: [file("test-curvature.v1.sqlite")],
        ])
        try store.write(record)
        _ = try place(store, id, layer: .places, name: "test-places.v1.sqlite", contents: "abc")
        // Trails: the main file is there, the overlay is not.
        _ = try place(store, id, layer: .trails, name: "test-trails.v1.sqlite", contents: "abc")
        // Curvature: one byte short of the recorded 3.
        _ = try place(store, id, layer: .curvature, name: "test-curvature.v1.sqlite", contents: "ab")

        #expect(Set(store.presentLayers(of: record).files.keys) == [.places])
        let pack = try #require(store.installedPack(from: record))
        #expect(Set(pack.files.keys) == [.places])
        // The record itself is untouched, so the sweep keeps every file it names.
        #expect(try store.record(for: id) == record)

        try FileManager.default.removeItem(at: store.layout.layerDirectory(id, layer: .places))
        #expect(store.installedPack(from: record) == nil)
    }

    @Test("a cached document stores data and meta and reads nil when either is missing")
    func cachedDocument() throws {
        let tmp = try TemporaryDirectory()
        let document = StorageLayout(root: tmp.url).manifest
        #expect(document.read() == nil)
        let meta = CachedDocument.Meta(etag: "\"e\"", fetchedAt: Date(timeIntervalSince1970: 100))
        try document.write(data: Data("{}".utf8), meta: meta)
        let read = try #require(document.read())
        #expect(read.data == Data("{}".utf8))
        #expect(read.meta == meta)
        try document.touch(fetchedAt: Date(timeIntervalSince1970: 200))
        #expect(document.read()?.meta.fetchedAt == Date(timeIntervalSince1970: 200))
        #expect(document.read()?.meta.etag == "\"e\"")
        try FileManager.default.removeItem(at: document.metaURL)
        #expect(document.read() == nil)   // data without meta
        try document.write(data: Data("{}".utf8), meta: meta)
        try FileManager.default.removeItem(at: document.dataURL)
        #expect(document.read() == nil)   // meta without data
    }
}
