import Foundation
import Synchronization

/// One scripted HTTP response.
///
/// A 3xx other than 304 with a `Location` header is a redirect, as in HTTP: the session's delegate decides whether to
/// follow it. A followed redirect is a new request to this server; a refused one comes back as the response.
public struct StubResponse: Sendable {
    /// The HTTP status code.
    public var status: Int
    /// The response headers; the stub adds `Content-Length` from `body`.
    public var headers: [String: String]
    /// The response body, delivered in one piece.
    public var body: Data
    /// When set, the request fails at the transport level with this error instead of getting a response.
    public var transportError: URLError.Code?
    /// Seconds to wait before the response (or the transport error) is delivered; a task cancelled meanwhile gets nothing.
    public var delay: TimeInterval
    /// When set, the response is held until the test releases the gate, however long that takes.
    public var gate: StubGate?
    /// Whether URLSession may store the response in its cache, as its headers allow. Off, so that no test finds what
    /// another left there.
    public var isCacheable = false
    /// Creates a response; every field has a default, a 200 with no headers and an empty body.
    public init(status: Int = 200, headers: [String: String] = [:], body: Data = Data(), transportError: URLError.Code? = nil,
                delay: TimeInterval = 0, gate: StubGate? = nil) {
        self.status = status; self.headers = headers; self.body = body; self.transportError = transportError; self.delay = delay
        self.gate = gate
    }
}

/// Routes requests of one `URLSession` to scripted responses, with no network.
///
/// Each server has an id that travels in an `X-Maqs-Stub` header added by its `configuration`, so tests
/// running in parallel never see each other's routes. Download tasks and data tasks both go through it.
public final class StubServer: Sendable {
    /// Answers one request to a routed URL.
    public typealias Handler = @Sendable (URLRequest) -> StubResponse

    /// The value of the `X-Maqs-Stub` header that sends a request to this server.
    public let id = UUID().uuidString
    private let routes = Mutex<[String: Handler]>([:])
    private let seen = Mutex<[URLRequest]>([])

    /// Creates a server with no routes and registers it in the process-wide table the stub protocol reads, which keeps
    /// it for the rest of the run.
    public init() { StubURLProtocol.register(self) }
    deinit { StubURLProtocol.unregister(id) }

    /// Scripts the response for an absolute URL (query string included).
    public func route(_ url: URL, _ handler: @escaping Handler) {
        routes.withLock { $0[url.absoluteString] = handler }
    }

    /// Scripts a fixed response for an absolute URL.
    public func route(_ url: URL, status: Int = 200, headers: [String: String] = [:], body: Data) {
        route(url) { _ in StubResponse(status: status, headers: headers, body: body) }
    }

    /// Every request this server answered, in order.
    public var requests: [URLRequest] { seen.withLock { $0 } }

    /// A foreground session configuration whose requests all reach this server.
    public var configuration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        configuration.httpAdditionalHeaders = ["X-Maqs-Stub": id]
        return configuration
    }

    func respond(to request: URLRequest) -> StubResponse {
        seen.withLock { $0.append(request) }
        guard let url = request.url, let handler = routes.withLock({ $0[url.absoluteString] }) else {
            return StubResponse(status: 404)
        }
        return handler(request)
    }
}

final class StubURLProtocol: URLProtocol {
    /// How often a response held by a `StubGate` checks whether it was released.
    private static let gatePollInterval: TimeInterval = 0.005
    private static let servers = Mutex<[String: StubServer]>([:])
    /// Set by `stopLoading`, so a delayed response is not delivered to a cancelled task.
    private let stopped = Mutex(false)
    private let delayed = Mutex<Delayed?>(nil)

    private struct Delayed {
        let stub: StubResponse
        let response: HTTPURLResponse
        let modes: [RunLoop.Mode]
    }

    static func register(_ server: StubServer) { servers.withLock { $0[server.id] = server } }
    static func unregister(_ id: String) { servers.withLock { $0[id] = nil } }

    override class func canInit(with request: URLRequest) -> Bool {
        request.value(forHTTPHeaderField: "X-Maqs-Stub") != nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let id = request.value(forHTTPHeaderField: "X-Maqs-Stub"),
              let server = Self.servers.withLock({ $0[id] }),
              let url = request.url
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let stub = server.respond(to: request)
        var headers = stub.headers
        headers["Content-Length"] = String(stub.body.count)
        let response = HTTPURLResponse(url: url, statusCode: stub.status, httpVersion: "HTTP/1.1", headerFields: headers)!
        guard stub.delay > 0 || stub.gate != nil else {
            deliver(stub, response: response)
            return
        }
        // A selector on the client thread's run loop, not a dispatch queue: a `@Sendable` closure cannot capture this
        // non-Sendable `URLProtocol`, and URLProtocol expects its client to be called from the thread that started loading.
        let modes = [RunLoop.current.currentMode ?? .default]
        delayed.withLock { $0 = Delayed(stub: stub, response: response, modes: modes) }
        perform(#selector(deliverDelayed), with: nil, afterDelay: stub.delay, inModes: modes)
    }

    @objc private func deliverDelayed() {
        guard let delayed = delayed.withLock({ $0 }) else { return }
        if let gate = delayed.stub.gate, !gate.isReleased {
            // Polled on the same run loop for the reason above; `stopLoading` cancels the next poll.
            perform(#selector(deliverDelayed), with: nil, afterDelay: Self.gatePollInterval, inModes: delayed.modes)
            return
        }
        deliver(delayed.stub, response: delayed.response)
    }

    private func deliver(_ stub: StubResponse, response: HTTPURLResponse) {
        guard !stopped.withLock({ $0 }) else { return }
        if let code = stub.transportError {
            client?.urlProtocol(self, didFailWithError: URLError(code))
            return
        }
        if (300..<400).contains(stub.status), stub.status != 304, let location = stub.headers["Location"],
           let target = URL(string: location, relativeTo: response.url)?.absoluteURL {
            var redirected = request
            redirected.url = target
            // The loading system asks the session's delegate. When it follows, it stops this protocol and the calls
            // below are ignored; when it refuses, they deliver the 3xx as the response.
            client?.urlProtocol(self, wasRedirectedTo: redirected, redirectResponse: response)
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: stub.isCacheable ? .allowed : .notAllowed)
        if !stub.body.isEmpty { client?.urlProtocol(self, didLoad: stub.body) }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {
        stopped.withLock { $0 = true }
        NSObject.cancelPreviousPerformRequests(withTarget: self)
    }
}
