import Foundation

/// The data-protection class of the files that must be readable while the phone is locked.
enum FileProtection {
    /// Marks the file at `url` Protected Until First User Authentication.
    ///
    /// The system can refuse the change with `EBUSY` for some milliseconds after an earlier change of the file's class
    /// (macOS 27, 2026-12-25), so a busy file is tried up to ten times more, 5 ms apart. Throws the system's own error
    /// when it has one, because the one Foundation wraps it in says no more than "unknown".
    static func setReadableAfterFirstUnlock(_ url: URL) throws {
        var retries = 10
        while true {
            do {
                try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                                      ofItemAtPath: url.path(percentEncoded: false))
                return
            } catch {
                let cause = (error as NSError).underlyingErrors.first.map { $0 as NSError } ?? error as NSError
                guard retries > 0, cause.domain == NSPOSIXErrorDomain, cause.code == Int(EBUSY) else { throw cause }
            }
            retries -= 1
            Thread.sleep(forTimeInterval: 0.005)
        }
    }
}
