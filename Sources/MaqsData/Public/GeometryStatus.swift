/// How completely a trail's geometry could be assembled.
///
/// A later version can add a case, also a minor one: give a `switch` over it a `default`.
public enum GeometryStatus: Sendable, Equatable {
    /// One continuous leg that uses every member way that is walked: lifts and ferries are left out.
    case ordered
    /// Several legs, separated by gaps; no member way is missing.
    case gaps
    /// Any number of legs: a member way is missing from the source data (or has fewer than two located nodes), or
    /// the trail has no geometry at all.
    case incomplete
    /// A status written by a newer data release, as the file states it.
    case other(String)

    init(_ text: String) {
        switch text {
        case "ordered": self = .ordered
        case "gaps": self = .gaps
        case "incomplete": self = .incomplete
        default: self = .other(text)
        }
    }
}
