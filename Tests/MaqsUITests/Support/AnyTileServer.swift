import Foundation
import MaqsTestSupport
import Synchronization

/// Stands in for the online provider when a test cannot name every tile URL a picture will ask for. One test at a time
/// uses it (``SharedGatewaySuite``).
final class AnyTileServer: URLProtocol {
    /// The answer for a tile's URL; nil never answers, until the request is cancelled.
    typealias Handler = @Sendable (_ request: URLRequest, _ z: Int, _ x: Int, _ y: Int)
        -> (status: Int, headers: [String: String], body: Data)?

    private struct State {
        var handler: Handler?
        var gate: StubGate?
        var asked = 0
        let cancellations = AsyncStream<URL>.makeStream()
    }

    private static let state = Mutex(State())
    private let isAnswered = Mutex(false)

    /// A session configuration whose every request gets `handler`'s answer, once `gate` is released when there is one;
    /// the counts start again.
    static func configuration(gate: StubGate? = nil, _ handler: @escaping Handler) -> URLSessionConfiguration {
        state.withLock { $0 = State(handler: handler, gate: gate) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AnyTileServer.self]
        return configuration
    }

    static var asked: Int { state.withLock { $0.asked } }
    /// The requests cancelled before they were answered. The URL loading system says so on a thread of its own, after
    /// whoever cancelled one has gone on, so one of an earlier test can be among them.
    static var cancellations: AsyncStream<URL> { state.withLock { $0.cancellations.stream } }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.state.withLock { $0.asked += 1 }
        answer()
    }

    /// Answers now, or looks again in a moment while the gate holds the answer: on this run loop, as `StubServer` does.
    @objc private func answer() {
        let (handler, gate) = Self.state.withLock { ($0.handler, $0.gate) }
        if let gate, !gate.isReleased {
            perform(#selector(answer), with: nil, afterDelay: 0.005, inModes: [RunLoop.current.currentMode ?? .default])
            return
        }
        let numbers = request.url?.pathComponents.suffix(3).compactMap { Int($0) } ?? []
        guard let url = request.url, numbers.count == 3,
              let answer = handler?(request, numbers[0], numbers[1], numbers[2]),
              let response = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: "HTTP/1.1",
                                             headerFields: answer.headers)
        else { return }
        isAnswered.withLock { $0 = true }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: answer.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {
        NSObject.cancelPreviousPerformRequests(withTarget: self)
        guard !isAnswered.withLock({ $0 }), let url = request.url else { return }
        _ = Self.state.withLock { $0.cancellations.continuation.yield(url) }
    }
}
