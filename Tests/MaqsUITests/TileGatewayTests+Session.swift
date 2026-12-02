import Foundation
import MaqsTestSupport
import Synchronization
import Testing

@testable import MaqsUI

/// What a `TileBodyCollector` handed its completion: the body and the `URLError` code, nil for none.
private final class CollectedBody: Sendable {
    private let result = Mutex<(data: Data?, error: URLError.Code?)?>(nil)
    var value: (data: Data?, error: URLError.Code?)? { result.withLock { $0 } }
    func record(_ data: Data?, _ error: (any Error)?) { result.withLock { $0 = (data, (error as? URLError)?.code) } }
}

extension SharedGatewaySuite.TileGatewayTests {
    // MARK: The body cap

    /// A body over the cap is no connection failure, so the base pack that covers the tile does not answer it.
    @Test func anOnlineBodyOneByteOverTheCapFailsAndNoBasePackAnswers() async throws {
        server.route(try Self.url(Self.outside), body: Data(count: GatewayConfiguration.maxTileBytes + 1))
        configure()
        GatewayState.shared.setTable(
            Self.basePack(try writeArchive("base.pmtiles", [(Self.outside, Data("base tile".utf8))])))
        #expect(try await failure(Self.outside) == .dataLengthExceedsMaximum)
        #expect(server.requests.count == 1)
        #expect(counters.failed == 1)
        #expect(counters.online == 0)
        #expect(counters.base == 0)
    }

    @Test func anOnlineBodyOfExactlyTheCapIsServed() async throws {
        let body = Data(repeating: 0x1A, count: GatewayConfiguration.maxTileBytes)
        server.route(try Self.url(Self.outside), body: body)
        configure()
        let (data, response) = try await get(Self.outside)
        #expect(response.statusCode == 200)
        #expect(data == body)
        #expect(counters.online == 1)
        #expect(counters.failed == 0)
    }

    /// A data task for a collector to be told about: on a stub session and never resumed, so nothing is sent.
    private func idleTask() throws -> (URLSession, URLSessionDataTask) {
        let session = URLSession(configuration: server.configuration)
        return (session, session.dataTask(with: try Self.url(Self.outside)))
    }

    /// What `collector` answers a 200 that declares `length` bytes, or no length.
    private static func disposition(of collector: TileBodyCollector, declaring length: Int?, in session: URLSession,
                                    for task: URLSessionDataTask) async throws -> URLSession.ResponseDisposition {
        let headers = length.map { ["Content-Length": String($0)] } ?? [:]
        let response = try #require(
            HTTPURLResponse(url: try url(outside), statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers))
        return try await waitForCallback {
            collector.urlSession(session, dataTask: task, didReceive: response, completionHandler: $0)
        }
    }

    /// The stub always declares its body's true length, so this check is driven by hand.
    @Test func aDeclaredLengthOverTheCapIsRefusedBeforeTheBodyIsRead() async throws {
        let (session, task) = try idleTask()
        defer { session.invalidateAndCancel() }
        let collected = CollectedBody()
        let over = TileBodyCollector(limit: 8) { data, _, error in collected.record(data, error) }
        #expect(try await Self.disposition(of: over, declaring: 9, in: session, for: task) == .cancel)
        // The cancelled task ends as cancelled; the answer says why instead, so it is counted as a failure.
        over.urlSession(session, task: task, didCompleteWithError: URLError(.cancelled))
        let value = try #require(collected.value)
        #expect(value.data == nil)
        #expect(value.error == .dataLengthExceedsMaximum)
        let exact = TileBodyCollector(limit: 8) { _, _, _ in }
        #expect(try await Self.disposition(of: exact, declaring: 8, in: session, for: task) == .allow)
    }

    /// URLSession inflates a gzip body itself, so the bytes delivered can far exceed the length declared (the
    /// encoded one): they are counted as they arrive.
    @Test func aBodyThatGrowsPastTheCapIsDroppedAndItsTaskCancelled() async throws {
        let (session, task) = try idleTask()
        defer { session.invalidateAndCancel() }
        let collected = CollectedBody()
        let collector = TileBodyCollector(limit: 8) { data, _, error in collected.record(data, error) }
        #expect(try await Self.disposition(of: collector, declaring: 4, in: session, for: task) == .allow)
        collector.urlSession(session, dataTask: task, didReceive: Data(count: 5))
        #expect(task.state == .suspended)
        collector.urlSession(session, dataTask: task, didReceive: Data(count: 4))
        #expect(task.state == .canceling)
        collector.urlSession(session, task: task, didCompleteWithError: URLError(.cancelled))
        let value = try #require(collected.value)
        #expect(value.data == nil)
        #expect(value.error == .dataLengthExceedsMaximum)
    }

    @Test func aBodyOfExactlyTheCapIsKeptWhole() async throws {
        let (session, task) = try idleTask()
        defer { session.invalidateAndCancel() }
        let collected = CollectedBody()
        let collector = TileBodyCollector(limit: 8) { data, _, error in collected.record(data, error) }
        #expect(try await Self.disposition(of: collector, declaring: nil, in: session, for: task) == .allow)
        collector.urlSession(session, dataTask: task, didReceive: Data(repeating: 1, count: 5))
        collector.urlSession(session, dataTask: task, didReceive: Data(repeating: 2, count: 3))
        #expect(task.state == .suspended)
        collector.urlSession(session, task: task, didCompleteWithError: nil)
        let value = try #require(collected.value)
        #expect(value.data == Data(repeating: 1, count: 5) + Data(repeating: 2, count: 3))
        #expect(value.error == nil)
    }

    // MARK: Stopped loads

    /// MapLibre cancels the tiles that leave the view all the time. Stopping a load cancels the gateway's own
    /// request, and its answer (cancelled, as the held response shows) is dropped and counted nowhere. The load is
    /// cancelled through a session, whose loading thread runs its run loop: started from a test's task, the gateway
    /// would queue an answer on a run loop that never runs, and a broken stop would pass.
    @Test func aStoppedOnlineLoadCancelsItsRequestAndDropsTheAnswerUncounted() async throws {
        let gate = StubGate()
        defer { gate.release() }
        server.route(try Self.url(Self.outside)) { _ in
            StubResponse(status: 200, body: Data("online tile".utf8), gate: gate)
        }
        configure()
        let load = Task { try await get(Self.outside) }
        try await Self.waitUntil { server.requests.count == 1 }
        load.cancel()
        try await Self.waitUntil { !logged.events.isEmpty }
        #expect(logged.events == [.answerDropped])
        #expect(counters == GatewayCounters())
        #expect(server.requests.count == 1)
    }

    // MARK: The gateway's own session

    /// The second step of an online tile, as `TileGateway` takes it; the answer the completion or the call gives.
    private static func send(_ online: OnlineTile) async throws -> TileAnswer {
        try await waitForCallback { resume in
            let sent = GatewayState.shared.send(online, completion: resume)
            if case .answer(let answer) = sent { resume(answer) }
        }
    }

    /// The online step of a tile request, from `start`; nil, and a recorded issue, when it is not routed online.
    private static func routedOnline(_ tile: TileRequest,
                                     sourceLocation: SourceLocation = #_sourceLocation) throws -> OnlineTile? {
        guard case .online(let online) = GatewayState.shared.start(URLRequest(url: try url(tile))) else {
            Issue.record("the tile was not routed online", sourceLocation: sourceLocation)
            return nil
        }
        return online
    }

    /// A runtime reconfiguration invalidates the old session. A task created on it would raise an Objective-C
    /// exception, which Swift cannot catch; the request goes out on the session current when it is sent.
    @Test func aReconfigurationBetweenRoutingAndSendingUsesTheNewSession() async throws {
        server.route(try Self.url(Self.outside), body: Data("old session".utf8))
        configure()
        let online = try #require(try Self.routedOnline(Self.outside))
        let replacement = StubServer()
        let body = Data("new session".utf8)
        replacement.route(try Self.url(Self.outside), body: body)
        configure(sessionConfiguration: replacement.configuration)
        guard case .response(let response, let data) = try await Self.send(online) else {
            Issue.record("no response")
            return
        }
        #expect(response.statusCode == 200)
        #expect(data == body)
        #expect(server.requests.isEmpty)
        #expect(replacement.requests.count == 1)
    }

    @Test func aReconfigurationThatTurnsOnlineOffBeforeSendingAsksNoNetwork() async throws {
        server.route(try Self.url(Self.outside), body: Data("online tile".utf8))
        configure()
        let online = try #require(try Self.routedOnline(Self.outside))
        configure(onlineAllowed: false)
        guard case .failure(let error) = try await Self.send(online) else {
            Issue.record("not a failure")
            return
        }
        #expect((error as? URLError)?.code == .notConnectedToInternet)
        #expect(server.requests.isEmpty)
    }

    @Test func theGatewaysSessionHasNoCacheAFifteenSecondTimeoutAndNoGateway() throws {
        let given = server.configuration
        given.protocolClasses = [TileGateway.self] + (given.protocolClasses ?? [])
        given.urlCache = URLCache(memoryCapacity: 1 << 20, diskCapacity: 0)
        given.requestCachePolicy = .returnCacheDataElseLoad
        given.timeoutIntervalForRequest = 60
        configure(sessionConfiguration: given)
        let session = try #require(GatewayState.shared.sessionConfigurationForTesting)
        #expect(session.urlCache == nil)
        #expect(session.requestCachePolicy == .reloadIgnoringLocalCacheData)
        #expect(session.timeoutIntervalForRequest == 15)
        let protocols = (session.protocolClasses ?? []).map(ObjectIdentifier.init)
        #expect(!protocols.contains(ObjectIdentifier(TileGateway.self)))
        #expect(session.httpAdditionalHeaders?["X-Maqs-Stub"] as? String == server.id)
        #expect(session.httpAdditionalHeaders?["User-Agent"] as? String == Self.userAgent)
    }

    @Test func theGatewaysOwnRequestsNeverComeBackToIt() async throws {
        let configuration = server.configuration
        configuration.protocolClasses = [TileGateway.self] + (configuration.protocolClasses ?? [])
        let body = Data("online tile".utf8)
        server.route(try Self.url(Self.outside), body: body)
        configure(sessionConfiguration: configuration)
        #expect(try await get(Self.outside).0 == body)
        #expect(server.requests.count == 1)
    }

    @Test func theSessionConfigurationGivenIsCopiedNotChanged() throws {
        let configuration = server.configuration
        let cache = URLCache(memoryCapacity: 1 << 20, diskCapacity: 0)
        configuration.urlCache = cache
        configure(sessionConfiguration: configuration)
        #expect(configuration.httpAdditionalHeaders?["User-Agent"] == nil)
        #expect(configuration.urlCache === cache)
        #expect(configuration.requestCachePolicy == .useProtocolCachePolicy)
    }
}
