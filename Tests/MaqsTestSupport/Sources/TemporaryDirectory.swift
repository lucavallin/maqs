import Foundation

/// A fresh directory per test, deleted on `deinit`.
public final class TemporaryDirectory: Sendable {
    /// The directory, under the system's temporary directory.
    public let url: URL

    /// Creates the directory; throws when the file system refuses.
    public init() throws {
        url = FileManager.default.temporaryDirectory
            .appending(path: "maqs-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }
}
