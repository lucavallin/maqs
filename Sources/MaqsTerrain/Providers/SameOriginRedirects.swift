import Foundation

/// The redirect policy of the online tile session: a redirect is followed only to the scheme, host and port of the
/// request it answers, so tiles come only from the host the app's `OnlineTerrainSource` names. A refused redirect comes
/// back as its 3xx, which `OnlineTileProvider` settles as a network failure.
///
/// MaqsUI's tile gateway has a twin of the same name and rule in `GatewayState.swift`, which this module cannot import.
/// MaqsCore's `HTTPSOnlyRedirects` is looser on purpose: the manifest and `sources.json` fetches may change host,
/// because GitHub sends a release download on to its asset host, but only to another https URL.
final class SameOriginRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard let from = task.originalRequest?.url, let to = request.url, Self.sameOrigin(from, to) else {
            logger.notice("online terrain redirect to another origin refused: status \(response.statusCode, privacy: .public)")
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    private static func sameOrigin(_ a: URL, _ b: URL) -> Bool {
        a.scheme?.lowercased() == b.scheme?.lowercased() && a.host()?.lowercased() == b.host()?.lowercased()
            && a.port == b.port
    }
}
