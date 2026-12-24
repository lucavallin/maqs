internal import CryptoKit
import Foundation

/// The `ETag` of the answers the gateway makes itself, and what a request says about them.
///
/// MapLibre draws the copy of a tile it cached and asks again with that copy's tag. Answered 200, it parses the tile a
/// second time, and at 7.1.0 a terrain tile parsed twice loses the border it took from its neighbours: a pale line along
/// the tile's edge in the hillshade (maplibre-native #4279). So a tile it already has is answered 304.
///
/// Every answer needs a tag of its own, an empty one too. MapLibre files an answer without a tag under the tag of the
/// copy it replaces (`OnlineFileRequest::completed`, `online_file_source.cpp` at `ios-v7.1.0`). The next 304 to that tag,
/// the provider's or the gateway's, would then keep a tile that is not the one the tag names.
enum TileTag {
    private static let prefix = "\"maqs-"

    /// For an answer without a tile, which no 304 may confirm.
    static let unconfirmed = prefix + "none\""

    /// For a tile of the provider's that came without a tag, when it replaces a copy of the gateway's, whose tag it would
    /// take over, or goes to a still picture (``SnapshotTile``). It confirms nothing either, but the copy is the provider's.
    static let provided = prefix + "provided\""

    static func tag(of tile: Data) -> String {
        prefix + SHA256.hash(data: tile).prefix(16).hexDigits + "\""
    }

    /// Whether `request` asks about a copy by a tag of the gateway's, which the provider knows nothing of.
    static func isOurs(_ request: URLRequest) -> Bool {
        request.value(forHTTPHeaderField: "If-None-Match")?.contains(prefix) == true
    }

    /// Whether `request` asks about a tile that came from the provider.
    static func hasProvidersTile(_ request: URLRequest) -> Bool {
        if isOurs(request) { return request.value(forHTTPHeaderField: "If-None-Match") == provided }
        return ["If-None-Match", "If-Modified-Since"].contains { request.value(forHTTPHeaderField: $0) != nil }
    }
}
