import Foundation
import Synchronization

/// Delegate-driven `URLSession` download tasks with async callers, usable with a background configuration.
///
/// A request's `key` decides everything on disk: the file lands at `layout.downloadURL(fileName: key)`, resume data
/// is kept at `layout.resumeDataURL(fileName:network:)` for the key, and the task's `taskDescription` is the key, so a
/// task that finishes after a relaunch, when no caller is waiting, leaves its file or resume data where the next
/// download of that key looks. The installer's key names the bytes (`<sha256>-<file>`), so a leftover can only be the
/// same bytes.
///
/// One task runs per key: a `download(_:progress:)` for a key whose task is running, started in this process or
/// restored after a relaunch, waits for that task, and every caller waiting on it gets the same outcome. The one
/// exception is a restored task over other networks than the request allows: it is cancelled and replaced (ADR 0043).
/// Restored tasks nobody waits for are cancelled earlier when they are no longer wanted
/// (``stopRestoredTasks(keepingResumeData:where:)``).
final class DownloadSession: NSObject, URLSessionDownloadDelegate, Sendable {
    /// One file to fetch.
    struct Request: Sendable {
        let url: URL
        let key: String
        /// The file's size as the manifest lists it, given to the system as the task's byte estimate so it can
        /// schedule the transfer (`countOfBytesClientExpectsToReceive`).
        let expectedBytes: Int64
        /// Which networks the file may come over.
        let network: DownloadNetwork

        /// `key` must be one path component (non-empty, no `/`, not `.` or `..`) that does not end in `.resume`;
        /// anything else is a programming error.
        init(url: URL, key: String, expectedBytes: Int64, network: DownloadNetwork) {
            guard Self.validKey(key) != nil else {
                preconditionFailure("DownloadSession.Request key is not one path component")
            }
            self.url = url
            self.key = key
            self.expectedBytes = expectedBytes
            self.network = network
        }

        /// `candidate` when it can name a file directly under `downloads/` without being another key's resume file,
        /// nil otherwise.
        static func validKey(_ candidate: String?) -> String? {
            guard let candidate, !candidate.isEmpty, !candidate.contains("/"), candidate != ".", candidate != "..",
                  !candidate.hasSuffix(".resume") else {
                return nil
            }
            return candidate
        }
    }

    private struct Waiter {
        let continuation: CheckedContinuation<Void, any Error>
        let progress: @Sendable (Int64) -> Void
    }

    /// The running task for one key and every caller waiting for it.
    private struct Transfer {
        let task: URLSessionDownloadTask
        /// Created from resume data, or restored after a relaunch (unknown), so a `206 Partial Content` is accepted.
        let resumed: Bool
        var waiters: [Waiter]
        var bytesWritten: Int64
    }

    private struct State {
        var transfers: [String: Transfer] = [:]
        /// Tasks whose file was moved into place; an entry lives until its task completes.
        var movedTaskIDs: Set<Int> = []
        /// Every task that completed in this process, so a caller never waits on a task an `allTasks` snapshot still
        /// listed but that will not call back again. One integer per task for the life of the process.
        var completedTaskIDs: Set<Int> = []
        /// Restored tasks cancelled here because they are not wanted any more. No download joins one, and the resume
        /// data in the error it ends with is dropped; `stopRestoredTasks(keepingResumeData:where:)` keeps it itself.
        var stoppedTaskIDs: Set<Int> = []
        /// The stopped tasks of which nothing is kept, not even a file that was complete when they were stopped.
        var discardedTaskIDs: Set<Int> = []
        /// Set by `discardRestoredTasks()`: from then on nothing is kept of a task nobody waits for.
        var discardsRestoredTasks = false

        func transfer(for task: URLSessionTask) -> Transfer? {
            guard let key = Request.validKey(task.taskDescription), let transfer = transfers[key],
                  transfer.task.taskIdentifier == task.taskIdentifier else { return nil }
            return transfer
        }

        /// Whether `task`, from an `allTasks` snapshot, can still deliver its file: it has not completed, and nothing
        /// here stopped it. The last check is for a snapshot older than the cancellation, which no test
        /// reaches: `allTasks` leaves a cancelled task out at once (macOS 27, 2026-12-25).
        func isRunning(_ task: URLSessionTask) -> Bool {
            task.state != .completed && !completedTaskIDs.contains(task.taskIdentifier)
                && !stoppedTaskIDs.contains(task.taskIdentifier)
        }

        /// Whether neither the file nor the resume data of `task` may be kept.
        func isDiscarded(_ task: URLSessionTask) -> Bool {
            discardedTaskIDs.contains(task.taskIdentifier) || (discardsRestoredTasks && transfer(for: task) == nil)
        }

        /// Cancels a restored task that is not wanted any more and keeps nothing of it.
        mutating func stop(_ task: URLSessionTask) {
            stoppedTaskIDs.insert(task.taskIdentifier)
            discardedTaskIDs.insert(task.taskIdentifier)
            task.cancel()
        }
    }

    private struct BackgroundEvents {
        var handler: (@MainActor () -> Void)?
        /// The session delivered all its events before the app handed over its handler.
        var finishedWithoutHandler = false
    }

    private enum Registration {
        case started(URLSessionDownloadTask)
        case joined(URLSessionDownloadTask, bytesWritten: Int64)
    }

    private let state = Mutex(State())
    private let backgroundEvents = Mutex(BackgroundEvents())
    private let sessionBox = Mutex<URLSession?>(nil)
    private let userAgent: String
    private let layout: StorageLayout

    /// Builds the one session this object delegates for.
    ///
    /// `configuration` is a class and this init mutates the instance it is given: its `httpAdditionalHeaders` gain
    /// `User-Agent: userAgent`, which also reaches tasks resumed from resume data (they carry no request of ours).
    /// Pass a configuration nothing else uses.
    init(configuration: URLSessionConfiguration, userAgent: String, layout: StorageLayout) {
        self.userAgent = userAgent
        self.layout = layout
        super.init()
        configuration.httpAdditionalHeaders = (configuration.httpAdditionalHeaders ?? [:])
            .merging(["User-Agent": userAgent]) { _, new in new }
        // The delegate methods never read the session through this box, so events a background session delivers
        // before the next line runs are handled all the same.
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        sessionBox.withLock { $0 = session }
    }

    /// The one `URLSession`; internal so tests can stand in for a task restored after a relaunch.
    var urlSession: URLSession {
        guard let session = sessionBox.withLock({ $0 }) else {
            // Set in init before any caller can reach this object; optional only because `self` is the delegate.
            preconditionFailure("DownloadSession used before its URLSession was created")
        }
        return session
    }

    /// Whether `status` means the file arrived: 200 for a fresh task, 200 or 206 for a task resumed from resume data
    /// (it asks for the rest of the file with a `Range` header; a server that ignores it sends the whole file with 200).
    static func isSuccess(status: Int, resumed: Bool) -> Bool {
        status == 200 || (resumed && status == 206)
    }

    /// Downloads `request.url` to `layout.downloadURL(fileName: request.key)`, replacing any file there; throws
    /// `TransferError`.
    ///
    /// Resumes from the key's resume data for the same networks when it is usable, and deletes that for the others.
    ///
    /// A transfer started or joined in this process is joined whatever networks it may use: installs run one at a time,
    /// and one with another choice starts only once the cancelled one has ended. A task restored after a relaunch is
    /// joined only when its request allows the networks `request` does. `progress` receives the bytes the current
    /// transfer has written; a caller that joins a running transfer gets one call at once with the bytes written so
    /// far.
    ///
    /// Cancellation is checked once, after the transfer is registered: a caller already cancelled then cancels the
    /// transfer, for every caller waiting on it. To stop a transfer that is running, the caller wraps this call in
    /// `withTaskCancellationHandler` with a handler that calls ``cancel(key:)``, as `Installer.fetch` does.
    func download(_ request: Request, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let running = await urlSession.allTasks
            .compactMap { $0 as? URLSessionDownloadTask }
            .filter { $0.taskDescription == request.key }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            let waiter = Waiter(continuation: continuation, progress: progress)
            let registration = state.withLock { state -> Registration in
                if let transfer = state.transfers[request.key] {
                    state.transfers[request.key]?.waiters.append(waiter)
                    return .joined(transfer.task, bytesWritten: transfer.bytesWritten)
                }
                let restoredTasks = running.filter { state.isRunning($0) }
                for task in restoredTasks where Self.network(of: task) != request.network {
                    logger.info("replacing a restored download over other networks than now asked for")
                    state.stop(task)
                }
                if let restored = restoredTasks.first(where: { Self.network(of: $0) == request.network }) {
                    let bytesWritten = restored.countOfBytesReceived
                    state.transfers[request.key] = Transfer(task: restored, resumed: true,
                                                            waiters: [waiter], bytesWritten: bytesWritten)
                    return .joined(restored, bytesWritten: bytesWritten)
                }
                let (task, resumed) = makeTask(for: request)
                state.transfers[request.key] = Transfer(task: task, resumed: resumed,
                                                        waiters: [waiter], bytesWritten: 0)
                return .started(task)
            }
            // Checked after registering, before the task runs: a cancellation handler that ran earlier found nothing
            // to cancel. Cancelling the task resumes this caller through didCompleteWithError, like any other.
            switch registration {
            case .joined(let task, let bytesWritten):
                progress(bytesWritten)
                if Task.isCancelled {
                    cancelKeepingResumeData(task, key: request.key)
                } else if task.state == .suspended {
                    // A task restored suspended would never call back; resuming one that is running does nothing. No
                    // test checks this branch: `allTasks` omits a task never resumed, and a suspended task on
                    // `StubURLProtocol` completes all the same when its answer arrives, so a test cannot tell it from
                    // a resumed one (macOS 27, 2026-12-02).
                    task.resume()
                }
            case .started(let task):
                if Task.isCancelled { cancelKeepingResumeData(task, key: request.key) } else { task.resume() }
            }
        }
    }

    /// Cancels every task for one of `keys` that nobody in this process waits for, left from before a relaunch, when it
    /// may use a network that `network` rules out, and drops the resume data it ends with. An install calls this when it
    /// is registered, so such a task does not go on over mobile data until the pack's turn comes.
    ///
    /// Only `.unmetered` rules a network out. For `.any` this does nothing: a restored unmetered task costs the user
    /// nothing while the pack waits, and the file is used if it finishes. If it has not by then, ``download(_:progress:)``
    /// replaces it, because it may be waiting for a network that does not come.
    func stopRestoredTasks(notAllowedBy network: DownloadNetwork, keys: Set<String>) async {
        guard network == .unmetered else { return }
        await stopRestoredTasks { key, network in keys.contains(key) && network == .any }
    }

    /// Cancels every task that nobody in this process waits for, left from before a relaunch, and that `isUnwanted`
    /// picks by its key and the networks it may use. A transfer a caller waits for is never touched: ``cancel(key:)``
    /// stops that one.
    ///
    /// With `keepingResumeData` the partial file is kept as on any cancellation, and this returns once the resume data
    /// is written, so the next download of the key finds it. Without it nothing is kept, not even a file that finishes
    /// at that moment.
    func stopRestoredTasks(keepingResumeData: Bool = false,
                           where isUnwanted: @Sendable (String, DownloadNetwork) -> Bool) async {
        let running = await urlSession.allTasks.compactMap { $0 as? URLSessionDownloadTask }
        var stopped: [(key: String, task: URLSessionDownloadTask)] = []
        for task in running {
            guard let key = Request.validKey(task.taskDescription), isUnwanted(key, Self.network(of: task)) else { continue }
            let isStopped = state.withLock { state in
                guard state.isRunning(task), state.transfer(for: task) == nil else { return false }
                if keepingResumeData { state.stoppedTaskIDs.insert(task.taskIdentifier) } else { state.stop(task) }
                return true
            }
            if isStopped { stopped.append((key, task)) }
        }
        guard !stopped.isEmpty else { return }
        logger.info("stopped \(stopped.count, privacy: .public) restored downloads that are not wanted any more")
        guard keepingResumeData else { return }
        for (key, task) in stopped {
            // No test gets resume data here (see `cancelKeepingResumeData(_:key:)`).
            guard let data = await task.cancelByProducingResumeData() else { continue }
            state.withLock { state in
                // A newer download of the key would leave this blob behind.
                guard state.transfers[key] == nil else { return }
                Self.keepResumeData(data, at: layout.resumeDataURL(fileName: key, network: Self.network(of: task)))
            }
        }
    }

    /// Cancels every task that nobody in this process waits for, one without a usable key included, and keeps nothing of
    /// it. This holds for the life of the process: `allTasks` leaves out a task that has just ended while its events are
    /// still on their way, and every restored task is one from before this call. Once this returns, only a
    /// ``download(_:progress:)`` that runs or is still to come writes into the downloads folder.
    func discardRestoredTasks() async {
        state.withLock { $0.discardsRestoredTasks = true }
        for task in await urlSession.allTasks {
            state.withLock { state in
                if state.transfer(for: task) == nil { state.stop(task) }
            }
        }
    }

    /// Cancels the transfer for `key`, keeping resume data at the key's resume URL when the server allows it; every
    /// caller waiting on it gets `.cancelled`. Does nothing when no transfer for `key` is running.
    func cancel(key: String) {
        guard let task = state.withLock({ $0.transfers[key]?.task }) else { return }
        cancelKeepingResumeData(task, key: key)
    }

    /// iOS: the app delegate's completion handler, run once on the main thread after the session has delivered all
    /// its events; at once when they were delivered before this call.
    func setBackgroundCompletionHandler(_ handler: @escaping @MainActor () -> Void) {
        let runNow = backgroundEvents.withLock { events in
            guard events.finishedWithoutHandler else {
                events.handler = handler
                return false
            }
            events.finishedWithoutHandler = false
            return true
        }
        if runNow { DispatchQueue.main.async { handler() } }   // UIKit requires the main thread
    }

    // MARK: URLSessionDownloadDelegate

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let key = Request.validKey(downloadTask.taskDescription) else {
            logger.error("discarded a finished download with no usable key")
            return
        }
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        do {
            // One lock for the look and the move: a task stopped before it leaves no file, and the file of one stopped
            // after it is there for whoever stopped the task to delete.
            try state.withLock { state in
                guard !state.isDiscarded(downloadTask) else { return }
                // No transfer means a task restored after a relaunch that nobody has joined: whether it was resumed is
                // unknown, and the installer hashes the file anyway.
                let resumed = state.transfer(for: downloadTask)?.resumed ?? true
                // An error body is not the file; didCompleteWithError reports the status.
                guard Self.isSuccess(status: status, resumed: resumed) else { return }
                try Self.moveFinishedDownload(from: location, to: layout.downloadURL(fileName: key))
                state.movedTaskIDs.insert(downloadTask.taskIdentifier)
            }
        } catch {
            let nsError = error as NSError
            logger.error("could not keep the download of \(key, privacy: .private): \(nsError.domain, privacy: .public) \(nsError.code, privacy: .public)")
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let callbacks = state.withLock { state -> [@Sendable (Int64) -> Void] in
            guard let transfer = state.transfer(for: downloadTask), let key = Request.validKey(downloadTask.taskDescription) else {
                return []
            }
            state.transfers[key]?.bytesWritten = totalBytesWritten
            return transfer.waiters.map(\.progress)
        }
        for callback in callbacks { callback(totalBytesWritten) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let key = Request.validKey(task.taskDescription)
        let nsError = error.map { $0 as NSError }
        let resumeData = nsError?.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        // One lock for all of it, so each waiter is resumed by exactly one call and the next download of this key
        // either runs before the resume data is written or sees all of it.
        let (transfer, moved) = state.withLock { state -> (Transfer?, Bool) in
            state.completedTaskIDs.insert(task.taskIdentifier)
            let moved = state.movedTaskIDs.remove(task.taskIdentifier) != nil
            guard let key else { return (nil, moved) }
            if let resumeData, !state.stoppedTaskIDs.contains(task.taskIdentifier), !state.isDiscarded(task) {
                Self.keepResumeData(resumeData, at: layout.resumeDataURL(fileName: key, network: Self.network(of: task)))
            }
            guard state.transfer(for: task) != nil else { return (nil, moved) }
            return (state.transfers.removeValue(forKey: key), moved)
        }
        guard let transfer, let key else {
            // A task restored after a relaunch that nobody joined: its file was kept by didFinishDownloadingTo, its
            // resume data above, both where the next download of its key looks.
            if let nsError, let key {
                logger.error("download of \(key, privacy: .private) with no caller failed: \(nsError.domain, privacy: .public) \(nsError.code, privacy: .public)")
            }
            return
        }
        let outcome: Result<Void, TransferError>
        if let nsError {
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                outcome = .failure(.cancelled)
            } else {
                logger.error("download of \(key, privacy: .private) failed: \(nsError.domain, privacy: .public) \(nsError.code, privacy: .public)")
                outcome = .failure(Self.isWriteFailure(nsError) ? .writeFailed : .transport)
            }
        } else {
            let status = (task.response as? HTTPURLResponse)?.statusCode ?? 0
            if !Self.isSuccess(status: status, resumed: transfer.resumed) {
                outcome = .failure(.http(status))
            } else if !moved {
                outcome = .failure(.writeFailed)
            } else {
                outcome = .success(())
            }
        }
        for waiter in transfer.waiters { waiter.continuation.resume(with: outcome) }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        // Taken, not read: the system's handler must run exactly once.
        let handler = backgroundEvents.withLock { events -> (@MainActor () -> Void)? in
            guard let handler = events.handler.take() else {
                events.finishedWithoutHandler = true
                return nil
            }
            return handler
        }
        guard let handler else { return }
        DispatchQueue.main.async { handler() }   // UIKit requires the main thread
    }

    // MARK: Helpers

    /// A task for `request`, resuming from its key's resume data when that is usable, fresh otherwise. Runs under
    /// the state lock, so no resume data is written for this key meanwhile.
    ///
    /// The resume file is read and deleted before URLSession sees it: `downloadTask(withResumeData:)` raises an
    /// uncaught Objective-C exception on bytes it cannot parse (seen with non-plist bytes and with a wrongly typed
    /// value; ADR 0014, the "Resume data" row; pinned by `DownloadSessionTests.unusableResumeData`), so only a
    /// property-list dictionary is handed over, and only once it is deleted. A blob that still crashes it does so
    /// once, not on every launch; one that cannot be deleted is not used.
    ///
    /// A task made from resume data goes over the networks its first request allowed, and nothing can change that. So
    /// it is used only when they are the ones `request` allows, and resume data for the others is deleted.
    ///
    /// Either task carries `request.expectedBytes` as its byte estimate before the caller resumes it.
    private func makeTask(for request: Request) -> (task: URLSessionDownloadTask, resumed: Bool) {
        let resumeURL = layout.resumeDataURL(fileName: request.key, network: request.network)
        var resumeData = try? Data(contentsOf: resumeURL)
        for url in layout.resumeDataURLs(fileName: request.key) {
            do {
                try FileManager.default.removeItem(at: url)
            } catch let error as CocoaError where error.code == .fileNoSuchFile {
                // No resume data for this key: the usual case.
            } catch {
                let nsError = error as NSError
                logger.error("did not use resume data of \(request.key, privacy: .private) that could not be deleted: \(nsError.domain, privacy: .public) \(nsError.code, privacy: .public)")
                if url == resumeURL { resumeData = nil }
            }
        }
        if let resumeData {
            if Self.isPropertyListDictionary(resumeData) {
                let task = urlSession.downloadTask(withResumeData: resumeData)
                if task.originalRequest?.url?.absoluteString == request.url.absoluteString,
                   Self.network(of: task) == request.network {
                    task.taskDescription = request.key
                    task.countOfBytesClientExpectsToReceive = request.expectedBytes
                    return (task, true)
                }
                // Never started and has no key: it completes as cancelled and is ignored.
                task.cancel()
            }
            logger.error("discarded resume data of \(request.key, privacy: .private) that does not resume its request")
        }
        var urlRequest = URLRequest(url: request.url, cachePolicy: .useProtocolCachePolicy)
        urlRequest.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        urlRequest.allowsExpensiveNetworkAccess = request.network == .any
        let task = urlSession.downloadTask(with: urlRequest)
        task.taskDescription = request.key
        task.countOfBytesClientExpectsToReceive = request.expectedBytes
        return (task, false)
    }

    /// Cancels `task` by its object, keeping resume data only while the task is still registered: once it has
    /// completed, a newer download of the key may already have used and deleted the blob.
    ///
    /// No test reaches the keep path. `StubURLProtocol` delivers a response in one piece, so a test cannot cancel a
    /// transfer partway through its body, and the tests that resume start from a blob they write themselves. The same
    /// goes for `stopRestoredTasks(keepingResumeData:where:)`, whose keep path was run once by hand against a local
    /// server that takes ranges: the next download went on from where the task was stopped (macOS 27, 2026-12-25).
    /// Resuming against GitHub's asset host (a 206, resume data across its signed redirect) is unverified (ADR 0014).
    private func cancelKeepingResumeData(_ task: URLSessionDownloadTask, key: String) {
        task.cancel { [self] data in
            guard let data else { return }
            state.withLock { state in
                guard state.transfer(for: task) != nil else { return }
                Self.keepResumeData(data, at: layout.resumeDataURL(fileName: key, network: Self.network(of: task)))
            }
        }
    }

    /// The networks `task` may use, read from its request, which a restored task and one made from resume data keep.
    private static func network(of task: URLSessionTask) -> DownloadNetwork {
        task.originalRequest?.allowsExpensiveNetworkAccess == false ? .unmetered : .any
    }

    /// Moves a finished download from URLSession's temporary file to `destination`, replacing any file there, then
    /// marks it Protected Until First User Authentication, so the installer can hash it after a background relaunch on
    /// a locked phone even when the app's default class is Complete (ADR 0028). A move keeps the file's own class, so
    /// the folder's does not help. Marking is best effort: it can fail while the phone is locked, and a download the
    /// installer cannot read is kept for its next attempt, never deleted.
    static func moveFinishedDownload(from location: URL, to destination: URL) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fileManager.fileExists(atPath: destination.path(percentEncoded: false)) {
            try fileManager.removeItem(at: destination)
        }
        try fileManager.moveItem(at: location, to: destination)
        do {
            try FileProtection.setReadableAfterFirstUnlock(destination)
        } catch {
            let nsError = error as NSError
            logger.error("protection not set on the download \(destination.lastPathComponent, privacy: .private): \(nsError.domain, privacy: .public) \(nsError.code, privacy: .public)")
        }
    }

    /// Whether a transfer ended because its file could not be written on the device, as when the disk is full, and not
    /// because of the network. A foreground session whose volume was full gave POSIX `ENOSPC` itself, with no `URLError`
    /// round it, and `FileManager` gives Cocoa's `fileWriteOutOfSpace` for the same disk (macOS 27, 2026-12-26); the
    /// `URLError` codes are those Apple documents for a download's file. Any other error counts as the network's.
    static func isWriteFailure(_ error: NSError) -> Bool {
        switch error.domain {
        case NSPOSIXErrorDomain where [ENOSPC, EDQUOT].contains(Int32(truncatingIfNeeded: error.code)):
            true
        case NSURLErrorDomain where [NSURLErrorCannotCreateFile, NSURLErrorCannotOpenFile, NSURLErrorCannotCloseFile,
                                     NSURLErrorCannotWriteToFile, NSURLErrorCannotRemoveFile,
                                     NSURLErrorCannotMoveFile].contains(error.code):
            true
        case NSCocoaErrorDomain where error.code == NSFileWriteOutOfSpaceError:
            true
        default:
            error.underlyingErrors.contains { isWriteFailure($0 as NSError) }
        }
    }

    private static func isPropertyListDictionary(_ data: Data) -> Bool {
        (try? PropertyListSerialization.propertyList(from: data, format: nil)) is [String: Any]
    }

    /// Readable once the phone has been unlocked once, so a transfer that fails on a locked phone can still resume.
    private static func keepResumeData(_ data: Data, at url: URL) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            logger.error("could not keep resume data \(url.lastPathComponent, privacy: .private)")
        }
    }
}
