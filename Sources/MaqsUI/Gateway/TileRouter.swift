import Foundation
import MaqsCore

/// One PMTiles file the gateway can read.
struct LocalArchive: Sendable, Equatable {
    var pack: PackID
    var layer: TileLayer
    var url: URL
    var minZoom: Int
    var maxZoom: Int
    var bounds: BoundingBox
    var dataDate: Date?
}

/// An installed region: its box and the archives of its pack.
struct InstalledRegion: Sendable, Equatable {
    var id: String
    var bbox: BoundingBox
    var archives: [LocalArchive]
}

/// What is installed: regions (the authority inside their boxes) and base packs (below online).
struct RoutingTable: Sendable, Equatable {
    var regions: [InstalledRegion]
    var basePacks: [LocalArchive]
}

/// Where a tile request is answered.
enum Route: Sendable, Equatable {
    /// From the first of these archives that has the tile, or by their word that none has.
    case local([URL])
    /// An installed region covers the tile but has no archive for it: answer with no tile, never online.
    case empty
    /// Outside every installed region.
    case online
}

/// Decides where a tile comes from. Inside an installed region the region is the authority, even for a layer it lacks;
/// outside every region it is online. Below online, through ``fallback(_:in:)``, sit the ring of tiles a region's
/// archives may hold round its box, and then the base packs.
enum TileRouter {
    static func route(_ request: TileRequest, in table: RoutingTable) -> Route {
        let covering = table.regions.filter { covers($0, request) }
        guard !covering.isEmpty else { return .online }
        // Past its last zoom a terrain archive still answers that it has no such tile: MapLibre then shades with the
        // tile above, so nothing is missing (ADR 0049). Of the other layers nothing would be drawn, so there it is a
        // hole. The archives that have the zoom rank before those that end earlier.
        let candidates = covering.flatMap(\.archives).filter {
            holds($0, request) || request.layer == .terrain && holds($0, request, anyFinerZoom: true)
        }
        return candidates.isEmpty ? .empty : .local(candidates.sorted(by: ranksBefore).map(\.url))
    }

    /// The archives to try, in order, when online cannot be asked or has failed: the regions whose box is at most one
    /// tile away, then the base packs that cover the tile. Only reading an archive tells whether it holds the tile:
    /// regions are cut with a ring of one tile at every zoom, or with none, and the header does not say which.
    static func fallback(_ request: TileRequest, in table: RoutingTable) -> [LocalArchive] {
        let ring = table.regions.flatMap(\.archives).filter { holds($0, request, ring: 1) }
        let basePacks = table.basePacks.filter { holds($0, request) }
        return ring.sorted(by: ranksBefore) + basePacks.sorted(by: ranksBefore)
    }

    /// A region covers a tile by the bounds of its archives of that layer, or by its own box when it has none.
    private static func covers(_ region: InstalledRegion, _ request: TileRequest) -> Bool {
        let box = tileBox(request)
        let ofLayer = region.archives.filter { $0.layer == request.layer }
        if ofLayer.isEmpty { return intersects(box, region.bbox) }
        return ofLayer.contains { intersects(box, $0.bounds) }
    }

    /// Whether the archive has the tile's layer and zoom, and its box touches the tile or one at most `ring` tiles away.
    /// With `anyFinerZoom`, a zoom past its last counts too.
    private static func holds(_ archive: LocalArchive, _ request: TileRequest, ring: Int = 0,
                              anyFinerZoom: Bool = false) -> Bool {
        archive.layer == request.layer && archive.minZoom <= request.z && (request.z <= archive.maxZoom || anyFinerZoom)
            && intersects(tileBox(request, ring: ring), archive.bounds)
    }

    /// Highest `maxZoom`, then lowest `minZoom`, so a region's own zoom 12 comes before a file of zoom 12 alone, then
    /// newest `dataDate` (none is oldest), then the pack id.
    private static func ranksBefore(_ a: LocalArchive, _ b: LocalArchive) -> Bool {
        if a.maxZoom != b.maxZoom { return a.maxZoom > b.maxZoom }
        if a.minZoom != b.minZoom { return a.minZoom < b.minZoom }
        if a.dataDate != b.dataDate { return (a.dataDate ?? .distantPast) > (b.dataDate ?? .distantPast) }
        return identifier(a.pack) < identifier(b.pack)
    }

    private static func identifier(_ pack: PackID) -> String {
        switch pack {
        case .region(let id), .base(let id): id
        }
    }

    /// The Web Mercator extent in degrees of the tile and `ring` tiles on each side of it. At the edge of the world it
    /// runs past the edge and does not wrap, as the archives' rings stop there.
    private static func tileBox(_ request: TileRequest, ring: Int = 0) -> BoundingBox {
        let n = Double(1 << request.z)
        func longitude(_ x: Int) -> Double { Double(x) / n * 360 - 180 }
        func latitude(_ y: Int) -> Double { atan(sinh(Double.pi * (1 - 2 * Double(y) / n))) * 180 / .pi }
        return BoundingBox(
            minLon: longitude(request.x - ring), minLat: latitude(request.y + 1 + ring),
            maxLon: longitude(request.x + 1 + ring), maxLat: latitude(request.y - ring))
    }

    /// Touching edges count as intersecting.
    private static func intersects(_ a: BoundingBox, _ b: BoundingBox) -> Bool {
        a.minLon <= b.maxLon && b.minLon <= a.maxLon && a.minLat <= b.maxLat && b.minLat <= a.maxLat
    }
}
