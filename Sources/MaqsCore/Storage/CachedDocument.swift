import Foundation

/// A fetched document and its fetch metadata, in two files. `read()` is `nil` unless both halves exist.
///
/// Each file is written atomically, but the pair is not. A crash between the two writes leaves the new document
/// beside the old metadata, which costs at most an earlier fetch: the old ETag no longer matches, so the server sends
/// the document again. Two writes must never overlap, or an older document can end up beside a newer ETag that every
/// later fetch confirms with a 304; `Maqs` runs one refresh of each document at a time, so its writes never do.
///
/// Both files are written Protected Until First User Authentication, whatever the app's default class: under Complete,
/// a background relaunch while the phone is locked could not read the cached manifest, and an `install` the app repeats
/// then would throw `noCatalog` (ADR 0028). The documents are public.
struct CachedDocument: Sendable {
    /// The `.meta.json` beside the document: its ETag and when it was fetched.
    ///
    /// Every format version a package has written stays readable (ADR 0029), each pinned by a golden in
    /// `CachedDocumentTests`:
    /// - 0, before `format_version` existed: `fetchedAt` as seconds since 2001, `JSONEncoder`'s default for a date.
    /// - 1: `"format_version": 1`, and `fetchedAt` in ISO 8601 UTC to the second, truncated, so a stored date is never
    ///   later than the fetch and a fresh cache never reads as stamped in the future.
    ///
    /// `fetchedAt` is read from a number or a string whatever the version; the number goes after a deprecation window.
    /// A version this package does not read throws `UnsupportedFormatVersion`, and ``CachedDocument/read()`` then finds
    /// nothing cached.
    struct Meta: Codable, Sendable, Equatable {
        /// The format version this package writes.
        static let formatVersion = 1

        var etag: String?
        var fetchedAt: Date

        /// The keys on disk, spelled out so that renaming a property cannot change the file.
        enum CodingKeys: String, CodingKey {
            case formatVersion = "format_version"
            case etag = "etag"
            case fetchedAt = "fetchedAt"
        }
    }

    let dataURL: URL
    let metaURL: URL

    /// Atomic, and readable once the phone has been unlocked once.
    private static let writingOptions: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]

    /// The document and its metadata; `nil` when either file is missing or cannot be read, or the metadata is in a format
    /// version this package does not read.
    func read() -> (data: Data, meta: Meta)? {
        guard let data = try? Data(contentsOf: dataURL),
              let metaData = try? Data(contentsOf: metaURL),
              let meta = try? JSONDecoder().decode(Meta.self, from: metaData)
        else { return nil }
        return (data, meta)
    }

    func write(data: Data, meta: Meta) throws {
        do {
            try data.write(to: dataURL, options: Self.writingOptions)
        } catch {
            throw StorageError.writeFailed(dataURL.lastPathComponent)
        }
        do {
            try Self.encode(meta).write(to: metaURL, options: Self.writingOptions)
        } catch {
            throw StorageError.writeFailed(metaURL.lastPathComponent)
        }
    }

    func touch(fetchedAt: Date) throws {
        guard let current = read() else { return }
        var meta = current.meta
        meta.fetchedAt = fetchedAt
        do {
            try Self.encode(meta).write(to: metaURL, options: Self.writingOptions)
        } catch {
            throw StorageError.writeFailed(metaURL.lastPathComponent)
        }
    }

    /// The `.meta.json` encoding, with sorted keys so the file is stable.
    private static func encode(_ meta: Meta) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(meta)
    }
}

// In an extension, so the memberwise initializer stays.
extension CachedDocument.Meta {
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decodeIfPresent(Int.self, forKey: .formatVersion) ?? 0
        guard (0...Self.formatVersion).contains(version) else { throw UnsupportedFormatVersion(version: version) }
        etag = try container.decodeIfPresent(String.self, forKey: .etag)
        if let seconds = try? container.decode(Double.self, forKey: .fetchedAt) {
            fetchedAt = Date(timeIntervalSinceReferenceDate: seconds)
        } else {
            let text = try container.decode(String.self, forKey: .fetchedAt)
            do {
                fetchedAt = try Date(text, strategy: .iso8601)
            } catch {
                throw DecodingError.dataCorruptedError(forKey: .fetchedAt, in: container, debugDescription: "not an ISO 8601 date")
            }
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.formatVersion, forKey: .formatVersion)
        try container.encodeIfPresent(etag, forKey: .etag)
        // `ISO8601FormatStyle` drops the fraction of a second, rounding down.
        try container.encode(fetchedAt.formatted(.iso8601), forKey: .fetchedAt)
    }
}
