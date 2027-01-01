import Foundation
import MaqsTestSupport
import Testing

@testable import MaqsCore
@testable import MaqsUI

@Suite struct MapInputsTests {
    private static let sources = OnlineSources(
        version: 1,
        basemap: [
            TileSource(id: "osm", provider: "P", tiles: "https://tiles.example/osm/{z}/{x}/{y}",
                       tilejson: URL(filePath: "/osm.json"), schema: "shortbread-1.0", format: "mvt", tileSize: nil,
                       minZoom: 0, maxZoom: 14, attribution: ["© OSM"]),
            TileSource(id: "second", provider: "Q", tiles: "https://other.example/{z}/{x}/{y}",
                       tilejson: URL(filePath: "/q.json"), schema: "shortbread-1.0", format: "mvt", tileSize: nil,
                       minZoom: 0, maxZoom: 12, attribution: []),
        ],
        terrain: [
            TileSource(id: "dem", provider: "P", tiles: "https://tiles.example/elevation/{z}/{x}/{y}",
                       tilejson: URL(filePath: "/dem.json"), schema: "terrarium", format: "webp", tileSize: 512,
                       minZoom: 0, maxZoom: 12, attribution: ["© DEM"]),
        ],
        landcover: [
            TileSource(id: "cover", provider: "P", tiles: "https://tiles.example/landcover/{z}/{x}/{y}",
                       tilejson: URL(filePath: "/cover.json"), schema: "versatiles-landcover-1.0", format: "mvt",
                       tileSize: nil, minZoom: 0, maxZoom: 10, attribution: ["© Cover"]),
        ])

    private static let box = BoundingBox(minLon: 12.21, minLat: 46.08, maxLon: 12.29, maxLat: 46.13)
    private static let date = Date(timeIntervalSince1970: 1_800_000_000)

    private func file(_ name: String, role: String? = nil) -> InstalledFile {
        InstalledFile(url: URL(filePath: "/packs/\(name)"), role: role, schemaVersion: 1, sha256: nil, bytes: 1,
                      dataDate: Self.date)
    }

    private var region: InstalledPack {
        InstalledPack(id: .region("test"), names: nil, bbox: nil, release: "data-ci", files: [
            .basemap: [file("test-basemap.v1.pmtiles")],
            .terrain: [file("test-terrain.v1.pmtiles")],
            .landcover: [file("test-landcover.v1.pmtiles")],
            .trails: [file("test-trails.v1.sqlite"), file("test-trails.v1.pmtiles", role: "overlay")],
            .places: [file("test-places.v1.sqlite"), file("test-places.v1.pmtiles", role: "overlay")],
            .curvature: [file("test-curvature.v1.sqlite")],
        ], bundled: false)
    }

    private var base: InstalledPack {
        InstalledPack(id: .base("triveneto"), names: nil, bbox: nil, release: "bundled",
                      files: [.basemap: [file("base.pmtiles")]], bundled: true)
    }

    private func info(_ name: String, minZoom: Int = 0, maxZoom: Int = 14) -> (URL, ArchiveInfo) {
        (URL(filePath: "/packs/\(name)"), ArchiveInfo(minZoom: minZoom, maxZoom: maxZoom, bounds: Self.box))
    }

    private var infos: [URL: ArchiveInfo] {
        Dictionary(uniqueKeysWithValues: [
            info("test-basemap.v1.pmtiles"), info("test-terrain.v1.pmtiles", maxZoom: 12), info("base.pmtiles", maxZoom: 9),
            info("test-landcover.v1.pmtiles", maxZoom: 10),
        ])
    }

    private func catalog() throws -> Catalog {
        let manifest = try Manifest.decode(try Fixtures.manifestData(), manifestHost: "github.com")
        return CatalogBuilder.build(manifest: manifest, fetchedAt: Date(timeIntervalSince1970: 0), layers: [.basemap],
                                    installed: [:])
    }

    // MARK: Templates

    @Test func theFirstOnlineSourcesFeedTheStyleAndTheGateway() {
        let templates = MapInputs.templates(sources: Self.sources, layers: [.basemap, .terrain], showsHillshade: true)
        #expect(templates.basemap == TileTemplate(template: "https://tiles.example/osm/{z}/{x}/{y}", minZoom: 0,
                                                  maxZoom: 14, tileSize: nil, attribution: ["© OSM"]))
        #expect(templates.terrain == TileTemplate(template: "https://tiles.example/elevation/{z}/{x}/{y}", minZoom: 0,
                                                  maxZoom: 12, tileSize: 512, attribution: ["© DEM"]))
        #expect(templates.onlineAllowed)
        #expect(templates.gateway == TileTemplates(basemap: "https://tiles.example/osm/{z}/{x}/{y}",
                                                   terrain: "https://tiles.example/elevation/{z}/{x}/{y}"))
    }

    @Test func landCoverComesWithTheLandcoverLayerFromItsFirstOnlineSource() {
        let templates = MapInputs.templates(sources: Self.sources, layers: [.basemap, .landcover], showsHillshade: true)
        #expect(templates.landcover == TileTemplate(template: "https://tiles.example/landcover/{z}/{x}/{y}", minZoom: 0,
                                                    maxZoom: 10, tileSize: nil, attribution: ["© Cover"]))
        #expect(templates.gateway.landcover == "https://tiles.example/landcover/{z}/{x}/{y}")
        let without = MapInputs.templates(sources: Self.sources, layers: [.basemap, .terrain], showsHillshade: true)
        #expect(without.landcover == nil && without.gateway.landcover == nil)
    }

    /// Online tiles off, or a cached `sources.json` from before land cover: the style still names land cover, on the
    /// reserved host, so an installed region's land cover draws.
    @Test func landCoverWithoutAnOnlineSourceIsOnTheReservedHost() {
        let offline = MapInputs.templates(sources: nil, layers: [.basemap, .landcover], showsHillshade: true)
        #expect(offline.landcover == TileTemplate(template: "https://maqs.invalid/landcover/{z}/{x}/{y}", minZoom: 0,
                                                  maxZoom: 10, tileSize: nil, attribution: []))
        let older = OnlineSources(version: 1, basemap: Self.sources.basemap, terrain: Self.sources.terrain, landcover: [])
        let cached = MapInputs.templates(sources: older, layers: [.basemap, .landcover], showsHillshade: true)
        #expect(cached.onlineAllowed)
        #expect(cached.gateway.landcover == "https://maqs.invalid/landcover/{z}/{x}/{y}")
    }

    @Test func hillshadeIsAbsentWithoutTheTerrainLayer() {
        let templates = MapInputs.templates(sources: Self.sources, layers: [.basemap, .trails], showsHillshade: true)
        #expect(templates.terrain == nil)
        #expect(templates.gateway.terrain == nil)
    }

    @Test func hillshadeIsAbsentWhenTheAppTurnsItOff() {
        let templates = MapInputs.templates(sources: Self.sources, layers: [.basemap, .terrain], showsHillshade: false)
        #expect(templates.terrain == nil)
    }

    /// Hillshade is one map's choice; the gateway serves every map of the process, so it keeps claiming terrain.
    @Test func theGatewayTemplatesAreTheSameWithHillshadeOnAndOff() {
        let on = MapInputs.templates(sources: Self.sources, layers: [.basemap, .terrain], showsHillshade: true)
        let off = MapInputs.templates(sources: Self.sources, layers: [.basemap, .terrain], showsHillshade: false)
        #expect(on.gateway == off.gateway)
        #expect(off.gateway.terrain == "https://tiles.example/elevation/{z}/{x}/{y}")
        let offline = MapInputs.templates(sources: nil, layers: [.basemap, .terrain], showsHillshade: false)
        #expect(offline.gateway.terrain == "https://maqs.invalid/terrain/{z}/{x}/{y}")
    }

    @Test func withOnlineTilesOffTheTemplatesNameTheReservedHost() {
        let templates = MapInputs.templates(sources: nil, layers: [.basemap, .terrain], showsHillshade: true)
        #expect(!templates.onlineAllowed)
        #expect(templates.basemap.template == "https://maqs.invalid/basemap/{z}/{x}/{y}")
        #expect(templates.basemap.attribution.isEmpty)
        #expect(templates.terrain?.template == "https://maqs.invalid/terrain/{z}/{x}/{y}")
        #expect(templates.terrain?.tileSize == 512)
    }

    // MARK: Installed content

    @Test func aRegionsTileArchivesAreReadForTheirHeaders() {
        #expect(MapInputs.tileArchives(of: [region, base]) == [
            URL(filePath: "/packs/test-basemap.v1.pmtiles"), URL(filePath: "/packs/test-landcover.v1.pmtiles"),
            URL(filePath: "/packs/test-terrain.v1.pmtiles"), URL(filePath: "/packs/base.pmtiles"),
        ])
    }

    @Test func aRegionAnswersItsLandCover() throws {
        let content = MapInputs.content(packs: [region], layers: [.basemap, .landcover, .terrain],
                                        catalog: try catalog(), archives: infos)
        #expect(content.table.regions.first?.archives.map(\.layer) == [.basemap, .landcover, .terrain])
        #expect(content.table.regions.first?.archives[1] == LocalArchive(
            pack: .region("test"), layer: .landcover, url: URL(filePath: "/packs/test-landcover.v1.pmtiles"),
            minZoom: 0, maxZoom: 10, bounds: Self.box, dataDate: Self.date))
    }

    @Test func aRegionAnswersItsBasemapAndTerrainAndAddsItsOverlays() throws {
        let content = MapInputs.content(packs: [region], layers: [.basemap, .terrain, .trails, .places],
                                        catalog: try catalog(), archives: infos)
        let installed = try #require(content.table.regions.first)
        #expect(content.table.regions.count == 1)
        #expect(installed.id == "test")
        #expect(installed.bbox == BoundingBox(minLon: 12.21, minLat: 46.08, maxLon: 12.29, maxLat: 46.13))
        #expect(installed.archives == [
            LocalArchive(pack: .region("test"), layer: .basemap, url: URL(filePath: "/packs/test-basemap.v1.pmtiles"),
                         minZoom: 0, maxZoom: 14, bounds: Self.box, dataDate: Self.date),
            LocalArchive(pack: .region("test"), layer: .landcover, url: URL(filePath: "/packs/test-landcover.v1.pmtiles"),
                         minZoom: 0, maxZoom: 10, bounds: Self.box, dataDate: Self.date),
            LocalArchive(pack: .region("test"), layer: .terrain, url: URL(filePath: "/packs/test-terrain.v1.pmtiles"),
                         minZoom: 0, maxZoom: 12, bounds: Self.box, dataDate: Self.date),
        ])
        #expect(content.table.basePacks.isEmpty)
        #expect(content.overlays == [
            OverlaySource(region: "test", layer: .trails, fileURL: URL(filePath: "/packs/test-trails.v1.pmtiles")),
            OverlaySource(region: "test", layer: .places, fileURL: URL(filePath: "/packs/test-places.v1.pmtiles")),
        ])
    }

    /// The finer file is a second terrain archive of the region; one of a role nobody knows is not drawn.
    @Test func aRegionAnswersFromItsFinerTerrainToo() throws {
        var files = region.files
        files[.terrain]?.append(file("test-terrain-detail.v1.pmtiles", role: "detail"))
        files[.terrain]?.append(file("test-terrain-x.v1.pmtiles", role: "x"))
        let pack = InstalledPack(id: .region("test"), names: nil, bbox: nil, release: "data-ci", files: files,
                                 bundled: false)
        #expect(MapInputs.tileArchives(of: [pack]).map(\.lastPathComponent).suffix(2)
            == ["test-terrain.v1.pmtiles", "test-terrain-detail.v1.pmtiles"])
        var headers = infos
        let (url, header) = info("test-terrain-detail.v1.pmtiles", minZoom: 12, maxZoom: 12)
        headers[url] = header
        let content = MapInputs.content(packs: [pack], layers: [.basemap, .terrain], catalog: try catalog(),
                                        archives: headers)
        let terrain = try #require(content.table.regions.first).archives.filter { $0.layer == .terrain }
        #expect(terrain.map { [$0.minZoom, $0.maxZoom] } == [[0, 12], [12, 12]])
    }

    @Test func overlaysComeOnlyForTheConfiguredLayers() throws {
        let content = MapInputs.content(packs: [region], layers: [.basemap, .places], catalog: try catalog(),
                                        archives: infos)
        #expect(content.overlays.map(\.layer) == [.places])
    }

    @Test func aBasePackSitsBelowOnlineNotAmongTheRegions() throws {
        let content = MapInputs.content(packs: [base], layers: [.basemap], catalog: try catalog(), archives: infos)
        #expect(content.table.regions.isEmpty)
        #expect(content.table.basePacks == [
            LocalArchive(pack: .base("triveneto"), layer: .basemap, url: URL(filePath: "/packs/base.pmtiles"),
                         minZoom: 0, maxZoom: 9, bounds: Self.box, dataDate: Self.date),
        ])
        #expect(content.overlays.isEmpty)
    }

    @Test func anArchiveWhoseHeaderCouldNotBeReadIsLeftOut() throws {
        var unreadable = infos
        unreadable[URL(filePath: "/packs/test-terrain.v1.pmtiles")] = nil
        let content = MapInputs.content(packs: [region], layers: [.basemap, .terrain], catalog: try catalog(),
                                        archives: unreadable)
        // The region still covers its box, so its terrain tiles are empty there rather than fetched online.
        #expect(content.table.regions.first?.archives.map(\.layer) == [.basemap, .landcover])
    }

    // MARK: Credit inputs

    private var everyLayer: Set<Layer> { [.basemap, .landcover, .terrain, .trails, .places] }

    @Test func theBasemapAlwaysDrawsAndTerrainWithHillshadeEachWithItsOnlineCredits() {
        let on = MapInputs.templates(sources: Self.sources, layers: [.basemap, .terrain], showsHillshade: true)
        #expect(MapInputs.creditInputs(templates: on, content: .none, overlays: MapOverlays()) == CreditInputs(
            drawn: [.basemap, .terrain], online: [.basemap: ["© OSM"], .terrain: ["© DEM"]], installed: []))
        let off = MapInputs.templates(sources: Self.sources, layers: [.basemap, .terrain], showsHillshade: false)
        #expect(MapInputs.creditInputs(templates: off, content: .none, overlays: MapOverlays()) == CreditInputs(
            drawn: [.basemap], online: [.basemap: ["© OSM"]], installed: []))
    }

    @Test func landCoverDrawsWithItsOnlineCreditAndCountsAsInstalledWithARegion() throws {
        let layers: Set<Layer> = [.basemap, .landcover]
        let templates = MapInputs.templates(sources: Self.sources, layers: layers, showsHillshade: false)
        #expect(MapInputs.creditInputs(templates: templates, content: .none, overlays: MapOverlays()) == CreditInputs(
            drawn: [.basemap, .landcover], online: [.basemap: ["© OSM"], .landcover: ["© Cover"]], installed: []))
        let content = MapInputs.content(packs: [region], layers: layers, catalog: try catalog(), archives: infos)
        #expect(MapInputs.creditInputs(templates: templates, content: content, overlays: MapOverlays()).installed
            == [.basemap, .landcover, .terrain])
    }

    @Test func withOnlineTilesOffNoLayerHasAnOnlineCredit() {
        let templates = MapInputs.templates(sources: nil, layers: [.basemap, .terrain], showsHillshade: true)
        let inputs = MapInputs.creditInputs(templates: templates, content: .none, overlays: MapOverlays())
        #expect(inputs.drawn == [.basemap, .terrain])
        #expect(inputs.online.values.allSatisfy { $0.isEmpty })
    }

    @Test func shownOverlaysOfAnInstalledRegionDrawAndEveryLayerIsInstalled() throws {
        let templates = MapInputs.templates(sources: Self.sources, layers: everyLayer, showsHillshade: true)
        let content = MapInputs.content(packs: [region], layers: everyLayer, catalog: try catalog(), archives: infos)
        let every = MapInputs.creditInputs(templates: templates, content: content,
                                           overlays: MapOverlays(trails: true, places: nil))
        #expect(every.drawn == everyLayer)
        #expect(every.installed == everyLayer)
        let somePlaces = MapInputs.creditInputs(templates: templates, content: content,
                                                overlays: MapOverlays(places: ["peak"]))
        #expect(somePlaces.drawn == [.basemap, .landcover, .terrain, .places])
    }

    @Test func hiddenOverlaysAndOverlaysWithNothingInstalledDoNotDraw() throws {
        let templates = MapInputs.templates(sources: Self.sources, layers: everyLayer, showsHillshade: true)
        let content = MapInputs.content(packs: [region], layers: everyLayer, catalog: try catalog(), archives: infos)
        #expect(MapInputs.creditInputs(templates: templates, content: content, overlays: MapOverlays()).drawn
            == [.basemap, .landcover, .terrain])
        #expect(MapInputs.creditInputs(templates: templates, content: .none,
                                       overlays: MapOverlays(trails: true, places: nil)).drawn
            == [.basemap, .landcover, .terrain])
    }

    @Test func aBasePackProvidesTheBasemapAndAnUnreadableArchiveNothing() throws {
        let templates = MapInputs.templates(sources: nil, layers: [.basemap, .terrain], showsHillshade: true)
        let basePack = MapInputs.content(packs: [base], layers: [.basemap], catalog: try catalog(), archives: infos)
        #expect(MapInputs.creditInputs(templates: templates, content: basePack, overlays: MapOverlays()).installed
            == [.basemap])
        var unreadable = infos
        unreadable[URL(filePath: "/packs/test-terrain.v1.pmtiles")] = nil
        let withoutTerrain = MapInputs.content(packs: [region], layers: [.basemap, .terrain], catalog: try catalog(),
                                               archives: unreadable)
        #expect(MapInputs.creditInputs(templates: templates, content: withoutTerrain, overlays: MapOverlays()).installed
            == [.basemap, .landcover])
    }

    @Test func withoutACatalogTheRegionCoversItsArchives() {
        let wide = BoundingBox(minLon: 12.0, minLat: 46.0, maxLon: 12.3, maxLat: 46.2)
        var archives = infos
        archives[URL(filePath: "/packs/test-terrain.v1.pmtiles")] = ArchiveInfo(minZoom: 0, maxZoom: 12, bounds: wide)
        let content = MapInputs.content(packs: [region], layers: [.basemap, .terrain], catalog: nil, archives: archives)
        #expect(content.table.regions.first?.bbox == BoundingBox(minLon: 12.0, minLat: 46.0, maxLon: 12.3, maxLat: 46.2))
    }
}
