import CoreLocation
import Foundation
import MaqsTestSupport
import Testing
@testable import MaqsData

@Suite struct AreasTests {
    private static let veneto: Area.ID = 43_648
    private static let bellunoDistrict: Area.ID = 46_429
    private static let limana: Area.ID = 46_745
    private static let belluno: Area.ID = 46_834
    private static let ponte: Area.ID = 46_895

    /// The point `x` east and `y` north of 12° E, 46° N, in hundredths of a degree.
    private static func point(_ x: Double, _ y: Double) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: 46 + y / 100, longitude: 12 + x / 100)
    }

    /// The closed ring of a rectangle from (`x`, `y`) to (`toX`, `toY`).
    private static func rectangle(_ x: Double, _ y: Double, _ toX: Double, _ toY: Double) -> [CLLocationCoordinate2D] {
        [point(x, y), point(toX, y), point(toX, toY), point(x, toY), point(x, y)]
    }

    /// Region 1 is 10 × 10. District 10 is its western half, with municipality 100 in the south and 101 in the north;
    /// the eastern half has no district, only municipality 102, whose parent is the region.
    private static let tree = [
        AreaRow(id: 1, relationID: 1, level: "region", name: "Regione", polygons: [[rectangle(0, 0, 10, 10)]]),
        AreaRow(id: 2, relationID: 10, level: "district", name: "Provincia", parent: 1, polygons: [[rectangle(0, 0, 5, 10)]]),
        AreaRow(id: 3, relationID: 100, name: "Sud", parent: 10, polygons: [[rectangle(0, 0, 5, 5)]]),
        AreaRow(id: 4, relationID: 101, name: "Nord", parent: 10, polygons: [[rectangle(0, 5, 5, 10)]]),
        AreaRow(id: 5, relationID: 102, name: "Est", parent: 1, polygons: [[rectangle(5, 0, 10, 10)]]),
    ]

    private func write(
        _ rows: [AreaRow], roads: [AreaRoadsRow] = [], in directory: TemporaryDirectory, region: String = "synthetic"
    ) throws -> URL {
        let url = directory.url.appending(path: "\(region)-boundaries.v1.sqlite")
        try LayerFileWriter.boundaries(areas: rows, roads: roads, to: url, region: region)
        return url
    }

    private func fixtureAreas() throws -> Areas {
        try Areas(files: [Fixtures.url("test/test-boundaries.v1.sqlite")])
    }

    private func box(_ x: Double, _ y: Double, _ toX: Double, _ toY: Double) throws -> QueryArea {
        try QueryArea(minLongitude: 12 + x / 100, minLatitude: 46 + y / 100,
                      maxLongitude: 12 + toX / 100, maxLatitude: 46 + toY / 100)
    }

    // MARK: Which areas a position is in

    @Test func aPointGivesItsAreasSmallestFirst() async throws {
        let areas = try fixtureAreas()
        let found = try await areas.areas(containing: CLLocationCoordinate2D(latitude: 46.1403, longitude: 12.2167))
        #expect(found.map(\.id) == [Self.belluno, Self.bellunoDistrict, Self.veneto])
        #expect(found.map(\.level) == [.municipality, .district, .region])
        #expect(found.map(\.name) == ["Belluno", "Belluno", "Veneto"])
        #expect(found.map(\.parent) == [Self.bellunoDistrict, Self.veneto, nil])
        #expect(found.last?.localizedNames
                == ["it": "Veneto", "de": "Venetien", "fr": "Vénétie", "fur": "Venit", "sl": "Veneto", "en": "Veneto"])
        #expect(found.first?.localizedNames == ["fur": "Belun"])
        let limana = try await areas.areas(containing: CLLocationCoordinate2D(latitude: 46.095, longitude: 12.187))
        #expect(limana.map(\.id) == [Self.limana, Self.bellunoDistrict, Self.veneto])
    }

    @Test func aPointOutsideEverythingGivesNothing() async throws {
        let areas = try fixtureAreas()
        // In the Adriatic and inside Veneto's bounding box, and in Vienna.
        for (latitude, longitude) in [(45.2, 12.6), (48.2, 16.37)] {
            #expect(try await areas.areas(containing: CLLocationCoordinate2D(latitude: latitude, longitude: longitude)).isEmpty)
        }
    }

    @Test func aPointInAHoleIsNotInside() async throws {
        let directory = try TemporaryDirectory()
        let hole = Self.rectangle(4, 4, 6, 6)
        let areas = try Areas(files: [write([
            AreaRow(id: 1, relationID: 20, name: "Fuori", polygons: [[Self.rectangle(0, 0, 10, 10), hole]]),
            AreaRow(id: 2, relationID: 10, name: "Enclave", polygons: [[hole]]),
        ], in: directory)])
        #expect(try await areas.areas(containing: Self.point(5, 5)).map(\.name) == ["Enclave"])
        #expect(try await areas.areas(containing: Self.point(2, 5)).map(\.name) == ["Fuori"])
        // On the enclave's border: its western side is its own, its eastern side the other's.
        #expect(try await areas.areas(containing: Self.point(4, 5)).map(\.name) == ["Enclave"])
        #expect(try await areas.areas(containing: Self.point(6, 5)).map(\.name) == ["Fuori"])
    }

    @Test func aPointInASecondPolygonIsInside() async throws {
        let directory = try TemporaryDirectory()
        let areas = try Areas(files: [write([
            AreaRow(id: 1, name: "Isole", polygons: [[Self.rectangle(0, 0, 2, 2)], [Self.rectangle(6, 6, 8, 8)]]),
        ], in: directory)])
        #expect(try await areas.areas(containing: Self.point(7, 7)).map(\.name) == ["Isole"])
        #expect(try await areas.areas(containing: Self.point(4, 4)).isEmpty)
    }

    @Test func aMunicipalityWithoutADistrictHasItsRegion() async throws {
        let directory = try TemporaryDirectory()
        let areas = try Areas(files: [write(Self.tree, in: directory)])
        let found = try await areas.areas(containing: Self.point(7, 7))
        #expect(found.map(\.id) == [102, 1])
        #expect(found.first?.parent == 1)
    }

    /// Border points of ``tree``'s municipalities, with the one that has them.
    @Test("a border point belongs to exactly one municipality", arguments: [
        (2.5, 5.0, 101), (5.0, 2.5, 102), (5.0, 7.5, 102), (5.0, 5.0, 102), (0.0, 5.0, 101),
    ] as [(Double, Double, Area.ID)])
    func aBorderPointBelongsToExactlyOneMunicipality(x: Double, y: Double, expected: Area.ID) async throws {
        let directory = try TemporaryDirectory()
        // Each municipality in a file of its own, as on the border between two regions.
        let urls = try Self.tree.suffix(3).map { try write([$0], in: directory, region: "r\($0.relationID)") }
        for files in [urls, urls.reversed(), [urls[1], urls[2], urls[0]]] {
            let areas = try Areas(files: files)
            #expect(try await areas.areas(containing: Self.point(x, y)).map(\.id) == [expected])
        }
    }

    @Test func overlappingAreasOfOneLevelComeById() async throws {
        let directory = try TemporaryDirectory()
        let small = AreaRow(id: 1, relationID: 30, level: "district", name: "A", polygons: [[Self.rectangle(4, 0, 6, 10)]])
        let large = AreaRow(id: 1, relationID: 20, level: "district", name: "B", polygons: [[Self.rectangle(0, 0, 6, 10)]])
        let urls = [try write([small], in: directory, region: "a"), try write([large], in: directory, region: "b")]
        for files in [urls, urls.reversed()] {
            #expect(try await Areas(files: files).areas(containing: Self.point(5, 5)).map(\.id) == [20, 30])
        }
    }

    // MARK: Several files

    @Test func anAreaInTwoFilesComesBackOnce() async throws {
        let directory = try TemporaryDirectory()
        // The second file's copies have another row id and name, and municipality 100 other roads.
        let copies = Self.tree.map { row in
            var copy = row
            copy.id += 20
            copy.name = "Copia \(row.relationID)"
            return copy
        }
        let first = try write(Self.tree, roads: [AreaRoadsRow(area: 100, highway: "secondary", length: 1_000)],
                              in: directory, region: "triveneto")
        let second = try write(copies, roads: [AreaRoadsRow(area: 100, highway: "primary", length: 5)],
                               in: directory, region: "veneto")
        let areas = try Areas(files: [first, second])
        #expect(try await areas.areas(containing: Self.point(2, 2)).map(\.name) == ["Sud", "Provincia", "Regione"])
        #expect(try await areas.area(100)?.name == "Sud")
        #expect(try await areas.children(of: 10).map(\.name) == ["Nord", "Sud"])
        #expect(try await areas.areas(level: .municipality, in: box(0, 0, 10, 10)).map(\.name) == ["Est", "Nord", "Sud"])
        #expect(try await areas.search("sud").map(\.id) == [100])
        #expect(try await areas.roadLengths(in: 100) == ["secondary": 1_000])
        // The name only the second copy has does not find the area: the first file answers for it.
        #expect(try await areas.search("copia").isEmpty)
        try await areas.setFiles([second, first])
        #expect(try await areas.search("copia").count == 5)
        #expect(try await areas.roadLengths(in: 100) == ["primary": 5])
    }

    // An older file can hold the area elsewhere, or under another parent. It is still the one that answers.
    @Test func theFirstFileAnswersEvenWhereItsCopyDiffers() async throws {
        let directory = try TemporaryDirectory()
        let old = AreaRow(id: 1, relationID: 7, name: "Vecchio", parent: 1, polygons: [[Self.rectangle(0, 0, 2, 2)]])
        let new = AreaRow(id: 1, relationID: 7, name: "Nuovo", parent: 2, polygons: [[Self.rectangle(6, 6, 8, 8)]])
        let areas = try Areas(files: [write([old], in: directory, region: "a"), write([new], in: directory, region: "b")])
        #expect(try await areas.areas(containing: Self.point(7, 7)).isEmpty)
        #expect(try await areas.areas(level: .municipality, in: box(6, 6, 8, 8)).isEmpty)
        #expect(try await areas.children(of: 2).isEmpty)
        #expect(try await areas.children(of: 1).map(\.name) == ["Vecchio"])
        let outline = try #require(await areas.outline(of: 7))
        #expect(outline == AreaOutline(polygons: [[Self.rectangle(0, 0, 2, 2)]]))
    }

    // MARK: The tree

    @Test func childrenAreOneStepDownLargerLevelsFirst() async throws {
        let fixture = try fixtureAreas()
        #expect(try await fixture.children(of: Self.veneto).map(\.id) == [Self.bellunoDistrict])
        #expect(try await fixture.children(of: Self.bellunoDistrict).map(\.name) == ["Belluno", "Limana", "Ponte nelle Alpi"])
        #expect(try await fixture.children(of: Self.belluno).isEmpty)
        #expect(try await fixture.children(of: 1).isEmpty)
        let directory = try TemporaryDirectory()
        let areas = try Areas(files: [write(Self.tree, in: directory)])
        #expect(try await areas.children(of: 1).map(\.id) == [10, 102])
    }

    @Test func anAreaWhoseParentIsNotInTheFilesStillAnswers() async throws {
        let directory = try TemporaryDirectory()
        let areas = try Areas(files: [write([
            AreaRow(id: 1, relationID: 100, name: "Orfano", parent: 999, polygons: [[Self.rectangle(0, 0, 5, 5)]]),
        ], in: directory)])
        #expect(try await areas.areas(containing: Self.point(2, 2)).map(\.id) == [100])
        #expect(try await areas.area(100)?.parent == 999)
        #expect(try await areas.area(999) == nil)
        #expect(try await areas.children(of: 999).map(\.id) == [100])
        #expect(try await areas.search("orfano").map(\.id) == [100])
    }

    // MARK: By id and by box

    @Test func anAreaIsFoundByItsId() async throws {
        let areas = try fixtureAreas()
        let found = try #require(await areas.area(Self.ponte))
        #expect(found == Area(id: Self.ponte, level: .municipality, name: "Ponte nelle Alpi", localizedNames: [:],
                              parent: Self.bellunoDistrict))
        // A row id is no area id.
        #expect(try await areas.area(1) == nil)
    }

    @Test func aBoxGivesTheAreasOfOneLevelThatMeetIt() async throws {
        let directory = try TemporaryDirectory()
        let areas = try Areas(files: [write(Self.tree, in: directory)])
        #expect(try await areas.areas(level: .municipality, in: box(1, 1, 2, 2)).map(\.name) == ["Sud"])
        #expect(try await areas.areas(level: .municipality, in: box(1, 1, 2, 7)).map(\.name) == ["Nord", "Sud"])
        #expect(try await areas.areas(level: .district, in: box(1, 1, 9, 9)).map(\.name) == ["Provincia"])
        #expect(try await areas.areas(level: .district, in: box(7, 1, 9, 9)).isEmpty)
        #expect(try await areas.areas(level: .region, in: box(20, 20, 30, 30)).isEmpty)
    }

    // MARK: Search

    @Test("search finds any language", arguments: [
        "Bolzano", "Bozen", "bolzano - bozen", "boz", "Balsan", "Bolzàno", "BÓZEN", "Bulsan", "Bocen", "Bolzane", "Botzen",
    ])
    func searchFindsAnyLanguage(text: String) async throws {
        let directory = try TemporaryDirectory()
        let areas = try Areas(files: [write([
            AreaRow(id: 1, relationID: 47_207, name: "Bolzano - Bozen", nameIT: "Bolzano", nameDE: "Bozen",
                    nameFR: "Bolzane", nameFUR: "Bulsan", nameSL: "Bocen", nameEN: "Balsan Botzen",
                    polygons: [[Self.rectangle(0, 0, 5, 5)]]),
            AreaRow(id: 2, relationID: 2, name: "Merano - Meran", polygons: [[Self.rectangle(5, 0, 10, 5)]]),
        ], in: directory)])
        #expect(try await areas.search(text).map(\.id) == [47_207])
    }

    @Test func searchFindsAccentsAndSharpSWithoutThem() async throws {
        let directory = try TemporaryDirectory()
        let areas = try Areas(files: [write([
            AreaRow(id: 1, level: "region", name: "Südtirol", polygons: [[Self.rectangle(0, 0, 5, 5)]]),
            AreaRow(id: 2, name: "Großdorf", polygons: [[Self.rectangle(5, 0, 10, 5)]]),
        ], in: directory)])
        #expect(try await areas.search("sudtirol").map(\.id) == [1])
        #expect(try await areas.search("grossdorf").map(\.id) == [2])
        #expect(try await fixtureAreas().search("venetie").map(\.id) == [Self.veneto])
    }

    @Test func anExactNameComesFirst() async throws {
        let directory = try TemporaryDirectory()
        let square = [[Self.rectangle(0, 0, 5, 5)]]
        // Thirty names that begin with the word, all before it in the usual order, and three areas called just that.
        let others = (1...30).map {
            AreaRow(id: $0, level: "district", name: "Wald-\($0)", polygons: square)
        }
        let areas = try Areas(files: [write(others + [
            AreaRow(id: 41, name: "Wald", polygons: square),
            AreaRow(id: 42, name: "Selva", nameDE: "Wäld", polygons: square),
            AreaRow(id: 43, level: "district", name: "WALD", polygons: square),
        ], in: directory)])
        for text in ["Wald", "  wäld "] {
            let found = try await areas.search(text)
            #expect(found.count == 20)
            #expect(found.prefix(3).map(\.id) == [43, 42, 41])
            #expect(found.dropFirst(3).allSatisfy { $0.id <= 30 })
        }
        #expect(try await areas.search("wald", limit: 2).map(\.id) == [43, 42])
    }

    @Test func anExactNameMayHaveSeveralWordsOrASharpS() async throws {
        let directory = try TemporaryDirectory()
        let square = [[Self.rectangle(0, 0, 5, 5)]]
        let areas = try Areas(files: [write([
            AreaRow(id: 1, level: "region", name: "Bad Großdorf am See", polygons: square),
            AreaRow(id: 2, name: "Bad Großdorf", polygons: square),
        ], in: directory)])
        #expect(try await areas.search("bad  grossdorf").map(\.id) == [2, 1])
    }

    @Test func searchPutsLargerLevelsFirstThenNames() async throws {
        #expect(try await fixtureAreas().search("bellu").map(\.id) == [Self.bellunoDistrict, Self.belluno])
        let directory = try TemporaryDirectory()
        let square = [[Self.rectangle(0, 0, 5, 5)]]
        let areas = try Areas(files: [write([
            AreaRow(id: 1, relationID: 5, name: "Augst", polygons: square),
            AreaRow(id: 2, relationID: 4, name: "Au", polygons: square),
            AreaRow(id: 3, relationID: 3, name: "Au", polygons: square),
            AreaRow(id: 4, relationID: 9, level: "region", name: "Aurich", polygons: square),
        ], in: directory)])
        // The two called just "Au" come before the region.
        #expect(try await areas.search("au").map(\.id) == [3, 4, 9, 5])
        #expect(try await areas.search("a").map(\.id) == [9, 3, 4, 5])
        #expect(try await areas.search("a", limit: 2).map(\.id) == [9, 3])
    }

    @Test("blank text and text without words of a name find nothing", arguments: ["", "  \n", "\"", "*", "NEAR(", "—", "a\"b"])
    func searchWithoutWords(text: String) async throws {
        #expect(try await fixtureAreas().search(text).isEmpty)
    }

    // MARK: Outlines

    @Test func outlinesComeInFullAndSimplified() async throws {
        let areas = try fixtureAreas()
        let full = try #require(await areas.outline(of: Self.limana, simplified: false))
        let simple = try #require(await areas.outline(of: Self.limana))
        #expect(full.polygons.count == 1)
        #expect(simple.polygons.count == 1)
        let fullRing = try #require(full.polygons.first?.first)
        let simpleRing = try #require(simple.polygons.first?.first)
        #expect(fullRing.count > 2 * simpleRing.count)
        #expect(full != simple)
        for ring in [fullRing, simpleRing] {
            #expect(ring.first?.latitude == ring.last?.latitude)
            #expect(ring.first?.longitude == ring.last?.longitude)
            #expect(ring.allSatisfy { (12.13...12.26).contains($0.longitude) && (46.01...46.13).contains($0.latitude) })
        }
        #expect(try await areas.outline(of: 1) == nil)
    }

    @Test func anOutlineKeepsItsPolygonsAndHoles() async throws {
        let directory = try TemporaryDirectory()
        let polygons = [[Self.rectangle(0, 0, 5, 5), Self.rectangle(1, 1, 2, 2)], [Self.rectangle(6, 6, 8, 8)]]
        let simple = [[Self.rectangle(0, 0, 5, 5)]]
        let areas = try Areas(files: [write([
            AreaRow(id: 1, name: "Isole", polygons: polygons, simplePolygons: simple),
        ], in: directory)])
        #expect(try await areas.outline(of: 1, simplified: false) == AreaOutline(polygons: polygons))
        #expect(try await areas.outline(of: 1) == AreaOutline(polygons: simple))
    }

    // MARK: Roads

    @Test func roadLengthsAreByHighwayClass() async throws {
        let areas = try fixtureAreas()
        let belluno = try await areas.roadLengths(in: Self.belluno)
        #expect(Set(belluno.keys) == ["primary", "secondary", "tertiary", "unclassified"])
        #expect(abs((belluno["primary"] ?? 0) - 2_200.864) < 0.001)
        #expect(Set(try await areas.roadLengths(in: Self.ponte).keys) == ["secondary"])
        // The district has the roads of its three municipalities.
        let district = try await areas.roadLengths(in: Self.bellunoDistrict)
        var sum: [String: Double] = [:]
        for child in try await areas.children(of: Self.bellunoDistrict) {
            sum.merge(try await areas.roadLengths(in: child.id), uniquingKeysWith: +)
        }
        #expect(Set(sum.keys) == Set(district.keys))
        #expect(district.allSatisfy { abs($0.value - (sum[$0.key] ?? 0)) < 0.001 })
        #expect(try await areas.roadLengths(in: 1).isEmpty)
    }

    @Test func anAreaWithoutRoadsInTheFirstFileHasNone() async throws {
        let directory = try TemporaryDirectory()
        let row = AreaRow(id: 1, relationID: 7, name: "Isola", polygons: [[Self.rectangle(0, 0, 2, 2)]])
        let first = try write([row], in: directory, region: "a")
        let second = try write([row], roads: [AreaRoadsRow(area: 7, highway: "primary", length: 9)], in: directory, region: "b")
        #expect(try await Areas(files: [first, second]).roadLengths(in: 7).isEmpty)
    }

    // MARK: Damaged files

    /// An outline that cannot be decoded, one without a polygon, one with an empty ring, and rings that are open or
    /// too short.
    @Test("a damaged outline is corrupt data", arguments: [
        ("!!!", "is not a valid polyline"), ("", "has a ring that is not closed"),
        ("open", "has a ring that is not closed"), ("short", "has a ring that is not closed"),
        ("trailing", "has a ring that is not closed"), (",", "has a ring that is not closed"),
        // Reading stops at the empty polygon, before the text that is no polyline.
        (",!!!", "has a ring that is not closed"),
    ])
    func aDamagedOutlineIsCorruptData(damage: String, detail: String) async throws {
        let directory = try TemporaryDirectory()
        let ring = Self.rectangle(0, 0, 5, 5)
        var row = AreaRow(id: 3, relationID: 77, name: "Rotto", polygons: [[ring]])
        switch damage {
        case "open": row.outline = Polyline6Encoder.encode(polygons: [[Array(ring.dropLast())]])
        case "short": row.outline = Polyline6Encoder.encode(polygons: [[[ring[0], ring[1], ring[0]]]])
        case "trailing": row.outline += ";"
        default: row.outline = damage
        }
        row.simpleOutline = row.outline
        let sound = AreaRow(id: 4, relationID: 78, name: "Sano", polygons: [[Self.rectangle(20, 20, 25, 25)]])
        let areas = try Areas(files: [write([row, sound], in: directory)])
        let expected = QueryError.corruptData(
            file: "synthetic-boundaries.v1.sqlite", detail: "the outline of area 77 \(detail)")
        await #expect(throws: expected) { try await areas.areas(containing: Self.point(2, 2)) }
        await #expect(throws: expected) { try await areas.outline(of: 77) }
        await #expect(throws: expected) { try await areas.outline(of: 77, simplified: false) }
        // What needs no outline, and positions elsewhere, still answer.
        #expect(try await areas.area(77)?.name == "Rotto")
        #expect(try await areas.search("rotto").map(\.id) == [77])
        #expect(try await areas.areas(containing: Self.point(22, 22)).map(\.id) == [78])
    }

    @Test func anUnknownLevelIsCorruptData() async throws {
        let directory = try TemporaryDirectory()
        let areas = try Areas(files: [write([
            AreaRow(id: 1, relationID: 5, level: "county", name: "Contea", polygons: [[Self.rectangle(0, 0, 5, 5)]]),
        ], in: directory)])
        let expected = QueryError.corruptData(file: "synthetic-boundaries.v1.sqlite", detail: "area 5 has no known level")
        await #expect(throws: expected) { try await areas.area(5) }
        await #expect(throws: expected) { try await areas.areas(containing: Self.point(2, 2)) }
    }

    // MARK: Invalid input

    /// Longitude and latitude: the no-fix value, NaN, infinity and values out of range.
    @Test("a position that is not real is invalid input, never an empty answer", arguments: [
        (-180.0, -180.0), (.nan, 46), (12, .infinity), (181, 46), (12, 91),
    ])
    func invalidPosition(longitude: Double, latitude: Double) async throws {
        let areas = try fixtureAreas()
        await #expect(throws: QueryError.invalidInput("position must be a real coordinate")) {
            try await areas.areas(containing: CLLocationCoordinate2D(latitude: latitude, longitude: longitude))
        }
    }

    @Test("a limit outside 1...500 is invalid input", arguments: [0, 501, -1])
    func invalidLimit(limit: Int) async throws {
        let areas = try fixtureAreas()
        await #expect(throws: QueryError.invalidInput("limit must be within 1...500")) {
            try await areas.search("belluno", limit: limit)
        }
    }

    @Test func aLimitAtTheEdgeIsAccepted() async throws {
        let areas = try fixtureAreas()
        #expect(try await areas.search("belluno", limit: 1).map(\.id) == [Self.bellunoDistrict])
        #expect(try await areas.search("belluno", limit: 500).count == 2)
    }

    @Test func aSearchTextTooLongToBindIsInvalidInput() async throws {
        let areas = try fixtureAreas()
        // A word with ß is searched in both spellings, so half the cap is enough.
        let text = "ß" + String(repeating: "a", count: Int(Connection.maximumValueBytes) / 2)
        await #expect(throws: QueryError.invalidInput("text must be at most 16 MiB")) { try await areas.search(text) }
    }

    // MARK: Files

    @Test func noFilesGiveEmptyAnswers() async throws {
        let areas = try Areas(files: [])
        #expect(try await areas.areas(containing: Self.point(2, 2)).isEmpty)
        #expect(try await areas.area(Self.veneto) == nil)
        #expect(try await areas.children(of: Self.veneto).isEmpty)
        #expect(try await areas.areas(level: .region, in: box(0, 0, 10, 10)).isEmpty)
        #expect(try await areas.search("veneto").isEmpty)
        #expect(try await areas.outline(of: Self.veneto) == nil)
        #expect(try await areas.roadLengths(in: Self.veneto).isEmpty)
    }

    @Test func setFilesReplacesTheFilesAndAFailureKeepsThem() async throws {
        let directory = try TemporaryDirectory()
        let areas = try fixtureAreas()
        await #expect(throws: QueryError.cannotOpen(file: "missing.sqlite")) {
            try await areas.setFiles([directory.url.appending(path: "missing.sqlite")])
        }
        #expect(try await areas.area(Self.veneto)?.name == "Veneto")
        try await areas.setFiles([write(Self.tree, in: directory)])
        #expect(try await areas.area(Self.veneto) == nil)
        #expect(try await areas.area(1)?.name == "Regione")
    }

    @Test func aFileOfAnotherLayerIsRejected() {
        #expect(throws: QueryError.wrongLayer(file: "test-places.v1.sqlite", expected: "boundaries", found: "places")) {
            _ = try Areas(files: [Fixtures.url("test/test-places.v1.sqlite")])
        }
    }
}
