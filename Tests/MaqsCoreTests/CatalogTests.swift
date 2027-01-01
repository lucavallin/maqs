import Foundation
import Testing
@testable import MaqsCore
import MaqsTestSupport

@Suite struct CatalogTests {
    let manifest: Manifest
    let fetchedAt = Date(timeIntervalSince1970: 1_000)

    init() throws {
        manifest = try Manifest.decode(try Fixtures.manifestData(), manifestHost: "github.com")
    }

    func build(layers: Set<Layer>, installed: [PackID: InstalledPack] = [:], manifest: Manifest? = nil) -> Catalog {
        CatalogBuilder.build(manifest: manifest ?? self.manifest, fetchedAt: fetchedAt, layers: layers, installed: installed)
    }

    /// An installed pack whose files match the fixture manifest's entries for `layers`, with optional overrides.
    func installedFromManifest(_ id: PackID, layers: Set<Layer>, release: String = "data-ci",
                               shaOverride: [Layer: String] = [:],
                               sourceLocation: SourceLocation = #_sourceLocation) throws -> InstalledPack {
        let selections = try #require(CatalogBuilder.selections(manifest: manifest, pack: id, layers: layers),
                                      sourceLocation: sourceLocation)
        var files: [Layer: [InstalledFile]] = [:]
        for (layer, selection) in selections {
            guard case .readable(let version, let entries) = selection else { continue }
            files[layer] = entries.map {
                InstalledFile(url: URL(filePath: "/x/\($0.file)"), role: $0.role, schemaVersion: version,
                              sha256: shaOverride[layer] ?? $0.sha256, bytes: $0.bytes, dataDate: $0.dataDate)
            }
        }
        return InstalledPack(id: id, names: nil, bbox: nil, release: release, files: files, bundled: false)
    }

    @Test("only configured layers appear, with bytes, version and dates")
    func configuredLayers() throws {
        let catalog = build(layers: [.trails, .places])
        #expect(catalog.release == "data-ci")
        #expect(catalog.fetchedAt == fetchedAt)
        let test = try #require(catalog.pack(.region("test")))
        #expect(Set(test.layers.keys) == [.trails, .places])
        guard case .available(let bytes, let version, _, let osm)? = test.layers[.trails] else { Issue.record("trails"); return }
        #expect(version == 1)
        #expect(osm != nil)
        let trailsEntries = try manifest.testEntries(.trails)
        #expect(bytes == trailsEntries.reduce(0) { $0 + $1.bytes })
        #expect(test.totalBytes == test.layers.values.reduce(0) { sum, a in
            if case .available(let b, _, _, _) = a { return sum + b } else { return sum } })
        #expect(test.status == .notInstalled)
    }

    @Test("names keep every language key and the bbox is the manifest's")
    func names() throws {
        let data = try Fixtures.manifestJSON { object in
            try editFirstPack(of: &object) { region in
                var name = try #require(region["name"] as? [String: String])
                name["de"] = "Nevegal (Test)"
                region["name"] = name
            }
        }
        let catalog = build(layers: [.trails], manifest: try Manifest.decode(data, manifestHost: "github.com"))
        let test = try #require(catalog.pack(.region("test")))
        #expect(test.names["de"] == "Nevegal (Test)")
        #expect(test.names["en"] == "Nevegal (test)")
        #expect(test.bbox == BoundingBox(minLon: 12.21, minLat: 46.08, maxLon: 12.29, maxLat: 46.13))
    }

    @Test("a layer the manifest does not offer is absent, not an error")
    func notOffered() throws {
        let catalog = build(layers: [.terrainHD, .trails])
        let test = try #require(catalog.pack(.region("test")))
        #expect(test.layers[.terrainHD] == nil)
        #expect(test.layers[.trails] != nil)
        #expect(test.status == .notInstalled)
    }

    @Test("a manifest with boundaries lists them for an app that asks for the layer")
    func aManifestWithBoundariesListsThem() throws {
        let catalog = build(layers: [.curvature, .boundaries])
        let test = try #require(catalog.pack(.region("test")))
        let file = try manifest.testEntry(.boundaries)
        #expect(file.file == "test-boundaries.v1.sqlite")
        #expect(test.layers[.boundaries] == .available(
            bytes: file.bytes, schemaVersion: 1, dataDate: file.dataDate, osmTimestamp: file.osmTimestamp))
        #expect(test.totalBytes == file.bytes + (try manifest.testEntry(.curvature).bytes))
        #expect(catalog.attribution[0].layers.contains(.boundaries))
    }

    @Test("an app that does not ask for boundaries is not offered them, and its pack is whole without them")
    func anAppThatDoesNotAskIsNotOfferedThem() throws {
        let id = PackID.region("test")
        let installed = try installedFromManifest(id, layers: [.curvature])
        let test = try #require(build(layers: [.curvature], installed: [id: installed]).pack(id))
        #expect(Set(test.layers.keys) == [.curvature])
        #expect(test.totalBytes == (try manifest.testEntry(.curvature).bytes))
        #expect(test.status == .installed(release: "data-ci"))
    }

    @Test("a layer the package does not know is ignored, and the known ones stay as they were")
    func aLayerThePackageDoesNotKnowIsIgnored() throws {
        let data = try Fixtures.manifestJSON { object in
            try editLayers(of: &object) { layers in
                var entry = try #require(layers["curvature"]?.first)
                entry["file"] = "test-roads.v1.sqlite"
                layers["roads"] = [entry]
            }
            // A release names a new layer in its credits too.
            var credits = try #require(object["attribution"] as? [[String: Any]])
            credits[0]["layers"] = try #require(credits[0]["layers"] as? [String]) + ["roads"]
            object["attribution"] = credits
        }
        let altered = try Manifest.decode(data, manifestHost: "github.com")
        #expect(altered.regions[0].layers["roads"]?.count == 1)
        #expect(altered.attribution[0].layers.contains("roads"))
        #expect(build(layers: Set(Layer.allCases), manifest: altered) == build(layers: Set(Layer.allCases)))
    }

    @Test("a pack of a release without boundaries is whole, and only that layer is missing once a release has it")
    func releaseWithoutBoundaries() throws {
        let id = PackID.region("test")
        let layers: Set<Layer> = [.curvature, .boundaries]
        let installed = try installedFromManifest(id, layers: [.curvature])
        let older = try Manifest.decode(try manifestWithoutBoundaries(), manifestHost: "github.com")
        let before = try #require(build(layers: layers, installed: [id: installed], manifest: older).pack(id))
        #expect(Set(before.layers.keys) == [.curvature])
        #expect(before.status == .installed(release: "data-ci"))
        let after = try #require(build(layers: layers, installed: [id: installed]).pack(id))
        #expect(after.status == .partiallyInstalled(missing: [.boundaries]))
    }

    @Test("an unreadable layer is reported with the versions offered")
    func unreadable() throws {
        let data = try Fixtures.manifestJSON { object in
            try editLayers(of: &object) { layers in
                layers["curvature"] = try #require(layers["curvature"]).map { var e = $0; e["layer_schema_version"] = 2; return e }
            }
        }
        let catalog = build(layers: [.curvature, .trails], manifest: try Manifest.decode(data, manifestHost: "github.com"))
        let test = try #require(catalog.pack(.region("test")))
        #expect(test.layers[.curvature] == .unreadable(offeredVersions: [2]))
        guard case .available = test.layers[.trails] else { Issue.record("trails should be available"); return }
    }

    @Test("installed, updateAvailable and partiallyInstalled follow the installed files")
    func statuses() throws {
        let id = PackID.region("test")
        let same = try installedFromManifest(id, layers: [.trails, .places])
        #expect(build(layers: [.trails, .places], installed: [id: same]).pack(id)?.status == .installed(release: "data-ci"))

        let changed = try installedFromManifest(id, layers: [.trails, .places], shaOverride: [.places: String(repeating: "0", count: 64)])
        let placesBytes = try manifest.testEntries(.places).reduce(0) { $0 + $1.bytes }
        #expect(build(layers: [.trails, .places], installed: [id: changed]).pack(id)?.status
                == .updateAvailable(release: "data-ci", bytes: placesBytes))

        let partial = try installedFromManifest(id, layers: [.trails])
        #expect(build(layers: [.trails, .places], installed: [id: partial]).pack(id)?.status == .partiallyInstalled(missing: [.places]))

        let both = try installedFromManifest(id, layers: [.trails], shaOverride: [.trails: String(repeating: "0", count: 64)])
        let trailsBytes = try manifest.testEntries(.trails).reduce(0) { $0 + $1.bytes }
        #expect(build(layers: [.trails, .places], installed: [id: both]).pack(id)?.status
                == .updateAvailable(release: "data-ci", bytes: trailsBytes + placesBytes))
    }

    @Test("a region a newer release lists with its old files, in an older release, is no update")
    func keptRegionIsNoUpdate() throws {
        let next = try Manifest.decode(try Fixtures.manifestJSON { $0["release"] = "data-2027-02" }, manifestHost: "github.com")
        #expect(next.release == "data-2027-02")
        #expect(try next.testEntries(.trails).allSatisfy { $0.url.path().contains("/data-ci/") })

        let id = PackID.region("test")
        let installed = try installedFromManifest(id, layers: [.trails, .places])
        #expect(build(layers: [.trails, .places], installed: [id: installed], manifest: next).pack(id)?.status
                == .installed(release: "data-ci"))
    }

    @Test("the installed bytes are those of the files on disk, whatever the release or the app's layers say")
    func installedBytes() throws {
        let id = PackID.region("test")
        func bytes(layers: Set<Layer>, installed: InstalledPack?) -> Int64? {
            build(layers: layers, installed: installed.map { [id: $0] } ?? [:]).pack(id)?.installedBytes
        }
        #expect(bytes(layers: [.trails], installed: nil) == nil)

        let current = try installedFromManifest(id, layers: [.trails, .places])
        #expect(current.bytes > 0)
        #expect(bytes(layers: [.trails, .places], installed: current) == current.bytes)
        // A layer the app does not ask for any more still takes its space.
        #expect(bytes(layers: [.trails], installed: current) == current.bytes)
        // Partly installed: what is there, not what the release lists.
        #expect(bytes(layers: [.trails, .places, .curvature], installed: current) == current.bytes)

        let old = InstalledPack(id: id, names: nil, bbox: nil, release: "data-old", files: [.trails: [
            InstalledFile(url: URL(filePath: "/x/old.sqlite"), role: nil, schemaVersion: 1,
                          sha256: String(repeating: "0", count: 64), bytes: 7, dataDate: nil)]], bundled: false)
        let trailsBytes = try manifest.testEntries(.trails).reduce(0) { $0 + $1.bytes }
        let summary = try #require(build(layers: [.trails], installed: [id: old]).pack(id))
        #expect(summary.status == .updateAvailable(release: "data-ci", bytes: trailsBytes))
        #expect(summary.installedBytes == 7)
    }

    @Test("a bundled pack is installed and never updatable")
    func bundled() throws {
        let id = PackID.base("triveneto")
        let bundled = InstalledPack(id: id, names: nil, bbox: nil, release: "bundled", files: [.basemap: [
            InstalledFile(url: URL(filePath: "/app/base.pmtiles"), role: nil, schemaVersion: 1, sha256: nil, bytes: 1, dataDate: nil)]], bundled: true)
        let catalog = build(layers: [.basemap], installed: [id: bundled])
        #expect(catalog.pack(id)?.status == .installed(release: "bundled"))
        #expect(catalog.pack(id)?.installedBytes == 1)
    }

    @Test("base packs are listed without names or bbox, and omitted when basemap is not configured")
    func basePacks() throws {
        let with = build(layers: [.basemap])
        let base = try #require(with.basePacks.first)
        #expect(base.id == .base("triveneto"))
        #expect(base.names.isEmpty && base.bbox == nil)
        #expect(Set(base.layers.keys) == [.basemap])
        #expect(build(layers: [.trails]).basePacks.isEmpty)
    }

    @Test("attribution maps known layer names and drops unknown ones")
    func attribution() throws {
        let data = try Fixtures.manifestJSON { object in
            var attribution = try #require(object["attribution"] as? [[String: Any]])
            try #require(!attribution.isEmpty)
            attribution[0]["layers"] = ["basemap", "roads"]
            object["attribution"] = attribution
        }
        let catalog = build(layers: [.basemap], manifest: try Manifest.decode(data, manifestHost: "github.com"))
        #expect(catalog.attribution[0].layers == [.basemap])
        #expect(catalog.attribution.count == manifest.attribution.count)
    }

    @Test("a bounding box contains its interior and rejects the outside")
    func bbox() {
        let box = BoundingBox(minLon: 12.21, minLat: 46.08, maxLon: 12.29, maxLat: 46.13)
        #expect(box.contains(longitude: 12.25, latitude: 46.10))
        #expect(!box.contains(longitude: 12.30, latitude: 46.10))
        #expect(BoundingBox([1, 2, 3]) == nil)
    }

    @Test("an inverted bounding box contains nothing and does not trap")
    func invertedBox() {
        let box = BoundingBox(minLon: 12.29, minLat: 46.13, maxLon: 12.21, maxLat: 46.08)
        #expect(!box.contains(longitude: 12.25, latitude: 46.10))
    }
}
