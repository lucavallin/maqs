import Foundation

/// Strict decoding of `sources.json` (`sources_version` 1). Unknown fields pass; wrong types, non-HTTPS URLs
/// and the other promises of `config/schemas/sources.schema.json` that clients rely on fail. So does a host the app does
/// not know: whoever can change the file on GitHub must not be able to send every map's requests to a server of theirs
/// (ADR 0052).
enum SourcesDocument {
    static let supportedVersion = 1

    private struct Document: Decodable {
        let sourcesVersion: Int
        let layers: Layers

        enum CodingKeys: String, CodingKey { case sourcesVersion = "sources_version", layers }

        /// Land cover is optional: cached and bundled copies from before it have none.
        struct Layers: Decodable { let basemap: [Source]; let terrain: [Source]; let landcover: [Source]? }

        struct Source: Decodable {
            let id: String, provider: String, tiles: String, tilejson: String, schema: String, format: String
            let tileSize: Int?, minZoom: Int, maxZoom: Int, attribution: [String]

            enum CodingKeys: String, CodingKey {
                case id, provider, tiles, tilejson, schema, format, attribution
                case tileSize = "tile_size", minZoom = "min_zoom", maxZoom = "max_zoom"
            }
        }
    }

    private struct Probe: Decodable {
        let sourcesVersion: Int
        enum CodingKeys: String, CodingKey { case sourcesVersion = "sources_version" }
    }

    /// Decodes the file, refusing one that names a host outside `hosts`.
    static func decode(_ data: Data, hosts: Set<String>) throws -> OnlineSources {
        guard let version = try? JSONDecoder().decode(Probe.self, from: data).sourcesVersion else {
            throw SourcesError.invalid("sources_version missing or not an integer")
        }
        guard version == supportedVersion else { throw SourcesError.unsupportedVersion(version) }
        let document: Document
        do {
            document = try JSONDecoder().decode(Document.self, from: data)
        } catch let error as DecodingError {
            throw SourcesError.invalid(error.fieldDescription)
        } catch {
            throw SourcesError.invalid("not valid JSON")
        }
        return OnlineSources(
            version: version,
            basemap: try convert(document.layers.basemap, layer: "basemap", kind: .vector(schema: "shortbread-1.0"), hosts: hosts),
            terrain: try convert(document.layers.terrain, layer: "terrain", kind: .terrain, hosts: hosts),
            landcover: try document.layers.landcover.map {
                try convert($0, layer: "landcover", kind: .vector(schema: "versatiles-landcover-1.0"), hosts: hosts)
            } ?? [])
    }

    /// What a layer's sources must be: vector tiles of one schema, or terrarium terrain.
    private enum Kind {
        case vector(schema: String)
        case terrain
    }

    private static let urlReason = "must be an https URL with a host and no credentials"

    /// An https URL with a host and no userinfo.
    private static func isPlainHTTPS(_ string: String) -> Bool {
        guard string.lowercased().hasPrefix("https://"), let components = URLComponents(string: string),
              let host = components.host, !host.isEmpty else { return false }
        return components.user == nil && components.password == nil
    }

    private static let hostReason = "host not allowed"

    /// Everything between `https://` and the next `/` is one of `hosts`, byte for byte. Nothing is parsed, so a port, a
    /// user name or a spelling that two URL parsers read differently is another host.
    private static func isOnHost(_ url: String, _ hosts: Set<String>) -> Bool {
        let rest = url.utf8.dropFirst("https://".utf8.count)
        guard let end = rest.firstIndex(of: UInt8(ascii: "/")) else { return false }
        return hosts.contains { $0.utf8.elementsEqual(rest[..<end]) }
    }

    /// The bytes RFC 3986 keeps as written in a path, besides `%` with two hex digits: letters, digits, `-._~`, the
    /// sub-delimiters `!$&'()*+,;=`, `:`, `@` and `/`. Foundation and NSURL keep each of them (probed 2026-12-03).
    private static let pathBytes = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~!$&'()*+,;=:@/".utf8)

    /// The template is ASCII, and its path, from the first `/` after the scheme's, holds only `pathBytes`, `%` with two
    /// hex digits, and the placeholders, which `hasEachPlaceholderOnceInOrder` has already checked.
    private static func keepsItsPathAsWritten(_ template: String) -> Bool {
        let bytes = Array(template.utf8)
        guard bytes.allSatisfy({ $0 < 0x80 }),
              var index = bytes.indices.dropFirst("https://".utf8.count).first(where: { bytes[$0] == UInt8(ascii: "/") })
        else { return false }
        func isHex(_ offset: Int) -> Bool {
            index + offset < bytes.count && Character(UnicodeScalar(bytes[index + offset])).isHexDigit
        }
        while index < bytes.count {
            switch bytes[index] {
            case UInt8(ascii: "{"): index += 3
            case UInt8(ascii: "%"):
                guard isHex(1), isHex(2) else { return false }
                index += 3
            case let byte where pathBytes.contains(byte): index += 1
            default: return false
            }
        }
        return true
    }

    /// No placeholder is followed by a digit or another placeholder. Every `}` closes a placeholder by now.
    private static func separatesItsPlaceholders(_ template: String) -> Bool {
        let bytes = Array(template.utf8)
        return zip(bytes, bytes.dropFirst()).allSatisfy { byte, next in
            byte != UInt8(ascii: "}") || !(next == UInt8(ascii: "{") || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(next))
        }
    }

    /// The template's braces, read in order, are exactly `{z}`, `{x}` and `{y}`.
    private static func hasEachPlaceholderOnceInOrder(_ template: String) -> Bool {
        let bytes = Array(template.utf8)
        let braces = bytes.indices.filter { bytes[$0] == UInt8(ascii: "{") || bytes[$0] == UInt8(ascii: "}") }
        guard braces.count == 6 else { return false }
        return zip(stride(from: 0, to: braces.count, by: 2), "zxy".utf8).allSatisfy { pair, name in
            let open = braces[pair]
            return bytes[open] == UInt8(ascii: "{") && braces[pair + 1] == open + 2 && bytes[open + 1] == name
                && bytes[open + 2] == UInt8(ascii: "}")
        }
    }

    private static func convert(_ sources: [Document.Source], layer: String, kind: Kind, hosts: Set<String>) throws -> [TileSource] {
        if sources.isEmpty { throw SourcesError.invalid("\(layer): must not be empty") }
        return try sources.enumerated().map { index, source in
            func fail(_ field: String, _ reason: String) -> SourcesError {
                .invalid("\(layer).[\(index)].\(field): \(reason)")
            }
            if source.id.isEmpty { throw fail("id", "must not be empty") }
            // Kebab-case with no length limit: the schema sets none on a source id, unlike a pack id's 64.
            if !PackID.isKebabCase(source.id.unicodeScalars) { throw fail("id", "must be lowercase kebab-case") }
            if source.provider.isEmpty { throw fail("provider", "must not be empty") }
            guard source.tiles.lowercased().hasPrefix("https://"), ["{z}", "{x}", "{y}"].allSatisfy(source.tiles.contains) else {
                throw fail("tiles", "must be https and contain {z}, {x} and {y}")
            }
            // The map's tile gateway takes a request with a query or fragment for no tile, so it would never
            // route such a template's tiles and the map would fetch them online inside installed regions
            // (ADR 0031). Bytes, for the reason given below.
            if source.tiles.utf8.contains(where: { $0 == UInt8(ascii: "?") || $0 == UInt8(ascii: "#") }) {
                throw fail("tiles", "must have no ? or #")
            }
            // Checked on the raw template: a placeholder in the host would pass the check below once
            // replaced by 0, and every tile would then go to a host the file never names (ADR 0031).
            // Bytes, not Characters: a combining mark joins the `/` before it into one Character,
            // and a prepend mark the `{` after it.
            let authority = source.tiles.utf8.dropFirst("https://".utf8.count).prefix { $0 != UInt8(ascii: "/") }
            if authority.contains(UInt8(ascii: "{")) { throw fail("tiles", "must have no { in its host") }
            // The gateway matches the rest of a template literally, while a tile URL carries a line break, a `{`
            // or a `}` percent-encoded, and it takes a URL whose placeholders repeat for no tile, so it would
            // never route such a template's tiles either (ADR 0031). Scalars and bytes: CR LF is one Character,
            // and a combining mark joins the `}` before it into one.
            if source.tiles.unicodeScalars.contains(where: { "\n\r\u{2028}\u{2029}".unicodeScalars.contains($0) }) {
                throw fail("tiles", "must have no line break")
            }
            guard hasEachPlaceholderOnceInOrder(source.tiles) else {
                throw fail("tiles", "must have {z}, {x} and {y} once each, in that order, and no other { or }")
            }
            // Likewise any character a URL path does not keep as written (RFC 3986), which NSURL, through which
            // MapLibre makes its requests, percent-encodes; and the gateway reads a placeholder's digits greedily, so
            // a digit or placeholder right after one runs into it (ADR 0031).
            guard keepsItsPathAsWritten(source.tiles) else {
                throw fail("tiles", "must be ASCII, with only letters, digits, -._~!$&'()*+,;=:@/ and %XX in its path besides {z}, {x} and {y}")
            }
            guard separatesItsPlaceholders(source.tiles) else {
                throw fail("tiles", "must have no digit or placeholder right after {z}, {x} or {y}")
            }
            let probe = ["{z}", "{x}", "{y}"].reduce(source.tiles) { $0.replacingOccurrences(of: $1, with: "0") }
            guard isPlainHTTPS(probe) else { throw fail("tiles", urlReason) }
            guard isPlainHTTPS(source.tilejson), let tilejson = URL(string: source.tilejson) else { throw fail("tilejson", urlReason) }
            guard isOnHost(source.tiles, hosts) else { throw fail("tiles", hostReason) }
            guard isOnHost(source.tilejson, hosts) else { throw fail("tilejson", hostReason) }
            switch kind {
            case .terrain:
                if source.schema != "terrarium" { throw fail("schema", "must be terrarium") }
                if source.format != "webp", source.format != "png" { throw fail("format", "must be webp or png") }
            case .vector(let schema):
                if source.schema != schema { throw fail("schema", "must be \(schema)") }
                if source.format != "mvt" { throw fail("format", "must be mvt") }
            }
            guard source.minZoom >= 0, source.minZoom <= source.maxZoom else {
                throw fail("min_zoom", "must be between 0 and max_zoom, at most 22")
            }
            guard source.maxZoom <= 22 else { throw fail("max_zoom", "must be between 0 and max_zoom, at most 22") }
            if source.attribution.isEmpty { throw fail("attribution", "must not be empty") }
            if source.attribution.contains(where: \.isEmpty) { throw fail("attribution", "must not contain empty strings") }
            if case .terrain = kind, source.tileSize != 256, source.tileSize != 512 {
                throw fail("tile_size", "must be 256 or 512")
            }
            return TileSource(id: source.id, provider: source.provider, tiles: source.tiles, tilejson: tilejson,
                              schema: source.schema, format: source.format, tileSize: source.tileSize,
                              minZoom: source.minZoom, maxZoom: source.maxZoom, attribution: source.attribution)
        }
    }
}
