import Foundation

/// The redirect policy of `HTTPClient`, the manifest and `sources.json` fetches: a redirect is followed only to an
/// https URL with a host and no user name or password. The host may change, because GitHub answers
/// `releases/latest/download/manifest.json` with a redirect to its asset host. A refused redirect comes back as the
/// 3xx response, which the clients report as a network error with that status. MaqsUI's tile gateway has a stricter,
/// same-origin twin, `SameOriginRedirects`, since a tile provider has no reason to send the map to another host.
final class HTTPSOnlyRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard let url = request.url, Self.allows(url) else {
            logger.notice("document redirect refused: status \(response.statusCode, privacy: .public)")
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    private static func allows(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && !(url.host() ?? "").isEmpty && url.user() == nil && url.password() == nil
    }
}
