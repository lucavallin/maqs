extension LookaheadTests {
    /// A stem (way 100) drawn north from node 1 to node 2 at the origin, where two branches leave: way 201 nearly
    /// straight on (about 6° to the left) and way 202 a sharper turn (about 31° to the right). No tags.
    static func fork() -> RoadNetwork {
        RoadNetwork([
            Way(100, [(1, 0, -100), (2, 0, 0)]),
            Way(201, [(2, 0, 0), (3, -10, 100)]),
            Way(202, [(2, 0, 0), (4, 60, 100)]),
        ])
    }

    /// One way (100) with two corners: a right bend at about 102 m and a left bend at about 306 m.
    static let sBend = Way(100, [(1, 0, 0), (5, 100, 20), (6, 200, 0), (7, 300, -20), (2, 400, 0)])

    /// A T-junction: the through road (100) drawn east through node 3, 100 m along it, and a stem (200) that ends
    /// there, heading north-east from the south-west, or north-west from the south-east when `mirrored`. No tags.
    static func tJunction(mirrored: Bool = false) -> RoadNetwork {
        RoadNetwork([
            Way(100, [(1, 0, 0), (3, 100, 0), (2, 200, 0)]),
            Way(200, [(4, mirrored ? 150 : 50, -100), (3, 100, 0)]),
        ])
    }

    /// A roundabout drawn as one ring (300), counter-clockwise round a 40 m square from its south-east corner (node
    /// 20), with a node at the middle of each side: south 11, east 12, north 13, west 14. It is `junction=roundabout`
    /// with no `oneway` tag, so one-way in its drawing direction. Along it: east 20 m, north 60 m, west 100 m, south
    /// 140 m, and the closing node 160 m.
    static let ring = Way(300, [
        (20, 40, 0), (12, 40, 20), (21, 40, 40), (13, 20, 40), (22, 0, 40), (14, 0, 20), (23, 0, 0), (11, 20, 0),
        (20, 40, 0),
    ], junction: "roundabout")

    /// The ring with an entry on SS1 (100) from the south, an exit on SP2 (200) to the east and SS1 (400) leaving
    /// north. From the entry the walk crosses the ring's closing node before it reaches either exit.
    static func roundabout() -> RoadNetwork {
        RoadNetwork([
            Way(100, [(1, 20, -100), (11, 20, 0)], ref: "SS1"),
            Way(200, [(12, 40, 20), (2, 140, 20)], ref: "SP2"),
            Self.ring,
            Way(400, [(13, 20, 40), (4, 20, 140)], ref: "SS1"),
        ])
    }
}
