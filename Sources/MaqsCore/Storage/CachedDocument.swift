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
    struct Meta: Codable, Sendable, Equatable {
        var etag: String?
        var fetchedAt: Date
    }

    let dataURL: URL
    let metaURL: URL

    /// Atomic, and readable once the phone has been unlocked once.
    private static let writingOptions: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]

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
            try JSONEncoder().encode(meta).write(to: metaURL, options: Self.writingOptions)
        } catch {
            throw StorageError.writeFailed(metaURL.lastPathComponent)
        }
    }

    func touch(fetchedAt: Date) throws {
        guard let current = read() else { return }
        var meta = current.meta
        meta.fetchedAt = fetchedAt
        do {
            try JSONEncoder().encode(meta).write(to: metaURL, options: Self.writingOptions)
        } catch {
            throw StorageError.writeFailed(metaURL.lastPathComponent)
        }
    }
}
