import Foundation
import Synchronization
import Testing
@testable import MaqsCore
import MaqsTestSupport

@Suite struct ManifestClientTests {
    let server = StubServer()
    let tmp: TemporaryDirectory
    let clock = Clock()

    final class Clock: Sendable {
        private let value = Mutex(Date(timeIntervalSince1970: 1_000_000))
        var now: Date { value.withLock { $0 } }
        func advance(_ seconds: TimeInterval) { value.withLock { $0 = $0.addingTimeInterval(seconds) } }
    }

    init() throws { tmp = try TemporaryDirectory() }

    func client(maxAge: Duration = .seconds(3_600)) -> ManifestClient {
        let http = HTTPClient(session: URLSession(configuration: server.configuration), userAgent: "Test/1 Maqs/0")
        return ManifestClient(http: http, cache: StorageLayout(root: tmp.url).manifest, url: Fixtures.manifestURL,
                              maxAge: maxAge, now: { [clock] in clock.now })
    }

    @Test("the first load fetches, caches the manifest and its etag, and records the fetch time")
    func firstLoad() async throws {
        try Fixtures.serveRelease(on: server)
        let loaded = try await client().load(policy: .ifStale)
        #expect(loaded.manifest.release == "data-ci")
        #expect(loaded.fetchedAt == clock.now)
        #expect(server.requests.count == 1)
        #expect(server.requests[0].value(forHTTPHeaderField: "User-Agent") == "Test/1 Maqs/0")
        #expect(server.requests[0].value(forHTTPHeaderField: "If-None-Match") == nil)
        let cached = try #require(StorageLayout(root: tmp.url).manifest.read())
        #expect(cached.meta.etag == "\"fixture-etag\"")
    }

    @Test("ifStale makes no request while the cache is fresh, and fetches once it is stale")
    func ifStale() async throws {
        try Fixtures.serveRelease(on: server)
        _ = try await client().load(policy: .ifStale)
        clock.advance(100)
        _ = try await client().load(policy: .ifStale)
        #expect(server.requests.count == 1)
        clock.advance(3_600)
        _ = try await client().load(policy: .ifStale)
        #expect(server.requests.count == 2)
    }

    @Test("always sends If-None-Match and a 304 keeps the manifest but refreshes the fetch time")
    func notModified() async throws {
        try Fixtures.serveRelease(on: server)
        _ = try await client().load(policy: .always)
        clock.advance(10)
        let second = try await client().load(policy: .always)
        #expect(server.requests.count == 2)
        #expect(server.requests[1].value(forHTTPHeaderField: "If-None-Match") == "\"fixture-etag\"")
        #expect(second.fetchedAt == clock.now)
        #expect(second.manifest.release == "data-ci")
        #expect(StorageLayout(root: tmp.url).manifest.read()?.meta.fetchedAt == clock.now)
    }

    @Test("a 429 is rateLimited and the cached manifest stays")
    func rateLimited() async throws {
        try Fixtures.serveRelease(on: server)
        _ = try await client().load(policy: .always)
        server.route(Fixtures.manifestURL, status: 429, body: Data())
        await #expect(throws: ManifestError.rateLimited) { _ = try await client().load(policy: .always) }
        #expect(client().cached()?.manifest.release == "data-ci")
    }

    @Test("a 500 is a network error with the status code")
    func serverError() async throws {
        server.route(Fixtures.manifestURL, status: 500, body: Data())
        await #expect(throws: ManifestError.network(statusCode: 500)) { _ = try await client().load(policy: .always) }
        #expect(client().cached() == nil)
    }

    @Test("a 304 with nothing cached is a network error with that status and caches nothing")
    func notModifiedWithoutCache() async throws {
        server.route(Fixtures.manifestURL, status: 304, body: Data())
        await #expect(throws: ManifestError.network(statusCode: 304)) { _ = try await client().load(policy: .always) }
        let cache = StorageLayout(root: tmp.url).manifest
        #expect(!FileManager.default.fileExists(atPath: cache.dataURL.path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: cache.metaURL.path(percentEncoded: false)))
    }

    @Test("a rejected body keeps the previous cached manifest")
    func rejectedBody() async throws {
        try Fixtures.serveRelease(on: server)
        _ = try await client().load(policy: .always)
        let bad = try Fixtures.manifestJSON { $0["manifest_version"] = 2 }
        server.route(Fixtures.manifestURL, body: bad)
        await #expect(throws: ManifestError.unsupportedVersion(2)) { _ = try await client().load(policy: .always) }
        #expect(client().cached()?.manifest.release == "data-ci")
    }

    @Test("a new client over the same directory starts from the cache")
    func persistence() async throws {
        try Fixtures.serveRelease(on: server)
        _ = try await client().load(policy: .always)
        let fresh = client()
        let cached = try #require(fresh.cached())
        #expect(cached.manifest.release == "data-ci")
        #expect(cached.fetchedAt == clock.now)
    }

    @Test("a cached manifest that no longer decodes is dropped, not served")
    func corruptCache() async throws {
        let document = StorageLayout(root: tmp.url).manifest
        try document.write(data: Data("nope".utf8), meta: .init(etag: nil, fetchedAt: clock.now))
        #expect(client().cached() == nil)
    }

    @Test("the session never sends no-cache")
    func noCacheHeader() async throws {
        try Fixtures.serveRelease(on: server)
        _ = try await client().load(policy: .always)
        #expect(server.requests[0].value(forHTTPHeaderField: "Cache-Control") == nil)
        #expect(server.requests[0].cachePolicy == .useProtocolCachePolicy)
    }

    @Test("a cache stamped in the future is stale")
    func futureStamp() async throws {
        try Fixtures.serveRelease(on: server)
        _ = try await client().load(policy: .ifStale)
        clock.advance(-3_600)
        _ = try await client().load(policy: .ifStale)
        #expect(server.requests.count == 2)
    }

    @Test("the age equal to maxAge is stale, just below it is fresh")
    func maxAgeBoundary() async throws {
        try Fixtures.serveRelease(on: server)
        _ = try await client().load(policy: .ifStale)
        clock.advance(3_599)
        _ = try await client().load(policy: .ifStale)
        #expect(server.requests.count == 1)
        clock.advance(1)
        _ = try await client().load(policy: .ifStale)
        #expect(server.requests.count == 2)
    }

    @Test("a corrupt cache is refetched without If-None-Match and overwritten")
    func corruptCacheRefetch() async throws {
        try Fixtures.serveRelease(on: server)
        let document = StorageLayout(root: tmp.url).manifest
        try document.write(data: Data("nope".utf8), meta: .init(etag: "\"fixture-etag\"", fetchedAt: clock.now))
        let loaded = try await client().load(policy: .always)
        #expect(loaded.manifest.release == "data-ci")
        #expect(server.requests[0].value(forHTTPHeaderField: "If-None-Match") == nil)
        #expect(client().cached()?.manifest.release == "data-ci")
    }

    @Test("a transport error is a network error without a status code")
    func transportError() async throws {
        server.route(Fixtures.manifestURL) { _ in StubResponse(transportError: .notConnectedToInternet) }
        await #expect(throws: ManifestError.network(statusCode: nil)) { _ = try await client().load(policy: .always) }
    }

    // MARK: Redirects

    /// Each target serves the real manifest, so a client that followed it would load it.
    @Test("a redirect that is not plain https is refused: the 3xx is a network error and nothing else is asked",
          arguments: ["http://github.com/lucavallin/maqs/releases/download/data-ci/manifest.json",
                      "https://u:p@objects.example/manifest.json",
                      "https://u@objects.example/manifest.json"])
    func refusedRedirect(_ location: String) async throws {
        let target = try #require(URL(string: location))
        server.route(Fixtures.manifestURL, status: 302, headers: ["Location": location], body: Data())
        server.route(target, body: try Fixtures.manifestData())
        await #expect(throws: ManifestError.network(statusCode: 302)) { _ = try await client().load(policy: .always) }
        #expect(server.requests.map(\.url) == [Fixtures.manifestURL])
        #expect(client().cached() == nil)
    }

    /// GitHub answers `releases/latest/download/manifest.json` with a redirect to its asset host.
    @Test("a redirect to another https host is followed and carries the User-Agent")
    func crossHostRedirect() async throws {
        let target = try #require(URL(string: "https://release-assets.githubusercontent.com/maqs/manifest.json"))
        server.route(Fixtures.manifestURL, status: 302, headers: ["Location": target.absoluteString], body: Data())
        server.route(target, headers: ["ETag": "\"asset-etag\""], body: try Fixtures.manifestData())
        let loaded = try await client().load(policy: .always)
        #expect(loaded.manifest.release == "data-ci")
        #expect(server.requests.map(\.url) == [Fixtures.manifestURL, target])
        #expect(server.requests.last?.value(forHTTPHeaderField: "User-Agent") == "Test/1 Maqs/0")
    }
}
