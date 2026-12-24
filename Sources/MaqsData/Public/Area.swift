/// An administrative area of an installed region: a region, a district or a municipality.
public struct Area: Sendable, Identifiable, Equatable {
    /// The OSM relation id. It survives a new data release, so an app can store it.
    public typealias ID = Int64

    /// How large an area is, in the tree of areas.
    ///
    /// Not every country has all three: Slovenia has municipalities only, and in Germany a city that is its own
    /// district has no municipality.
    ///
    /// A later version can add a case, also a minor one: give a `switch` over it a `default`.
    public enum Level: String, Sendable, CaseIterable {
        /// The largest: an Italian region, a Swiss canton, an Austrian or German state.
        case region
        /// Between the two: an Italian province, a French department, an Austrian or German district.
        case district
        /// The smallest: an Italian *comune*, a Swiss, Austrian or German municipality, a French commune.
        case municipality
    }

    /// The OSM relation id.
    public let id: ID
    /// The area's level.
    public let level: Level
    /// The `name` tag, which can hold several languages (`Bolzano - Bozen`). Names are not unique.
    public let name: String
    /// The `name:it`, `name:de`, `name:fr`, `name:fur`, `name:sl` and `name:en` tags, keyed `it`, `de`, `fr`, `fur`,
    /// `sl` and `en`; only tags the area has.
    public let localizedNames: [String: String]
    /// The smallest area of a larger level that holds this one, or nil when its file has none. A municipality can have
    /// a region here, where there is no district.
    public let parent: ID?
}
