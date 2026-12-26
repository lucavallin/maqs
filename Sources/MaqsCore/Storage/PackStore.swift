import Foundation

/// Owns the storage root: creates it, keeps it out of backups, reads and writes `pack.json`, moves files into place.
///
/// Paths handed to string-path APIs always use `path(percentEncoded: false)`: `URL.path()` percent-encodes
/// (`Application%20Support`) and would miss real files (pinned by `StorageTests.spacesInPath`).
struct PackStore: Sendable {
    let layout: StorageLayout

    init(root: URL) throws {
        layout = StorageLayout(root: root)
        for directory in [layout.root, layout.packsDirectory, layout.downloadsDirectory] {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            } catch {
                throw StorageError.cannotCreateDirectory(directory.lastPathComponent)
            }
        }
        var root = layout.root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        do {
            try root.setResourceValues(values)
        } catch {
            throw StorageError.writeFailed(root.lastPathComponent)
        }
        // A new file or folder takes the class of the folder it is made in, so this covers what no write names a class
        // for (ADR 0028). Set at every launch, so the folders of an earlier version take it too. Only logged on
        // failure: CI's macOS runner refuses a class on any folder, and every file that must be readable while the
        // phone is locked names its class itself.
        for directory in [layout.root, layout.packsDirectory, layout.downloadsDirectory] {
            do {
                try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                                      ofItemAtPath: directory.path(percentEncoded: false))
            } catch {
                let nsError = error as NSError
                logger.error("protection not set on the folder \(directory.lastPathComponent, privacy: .public): \(nsError.domain, privacy: .public) \(nsError.code, privacy: .public)")
            }
        }
    }

    /// The `pack.json` encoding. Sorted keys and ISO 8601 dates keep the file stable and diffable.
    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    /// `nil` when nothing is installed; `corruptRecord` when `pack.json` exists but cannot be read, names another pack,
    /// or names a file or digest the manifest would refuse; `UnsupportedFormatVersion` when a newer package wrote it,
    /// so its files must be kept (ADR 0029). Whether the files are on disk is not checked here: see
    /// ``presentLayers(of:)``.
    func record(for id: PackID) throws -> PackRecord? {
        let url = layout.recordURL(id)
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return nil }
        let record: PackRecord
        do {
            record = try Self.makeDecoder().decode(PackRecord.self, from: Data(contentsOf: url))
        } catch let error as UnsupportedFormatVersion {
            throw error
        } catch {
            throw StorageError.corruptRecord(id)
        }
        // Names and digests become path components. The file may come from a device restore or have been changed
        // outside the package, so they pass the manifest's rules again.
        guard record.id == id,
              record.files.values.joined().allSatisfy({ Manifest.isValidFileName($0.fileName) && Manifest.isValidSHA256($0.sha256) })
        else {
            throw StorageError.corruptRecord(id)
        }
        return record
    }

    /// Every readable record. A corrupt one is logged and skipped so the rest of the catalog still works.
    func records() -> [PackID: PackRecord] {
        var result: [PackID: PackRecord] = [:]
        for (id, name) in packDirectories() {
            do {
                if let record = try record(for: id) { result[id] = record }
            } catch {
                logger.error("pack record unreadable: \(name, privacy: .private)")
            }
        }
        return result
    }

    /// Writes `pack.json` atomically. Call it last, after every file it names is in place.
    func write(_ record: PackRecord) throws {
        let url = layout.recordURL(record.id)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Self.makeEncoder().encode(record).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            throw StorageError.writeFailed("pack.json")
        }
    }

    /// Deletes `pack.json` first, so no reader finds a half-deleted pack, then the directory. Refuses an id that is not
    /// valid (``PackID/isValid``), which could point the deletion outside `packs/`.
    func removePack(_ id: PackID) throws {
        guard id.isValid else { throw StorageError.invalidPackID(id) }
        let record = layout.recordURL(id)
        let directory = layout.packDirectory(id)
        do {
            if FileManager.default.fileExists(atPath: record.path(percentEncoded: false)) { try FileManager.default.removeItem(at: record) }
            if FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)) {
                try FileManager.default.removeItem(at: directory)
            }
        } catch {
            throw StorageError.writeFailed(id.directoryName)
        }
    }

    /// Empties `packs/` and `downloads/`, whatever the names in them, each pack's `pack.json` first, as in
    /// ``removePack(_:)``. One entry that cannot be deleted does not stop the others.
    ///
    /// - Throws: `writeFailed` with the first entry, or folder, that is left.
    func removeEverything() throws {
        let fileManager = FileManager.default
        var left: String?
        for folder in [layout.packsDirectory, layout.downloadsDirectory] {
            let names: [String]
            do {
                names = try fileManager.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                continue   // deleted outside the package: nothing is left in it
            } catch {
                logger.error("\(folder.lastPathComponent, privacy: .public) folder unreadable")
                left = left ?? folder.lastPathComponent
                continue
            }
            for name in names.sorted() {
                let url = folder.appending(path: name)
                // Without an error of its own: a download has none, and one that stays fails the next line too.
                try? fileManager.removeItem(at: url.appending(path: "pack.json"))
                do {
                    try fileManager.removeItem(at: url)
                } catch {
                    let nsError = error as NSError
                    logger.error("could not delete \(name, privacy: .private): \(nsError.domain, privacy: .public) \(nsError.code, privacy: .public)")
                    left = left ?? name
                }
            }
        }
        if let left { throw StorageError.writeFailed(left) }
    }

    /// Marks a verified download Protected Until First User Authentication, then moves it into place in one `rename(2)`,
    /// which replaces an existing file atomically. A file that cannot be marked is not installed.
    func moveIntoPlace(from source: URL, to destination: URL) throws {
        do {
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            throw StorageError.cannotCreateDirectory(destination.deletingLastPathComponent().lastPathComponent)
        }
        // Readable once the phone has been unlocked once, so an app can record a trip with the screen locked. The files
        // hold public data.
        do {
            try FileProtection.setReadableAfterFirstUnlock(source)
        } catch {
            let nsError = error as NSError
            logger.error("protection failed: \(nsError.domain, privacy: .public) \(nsError.code, privacy: .public)")
            throw StorageError.writeFailed(destination.lastPathComponent)
        }
        let result: Int32 = source.withUnsafeFileSystemRepresentation { from in
            destination.withUnsafeFileSystemRepresentation { to in
                guard let from, let to else { return -1 }
                return rename(from, to)
            }
        }
        guard result == 0 else {
            logger.error("rename failed, errno \(errno, privacy: .public)")
            throw StorageError.writeFailed(destination.lastPathComponent)
        }
    }

    /// The record without the layers whose files are not all on disk as regular files of their recorded size.
    ///
    /// Exclusion from backup is only a hint, so a device restore can bring back `pack.json` without its files, and
    /// files can be deleted outside the package. Such a layer reads as not installed, and the next install downloads
    /// it again. Only metadata is read, which works on a protected file before first unlock. Not used by the sweep,
    /// which deletes every file the record does not name.
    func presentLayers(of record: PackRecord) -> PackRecord {
        var present = record
        present.files = record.files.filter { layer, files in
            let whole = files.allSatisfy { file in
                let url = layout.fileURL(record.id, layer: layer, sha256: file.sha256, fileName: file.fileName)
                guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                      values.isRegularFile == true, let size = values.fileSize
                else { return false }
                return Int64(size) == file.bytes
            }
            if !whole {
                logger.error("missing or wrong-size file: \(record.id.directoryName, privacy: .private) \(layer.rawValue, privacy: .public)")
            }
            return whole
        }
        return present
    }

    /// The installed pack readers get: the layers of ``presentLayers(of:)``, or `nil` when none is left, so the pack
    /// reads as not installed.
    func installedPack(from record: PackRecord) -> InstalledPack? {
        let present = presentLayers(of: record)
        guard !present.files.isEmpty else { return nil }
        var files: [Layer: [InstalledFile]] = [:]
        for (layer, recorded) in present.files {
            files[layer] = recorded.map {
                InstalledFile(url: layout.fileURL(record.id, layer: layer, sha256: $0.sha256, fileName: $0.fileName), role: $0.role,
                              schemaVersion: $0.schemaVersion, sha256: $0.sha256, bytes: $0.bytes, dataDate: $0.dataDate)
            }
        }
        return InstalledPack(id: record.id, names: record.names, bbox: record.bbox, release: record.release, files: files,
                             bundled: false)
    }

    /// Cleans every pack directory. Call it at launch only: it must not race an install.
    func sweep() {
        for (id, _) in packDirectories() { sweep(id) }
    }

    /// Cleans one pack directory; the installer calls it after that pack's own install.
    ///
    /// - No `pack.json` at all: an interrupted first install or removal, so the directory goes.
    /// - An unreadable `pack.json`, or one in a format version this package does not read: the directory stays (data
    ///   protection can hide a file before first unlock, and a newer package names files this one cannot know).
    /// - Otherwise every regular file the record does not name goes, then directories left empty.
    ///
    /// `downloads/` is left alone: partial and completed downloads are reused after a hash check.
    func sweep(_ id: PackID) {
        let fm = FileManager.default
        let directory = layout.packDirectory(id)
        guard fm.fileExists(atPath: directory.path(percentEncoded: false)) else { return }
        if !fm.fileExists(atPath: layout.recordURL(id).path(percentEncoded: false)) {
            remove(directory)
            return
        }
        let record: PackRecord
        do {
            guard let found = try self.record(for: id) else { return }
            record = found
        } catch let error as UnsupportedFormatVersion {
            logger.error("sweep skipped, pack record in format version \(error.version, privacy: .public): \(id.directoryName, privacy: .private)")
            return
        } catch {
            logger.error("sweep skipped, pack record unreadable: \(id.directoryName, privacy: .private)")
            return
        }
        // The enumerator reports symlink-resolved paths, so both sides are resolved the same way.
        let named = Set(record.files.flatMap { layer, files in
            files.map { Self.resolved(layout.fileURL(id, layer: layer, sha256: $0.sha256, fileName: $0.fileName)) }
        })
        let recordPath = Self.resolved(layout.recordURL(id))
        let resolvedDirectory = directory.resolvingSymlinksInPath()
        guard let enumerator = fm.enumerator(at: resolvedDirectory, includingPropertiesForKeys: [.isRegularFileKey]) else { return }
        var directories: [URL] = []
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
            if values?.isDirectory == true { directories.append(url); continue }
            guard values?.isRegularFile == true else { continue }
            let path = Self.resolved(url)
            if path == recordPath || named.contains(path) { continue }
            remove(url)
        }
        for url in directories.reversed() where url != resolvedDirectory {
            if let contents = try? fm.contentsOfDirectory(atPath: url.path(percentEncoded: false)), contents.isEmpty {
                remove(url)
            }
        }
    }

    private static func resolved(_ url: URL) -> String { url.resolvingSymlinksInPath().path(percentEncoded: false) }

    private func remove(_ url: URL) {
        do {
            try FileManager.default.removeItem(at: url)
            logger.info("swept \(url.lastPathComponent, privacy: .private)")
        } catch {
            logger.error("sweep could not remove \(url.lastPathComponent, privacy: .private)")
        }
    }

    /// The entries of `packs/` named like a pack directory, with their ids. An unreadable `packs/` is logged and reads
    /// as empty: nothing is installed and the sweep deletes nothing.
    private func packDirectories() -> [(PackID, String)] {
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: layout.packsDirectory.path(percentEncoded: false))
        } catch {
            logger.error("packs folder unreadable")
            return []
        }
        return names.compactMap { name in
            if name.hasPrefix("region-") { return (.region(String(name.dropFirst("region-".count))), name) }
            if name.hasPrefix("base-") { return (.base(String(name.dropFirst("base-".count))), name) }
            return nil
        }
    }
}
