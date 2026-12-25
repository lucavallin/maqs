/// Which networks the files of an install may be downloaded over.
public enum DownloadNetwork: Sendable {
    /// Any network, mobile data included.
    case any
    /// Only a network the system does not call expensive: no mobile data and no personal hotspot. Low Data Mode, which
    /// is about something else, changes nothing.
    ///
    /// With a background session (``MaqsConfiguration/backgroundSessionIdentifier``) the download waits until there is
    /// such a network, and the pack stays ``PackState/downloading(_:)`` meanwhile. Every later install, also one over
    /// ``any`` network, stays queued behind it. With a foreground session it fails
    /// with ``DownloadError/network(statusCode:)`` without a status.
    case unmetered
}
