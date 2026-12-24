import Foundation
import Synchronization
import Testing
@testable import MaqsCore
import MaqsTestSupport

@Suite(.timeLimit(.minutes(1))) struct DownloadSessionTests {
    let server = StubServer()
    let tmp: TemporaryDirectory
    let layout: StorageLayout

    init() throws {
        tmp = try TemporaryDirectory()
        layout = StorageLayout(root: tmp.url)
        try FileManager.default.createDirectory(at: layout.downloadsDirectory, withIntermediateDirectories: true)
    }

    func session() -> DownloadSession {
        DownloadSession(configuration: server.configuration, userAgent: "T Maqs/0", layout: layout)
    }

    func request(_ key: String) -> DownloadSession.Request {
        DownloadSession.Request(url: URL(string: "https://github.com/dl/\(key)")!, key: key, expectedBytes: 50_000)
    }

    func downloadExists(_ key: String) -> Bool {
        FileManager.default.fileExists(atPath: layout.downloadURL(fileName: key).path(percentEncoded: false))
    }

    func downloaded(_ key: String) throws -> String {
        try String(contentsOf: layout.downloadURL(fileName: key), encoding: .utf8)
    }

    /// Writes resume data for `key`'s URL and returns it. Real resume data is a keyed archive that also names the
    /// partial file; URLSession takes this smaller dictionary as resume data for the URL (seen on macOS 27 and the
    /// iOS 27 Simulator).
    func writeResumeData(for key: String) throws -> Data {
        let blob = try PropertyListSerialization.data(
            fromPropertyList: ["NSURLSessionDownloadURL": request(key).url.absoluteString], format: .binary, options: 0)
        try blob.write(to: layout.resumeDataURL(fileName: key))
        return blob
    }

    /// Routes `key` to `body` and returns a stream that yields each time a request for it reaches the stub. `gate`
    /// holds the answer to the first request only: a later one, which a download that joins never sends, is answered
    /// at once, so a download that fails to join fails the test's request count instead of waiting on the gate.
    func routeHeld(_ key: String, body: String, gate: StubGate) -> AsyncStream<Void> {
        let (reached, continuation) = AsyncStream<Void>.makeStream()
        let requests = Mutex(0)
        server.route(request(key).url) { _ in
            continuation.yield()
            let isFirst = requests.withLock { count in
                count += 1
                return count == 1
            }
            return StubResponse(status: 200, body: Data(body.utf8), gate: isFirst ? gate : nil)
        }
        return reached
    }

    func expectCancelled(_ task: Task<Void, any Error>, sourceLocation: SourceLocation = #_sourceLocation) async {
        let error = await #expect(throws: TransferError.self, sourceLocation: sourceLocation) { try await task.value }
        guard case .cancelled = error else {
            Issue.record("expected cancellation, got \(String(describing: error))", sourceLocation: sourceLocation)
            return
        }
    }

    // MARK: Transfers

    @Test("a download lands at its key's destination, reports progress, and sends the User-Agent")
    func success() async throws {
        let body = Data(repeating: 1, count: 50_000)
        server.route(request("a.bin").url, body: body)
        let received = Mutex<Int64>(0)
        try await session().download(request("a.bin")) { bytes in received.withLock { $0 = bytes } }
        #expect(try Data(contentsOf: layout.downloadURL(fileName: "a.bin")) == body)
        #expect(received.withLock { $0 } == 50_000)
        #expect(server.requests.first?.value(forHTTPHeaderField: "User-Agent") == "T Maqs/0")
        #expect(server.requests.first?.value(forHTTPHeaderField: "Cache-Control") == nil)
    }

    @Test("a 404 is an http error and leaves no file")
    func notFound() async throws {
        server.route(request("b.bin").url, status: 404, body: Data("nope".utf8))
        await #expect(throws: TransferError.http(404)) { try await session().download(request("b.bin")) { _ in } }
        #expect(!downloadExists("b.bin"))
    }

    @Test("a fresh task answered with 206 is an http error and leaves no file")
    func partialContentOnFreshTask() async throws {
        server.route(request("p.bin").url, status: 206, body: Data("part".utf8))
        await #expect(throws: TransferError.http(206)) { try await session().download(request("p.bin")) { _ in } }
        #expect(!downloadExists("p.bin"))
    }

    @Test("a transport failure is a transport error and leaves no file")
    func transportFailure() async throws {
        server.route(request("t.bin").url) { _ in StubResponse(transportError: .networkConnectionLost) }
        let error = await #expect(throws: TransferError.self) { try await session().download(request("t.bin")) { _ in } }
        guard case .transport = error else {
            Issue.record("expected a transport error, got \(String(describing: error))")
            return
        }
        #expect(!downloadExists("t.bin"))
    }

    @Test("a download replaces a stale file at the destination")
    func replaces() async throws {
        try Data("old".utf8).write(to: layout.downloadURL(fileName: "c.bin"))
        server.route(request("c.bin").url, body: Data("new".utf8))
        try await session().download(request("c.bin")) { _ in }
        #expect(try downloaded("c.bin") == "new")
    }

    @Test("concurrent downloads of different keys on one session do not mix up their destinations")
    func concurrent() async throws {
        for i in 0..<5 { server.route(request("f\(i).bin").url, body: Data("file \(i)".utf8)) }
        let session = session()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<5 { group.addTask { try await session.download(self.request("f\(i).bin")) { _ in } } }
            try await group.waitForAll()
        }
        for i in 0..<5 { #expect(try downloaded("f\(i).bin") == "file \(i)") }
    }

    @Test("unusable resume data is discarded and the download starts fresh", arguments: ["not a property list", "empty dictionary"])
    func unusableResumeData(kind: String) async throws {
        let blob = kind == "empty dictionary"
            ? try PropertyListSerialization.data(fromPropertyList: [String: String](), format: .binary, options: 0)
            : Data(kind.utf8)
        try blob.write(to: layout.resumeDataURL(fileName: "r.bin"))
        server.route(request("r.bin").url, body: Data("fresh".utf8))
        try await session().download(request("r.bin")) { _ in }
        #expect(try downloaded("r.bin") == "fresh")
        #expect(server.requests.count == 1)
        #expect(!FileManager.default.fileExists(atPath: layout.resumeDataURL(fileName: "r.bin").path(percentEncoded: false)))
    }

    @Test("every download task carries the file's size as its byte estimate, fresh or resumed from resume data",
          arguments: [false, true])
    func byteEstimate(resumed: Bool) async throws {
        if resumed { _ = try writeResumeData(for: "e.bin") }
        let gate = StubGate()
        defer { gate.release() }
        let (reached, reachedContinuation) = AsyncStream<Void>.makeStream()
        // Only a task resumed from resume data accepts a 206, so the resumed case also shows that the blob was used.
        server.route(request("e.bin").url) { _ in
            reachedContinuation.yield()
            return StubResponse(status: resumed ? 206 : 200, body: Data("estimate".utf8), gate: gate)
        }
        let session = session()
        let download = Task { try await session.download(self.request("e.bin")) { _ in } }
        var reachedIterator = reached.makeAsyncIterator()
        _ = await reachedIterator.next()
        let task = await session.urlSession.allTasks.first { $0.taskDescription == "e.bin" }
        #expect(task?.countOfBytesClientExpectsToReceive == request("e.bin").expectedBytes)
        gate.release()
        try await download.value
        #expect(try downloaded("e.bin") == "estimate")
        #expect(!FileManager.default.fileExists(atPath: layout.resumeDataURL(fileName: "e.bin").path(percentEncoded: false)))
    }

    @Test("resume data that cannot be deleted is not used: the download starts fresh and the blob stays")
    func undeletableResumeData() async throws {
        let blob = try writeResumeData(for: "u.bin")
        // A read-only directory refuses the delete. The answer is a 206, which only a task resumed from resume data
        // accepts, so a blob used anyway fails past the status check instead of with http(206).
        let downloads = layout.downloadsDirectory.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: downloads)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: downloads) }
        server.route(request("u.bin").url, status: 206, body: Data("part".utf8))
        await #expect(throws: TransferError.http(206)) { try await session().download(request("u.bin")) { _ in } }
        #expect(server.requests.count == 1)
        #expect(try Data(contentsOf: layout.resumeDataURL(fileName: "u.bin")) == blob)
    }

    // MARK: Cancellation

    @Test("cancelling a running download throws cancelled and leaves no destination file")
    func cancel() async throws {
        let gate = StubGate()
        defer { gate.release() }
        let reached = routeHeld("slow.bin", body: "slow", gate: gate)
        let session = session()
        let task = Task { try await session.download(self.request("slow.bin")) { _ in } }
        var iterator = reached.makeAsyncIterator()
        _ = await iterator.next()
        session.cancel(key: "slow.bin")
        await expectCancelled(task)
        #expect(!downloadExists("slow.bin"))
    }

    @Test("a download called from an already-cancelled task is cancelled instead of running to the end")
    func alreadyCancelled() async throws {
        server.route(request("late.bin").url) { _ in StubResponse(status: 200, body: Data("late".utf8), delay: 2) }
        let session = session()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await session.download(self.request("late.bin")) { _ in }
        }
        await expectCancelled(task)
        #expect(!downloadExists("late.bin"))
    }

    // MARK: One task per key

    @Test("two downloads of one key share one request and both complete")
    func sharedTransfer() async throws {
        let gate = StubGate()
        defer { gate.release() }
        let reached = routeHeld("s.bin", body: "shared", gate: gate)
        let session = session()
        let first = Task { try await session.download(self.request("s.bin")) { _ in } }
        var reachedIterator = reached.makeAsyncIterator()
        _ = await reachedIterator.next()
        let (joined, joinedContinuation) = AsyncStream<Int64>.makeStream()
        let second = Task { try await session.download(self.request("s.bin")) { joinedContinuation.yield($0) } }
        var joinedIterator = joined.makeAsyncIterator()
        _ = await joinedIterator.next()
        // Both downloads wait on the one request before its answer is let through.
        gate.release()
        try await first.value
        try await second.value
        #expect(server.requests.count == 1)
        #expect(try downloaded("s.bin") == "shared")
    }

    @Test("cancelling a shared transfer cancels every download waiting on it")
    func sharedCancel() async throws {
        let gate = StubGate()
        defer { gate.release() }
        let reached = routeHeld("sc.bin", body: "shared", gate: gate)
        let session = session()
        let first = Task { try await session.download(self.request("sc.bin")) { _ in } }
        var reachedIterator = reached.makeAsyncIterator()
        _ = await reachedIterator.next()
        let (joined, joinedContinuation) = AsyncStream<Int64>.makeStream()
        let second = Task { try await session.download(self.request("sc.bin")) { joinedContinuation.yield($0) } }
        var joinedIterator = joined.makeAsyncIterator()
        _ = await joinedIterator.next()
        session.cancel(key: "sc.bin")
        await expectCancelled(first)
        await expectCancelled(second)
        #expect(server.requests.count == 1)
        #expect(!downloadExists("sc.bin"))
    }

    @Test("a download joins a running task for its key that it did not start, as after a relaunch")
    func joinsRestoredTask() async throws {
        let gate = StubGate()
        defer { gate.release() }
        let reached = routeHeld("o.bin", body: "restored", gate: gate)
        let session = session()
        let restored = session.urlSession.downloadTask(with: request("o.bin").url)
        restored.taskDescription = "o.bin"
        restored.resume()
        var reachedIterator = reached.makeAsyncIterator()
        _ = await reachedIterator.next()
        let progress = Mutex<[Int64]>([])
        let (joined, joinedContinuation) = AsyncStream<Void>.makeStream()
        let download = Task {
            try await session.download(self.request("o.bin")) { bytes in
                progress.withLock { $0.append(bytes) }
                joinedContinuation.yield()
            }
        }
        var joinedIterator = joined.makeAsyncIterator()
        _ = await joinedIterator.next()
        // The download has joined the restored task, whose answer is still held.
        gate.release()
        try await download.value
        #expect(server.requests.count == 1)
        #expect(try downloaded("o.bin") == "restored")
        #expect(progress.withLock { $0.first } == 0)
    }

    @Test("a download called from an already-cancelled task cancels the running transfer it joins, for every caller")
    func cancelledJoinCancelsTransfer() async throws {
        let gate = StubGate()
        defer { gate.release() }
        let reached = routeHeld("jc.bin", body: "joined", gate: gate)
        let session = session()
        let first = Task { try await session.download(self.request("jc.bin")) { _ in } }
        await waitForRequests([reached])
        let second = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await session.download(self.request("jc.bin")) { _ in }
        }
        // A regression lets both wait on the held answer: releasing it at the suite's time limit fails the test
        // instead of hanging the run.
        await withTaskCancellationHandler {
            await expectCancelled(first)
            await expectCancelled(second)
        } onCancel: {
            gate.release()
        }
        #expect(server.requests.count == 1)
        #expect(!downloadExists("jc.bin"))
    }

    @Test("a task with no caller that fails keeps its resume data under its key")
    func orphanFailureKeepsResumeData() throws {
        let session = session()
        let other = URLSession(configuration: .ephemeral)
        let orphan = other.downloadTask(with: request("lost.bin").url)
        orphan.taskDescription = "lost.bin"
        let error = NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled,
                            userInfo: [NSURLSessionDownloadTaskResumeData: Data("resume".utf8)])
        session.urlSession(other, task: orphan, didCompleteWithError: error)
        #expect(try Data(contentsOf: layout.resumeDataURL(fileName: "lost.bin")) == Data("resume".utf8))
        orphan.cancel()
    }

    // MARK: Background events

    @Test("a background handler set before the events finish runs once, on the main thread")
    func backgroundHandlerFirst() async {
        let session = session()
        let (calls, callsContinuation) = AsyncStream<Bool>.makeStream()
        session.setBackgroundCompletionHandler { callsContinuation.yield(Thread.isMainThread) }
        session.urlSessionDidFinishEvents(forBackgroundURLSession: URLSession.shared)
        session.urlSessionDidFinishEvents(forBackgroundURLSession: URLSession.shared)
        await MainActor.run {}
        callsContinuation.finish()
        var seen: [Bool] = []
        for await onMain in calls { seen.append(onMain) }
        #expect(seen == [true])
    }

    @Test("a background handler set after the events finished runs at once, and only that one")
    func backgroundEventsFirst() async {
        let session = session()
        let (calls, callsContinuation) = AsyncStream<String>.makeStream()
        session.urlSessionDidFinishEvents(forBackgroundURLSession: URLSession.shared)
        session.setBackgroundCompletionHandler { callsContinuation.yield(Thread.isMainThread ? "first on main" : "first") }
        session.setBackgroundCompletionHandler { callsContinuation.yield("second") }
        await MainActor.run {}
        callsContinuation.finish()
        var seen: [String] = []
        for await call in calls { seen.append(call) }
        #expect(seen == ["first on main"])
    }

    /// UIKit's handler is not `Sendable`: it may hold anything of the main actor's, as this one does.
    @Test("a background handler that is not Sendable goes over the session's thread and runs once") @MainActor
    func backgroundHandlerNotSendable() async {
        final class Calls { var count = 0 }
        let session = session()
        let calls = Calls()
        let handler: () -> Void = { calls.count += 1 }
        session.setBackgroundCompletionHandler { handler() }
        await withCheckedContinuation { done in
            DispatchQueue.global().async {
                session.urlSessionDidFinishEvents(forBackgroundURLSession: URLSession.shared)
                done.resume()
            }
        }
        // Behind the handler on the main queue.
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        #expect(calls.count == 1)
    }

    // MARK: Rules

    @Test("a fresh task succeeds only on 200; a task resumed from resume data also on 206", arguments: [
        (200, false, true), (206, false, false), (200, true, true), (206, true, true),
        (204, false, false), (304, true, false), (404, true, false), (416, true, false), (0, false, false),
    ])
    func successStatus(status: Int, resumed: Bool, success: Bool) {
        #expect(DownloadSession.isSuccess(status: status, resumed: resumed) == success)
    }

    @Test("a key is one path component", arguments: [
        ("a.bin", true), ("0123abcd-veneto-trails.v1.sqlite", true), ("..a", true),
        ("", false), (".", false), ("..", false), ("a/b", false), ("/a", false), ("../a", false),
        ("a.bin.resume", false), ("a.resumed", true),
    ])
    func keyValidation(key: String, valid: Bool) {
        #expect((DownloadSession.Request.validKey(key) != nil) == valid)
    }

    #if os(macOS)
    // Exit tests are unavailable on the iOS Simulator; the rule itself is covered on every platform by keyValidation.
    @Test("a request with a key that is not one path component stops the program")
    func invalidKeyTraps() async {
        await #expect(processExitsWith: .failure) {
            _ = DownloadSession.Request(url: URL(string: "https://github.com/dl/x")!, key: "../x", expectedBytes: 1)
        }
    }
    #endif

    // MARK: Hash and progress

    @Test("sha256 of a file larger than one read chunk matches CryptoKit over its bytes")
    func hash() throws {
        let url = layout.downloadURL(fileName: "h.bin")
        let data = Data((0..<2_621_440).map { UInt8($0 % 251) })
        try data.write(to: url)
        #expect(try FileHash.sha256(of: url) == SHA256Hex.hex(of: data))
    }

    @Test("sha256 of an empty file is the digest of no bytes, and a missing file throws")
    func hashEdges() throws {
        let empty = layout.downloadURL(fileName: "empty.bin")
        try Data().write(to: empty)
        #expect(try FileHash.sha256(of: empty) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        #expect(throws: (any Error).self) { try FileHash.sha256(of: layout.downloadURL(fileName: "missing.bin")) }
    }

    @Test("progress fraction is 0 for an unknown total and stays within 0…1")
    func progressFraction() {
        #expect(DownloadProgress(bytesReceived: 10, totalBytes: 0).fraction == 0)
        #expect(DownloadProgress(bytesReceived: 25, totalBytes: 100).fraction == 0.25)
        #expect(DownloadProgress(bytesReceived: 150, totalBytes: 100).fraction == 1)
    }
}
