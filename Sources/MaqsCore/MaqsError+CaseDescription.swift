extension MaqsError {
    /// The error's case, with the values any log may show: a status, a version, a layer, the path of a JSON field. The
    /// names of files and packs are left out, because a region's name says where the user is or is going.
    var caseDescription: String {
        switch self {
        case .manifest, .sources, .invalidConfiguration: String(describing: self)
        case .download(let error):
            switch error {
            case .checksumMismatch: "download(checksumMismatch)"
            case .sizeMismatch: "download(sizeMismatch)"
            case .notInCatalog: "download(notInCatalog)"
            case .network, .cancelled, .layerUnreadable, .noCatalog: String(describing: self)
            }
        case .storage(let error):
            switch error {
            case .cannotCreateDirectory: "storage(cannotCreateDirectory)"
            case .writeFailed: "storage(writeFailed)"
            case .corruptRecord: "storage(corruptRecord)"
            case .fileNotFound: "storage(fileNotFound)"
            case .invalidPackID: "storage(invalidPackID)"
            }
        }
    }
}
