import Foundation
import os

/// The file a still picture's style goes through: MapLibre's snapshotter takes a URL, never the text. It holds the
/// coordinates of the app's areas, lines and markers, so it is protected, has a name that says nothing and is removed when the
/// picture is done, whatever came of it. One picture is drawn at a time, so the folder is its own: what a process that
/// was killed left behind goes with the next snapshotter or picture.
enum SnapshotStyleFile {
    static var directory: URL {
        FileManager.default.temporaryDirectory.appending(path: "maqs-snapshot", directoryHint: .isDirectory)
    }

    static func write(_ style: Data) throws(MapError) -> URL {
        remove()
        let file = directory.appending(path: UUID().uuidString + ".json")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try style.write(to: file, options: [.atomic, .completeFileProtection])
        } catch {
            log("written", error)
            remove()
            throw .snapshotFailed
        }
        return file
    }

    static func remove() {
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        do {
            try FileManager.default.removeItem(at: directory)
        } catch {
            log("removed", error)
        }
    }

    private static func log(_ action: StaticString, _ error: any Error) {
        let nsError = error as NSError
        logger.error("map snapshot style not \(action, privacy: .public): \(nsError.domain, privacy: .public) \(nsError.code, privacy: .public)")
    }
}
