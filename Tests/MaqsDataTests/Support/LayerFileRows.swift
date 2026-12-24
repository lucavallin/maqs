import CoreLocation

/// A bounding box as the layer files store it, for the R*Tree row of a record.
struct RowBox {
    var minLon: Double
    var minLat: Double
    var maxLon: Double
    var maxLat: Double

    /// The box around `coordinates`, or `nil` when there are none (the pipeline then writes no R*Tree row).
    init?(around coordinates: [CLLocationCoordinate2D]) {
        guard let first = coordinates.first else { return nil }
        minLon = first.longitude
        maxLon = first.longitude
        minLat = first.latitude
        maxLat = first.latitude
        for coordinate in coordinates.dropFirst() {
            minLon = min(minLon, coordinate.longitude)
            maxLon = max(maxLon, coordinate.longitude)
            minLat = min(minLat, coordinate.latitude)
            maxLat = max(maxLat, coordinate.latitude)
        }
    }
}

/// One `trails` row. `nil` columns are NULL; `bbox` nil writes no R*Tree row and NULL bounds, as the pipeline does
/// for a trail without geometry.
struct TrailRow {
    var id: Int64
    var source: String
    var sourceID: String
    var sourceLicence: String?
    var sourceDate: String?
    var osmType: String?
    var osmID: Int64?
    var ref: String?
    var refREI: String?
    var name: String?
    var difficulty: Int?
    var difficultyScheme: String?
    var difficultyValue: String?
    var network: String?
    var `operator`: String?
    var osmcSymbol: String?
    var fromName: String?
    var toName: String?
    var roundtrip: Bool?
    var surveyDate: String?
    var website: String?
    var length: Double
    var ascent: Double?
    var descent: Double?
    var bbox: RowBox?
    var geometry: String
    var geometryStatus: String
    var secondaryOf: Int64?

    /// An OSM relation trail by default (`relation/<id>`). `geometry` defaults to `legs` encoded, `bbox` to the box around them.
    init(
        id: Int64, source: String = "osm", sourceID: String? = nil, sourceLicence: String? = "ODbL 1.0",
        sourceDate: String? = "2026-10-14T20:21:12Z", osmType: String? = "relation", osmID: Int64? = nil,
        ref: String? = nil, refREI: String? = nil, name: String? = nil,
        difficulty: Int? = nil, difficultyScheme: String? = nil, difficultyValue: String? = nil,
        network: String? = nil, operator: String? = nil, osmcSymbol: String? = nil,
        fromName: String? = nil, toName: String? = nil, roundtrip: Bool? = nil,
        surveyDate: String? = nil, website: String? = nil,
        length: Double = 0, ascent: Double? = nil, descent: Double? = nil,
        legs: [[CLLocationCoordinate2D]] = [], geometry: String? = nil, geometryStatus: String = "ordered",
        secondaryOf: Int64? = nil
    ) {
        self.id = id
        self.source = source
        self.sourceID = sourceID ?? "relation/\(id)"
        self.sourceLicence = sourceLicence
        self.sourceDate = sourceDate
        self.osmType = osmType
        self.osmID = osmID ?? (osmType == nil ? nil : id)
        self.ref = ref
        self.refREI = refREI
        self.name = name
        self.difficulty = difficulty
        self.difficultyScheme = difficultyScheme
        self.difficultyValue = difficultyValue
        self.network = network
        self.operator = `operator`
        self.osmcSymbol = osmcSymbol
        self.fromName = fromName
        self.toName = toName
        self.roundtrip = roundtrip
        self.surveyDate = surveyDate
        self.website = website
        self.length = length
        self.ascent = ascent
        self.descent = descent
        self.bbox = RowBox(around: legs.flatMap { $0 })
        self.geometry = geometry ?? Polyline6Encoder.encode(legs: legs)
        self.geometryStatus = geometryStatus
        self.secondaryOf = secondaryOf
    }
}

/// One `places` row; the R*Tree row is the point itself.
struct PlaceRow {
    var id: Int64
    var osmType: String
    var osmID: Int64
    var kind: String
    var name: String?
    var nameIT: String?
    var nameDE: String?
    var nameFUR: String?
    var nameSL: String?
    var nameFR: String?
    var ele: Double?
    var wikidata: String?
    var coordinate: CLLocationCoordinate2D
    var rankScore: Double

    /// An OSM node by default, with `osmID` equal to `id`.
    init(
        id: Int64, osmType: String = "node", osmID: Int64? = nil, kind: String = "peak",
        name: String? = nil, nameIT: String? = nil, nameDE: String? = nil, nameFUR: String? = nil, nameSL: String? = nil,
        nameFR: String? = nil, ele: Double? = nil, wikidata: String? = nil, coordinate: CLLocationCoordinate2D,
        rankScore: Double = 0
    ) {
        self.id = id
        self.osmType = osmType
        self.osmID = osmID ?? id
        self.kind = kind
        self.name = name
        self.nameIT = nameIT
        self.nameDE = nameDE
        self.nameFUR = nameFUR
        self.nameSL = nameSL
        self.nameFR = nameFR
        self.ele = ele
        self.wikidata = wikidata
        self.coordinate = coordinate
        self.rankScore = rankScore
    }
}

/// One `segments` row. `bbox` nil writes no R*Tree row and NULL bounds.
struct SegmentRow {
    var id: Int64
    var osmWayID: Int64
    var name: String?
    var ref: String?
    var highway: String
    var surface: String?
    var oneway: Int
    var maxspeed: String?
    var length: Double
    var score: Double
    var startNode: Int64
    var endNode: Int64
    var bbox: RowBox?
    var geometry: String
    var junction: String?

    /// `osmWayID` defaults to `id`, `geometry` to `coordinates` encoded and `bbox` to the box around them.
    init(
        id: Int64, osmWayID: Int64? = nil, name: String? = nil, ref: String? = nil, highway: String = "secondary",
        surface: String? = nil, oneway: Int = 0, maxspeed: String? = nil, length: Double = 0, score: Double = 0,
        startNode: Int64, endNode: Int64, coordinates: [CLLocationCoordinate2D] = [], geometry: String? = nil,
        junction: String? = nil
    ) {
        self.id = id
        self.osmWayID = osmWayID ?? id
        self.name = name
        self.ref = ref
        self.highway = highway
        self.surface = surface
        self.oneway = oneway
        self.maxspeed = maxspeed
        self.length = length
        self.score = score
        self.startNode = startNode
        self.endNode = endNode
        self.bbox = RowBox(around: coordinates)
        self.geometry = geometry ?? Polyline6Encoder.encode(coordinates)
        self.junction = junction
    }
}

/// One `corners` row; the R*Tree row is the apex.
struct CornerRow {
    var id: Int64
    var segmentID: Int64
    var ordinal: Int
    var apex: CLLocationCoordinate2D
    var minRadius: Double
    /// `left` or `right`, in the segment's drawing direction.
    var direction: String
    var entry: Double
    var apexDistance: Double
    var exit: Double
}

/// One `areas` row. Its bounds and R*Tree row are the box around `polygons`, as the columns are NOT NULL.
struct AreaRow {
    var id: Int64
    var relationID: Int64
    /// `region`, `district` or `municipality`.
    var level: String
    var name: String
    var nameIT: String?
    var nameDE: String?
    var nameFR: String?
    var nameFUR: String?
    var nameSL: String?
    var nameEN: String?
    var parent: Int64?
    var bbox: RowBox?
    var outline: String
    var simpleOutline: String

    /// `relationID` defaults to `id` and `simplePolygons` to `polygons`. A polygon is its closed rings, the outer one
    /// first.
    init(
        id: Int64, relationID: Int64? = nil, level: String = "municipality", name: String, nameIT: String? = nil,
        nameDE: String? = nil, nameFR: String? = nil, nameFUR: String? = nil, nameSL: String? = nil,
        nameEN: String? = nil, parent: Int64? = nil, polygons: [[[CLLocationCoordinate2D]]],
        simplePolygons: [[[CLLocationCoordinate2D]]]? = nil
    ) {
        self.id = id
        self.relationID = relationID ?? id
        self.level = level
        self.name = name
        self.nameIT = nameIT
        self.nameDE = nameDE
        self.nameFR = nameFR
        self.nameFUR = nameFUR
        self.nameSL = nameSL
        self.nameEN = nameEN
        self.parent = parent
        self.bbox = RowBox(around: polygons.flatMap { $0 }.flatMap { $0 })
        self.outline = Polyline6Encoder.encode(polygons: polygons)
        self.simpleOutline = Polyline6Encoder.encode(polygons: simplePolygons ?? polygons)
    }
}

/// One `road_pieces` row: the stretch of a way that lies in an area.
struct RoadPieceRow {
    var wayID: Int64
    var from: Double
    var to: Double
    var area: Int64
    var highway = "secondary"
}

/// One `area_roads` row: the length of road of one class in an area and the areas below it.
struct AreaRoadsRow {
    var area: Int64
    var highway: String
    var length: Double
}

/// One `junctions` row: a node of another way met by the segment at `along` metres from its first vertex.
struct JunctionRow {
    var segmentID: Int64
    var node: Int64
    var along: Double
}
