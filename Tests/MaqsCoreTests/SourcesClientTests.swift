import Foundation
import Synchronization
import Testing
@testable import MaqsCore
import MaqsTestSupport

@Suite struct SourcesClientTests {
    let server = StubServer()
    let tmp: TemporaryDirectory
    let url = URL(string: "https://raw.githubusercontent.com/lucavallin/maqs/main/config/sources.json")!
    let now = Date(timeIntervalSince1970: 5_000_000)
    let hosts = MaqsConfiguration.defaultTileHosts

    init() throws { tmp = try TemporaryDirectory() }

    func client(at date: Date? = nil, hosts: Set<String> = MaqsConfiguration.defaultTileHosts) -> SourcesClient {
        let stamp = date ?? now
        return SourcesClient(http: HTTPClient(session: URLSession(configuration: server.configuration), userAgent: "T Maqs/0"),
                             cache: StorageLayout(root: tmp.url).sources, url: url, bundled: SourcesClient.bundledURL,
                             hosts: hosts, maxAge: .seconds(3_600), now: { stamp })
    }

    /// The bundled document with one source entry changed (or a top-level key, when `layer` is nil).
    func bundledData(layer: String = "terrain", _ change: (inout [String: Any]) -> Void) throws -> Data {
        var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: SourcesClient.bundledURL)) as? [String: Any])
        var layers = try #require(object["layers"] as? [String: [[String: Any]]])
        var entries = try #require(layers[layer])
        try #require(!entries.isEmpty)
        change(&entries[0])
        layers[layer] = entries
        object["layers"] = layers
        return try JSONSerialization.data(withJSONObject: object)
    }

    @Test("with nothing cached the bundled copy is served, without a request")
    func bundledFallback() throws {
        let sources = try #require(client().current())
        #expect(sources.version == 1)
        #expect(sources.basemap.first?.id == "versatiles-osm")
        #expect(sources.basemap.first?.schema == "shortbread-1.0")
        #expect(sources.terrain.first?.tileSize == 512)
        #expect(sources.terrain.first?.maxZoom == 12)
        #expect(sources.terrain.first?.attribution == ["© Mapterhorn"])
        #expect(sources.basemap.first?.attribution == ["© OpenStreetMap contributors"])
        let landcover = try #require(sources.landcover.first)
        #expect(landcover.id == "versatiles-landcover")
        #expect(landcover.schema == "versatiles-landcover-1.0" && landcover.format == "mvt")
        #expect(landcover.maxZoom == 10 && landcover.tileSize == nil)
        #expect(landcover.attribution == ["© OpenStreetMap contributors", "ESA WorldCover 2021 (CC BY 4.0)"])
        #expect(server.requests.isEmpty)
    }

    @Test("a document from before land cover decodes with no land cover source")
    func withoutLandcover() throws {
        var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: SourcesClient.bundledURL)) as? [String: Any])
        var layers = try #require(object["layers"] as? [String: Any])
        layers["landcover"] = nil
        object["layers"] = layers
        let sources = try SourcesDocument.decode(JSONSerialization.data(withJSONObject: object), hosts: hosts)
        #expect(sources.landcover.isEmpty)
        #expect(sources.basemap.first?.id == "versatiles-osm")
    }

    @Test("refresh fetches, caches, and the cached copy is preferred to the bundled one")
    func refresh() async throws {
        server.route(url, headers: ["ETag": "\"s1\""], body: try bundledData(layer: "basemap") { $0["id"] = "versatiles-osm-next" })
        let refreshed = try await client().refresh(policy: .always)
        #expect(refreshed.basemap.first?.id == "versatiles-osm-next")
        #expect(client().current()?.basemap.first?.id == "versatiles-osm-next")
    }

    @Test("an unsupported sources_version is a typed error and the last good copy stays")
    func unsupported() async throws {
        var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: SourcesClient.bundledURL)) as? [String: Any])
        object["sources_version"] = 7
        server.route(url, body: try JSONSerialization.data(withJSONObject: object))
        await #expect(throws: SourcesError.unsupportedVersion(7)) { _ = try await client().refresh(policy: .always) }
        #expect(client().current()?.basemap.first?.id == "versatiles-osm")
    }

    @Test("a 304 keeps the cache; a 500 is a network error")
    func statuses() async throws {
        server.route(url, headers: ["ETag": "\"s1\""], body: try Data(contentsOf: SourcesClient.bundledURL))
        _ = try await client().refresh(policy: .always)
        server.route(url) { request in
            request.value(forHTTPHeaderField: "If-None-Match") == "\"s1\"" ? StubResponse(status: 304) : StubResponse(status: 500)
        }
        _ = try await client().refresh(policy: .always)
        server.route(url, status: 500, body: Data())
        await #expect(throws: SourcesError.network(statusCode: 500)) { _ = try await client().refresh(policy: .always) }
    }

    @Test("a 304 with nothing cached is a network error with that status and caches nothing")
    func notModifiedWithoutCache() async throws {
        server.route(url, status: 304, body: Data())
        await #expect(throws: SourcesError.network(statusCode: 304)) { _ = try await client().refresh(policy: .always) }
        let cache = StorageLayout(root: tmp.url).sources
        #expect(!FileManager.default.fileExists(atPath: cache.dataURL.path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: cache.metaURL.path(percentEncoded: false)))
    }

    @Test("a 304 persists the new fetch date")
    func notModifiedStamps() async throws {
        server.route(url, headers: ["ETag": "\"s1\""], body: try Data(contentsOf: SourcesClient.bundledURL))
        _ = try await client().refresh(policy: .always)
        server.route(url, status: 304, body: Data())
        let later = now.addingTimeInterval(500)
        _ = try await client(at: later).refresh(policy: .always)
        #expect(StorageLayout(root: tmp.url).sources.read()?.meta.fetchedAt == later)
    }

    @Test("ifStale serves a fresh cache without a request, and treats a future-stamped cache as stale")
    func freshness() async throws {
        server.route(url, headers: ["ETag": "\"s1\""], body: try Data(contentsOf: SourcesClient.bundledURL))
        _ = try await client().refresh(policy: .always)
        _ = try await client(at: now.addingTimeInterval(100)).refresh(policy: .ifStale)
        #expect(server.requests.count == 1)
        _ = try await client(at: now.addingTimeInterval(-100)).refresh(policy: .ifStale)
        #expect(server.requests.count == 2)
        _ = try await client(at: now.addingTimeInterval(3_600)).refresh(policy: .ifStale)
        #expect(server.requests.count == 2 + 1)
    }

    @Test("a transport error is a network error without a status code")
    func transport() async throws {
        server.route(url) { _ in StubResponse(transportError: .notConnectedToInternet) }
        await #expect(throws: SourcesError.network(statusCode: nil)) { _ = try await client().refresh(policy: .always) }
    }

    @Test("a cancelled request is a CancellationError, not a network error")
    func cancelled() async throws {
        server.route(url) { _ in StubResponse(transportError: .cancelled) }
        await #expect(throws: CancellationError.self) { _ = try await client().refresh(policy: .always) }
    }

    @Test("a redirect to plain http is refused as a network error with its status, and the last good copy stays")
    func refusedRedirect() async throws {
        let target = try #require(URL(string: "http://raw.githubusercontent.com/lucavallin/maqs/main/config/sources.json"))
        server.route(url, status: 302, headers: ["Location": target.absoluteString], body: Data())
        server.route(target, body: try bundledData(layer: "basemap") { $0["id"] = "versatiles-osm-next" })
        await #expect(throws: SourcesError.network(statusCode: 302)) { _ = try await client().refresh(policy: .always) }
        #expect(server.requests.map(\.url) == [url])
        #expect(client().current()?.basemap.first?.id == "versatiles-osm")
    }

    @Test("a redirect to another https host is followed and carries the User-Agent")
    func crossHostRedirect() async throws {
        let target = try #require(URL(string: "https://mirror.example/maqs/config/sources.json"))
        server.route(url, status: 301, headers: ["Location": target.absoluteString], body: Data())
        server.route(target, body: try bundledData(layer: "basemap") { $0["id"] = "versatiles-osm-next" })
        let refreshed = try await client().refresh(policy: .always)
        #expect(refreshed.basemap.first?.id == "versatiles-osm-next")
        #expect(server.requests.map(\.url) == [url, target])
        #expect(server.requests.last?.value(forHTTPHeaderField: "User-Agent") == "T Maqs/0")
    }

    struct Invalid: Sendable, CustomTestStringConvertible {
        let name: String
        let layer: String
        let change: @Sendable (inout [String: Any]) -> Void
        let message: String
        var testDescription: String { name }
    }

    static let invalidCases: [Invalid] = [
        .init(name: "http tiles", layer: "terrain", change: { $0["tiles"] = "http://t.example/{z}/{x}/{y}" },
              message: "terrain.[0].tiles: must be https and contain {z}, {x} and {y}"),
        .init(name: "tiles without {y}", layer: "basemap", change: { $0["tiles"] = "https://t.example/{z}/{x}" },
              message: "basemap.[0].tiles: must be https and contain {z}, {x} and {y}"),
        .init(name: "http tilejson", layer: "basemap", change: { $0["tilejson"] = "http://t.example/tiles.json" },
              message: "basemap.[0].tilejson: must be an https URL with a host and no credentials"),
        .init(name: "negative min zoom", layer: "basemap", change: { $0["min_zoom"] = -1 },
              message: "basemap.[0].min_zoom: must be between 0 and max_zoom, at most 22"),
        .init(name: "min above max", layer: "basemap", change: { $0["min_zoom"] = 15 },
              message: "basemap.[0].min_zoom: must be between 0 and max_zoom, at most 22"),
        .init(name: "max above 22", layer: "terrain", change: { $0["max_zoom"] = 23 },
              message: "terrain.[0].max_zoom: must be between 0 and max_zoom, at most 22"),
        .init(name: "empty id", layer: "basemap", change: { $0["id"] = "" }, message: "basemap.[0].id: must not be empty"),
        .init(name: "empty provider", layer: "terrain", change: { $0["provider"] = "" }, message: "terrain.[0].provider: must not be empty"),
        .init(name: "no attribution", layer: "basemap", change: { $0["attribution"] = [String]() },
              message: "basemap.[0].attribution: must not be empty"),
        .init(name: "empty attribution string", layer: "terrain", change: { $0["attribution"] = [""] },
              message: "terrain.[0].attribution: must not contain empty strings"),
        .init(name: "missing tile size", layer: "terrain", change: { $0["tile_size"] = nil },
              message: "terrain.[0].tile_size: must be 256 or 512"),
        .init(name: "odd tile size", layer: "terrain", change: { $0["tile_size"] = 300 },
              message: "terrain.[0].tile_size: must be 256 or 512"),
        .init(name: "uppercase placeholder", layer: "basemap", change: { $0["tiles"] = "https://t.example/{Z}/{x}/{y}" },
              message: "basemap.[0].tiles: must be https and contain {z}, {x} and {y}"),
        .init(name: "tiles without host", layer: "basemap", change: { $0["tiles"] = "https:///{z}/{x}/{y}" },
              message: "basemap.[0].tiles: must be an https URL with a host and no credentials"),
        .init(name: "tiles with credentials", layer: "terrain", change: { $0["tiles"] = "https://u:p@t.example/{z}/{x}/{y}" },
              message: "terrain.[0].tiles: must be an https URL with a host and no credentials"),
        // {z} in the host would pass the check on the URL with the placeholders replaced (ADR 0031).
        .init(name: "{z} in the tiles host", layer: "basemap", change: { $0["tiles"] = "https://{z}.t.example/{z}/{x}/{y}" },
              message: "basemap.[0].tiles: must have no { in its host"),
        .init(name: "{s} in the tiles host", layer: "terrain", change: { $0["tiles"] = "https://{s}.t.example/{z}/{x}/{y}" },
              message: "terrain.[0].tiles: must have no { in its host"),
        // U+0600 is a prepend mark, so it and the { after it make one Character.
        .init(name: "{ joined to a prepend mark in the tiles host", layer: "basemap",
              change: { $0["tiles"] = "https://a\u{600}{z}.t.example/{z}/{x}/{y}" },
              message: "basemap.[0].tiles: must have no { in its host"),
        // The map's tile gateway takes a request with a query or fragment for no tile, so such a
        // template's tiles would be fetched online inside an installed region (ADR 0031).
        .init(name: "a query after the tiles host", layer: "basemap", change: { $0["tiles"] = "https://t-1.example?z={z}&x={x}&y={y}" },
              message: "basemap.[0].tiles: must have no ? or #"),
        .init(name: "a fragment after the tiles host", layer: "basemap", change: { $0["tiles"] = "https://t-1.example#{z}/{x}/{y}" },
              message: "basemap.[0].tiles: must have no ? or #"),
        .init(name: "a query after {y}", layer: "terrain", change: { $0["tiles"] = "https://t.example/{z}/{x}/{y}.webp?key=1" },
              message: "terrain.[0].tiles: must have no ? or #"),
        .init(name: "a fragment between the placeholders", layer: "landcover", change: { $0["tiles"] = "https://t.example/{z}/{x}#/{y}" },
              message: "landcover.[0].tiles: must have no ? or #"),
        // A combining mark makes one Character with the ? or # before it.
        .init(name: "? joined to a combining mark", layer: "basemap",
              change: { $0["tiles"] = "https://t.example?\u{301}z={z}&x={x}&y={y}" },
              message: "basemap.[0].tiles: must have no ? or #"),
        .init(name: "# joined to an enclosing mark", layer: "terrain",
              change: { $0["tiles"] = "https://t.example/{z}/{x}/{y}#\u{20DD}" },
              message: "terrain.[0].tiles: must have no ? or #"),
        // The gateway matches a template literally, while a tile URL carries a line break
        // percent-encoded, so it would never route these either (ADR 0031). CR LF is one Character.
        .init(name: "LF after {y}", layer: "basemap", change: { $0["tiles"] = "https://t.example/{z}/{x}/{y}\n" },
              message: "basemap.[0].tiles: must have no line break"),
        .init(name: "CR LF after {y}", layer: "terrain", change: { $0["tiles"] = "https://t.example/{z}/{x}/{y}\r\n.webp" },
              message: "terrain.[0].tiles: must have no line break"),
        .init(name: "U+2028 before {x}", layer: "landcover", change: { $0["tiles"] = "https://t.example/{z}/\u{2028}{x}/{y}" },
              message: "landcover.[0].tiles: must have no line break"),
        .init(name: "U+2029 before {z}", layer: "basemap", change: { $0["tiles"] = "https://t.example/\u{2029}{z}/{x}/{y}" },
              message: "basemap.[0].tiles: must have no line break"),
        // The gateway takes a URL whose placeholders repeat for no tile, and a tile URL carries any
        // other { or } percent-encoded, so it would never route these (ADR 0031).
        .init(name: "{z} twice", layer: "basemap", change: { $0["tiles"] = "https://t.example/{z}/{z}/{x}/{y}" },
              message: "basemap.[0].tiles: must have {z}, {x} and {y} once each, in that order, and no other { or }"),
        .init(name: "{y} again after {y}", layer: "terrain", change: { $0["tiles"] = "https://t.example/{z}/{x}/{y}/{y}.webp" },
              message: "terrain.[0].tiles: must have {z}, {x} and {y} once each, in that order, and no other { or }"),
        .init(name: "placeholders out of order", layer: "landcover", change: { $0["tiles"] = "https://t.example/{x}/{z}/{y}" },
              message: "landcover.[0].tiles: must have {z}, {x} and {y} once each, in that order, and no other { or }"),
        .init(name: "another placeholder in the path", layer: "basemap", change: { $0["tiles"] = "https://t.example/{s}/{z}/{x}/{y}" },
              message: "basemap.[0].tiles: must have {z}, {x} and {y} once each, in that order, and no other { or }"),
        .init(name: "a stray }", layer: "terrain", change: { $0["tiles"] = "https://t.example/{z}/{x}/{y}}" },
              message: "terrain.[0].tiles: must have {z}, {x} and {y} once each, in that order, and no other { or }"),
        .init(name: "a stray {", layer: "landcover", change: { $0["tiles"] = "https://t.example/{{z}/{x}/{y}" },
              message: "landcover.[0].tiles: must have {z}, {x} and {y} once each, in that order, and no other { or }"),
        // A combining mark makes one Character with the } before it, hiding that {z} from a search by Character.
        .init(name: "a repeated {z} joined to a combining mark", layer: "basemap",
              change: { $0["tiles"] = "https://t.example/{z}\u{301}/{z}/{x}/{y}" },
              message: "basemap.[0].tiles: must have {z}, {x} and {y} once each, in that order, and no other { or }"),
        // The gateway matches the rest of a template literally, while NSURL, through which MapLibre makes its
        // requests, writes these characters percent-encoded in a tile URL, and the gateway reads a
        // placeholder's digits greedily, so a digit or placeholder right after one runs into it (ADR 0031).
        .init(name: "a space in the path", layer: "basemap", change: { $0["tiles"] = "https://t.example/a b/{z}/{x}/{y}" },
              message: "basemap.[0].tiles: must be ASCII, with only letters, digits, -._~!$&'()*+,;=:@/ and %XX in its path besides {z}, {x} and {y}"),
        .init(name: "a non-ASCII letter in the path", layer: "terrain", change: { $0["tiles"] = "https://t.example/caf\u{E9}/{z}/{x}/{y}" },
              message: "terrain.[0].tiles: must be ASCII, with only letters, digits, -._~!$&'()*+,;=:@/ and %XX in its path besides {z}, {x} and {y}"),
        .init(name: "a combining mark after the host's /", layer: "basemap", change: { $0["tiles"] = "https://t.example/\u{301}{z}/{x}/{y}" },
              message: "basemap.[0].tiles: must be ASCII, with only letters, digits, -._~!$&'()*+,;=:@/ and %XX in its path besides {z}, {x} and {y}"),
        .init(name: "a non-ASCII host", layer: "landcover", change: { $0["tiles"] = "https://t\u{E9}.example/{z}/{x}/{y}" },
              message: "landcover.[0].tiles: must be ASCII, with only letters, digits, -._~!$&'()*+,;=:@/ and %XX in its path besides {z}, {x} and {y}"),
        .init(name: "angle brackets in the path", layer: "basemap", change: { $0["tiles"] = "https://t.example/<{z}>/{x}/{y}" },
              message: "basemap.[0].tiles: must be ASCII, with only letters, digits, -._~!$&'()*+,;=:@/ and %XX in its path besides {z}, {x} and {y}"),
        .init(name: "a % without hex digits", layer: "terrain", change: { $0["tiles"] = "https://t.example/a%zz/{z}/{x}/{y}" },
              message: "terrain.[0].tiles: must be ASCII, with only letters, digits, -._~!$&'()*+,;=:@/ and %XX in its path besides {z}, {x} and {y}"),
        .init(name: "a % cut short at the end", layer: "basemap", change: { $0["tiles"] = "https://t.example/{z}/{x}/{y}%4" },
              message: "basemap.[0].tiles: must be ASCII, with only letters, digits, -._~!$&'()*+,;=:@/ and %XX in its path besides {z}, {x} and {y}"),
        .init(name: "a digit after {y}", layer: "basemap", change: { $0["tiles"] = "https://t.example/{z}/{x}/{y}2x.png" },
              message: "basemap.[0].tiles: must have no digit or placeholder right after {z}, {x} or {y}"),
        .init(name: "a digit after {z}", layer: "terrain", change: { $0["tiles"] = "https://t.example/{z}0/{x}/{y}" },
              message: "terrain.[0].tiles: must have no digit or placeholder right after {z}, {x} or {y}"),
        .init(name: "{x} right after {z}", layer: "landcover", change: { $0["tiles"] = "https://t.example/{z}{x}/{y}" },
              message: "landcover.[0].tiles: must have no digit or placeholder right after {z}, {x} or {y}"),
        .init(name: "tilejson with credentials", layer: "terrain", change: { $0["tilejson"] = "https://u@t.example/tiles.json" },
              message: "terrain.[0].tilejson: must be an https URL with a host and no credentials"),
        .init(name: "tilejson without host", layer: "basemap", change: { $0["tilejson"] = "https:///tiles.json" },
              message: "basemap.[0].tilejson: must be an https URL with a host and no credentials"),
        .init(name: "id not kebab-case", layer: "basemap", change: { $0["id"] = "Versa_Tiles" },
              message: "basemap.[0].id: must be lowercase kebab-case"),
        .init(name: "id in uppercase", layer: "basemap", change: { $0["id"] = "VersaTiles" },
              message: "basemap.[0].id: must be lowercase kebab-case"),
        .init(name: "id with a non-ASCII letter", layer: "basemap", change: { $0["id"] = "versatiles-osm\u{E9}" },
              message: "basemap.[0].id: must be lowercase kebab-case"),
        .init(name: "id with a combining mark", layer: "terrain", change: { $0["id"] = "mapterhorne\u{301}" },
              message: "terrain.[0].id: must be lowercase kebab-case"),
        .init(name: "id with a full-width letter", layer: "terrain", change: { $0["id"] = "\u{FF4D}apterhorn" },
              message: "terrain.[0].id: must be lowercase kebab-case"),
        .init(name: "id with a leading hyphen", layer: "basemap", change: { $0["id"] = "-versatiles" },
              message: "basemap.[0].id: must be lowercase kebab-case"),
        .init(name: "id with a trailing hyphen", layer: "basemap", change: { $0["id"] = "versatiles-" },
              message: "basemap.[0].id: must be lowercase kebab-case"),
        .init(name: "id with a doubled hyphen", layer: "landcover", change: { $0["id"] = "versatiles--landcover" },
              message: "landcover.[0].id: must be lowercase kebab-case"),
        .init(name: "basemap schema", layer: "basemap", change: { $0["schema"] = "terrarium" },
              message: "basemap.[0].schema: must be shortbread-1.0"),
        .init(name: "basemap format", layer: "basemap", change: { $0["format"] = "png" },
              message: "basemap.[0].format: must be mvt"),
        .init(name: "terrain schema", layer: "terrain", change: { $0["schema"] = "shortbread-1.0" },
              message: "terrain.[0].schema: must be terrarium"),
        .init(name: "terrain format", layer: "terrain", change: { $0["format"] = "mvt" },
              message: "terrain.[0].format: must be webp or png"),
        .init(name: "landcover schema", layer: "landcover", change: { $0["schema"] = "shortbread-1.0" },
              message: "landcover.[0].schema: must be versatiles-landcover-1.0"),
        .init(name: "landcover format", layer: "landcover", change: { $0["format"] = "png" },
              message: "landcover.[0].format: must be mvt"),
        .init(name: "landcover http tiles", layer: "landcover", change: { $0["tiles"] = "http://t.example/{z}/{x}/{y}" },
              message: "landcover.[0].tiles: must be https and contain {z}, {x} and {y}"),
        // Only the decoder catches these two, so their path is the decoder's, from the document's root.
        .init(name: "missing provider", layer: "terrain", change: { $0["provider"] = nil },
              message: "layers.terrain.[0]: missing provider"),
        .init(name: "min zoom as a string", layer: "basemap", change: { $0["min_zoom"] = "0" },
              message: "layers.basemap.[0].min_zoom: wrong type"),
    ]

    @Test("an empty layer list is rejected", arguments: ["basemap", "terrain", "landcover"])
    func emptyLayer(_ layer: String) throws {
        var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: SourcesClient.bundledURL)) as? [String: Any])
        var layers = try #require(object["layers"] as? [String: [[String: Any]]])
        layers[layer] = []
        object["layers"] = layers
        let data = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: SourcesError.invalid("\(layer): must not be empty")) { try SourcesDocument.decode(data, hosts: hosts) }
    }

    @Test("a kebab-case source id longer than a pack id's 64 characters is accepted, as the schema sets no limit")
    func longSourceID() throws {
        let id = Array(repeating: "versatiles", count: 9).joined(separator: "-")
        try #require(id.count > 64)
        let data = try bundledData(layer: "basemap") { $0["id"] = id }
        #expect(try SourcesDocument.decode(data, hosts: hosts).basemap.first?.id == id)
    }

    @Test("a tiles template whose placeholders follow the host's end is accepted", arguments: [
        "https://t-1.example/{z}/{x}/{y}",
    ])
    func placeholdersAfterHost(_ tiles: String) throws {
        let data = try bundledData(layer: "basemap") { $0["tiles"] = tiles }
        #expect(try SourcesDocument.decode(data, hosts: ["t-1.example", "tiles.versatiles.org"]).basemap.first?.tiles == tiles)
    }

    @Test("a tiles template with text before, between and after its placeholders is accepted", arguments: [
        "https://t.example/v1/{z}-{x}/{y}@2x.webp",
        "https://t.example/{z}/{x}/{y}.png",
        "https://t.example/A-Z_a.z~!$&'()*+,;=:@/%2F%7e%41/{z}/{x}/{y}",
        "https://t.example/{z}/{x}/{y}%41",
    ])
    func textAroundPlaceholders(_ tiles: String) throws {
        let data = try bundledData(layer: "terrain") { $0["tiles"] = tiles }
        #expect(try SourcesDocument.decode(data, hosts: ["t.example", "tiles.versatiles.org"]).terrain.first?.tiles == tiles)
    }

    @Test("a corrupt cached file falls back to the bundled copy and a refresh overwrites it without If-None-Match")
    func corruptCache() async throws {
        let cache = StorageLayout(root: tmp.url).sources
        try cache.write(data: Data("{not json".utf8), meta: .init(etag: "\"old\"", fetchedAt: now))
        #expect(client().current()?.basemap.first?.id == "versatiles-osm")
        server.route(url, headers: ["ETag": "\"s2\""], body: try Data(contentsOf: SourcesClient.bundledURL))
        _ = try await client().refresh(policy: .always)
        #expect(server.requests[0].value(forHTTPHeaderField: "If-None-Match") == nil)
        #expect(cache.read()?.meta.etag == "\"s2\"")
        #expect(try SourcesDocument.decode(#require(cache.read()).data, hosts: hosts).version == 1)
    }

    @Test("a document that breaks the schema is rejected naming the field only", arguments: invalidCases)
    func invalid(_ testCase: Invalid) throws {
        let data = try bundledData(layer: testCase.layer, testCase.change)
        #expect(throws: SourcesError.invalid(testCase.message)) { try SourcesDocument.decode(data, hosts: hosts) }
    }

    // MARK: Hosts (ADR 0052)

    @Test("tiles from a host that is not on the list are refused, however close its name comes", arguments: [
        "t.example", "tiles.versatiles.org.t.example", "xtiles.versatiles.org", "versatiles.org", "tiles.versatiles.org.",
        "Tiles.VersaTiles.org", "tiles.versatiles.org:8443", "tiles.versatiles.org%2Et.example",
        "tiles.versatiles.org\\", "127.0.0.1",
    ])
    func unknownTilesHost(_ host: String) throws {
        let data = try bundledData(layer: "basemap") { $0["tiles"] = "https://\(host)/{z}/{x}/{y}" }
        #expect(throws: SourcesError.self) { try SourcesDocument.decode(data, hosts: hosts) }
    }

    @Test("the refusal names the field and not the host")
    func unknownHostMessage() throws {
        let tiles = try bundledData(layer: "landcover") { $0["tiles"] = "https://t.example/{z}/{x}/{y}" }
        #expect(throws: SourcesError.invalid("landcover.[0].tiles: host not allowed")) { try SourcesDocument.decode(tiles, hosts: hosts) }
        let tilejson = try bundledData(layer: "terrain") { $0["tilejson"] = "https://t.example/tiles.json" }
        #expect(throws: SourcesError.invalid("terrain.[0].tilejson: host not allowed")) {
            try SourcesDocument.decode(tilejson, hosts: hosts)
        }
    }

    @Test("a tilejson URL whose host ends before the first / is refused", arguments: [
        "https://tiles.versatiles.org?@t.example/tiles.json", "https://tiles.versatiles.org#.t.example/tiles.json",
        "https://tiles.versatiles.org",
    ])
    func tilejsonHost(_ tilejson: String) throws {
        let data = try bundledData(layer: "basemap") { $0["tilejson"] = tilejson }
        #expect(throws: SourcesError.self) { try SourcesDocument.decode(data, hosts: hosts) }
    }

    @Test("every host on the list can be moved to with sources.json alone", arguments: MaqsConfiguration.defaultTileHosts.sorted())
    func listedHost(_ host: String) async throws {
        let tiles = "https://\(host)/v1/{z}/{x}/{y}"
        server.route(url, body: try bundledData(layer: "basemap") {
            $0["tiles"] = tiles
            $0["tilejson"] = "https://\(host)/tiles.json"
        })
        _ = try await client().refresh(policy: .always)
        #expect(client().current()?.basemap.first?.tiles == tiles)
    }

    /// What a refresh can be answered with that must not reach the map.
    enum Bad: String, CaseIterable, CustomTestStringConvertible {
        case unknownHost = "another host", http = "plain http", malformed = "not JSON", truncated = "a truncated file", empty = "an empty file"
        var testDescription: String { rawValue }
    }

    func body(_ bad: Bad) throws -> Data {
        let good = try Data(contentsOf: SourcesClient.bundledURL)
        return switch bad {
        case .unknownHost: try bundledData(layer: "basemap") { $0["tiles"] = "https://t.example/{z}/{x}/{y}" }
        case .http: try bundledData(layer: "basemap") { $0["tiles"] = "http://tiles.versatiles.org/tiles/osm/{z}/{x}/{y}" }
        case .malformed: Data("<html>not found</html>".utf8)
        case .truncated: good.prefix(good.count / 2)
        case .empty: Data()
        }
    }

    @Test("with nothing cached, a file that is refused leaves the built-in server and caches nothing", arguments: Bad.allCases)
    func refusedFile(_ bad: Bad) async throws {
        server.route(url, headers: ["ETag": "\"bad\""], body: try body(bad))
        await #expect(throws: SourcesError.self) { _ = try await client().refresh(policy: .always) }
        #expect(client().current()?.basemap.first?.tiles == "https://tiles.versatiles.org/tiles/osm/{z}/{x}/{y}")
        #expect(StorageLayout(root: tmp.url).sources.read() == nil)
    }

    @Test("a file that is refused leaves the last good copy", arguments: Bad.allCases)
    func refusedFileAfterAGoodOne(_ bad: Bad) async throws {
        server.route(url, body: try bundledData(layer: "basemap") { $0["id"] = "versatiles-osm-next" })
        _ = try await client().refresh(policy: .always)
        server.route(url, body: try body(bad))
        await #expect(throws: SourcesError.self) { _ = try await client().refresh(policy: .always) }
        #expect(client().current()?.basemap.first?.id == "versatiles-osm-next")
    }

    @Test("a cached copy that is refused now is not used, and the next refresh replaces it", arguments: Bad.allCases)
    func refusedCache(_ bad: Bad) async throws {
        let cache = StorageLayout(root: tmp.url).sources
        try cache.write(data: try body(bad), meta: .init(etag: "\"old\"", fetchedAt: now))
        #expect(client().current()?.basemap.first?.tiles == "https://tiles.versatiles.org/tiles/osm/{z}/{x}/{y}")
        server.route(url, headers: ["ETag": "\"s2\""], body: try Data(contentsOf: SourcesClient.bundledURL))
        _ = try await client().refresh(policy: .ifStale)
        #expect(server.requests.first?.value(forHTTPHeaderField: "If-None-Match") == nil)
        #expect(cache.read()?.meta.etag == "\"s2\"")
    }

    @Test("an app that serves its own tiles names its host")
    func ownHost() async throws {
        let tiles = "https://tiles.mine.example:8443/{z}/{x}/{y}"
        server.route(url, body: try bundledData(layer: "basemap") { $0["tiles"] = tiles })
        let client = client(hosts: MaqsConfiguration.defaultTileHosts.union(["tiles.mine.example:8443"]))
        #expect(try await client.refresh(policy: .always).basemap.first?.tiles == tiles)
    }

    @Test("the built-in copy is used whatever hosts the app allows")
    func builtInCopyWithOtherHosts() {
        #expect(client(hosts: ["tiles.mine.example"]).current()?.basemap.first?.id == "versatiles-osm")
    }

    #if os(macOS)
    /// CI checks sources.json against the schema, so a host only one side knows would pass CI and be refused by every
    /// app, or the other way round.
    @Test("the schema allows the same hosts, in tiles and in tilejson")
    func schemaHosts() throws {
        let root = (0..<3).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }
        let data = try Data(contentsOf: root.appending(path: "config/schemas/sources.schema.json"))
        let schema = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let common = try #require((schema["$defs"] as? [String: Any])?["common"] as? [String: Any])
        let properties = try #require(common["properties"] as? [String: [String: Any]])
        for field in ["tiles", "tilejson"] {
            let pattern = try #require(properties[field]?["pattern"] as? String)
            let match = try #require(pattern.firstMatch(of: /^\^https:\/\/\(\?:([^)]*)\)\//))
            let listed = match.1.split(separator: "|").map { String($0).replacing("\\.", with: ".") }
            #expect(Set(listed) == hosts, "\(field)")
        }
    }
    #endif

    @Test("the built-in copy needs only the default hosts")
    func bundledHosts() throws {
        #expect(throws: Never.self) { try SourcesDocument.decode(Data(contentsOf: SourcesClient.bundledURL), hosts: hosts) }
    }
}
