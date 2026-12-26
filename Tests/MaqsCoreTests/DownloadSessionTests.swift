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

    func request(_ key: String, network: DownloadNetwork = .any) -> DownloadSession.Request {
        DownloadSession.Request(url: URL(string: "https://github.com/dl/\(key)")!, key: key, expectedBytes: 50_000,
                                network: network)
    }

    func downloadExists(_ key: String) -> Bool {
        FileManager.default.fileExists(atPath: layout.downloadURL(fileName: key).path(percentEncoded: false))
    }

    func downloaded(_ key: String) throws -> String {
        try String(contentsOf: layout.downloadURL(fileName: key), encoding: .utf8)
    }

    /// Writes resume data for `key`'s URL and returns it. Real resume data is a keyed archive that also names the
    /// partial file; URLSession takes this smaller dictionary as resume data for the URL (seen on macOS 27 and the
    /// iOS 27 Simulator). Like the real one it carries the request it came from, which says what the task may use.
    @discardableResult
    func writeResumeData(for key: String, network: DownloadNetwork = .any) throws -> Data {
        var original = URLRequest(url: request(key).url)
        original.allowsExpensiveNetworkAccess = network == .any
        // URLSession finds the request only under this key, not under Foundation's `root` (macOS 27).
        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        archiver.encode(original as NSURLRequest, forKey: "NSKeyedArchiveRootObjectKey")
        archiver.finishEncoding()
        let blob = try PropertyListSerialization.data(
            fromPropertyList: ["NSURLSessionDownloadURL": request(key).url.absoluteString,
                               "NSURLSessionResumeOriginalRequest": archiver.encodedData,
                               "NSURLSessionResumeCurrentRequest": archiver.encodedData], format: .binary, options: 0)
        try blob.write(to: layout.resumeDataURL(fileName: key, network: network))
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

    @Test("a download that could not be written to the disk is a write failure, not a transport error")
    func writeFailure() async throws {
        server.route(request("w.bin").url) { _ in StubResponse(transportError: .cannotWriteToFile) }
        await #expect(throws: TransferError.writeFailed) { try await session().download(request("w.bin")) { _ in } }
        #expect(!downloadExists("w.bin"))
    }

    @Test("a full disk and the system's file errors are write failures; a lost connection is not", arguments: [
        // What URLSession reports when its folder's volume is full (macOS 27, 2026-12-26).
        (NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC)), true),
        (NSError(domain: NSPOSIXErrorDomain, code: Int(EDQUOT)), true),
        (NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotCreateFile), true),
        (NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotOpenFile), true),
        (NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotCloseFile), true),
        (NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotWriteToFile), true),
        (NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotMoveFile), true),
        (NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotRemoveFile), true),
        // FileManager's error for a full disk, with nothing under it.
        (NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError), true),
        (NSError(domain: NSURLErrorDomain, code: NSURLErrorUnknown, userInfo: [
            NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))]), true),
        (NSError(domain: NSURLErrorDomain, code: NSURLErrorNetworkConnectionLost), false),
        (NSError(domain: NSURLErrorDomain, code: NSURLErrorNetworkConnectionLost, userInfo: [
            NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(ECONNRESET))]), false),
        // The same number in another domain.
        (NSError(domain: NSCocoaErrorDomain, code: Int(ENOSPC)), false),
    ])
    func writeFailures(error: NSError, isWriteFailure: Bool) {
        #expect(DownloadSession.isWriteFailure(error) == isWriteFailure)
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
        try blob.write(to: layout.resumeDataURL(fileName: "r.bin", network: .any))
        server.route(request("r.bin").url, body: Data("fresh".utf8))
        try await session().download(request("r.bin")) { _ in }
        #expect(try downloaded("r.bin") == "fresh")
        #expect(server.requests.count == 1)
        #expect(!FileManager.default.fileExists(atPath: layout.resumeDataURL(fileName: "r.bin", network: .any).path(percentEncoded: false)))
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
        #expect(!FileManager.default.fileExists(atPath: layout.resumeDataURL(fileName: "e.bin", network: .any).path(percentEncoded: false)))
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
        #expect(try Data(contentsOf: layout.resumeDataURL(fileName: "u.bin", network: .any)) == blob)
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

    @Test("a download joins a running task for its key and networks that it did not start, as after a relaunch",
          arguments: [DownloadNetwork.any, .unmetered])
    func joinsRestoredTask(network: DownloadNetwork) async throws {
        let gate = StubGate()
        defer { gate.release() }
        let reached = routeHeld("o.bin", body: "restored", gate: gate)
        let session = session()
        _ = startRestored("o.bin", network: network, on: session)
        await waitForRequests([reached])
        let progress = Mutex<[Int64]>([])
        let (joined, joinedContinuation) = AsyncStream<Void>.makeStream()
        let download = Task {
            try await session.download(self.request("o.bin", network: network)) { bytes in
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
        #expect(try Data(contentsOf: layout.resumeDataURL(fileName: "lost.bin", network: .any)) == Data("resume".utf8))
        orphan.cancel()
    }

    // MARK: Metered networks

    @Test("every request says whether it may use an expensive network", arguments: [
        (DownloadNetwork.any, true), (.unmetered, false),
    ])
    func requestsCarryTheNetwork(network: DownloadNetwork, expensiveAllowed: Bool) async throws {
        server.route(request("n.bin").url, body: Data("n".utf8))
        try await session().download(request("n.bin", network: network)) { _ in }
        #expect(server.requests.map(\.allowsExpensiveNetworkAccess) == [expensiveAllowed])
    }

    @Test("resume data is used only by a download over the same networks; another starts over and leaves neither resume file",
          arguments: [DownloadNetwork.any, .unmetered], [DownloadNetwork.any, .unmetered])
    func resumeDataIsUsedOnlyForTheSameNetwork(from: DownloadNetwork, to: DownloadNetwork) async throws {
        try writeResumeData(for: "m.bin", network: from)
        // Only a task made from resume data accepts a 206.
        server.route(request("m.bin").url, status: from == to ? 206 : 200, body: Data("rest".utf8))
        try await session().download(request("m.bin", network: to)) { _ in }
        #expect(try downloaded("m.bin") == "rest")
        #expect(server.requests.map(\.allowsExpensiveNetworkAccess) == [to == .any])
        for url in layout.resumeDataURLs(fileName: "m.bin") { #expect(!exists(url)) }
    }

    @Test("resume data whose request allows metered networks is not used for an unmetered download, whatever its file is called")
    func resumeDataUnderTheWrongName() async throws {
        let blob = try writeResumeData(for: "w.bin", network: .any)
        try FileManager.default.removeItem(at: layout.resumeDataURL(fileName: "w.bin", network: .any))
        try blob.write(to: layout.resumeDataURL(fileName: "w.bin", network: .unmetered))
        server.route(request("w.bin").url, body: Data("fresh".utf8))
        try await session().download(request("w.bin", network: .unmetered)) { _ in }
        #expect(try downloaded("w.bin") == "fresh")
        #expect(server.requests.map(\.allowsExpensiveNetworkAccess) == [false])
    }

    /// Starts a task for `key` that no caller waits for, as after a relaunch.
    func startRestored(_ key: String, network: DownloadNetwork, on session: DownloadSession) -> URLSessionDownloadTask {
        var original = URLRequest(url: request(key).url)
        original.allowsExpensiveNetworkAccess = network == .any
        let task = session.urlSession.downloadTask(with: original)
        task.taskDescription = key
        task.resume()
        return task
    }

    @Test("a restored task of another network is cancelled and replaced, not joined, and leaves no resume data",
          arguments: [DownloadNetwork.any, .unmetered])
    func aRestoredTaskOfAnotherNetworkIsReplaced(running: DownloadNetwork) async throws {
        let wanted: DownloadNetwork = running == .any ? .unmetered : .any
        let gate = StubGate()
        defer { gate.release() }
        let reached = routeHeld("x.bin", body: "replaced", gate: gate)
        let session = session()
        let restored = startRestored("x.bin", network: running, on: session)
        await waitForRequests([reached])
        // Only the restored task's answer is held: a download that joins it fails the test at the suite's time limit
        // instead of hanging the run.
        try await withTaskCancellationHandler {
            try await session.download(request("x.bin", network: wanted)) { _ in }
        } onCancel: {
            gate.release()
        }
        // Its answer is still held, so only a cancellation can have stopped it.
        #expect(restored.state != .running)
        #expect(server.requests.map(\.allowsExpensiveNetworkAccess) == [running == .any, wanted == .any])
        #expect(try downloaded("x.bin") == "replaced")
        for url in layout.resumeDataURLs(fileName: "x.bin") { #expect(!exists(url)) }
    }

    @Test("a replaced task that ends with resume data keeps none of it")
    func replacedTaskKeepsNoResumeData() async throws {
        let gate = StubGate()
        defer { gate.release() }
        let reached = routeHeld("k.bin", body: "new", gate: gate)
        let session = session()
        let restored = startRestored("k.bin", network: .any, on: session)
        await waitForRequests([reached])
        try await withTaskCancellationHandler {
            try await session.download(request("k.bin", network: .unmetered)) { _ in }
        } onCancel: {
            gate.release()
        }
        // `StubURLProtocol` gives a cancelled task no resume data, as a server that takes ranges would.
        let failure = NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled,
                              userInfo: [NSURLSessionDownloadTaskResumeData: Data("resume".utf8)])
        session.urlSession(session.urlSession, task: restored, didCompleteWithError: failure)
        for url in layout.resumeDataURLs(fileName: "k.bin") { #expect(!exists(url)) }
    }

    @Test("a restored task that may use a metered network is stopped for an unmetered install; one kept off them never is",
          arguments: [(DownloadNetwork.any, DownloadNetwork.unmetered, true), (.any, .any, false),
                      (.unmetered, .any, false), (.unmetered, .unmetered, false)])
    func stopsRestoredTasks(running: DownloadNetwork, wanted: DownloadNetwork, stopped: Bool) async throws {
        let gate = StubGate()
        defer { gate.release() }
        let reached = [routeHeld("s.bin", body: "s", gate: gate), routeHeld("other.bin", body: "o", gate: gate)]
        let session = session()
        let restored = startRestored("s.bin", network: running, on: session)
        let other = startRestored("other.bin", network: running, on: session)
        await waitForRequests(reached)
        await session.stopRestoredTasks(notAllowedBy: wanted, keys: ["s.bin"])
        #expect((restored.state != .running) == stopped)
        #expect(other.state == .running)
        // `StubURLProtocol` gives a cancelled task no resume data, as a server that takes ranges would.
        let failure = NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled,
                              userInfo: [NSURLSessionDownloadTaskResumeData: Data("resume".utf8)])
        session.urlSession(session.urlSession, task: restored, didCompleteWithError: failure)
        #expect(exists(layout.resumeDataURL(fileName: "s.bin", network: running)) == !stopped)
    }

    @Test("a transfer a caller of this process waits for is not stopped with the restored ones")
    func sparesItsOwnTransfers() async throws {
        let gate = StubGate()
        defer { gate.release() }
        let reached = routeHeld("own.bin", body: "own", gate: gate)
        let session = session()
        let download = Task { try await session.download(self.request("own.bin")) { _ in } }
        await waitForRequests([reached])
        await session.stopRestoredTasks(notAllowedBy: .unmetered, keys: ["own.bin"])
        gate.release()
        try await download.value
        #expect(try downloaded("own.bin") == "own")
        #expect(server.requests.count == 1)
    }

    @Test("a download over the networks of a stopped task starts afresh")
    func startsAfreshAfterAStop() async throws {
        let gate = StubGate()
        defer { gate.release() }
        let reached = routeHeld("z.bin", body: "fresh", gate: gate)
        let session = session()
        _ = startRestored("z.bin", network: .any, on: session)
        await waitForRequests([reached])
        await session.stopRestoredTasks(notAllowedBy: .unmetered, keys: ["z.bin"])
        try await session.download(request("z.bin", network: .any)) { _ in }
        #expect(try downloaded("z.bin") == "fresh")
        #expect(server.requests.count == 2)
    }

    @Test("a stopped task is not joined by the next download over its networks, whether its resume data is kept or not",
          arguments: [true, false])
    func stoppedTaskIsNotJoined(keepingResumeData: Bool) async throws {
        let gate = StubGate()
        defer { gate.release() }
        let reached = routeHeld("y.bin", body: "fresh", gate: gate)
        let session = session()
        let restored = startRestored("y.bin", network: .any, on: session)
        await waitForRequests([reached])
        await session.stopRestoredTasks(keepingResumeData: keepingResumeData) { key, _ in key == "y.bin" }
        #expect(restored.state != .running)
        try await session.download(request("y.bin")) { _ in }
        #expect(try downloaded("y.bin") == "fresh")
        #expect(server.requests.count == 2)
    }

    @Test("a file that finishes just as its task is stopped is kept only with the resume data",
          arguments: [true, false])
    func finishAfterAStop(keepingResumeData: Bool) async throws {
        let gate = StubGate()
        defer { gate.release() }
        let reached = routeHeld("f.bin", body: "late", gate: gate)
        let session = session()
        let restored = startRestored("f.bin", network: .any, on: session)
        await waitForRequests([reached])
        await session.stopRestoredTasks(keepingResumeData: keepingResumeData) { key, _ in key == "f.bin" }

        // The stub cannot finish a task that was cancelled, so another session's task, which has its answer, stands in
        // for it: the session knows its tasks by identifier, and each is the first of its own session.
        let other = URLSession(configuration: server.configuration)
        let (answered, signal) = AsyncStream<Void>.makeStream()
        let finished = other.downloadTask(with: request("f.bin").url) { _, _, _ in signal.yield() }
        finished.resume()
        await waitForRequests([answered])
        finished.taskDescription = "f.bin"
        try #require(finished.taskIdentifier == restored.taskIdentifier)
        let location = tmp.url.appending(path: "finished.tmp")
        try Data("late".utf8).write(to: location)
        session.urlSession(session.urlSession, downloadTask: finished, didFinishDownloadingTo: location)
        #expect(downloadExists("f.bin") == keepingResumeData)
    }

    @Test("a task with no caller that fails keeps its resume data for downloads over the same networks")
    func orphanFailureKeepsItsNetwork() throws {
        let session = session()
        let other = URLSession(configuration: .ephemeral)
        var original = URLRequest(url: request("lost.bin").url)
        original.allowsExpensiveNetworkAccess = false
        let orphan = other.downloadTask(with: original)
        orphan.taskDescription = "lost.bin"
        let error = NSError(domain: NSURLErrorDomain, code: NSURLErrorNetworkConnectionLost,
                            userInfo: [NSURLSessionDownloadTaskResumeData: Data("resume".utf8)])
        session.urlSession(other, task: orphan, didCompleteWithError: error)
        #expect(try Data(contentsOf: layout.resumeDataURL(fileName: "lost.bin", network: .unmetered)) == Data("resume".utf8))
        #expect(!exists(layout.resumeDataURL(fileName: "lost.bin", network: .any)))
        orphan.cancel()
    }

    /// `allTasks` can leave out a task that ended before the call, while its events are still on their way.
    @Test("nothing of a restored task is kept once they are discarded, and a new download still is")
    func discardRestored() async throws {
        let session = session()
        await session.discardRestoredTasks()

        server.route(request("late.bin").url, body: Data("late".utf8))
        let other = URLSession(configuration: server.configuration)
        let (answered, signal) = AsyncStream<Void>.makeStream()
        let finished = other.downloadTask(with: request("late.bin").url) { _, _, _ in signal.yield() }
        finished.resume()
        await waitForRequests([answered])
        finished.taskDescription = "late.bin"
        let location = tmp.url.appending(path: "finished.tmp")
        try Data("late".utf8).write(to: location)
        session.urlSession(session.urlSession, downloadTask: finished, didFinishDownloadingTo: location)
        #expect(!downloadExists("late.bin"))
        let error = NSError(domain: NSURLErrorDomain, code: NSURLErrorNetworkConnectionLost,
                            userInfo: [NSURLSessionDownloadTaskResumeData: Data("resume".utf8)])
        session.urlSession(session.urlSession, task: finished, didCompleteWithError: error)
        #expect(!exists(layout.resumeDataURL(fileName: "late.bin", network: .any)))

        server.route(request("new.bin").url, body: Data("new".utf8))
        try await session.download(request("new.bin")) { _ in }
        #expect(try downloaded("new.bin") == "new")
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
            _ = DownloadSession.Request(url: URL(string: "https://github.com/dl/x")!, key: "../x", expectedBytes: 1, network: .any)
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
