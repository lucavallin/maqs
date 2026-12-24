/// A stretch of one road, as ``Roads/match(_:)`` returns it and ``Areas/coveredRoads(by:)`` takes it.
///
/// An app can store stretches and add up those of many tracks later. The encoded form stays the same in later
/// versions: an object with the keys `way`, `from` and `to`.
///
/// Both ends are measured along the way as the files draw it, from its first vertex, on the scale that ends at
/// ``RoadSegment/length``. The boundaries files measure their roads on the same scale, up to the same last number, so a
/// way covered from 0 to its length counts exactly as long as it does in an area's total. After a data update a way can
/// be longer or shorter than when a stretch was stored. The stretch then keeps its metres, and what lies beyond the
/// way's new end counts for nothing.
public struct RoadStretch: Sendable, Hashable, Codable {
    /// The OSM way id.
    public let way: RoadSegment.ID
    /// Where the stretch begins, in metres along the way in drawing direction, whichever way it was travelled.
    public let from: Double
    /// Where it ends, above ``from``.
    public let to: Double

    /// Creates a stretch as given. One that isn't a real stretch (``from`` not below ``to``, or not a finite number)
    /// covers nothing.
    public init(way: RoadSegment.ID, from: Double, to: Double) {
        self.way = way
        self.from = from
        self.to = to
    }

    private enum CodingKeys: String, CodingKey {
        case way = "way"
        case from = "from"
        case to = "to"
    }
}
