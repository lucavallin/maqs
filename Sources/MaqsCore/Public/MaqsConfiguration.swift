import Foundation

/// Everything an app tells `MaqsCore` once, when it creates its ``Maqs`` instance.
public struct MaqsConfiguration: Sendable {
    /// The layers this app needs. Only these are shown in the catalog and downloaded.
    public var layers: Set<Layer>
    /// An app-identifying `User-Agent` prefix such as `"MyApp/1.2 (iOS)"`. The package appends its own token.
    /// Free tile providers block generic agents; this is required, and ``Maqs/init(configuration:)`` throws
    /// ``MaqsError/invalidConfiguration(_:)`` when it is empty or only whitespace.
    public var userAgent: String
    /// `false` turns every online tile and DEM request off (ADR 0008): ``Maqs/onlineSources`` is then `nil`.
    /// `manifest.json` and `sources.json` fetches stay allowed; they carry no position.
    public var onlineTiles: Bool = true
    /// A background `URLSession` identifier. Set it on iOS so downloads survive suspension;
    /// `nil` uses a foreground session (macOS, tests).
    public var backgroundSessionIdentifier: String?
    /// Where the latest manifest is read from. Only this file is read through `latest`.
    public var manifestURL = Self.literalURL("https://github.com/lucavallin/maqs/releases/latest/download/manifest.json")
    /// Where the online providers file is read from. An app that serves its own file also has to add the hosts it names
    /// to ``tileHosts``; otherwise the file is refused and the map streams from the built-in provider.
    public var sourcesURL = Self.literalURL("https://raw.githubusercontent.com/lucavallin/maqs/main/config/sources.json")
    /// The servers ``sourcesURL`` may send the map to, each as it is written between `https://` and the next `/`: a
    /// lowercase host, with its port if it has one. A file that names any other is refused like a damaged one, and the
    /// last good copy or the built-in one stays in use. An app with a tile server of its own adds its host.
    public var tileHosts: Set<String> = Self.defaultTileHosts
    /// The storage root. `nil` means `Application Support/Maqs` in the app's container.
    public var storageDirectory: URL?
    /// How old a cached manifest may be before ``RefreshPolicy/ifStale`` fetches again.
    public var catalogMaxAge: Duration = .seconds(86_400)

    /// Test seam: a stub `URLProtocol` is injected through `protocolClasses`. Ignored for background sessions.
    var urlSessionConfiguration: URLSessionConfiguration = .default
    /// Test seam: the clock used for staleness.
    var now: @Sendable () -> Date = { Date() }

    /// The server in use, and one each for the basemap and the terrain that the file can move every app to without an
    /// update, should that one fail (ADR 0052). Only hosts where nobody else can publish files belong here.
    /// `config/schemas/sources.schema.json` has the same list.
    public static let defaultTileHosts: Set<String> = ["tiles.versatiles.org", "vector.openstreetmap.org", "tiles.mapterhorn.com"]

    /// Creates a configuration with the two required values; every other field has a default.
    public init(layers: Set<Layer>, userAgent: String) {
        self.layers = layers
        self.userAgent = userAgent
    }

    /// The full `User-Agent` header value: the app's string followed by the package token.
    package var fullUserAgent: String { "\(userAgent) \(MaqsVersion.userAgentToken)" }

    /// A default URL spelled in this file. A literal that is not a URL is a programming error, never input, and
    /// `MaqsConfigurationTests` pins both defaults, so a typo traps in the tests before it ships.
    private static func literalURL(_ literal: StaticString) -> URL {
        guard let url = URL(string: literal.description) else { preconditionFailure("not a URL: \(literal)") }
        return url
    }
}
