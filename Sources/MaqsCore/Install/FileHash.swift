import CryptoKit
import Foundation

/// Streaming SHA-256 of a file, 1 MiB at a time. Each chunk comes back autoreleased and would otherwise stay alive
/// until the caller's pool drains, which in the installer's verify loop is after every file of the pack; draining a
/// pool per chunk keeps the footprint near one chunk, however large the file.
enum FileHash {
    /// The lowercase hex SHA-256 digest of the file at `url`; throws when the file cannot be opened or read.
    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var reading = true
        while reading {
            reading = try autoreleasepool {
                guard let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty else { return false }
                hasher.update(data: chunk)
                return true
            }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
