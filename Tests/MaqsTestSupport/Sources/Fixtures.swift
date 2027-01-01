import Foundation
import MaqsPMTiles

/// Access to the committed test-region outputs and the `data-ci` manifest.
public enum Fixtures {
    /// Thrown when a fixture path does not exist in the bundle.
    public struct Missing: Error, CustomStringConvertible {
        /// The path relative to `Fixtures/`.
        public let path: String
        /// Names the missing path.
        public var description: String { "fixture not found: \(path)" }
    }

    /// The manifest URL every fixture-driven test uses; its host matches the fixture entry URLs.
    public static let manifestURL = URL(string: "https://github.com/lucavallin/maqs/releases/latest/download/manifest.json")!

    /// A fixture by path relative to `Fixtures/` (`"test/test-trails.v1.sqlite"`).
    public static func url(_ relativePath: String) throws -> URL {
        let parts = relativePath.split(separator: "/").map(String.init)
        let name = parts.last ?? relativePath
        let subdirectory = (["Fixtures"] + parts.dropLast()).joined(separator: "/")
        guard let url = Bundle.module.url(forResource: name, withExtension: nil, subdirectory: subdirectory) else {
            throw Missing(path: relativePath)
        }
        return url
    }

    /// Writes the terrain archive at `source` to `target`, which may be the same file, with its tiles up to `zoom` only.
    /// It stays as long as it was, with nothing after the tiles, because an installed file is checked by its size.
    public static func cutTerrain(_ source: URL, toZoom zoom: Int, at target: URL) throws {
        let archive = try PMTilesArchive(url: source)
        let box = archive.header.bounds
        var tiles: [(z: Int, x: Int, y: Int, data: Data)] = []
        for z in 0...zoom {
            let n = Double(1 << z)
            func column(_ longitude: Double) -> Int { Int((longitude + 180) / 360 * n) }
            func row(_ latitude: Double) -> Int {
                let angle = latitude * .pi / 180
                return Int((1 - log(tan(angle) + 1 / cos(angle)) / .pi) / 2 * n)
            }
            // One tile more on each side, for a region cut with a ring. A tile off the map is not in the archive.
            for x in column(box.west) - 1...column(box.east) + 1 {
                for y in row(box.north) - 1...row(box.south) + 1 {
                    if let data = try archive.tile(z: z, x: x, y: y) { tiles.append((z, x, y, data)) }
                }
            }
        }
        var metadata: [String: any Sendable] = [:]
        metadata["tile_schema"] = archive.tileSchema
        metadata["tile_size"] = archive.tileSize
        // The writer has a fixed box; the box is the header's bytes 102 to 117.
        let whole = try Data(contentsOf: source)
        try PMTilesWriter.write(tiles: tiles, to: target, tileType: archive.header.tileType, metadata: metadata)
        var cut = try Data(contentsOf: target)
        cut.replaceSubrange(102..<118, with: whole[102..<118])
        cut.append(Data(count: max(0, whole.count - cut.count)))
        try cut.write(to: target)
    }

    /// The `data-ci` manifest, byte for byte.
    public static func manifestData() throws -> Data {
        try Data(contentsOf: url("manifest.json"))
    }

    /// The fixture manifest after an in-place edit of its JSON object, re-encoded.
    public static func manifestJSON(mutating edit: (inout [String: Any]) throws -> Void) throws -> Data {
        var object = try JSONSerialization.jsonObject(with: manifestData()) as? [String: Any] ?? [:]
        try edit(&object)
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    /// Every `url` in a manifest, with the `file` it names.
    public static func entryURLs(in manifest: Data) throws -> [(url: URL, file: String)] {
        let object = try JSONSerialization.jsonObject(with: manifest) as? [String: Any] ?? [:]
        var result: [(URL, String)] = []
        func walk(_ packs: Any?) {
            for pack in packs as? [[String: Any]] ?? [] {
                for entries in (pack["layers"] as? [String: [[String: Any]]] ?? [:]).values {
                    for entry in entries {
                        if let s = entry["url"] as? String, let url = URL(string: s), let file = entry["file"] as? String {
                            result.append((url, file))
                        }
                    }
                }
            }
        }
        walk(object["regions"])
        walk(object["base"])
        return result
    }

    /// Serves `manifest` (default: the fixture manifest) at ``manifestURL`` and each entry URL from the
    /// fixture file of the same name. The base pack's file is not committed, so its URL serves
    /// `test/test-basemap.v1.pmtiles`; tests that install a base pack rewrite its `sha256` and `bytes` first.
    public static func serveRelease(on server: StubServer, manifest: Data? = nil, etag: String? = "\"fixture-etag\"") throws {
        let manifest = try manifest ?? manifestData()
        var base: [String: String] = ["Content-Type": "application/json"]
        if let etag { base["ETag"] = etag }
        let headers = base
        server.route(manifestURL) { request in
            if let etag, request.value(forHTTPHeaderField: "If-None-Match") == etag {
                return StubResponse(status: 304, headers: ["ETag": etag])
            }
            return StubResponse(status: 200, headers: headers, body: manifest)
        }
        for (url, file) in try entryURLs(in: manifest) {
            let local = file.hasPrefix("base-") ? "test/test-basemap.v1.pmtiles" : "test/\(file)"
            let data = try Data(contentsOf: try Self.url(local))
            server.route(url, body: data)
        }
    }

    /// SHA-256 and size of a fixture, for tests that rewrite manifest entries.
    public static func digest(_ relativePath: String) throws -> (sha256: String, bytes: Int) {
        let data = try Data(contentsOf: url(relativePath))
        return (SHA256Hex.hex(of: data), data.count)
    }
}
