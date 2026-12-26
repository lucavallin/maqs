import Foundation
import Synchronization

/// Installs one pack: downloads every file of the chosen entries (at most two at once), verifies size and SHA-256,
/// moves the files into place, writes `pack.json` last, then sweeps the files the record no longer names.
///
/// What a crash leaves at each step: while downloading or verifying, only `downloads/` changes, and a completed file
/// there is reused after a hash check. Files are moved to `packs/<pack>/<layer>/<sha256>/<file>`, never over a file
/// the live `pack.json` names with other bytes, so until `pack.json` is replaced the old pack is whole and the moved
/// files are orphans the launch sweep removes. After `pack.json` is replaced, the new pack is whole and the old files
/// are orphans.
struct Installer: Sendable {
    /// One file to fetch for one layer.
    struct FileJob: Sendable, Equatable {
        let layer: Layer
        let entry: ManifestEntry

        /// The `DownloadSession` key: it names the bytes, so a file left in `downloads/` can only be this one.
        var key: String { "\(entry.sha256)-\(entry.file)" }
    }

    /// What one install downloads and the record it writes.
    struct Plan: Sendable {
        let id: PackID
        let release: String
        /// Files to download; layers already installed with the same SHA-256s are not in it.
        let jobs: [FileJob]
        /// The record to write when every job has been verified and moved: the existing record's layers, with the
        /// layers being installed replaced.
        let record: PackRecord
        /// Bytes to download, as the manifest lists them.
        var totalBytes: Int64 { jobs.reduce(0) { $0 + $1.entry.bytes } }
    }

    /// Most downloads one install runs at once.
    static let concurrency = 2

    let store: PackStore
    let session: DownloadSession

    /// Decides what to download. Throws `layerUnreadable` before any request when a configured layer offers no
    /// version this package reads. `region` is the pack's entry in the manifest, `nil` for a base pack: the record takes
    /// its names and box from there, never from `existing`.
    static func plan(id: PackID, release: String, region: ManifestRegion?,
                     selections: [Layer: ReadableVersions.Selection], existing: PackRecord?) throws -> Plan {
        var jobs: [FileJob] = []
        // Starts from every installed layer: a layer left out here would be deleted by the sweep after the install.
        var files = existing?.files ?? [:]
        for (layer, selection) in selections.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            switch selection {
            case .unreadable:
                throw DownloadError.layerUnreadable(layer)
            case .readable(let version, let entries):
                if let installed = existing?.files[layer], Set(installed.map(\.sha256)) == Set(entries.map(\.sha256)) {
                    continue
                }
                jobs += entries.map { FileJob(layer: layer, entry: $0) }
                files[layer] = entries.map {
                    RecordFile(fileName: $0.file, role: $0.role, schemaVersion: version, sha256: $0.sha256,
                               bytes: $0.bytes, dataDate: $0.dataDate)
                }
            }
        }
        let record = PackRecord(id: id, release: release, files: files, names: PackRecord.usable(region?.name ?? [:]),
                                bbox: region.flatMap { BoundingBox($0.bbox) })
        return Plan(id: id, release: release, jobs: jobs, record: record)
    }

    /// Runs `plan`. Throws `DownloadError` for a transfer, size, checksum or cancellation failure or a download that
    /// cannot be read, and `StorageError` when a download cannot be written, as on a full disk, a file cannot be moved
    /// or the record cannot be written; in every case the installed pack is the one before the call.
    ///
    /// Every file is downloaded over a network `network` allows. `progress` gets the bytes received over every file,
    /// from several threads, and once more with the final count when every download has finished. `onVerifying` is
    /// called once, when every download has finished and hashing starts.
    ///
    /// `@concurrent`, so the hashing and moving never hold the caller's actor (`Maqs`), which keeps answering other
    /// calls while they run.
    @concurrent func run(_ plan: Plan, network: DownloadNetwork, progress: @escaping @Sendable (DownloadProgress) -> Void,
             onVerifying: @escaping @Sendable () -> Void) async throws {
        let total = plan.totalBytes
        let received = Mutex<[String: Int64]>([:])
        let report: @Sendable (String, Int64) -> Void = { key, bytes in
            let sum = received.withLock { received in
                received[key] = bytes
                return received.values.reduce(0, +)
            }
            progress(DownloadProgress(bytesReceived: sum, totalBytes: total))
        }
        // When a download throws, leaving the group cancels the others, and each cancels its transfer.
        try await withThrowingTaskGroup(of: Void.self) { group in
            var pending = plan.jobs[...]
            var running = 0
            while running > 0 || !pending.isEmpty {
                while running < Self.concurrency, let job = pending.popFirst() {
                    group.addTask { try await fetch(job, network: network) { report(job.key, $0) } }
                    running += 1
                }
                _ = try await group.next()
                running -= 1
            }
        }
        // Every transfer has completed, so no callback can follow this one.
        progress(DownloadProgress(bytesReceived: received.withLock { $0.values.reduce(0, +) }, totalBytes: total))

        onVerifying()
        try signposter.withIntervalSignpost(
            "verify", id: signposter.makeSignpostID(),
            "\(plan.jobs.count, privacy: .public) files, \(total, privacy: .private) bytes"
        ) {
            for job in plan.jobs {
                if Task.isCancelled { throw DownloadError.cancelled }
                try verify(job)
            }
        }
        do {
            try signposter.withIntervalSignpost(
                "move", id: signposter.makeSignpostID(),
                "\(plan.jobs.count, privacy: .public) files, \(total, privacy: .private) bytes"
            ) {
                for job in plan.jobs {
                    try store.moveIntoPlace(from: store.layout.downloadURL(fileName: job.key),
                                            to: store.layout.fileURL(plan.id, layer: job.layer, sha256: job.entry.sha256,
                                                                     fileName: job.entry.file))
                }
                try store.write(plan.record)
            }
        } catch {
            // The record is unchanged and names none of the files moved so far; the sweep removes them, and the
            // whole directory when this was the first install.
            store.sweep(plan.id)
            throw error
        }
        store.sweep(plan.id)
        logger.info("installed \(plan.id.directoryName, privacy: .private): \(plan.jobs.count, privacy: .public) files, \(total, privacy: .private) bytes")
    }

    /// Reuses a completed file in `downloads/` when its size and hash match, and throws when it cannot be read;
    /// otherwise downloads it, resuming when the session kept resume data.
    private func fetch(_ job: FileJob, network: DownloadNetwork,
                       progress: @escaping @Sendable (Int64) -> Void) async throws {
        if Task.isCancelled { throw DownloadError.cancelled }
        let destination = store.layout.downloadURL(fileName: job.key)
        if try reuseLeftover(job, at: destination) {
            progress(job.entry.bytes)
            return
        }
        let request = DownloadSession.Request(url: job.entry.url, key: job.key, expectedBytes: job.entry.bytes,
                                              network: network)
        do {
            // The session checks for cancellation once the transfer is registered, so a cancellation that arrives
            // before then, when this handler finds nothing to cancel, still stops it.
            try await withTaskCancellationHandler {
                try await session.download(request, progress: progress)
            } onCancel: { [session] in
                session.cancel(key: job.key)
            }
        } catch let error as TransferError {
            throw Self.downloadError(error, file: job.entry.file)
        } catch is CancellationError {
            throw DownloadError.cancelled
        }
    }

    /// Whether a file already at `url` is the job's bytes. One of another size or digest is deleted, so a failed
    /// download leaves nothing to hash again next time. One that cannot be read throws, through ``digest(of:file:)``,
    /// and is kept: downloading it again would replace it.
    private func reuseLeftover(_ job: FileJob, at url: URL) throws -> Bool {
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return false }
        if Self.size(of: url) == job.entry.bytes, try digest(of: url, file: job.entry.file) == job.entry.sha256 {
            logger.info("reusing the download of \(job.entry.file, privacy: .private)")
            return true
        }
        discard(url, file: job.entry.file)
        return false
    }

    /// Size first, so a short or long file is never hashed. A file of another size or digest is deleted; one that
    /// cannot be read is kept (``digest(of:file:)``).
    private func verify(_ job: FileJob) throws {
        let url = store.layout.downloadURL(fileName: job.key)
        guard Self.size(of: url) == job.entry.bytes else {
            logger.error("size mismatch: \(job.entry.file, privacy: .private)")
            discard(url, file: job.entry.file)
            throw DownloadError.sizeMismatch(file: job.entry.file)
        }
        guard try digest(of: url, file: job.entry.file) == job.entry.sha256 else {
            logger.error("checksum mismatch: \(job.entry.file, privacy: .private)")
            discard(url, file: job.entry.file)
            throw DownloadError.checksumMismatch(file: job.entry.file)
        }
    }

    /// The SHA-256 of a download. A file that cannot be read, as under Complete data protection while the phone is
    /// locked, may well be the right bytes, so it is kept for the next attempt rather than deleted and downloaded again
    /// (up to 1.9 GiB; ADR 0028). The install fails with `network(statusCode: nil)`, whose text says to try again,
    /// because a new case would change the public `DownloadError`.
    private func digest(of url: URL, file: String) throws -> String {
        do {
            return try FileHash.sha256(of: url)
        } catch {
            let nsError = error as NSError
            logger.error("cannot read the download of \(file, privacy: .private), kept for the next attempt: \(nsError.domain, privacy: .public) \(nsError.code, privacy: .public)")
            throw DownloadError.network(statusCode: nil)
        }
    }

    /// Deletes a download that is not the expected file. A failure is only logged: the next download of the key
    /// replaces the file, and verification refuses it meanwhile.
    private func discard(_ url: URL, file: String) {
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            logger.error("could not delete the download of \(file, privacy: .private)")
        }
    }

    private static func size(of url: URL) -> Int64? {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
        return (attributes?[.size] as? NSNumber)?.int64Value
    }

    /// The error the caller sees for a failed transfer: a `StorageError` when the device could not keep the file, else
    /// a `DownloadError`. A status of 0 means no HTTP response, so no status.
    private static func downloadError(_ error: TransferError, file: String) -> any Error {
        switch error {
        case .cancelled:
            return DownloadError.cancelled
        case .http(let status):
            logger.error("download of \(file, privacy: .private) failed: HTTP \(status, privacy: .public)")
            return DownloadError.network(statusCode: status == 0 ? nil : status)
        case .transport:
            logger.error("download of \(file, privacy: .private) failed")
            return DownloadError.network(statusCode: nil)
        case .writeFailed:
            logger.error("download of \(file, privacy: .private) could not be written")
            return StorageError.writeFailed(file)
        }
    }
}
