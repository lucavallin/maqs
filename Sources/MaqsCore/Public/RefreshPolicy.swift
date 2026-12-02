/// When a cached document is good enough.
public enum RefreshPolicy: Sendable, Equatable {
    /// Use the cache while it is younger than the configured maximum age; fetch otherwise.
    case ifStale
    /// Always ask the server, with `If-None-Match` so an unchanged document costs no body.
    case always
}
