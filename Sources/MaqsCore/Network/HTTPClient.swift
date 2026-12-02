import Foundation

/// Small-document GETs with the package's User-Agent and conditional requests. Not for pack files.
///
/// A redirect is followed only to another https URL (`HTTPSOnlyRedirects`); a refused one is answered as its status.
struct HTTPClient: Sendable {
    enum Response: Sendable, Equatable {
        case ok(Data, etag: String?)
        case notModified
        case status(Int)
    }

    let session: URLSession
    let userAgent: String

    func get(_ url: URL, ifNoneMatch etag: String?) async throws -> Response {
        var request = URLRequest(url: url, cachePolicy: .useProtocolCachePolicy)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        let (data, response) = try await session.data(for: request, delegate: HTTPSOnlyRedirects())
        guard let http = response as? HTTPURLResponse else { return .status(0) }
        switch http.statusCode {
        case 200: return .ok(data, etag: http.value(forHTTPHeaderField: "ETag"))
        case 304: return .notModified
        default: return .status(http.statusCode)
        }
    }
}
