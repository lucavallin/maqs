#if canImport(MapLibre)
import CoreLocation
import Foundation
import MaqsCore
import MaqsPMTiles
import MaqsTestSupport
import SwiftUI
import Testing
import UIKit

@testable import MaqsUI

extension SharedGatewaySuite {
    /// Still pictures drawn by MapLibre's snapshotter through the gateway.
    @MainActor @Suite(.timeLimit(.minutes(2))) struct MapSnapshotTests {
        /// Farther than the ring of tiles round the installed region at every zoom used here.
        private static let elsewhere = CLLocationCoordinate2D(latitude: 46.6, longitude: 13.2)
        private static let size = CGSize(width: 300, height: 200)
        /// A map drawn has roads, areas and smooth edges in many colours; an empty one has its background.
        private static let drawnColors = 50

        private let server = StubServer()
        private let directory: TemporaryDirectory

        init() throws {
            directory = try TemporaryDirectory()
            GatewayState.shared.resetForTesting()
            NetworkTripwire.reset()
        }

        // MARK: Helpers

        private func seams(_ connectivity: Connectivity, _ session: URLSessionConfiguration? = nil) -> MapSeams {
            MapSeams(gatewaySession: session ?? server.configuration,
                     connectivity: { AsyncStream { $0.yield(connectivity) } })
        }

        /// A snapshotter over `maqs`, with MapLibre's network and its tile cache as in a fresh process.
        private func snapshotter(_ maqs: Maqs, _ seams: MapSeams) async throws -> MapSnapshotter {
            let snapshotter = try MapSnapshotter(maqs: maqs, configuration: MapConfiguration(), seams: seams)
            NetworkTripwire.install()
            if let error = await MapNetwork.clearAmbientCache() { throw error }
            return snapshotter
        }

        private func offlineInTheRegion() async throws -> MapSnapshotter {
            try await snapshotter(try await TestRegion.installEveryMapLayer(on: server, in: directory), seams(.offline))
        }

        /// A snapshotter with nothing installed whose basemap tiles come from `handler`.
        private func online(_ handler: @escaping AnyTileServer.Handler) async throws -> MapSnapshotter {
            try await snapshotter(try TestRegion.maqs(on: server, layers: [.basemap], in: directory),
                                  seams(.online, AnyTileServer.configuration(handler)))
        }

        private func request(at center: CLLocationCoordinate2D = TestRegion.center, zoom: Double = 13,
                             drawsCredits: Bool = false) -> MapSnapshotRequest {
            var request = MapSnapshotRequest(frame: .center(center, zoom: zoom), size: Self.size,
                                             drawsCredits: drawsCredits)
            // The first two pictures of a process took about 12 and 17 seconds on a CI runner. Every answer had come
            // within half a second and the main thread was free after 12, so most of it is unexplained; MapLibre may
            // have been compiling its shaders. No test waits this out.
            request.timeout = .seconds(60)
            return request
        }

        private var styleFolderIsGone: Bool {
            !FileManager.default.fileExists(atPath: SnapshotStyleFile.directory.path)
        }

        /// Keeps a picture with the test's results, to look at.
        private func keep(_ snapshot: MapSnapshot, _ name: String) throws {
            Attachment.record(try #require(snapshot.image.pngData()), named: name + ".png")
        }

        private func line(_ id: String, _ longitudes: ClosedRange<Double>, _ color: Color?) -> MapLine {
            MapLine(id: id, coordinates: [longitudes.lowerBound, longitudes.upperBound].map {
                CLLocationCoordinate2D(latitude: 46.105, longitude: $0)
            }, color: color, width: 8)
        }

        // MARK: What is drawn

        @Test func anInstalledRegionDrawsWithoutTheNetwork() async throws {
            let snapshotter = try await offlineInTheRegion()
            let requests = server.requests.count
            let snapshot = try await snapshotter.snapshot(request())
            try keep(snapshot, "light")
            #expect(snapshot.isComplete)
            #expect(try Pixels(snapshot.image).colors.count > Self.drawnColors)
            #expect(GatewayState.shared.counters.local > 0)
            #expect(GatewayState.shared.counters.failed == 0)
            #expect(server.requests.count == requests)
            #expect(NetworkTripwire.requests.isEmpty)
        }

        @Test(arguments: [(300.0, 200.0, 3.0), (40, 40, 2), (100.5, 65, 2)])
        func theImageHasTheSizeAndScaleAsked(_ width: Double, _ height: Double, _ scale: Double) async throws {
            var request = request()
            request.size = CGSize(width: width, height: height)
            request.scale = scale
            let image = try await offlineInTheRegion().snapshot(request).image
            #expect(image.size == request.size)
            #expect(Double(image.scale) == scale)
            let pixels = try Pixels(image)
            #expect(pixels.width == Int(width * scale) && pixels.height == Int(height * scale))
        }

        /// One line, and several of different colours end to end, as a track coloured by speed is drawn: each colour is
        /// where its part of the track is.
        @Test(arguments: [CGSize(width: 300, height: 200), CGSize(width: 60, height: 50)])
        func aLinesEndsFallOnItsPoints(_ size: CGSize) async throws {
            let parts: [(ClosedRange<Double>, Color, Pixels.Color)] = [
                (12.235...12.245, Color(.sRGB, red: 1, green: 0, blue: 0), Pixels.Color(red: 255, green: 0, blue: 0)),
                (12.245...12.255, Color(.sRGB, red: 0, green: 0, blue: 1), Pixels.Color(red: 0, green: 0, blue: 255)),
                (12.255...12.265, Color(.sRGB, red: 1, green: 0, blue: 1), Pixels.Color(red: 255, green: 0, blue: 255)),
            ]
            let box = BoundingBox(minLon: 12.235, minLat: 46.105, maxLon: 12.265, maxLat: 46.105)
            let snapshot = try await offlineInTheRegion().snapshot(MapSnapshotRequest(
                frame: .bounds(box, insets: EdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 5)), size: size,
                lines: parts.enumerated().map { line("part \($0.offset)", $0.element.0, $0.element.1) }, drawsCredits: false))
            try keep(snapshot, "colours-\(Int(size.width))")
            let pixels = try Pixels(snapshot.image)
            for (longitudes, _, expected) in parts {
                let middle = (longitudes.lowerBound + longitudes.upperBound) / 2
                let point = snapshot.point(for: CLLocationCoordinate2D(latitude: 46.105, longitude: middle))
                #expect(try pixels.color(at: point) == expected)
            }
            // The ends are on the insets, and past them there is no line: round caps and the casing add 6 points.
            let start = snapshot.point(for: CLLocationCoordinate2D(latitude: 46.105, longitude: 12.235))
            let end = snapshot.point(for: CLLocationCoordinate2D(latitude: 46.105, longitude: 12.265))
            #expect(abs(start.x - 10) < 0.01 && abs(end.x - (size.width - 5)) < 0.01)
            #expect(try pixels.color(at: CGPoint(x: start.x + 1, y: start.y)) == parts[0].2)
            #expect(try pixels.color(at: CGPoint(x: start.x - 8, y: start.y)) != parts[0].2)
        }

        @Test func aLineWithoutAColourIsGreyAsOnAMap() async throws {
            var request = request()
            request.lines = [line("plain", 12.24...12.26, nil)]
            let snapshot = try await offlineInTheRegion().snapshot(request)
            let color = try Pixels(snapshot.image).color(at: snapshot.point(for: TestRegion.center))
            #expect(color == Pixels.Color(red: 0x8A, green: 0x8F, blue: 0x96))
        }

        /// A picture's areas are filled as a map's: the colour of the scheme, the hole left open, an edge around
        /// it, a line above the fill.
        @Test(arguments: [false, true])
        func aStillImageShowsAreas(dark: Bool) async throws {
            func ring(_ west: Double, _ south: Double, _ east: Double, _ north: Double) -> [CLLocationCoordinate2D] {
                [(west, south), (east, south), (east, north), (west, north), (west, south)].map {
                    CLLocationCoordinate2D(latitude: $0.1, longitude: $0.0)
                }
            }
            let adaptive = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? .blue : .red })
            var request = MapSnapshotRequest(frame: .center(Self.elsewhere, zoom: 13), size: Self.size, dark: dark, drawsCredits: false)
            let snapshotter = try await offlineInTheRegion()
            let plain = try Pixels(try await snapshotter.snapshot(request).image)
            request.areas = [
                MapArea(id: "holed", polygons: [[ring(13.18, 46.59, 13.2, 46.61), ring(13.188, 46.598, 13.192, 46.602)]],
                        color: adaptive, opacity: 1, edge: MapArea.Edge(color: Color(uiColor: .black), width: 8)),
                MapArea(id: "tinted", polygons: [[ring(13.2, 46.59, 13.22, 46.61)]], color: adaptive, opacity: 0.5),
            ]
            request.lines = [MapLine(id: "line", coordinates: [
                CLLocationCoordinate2D(latitude: 46.605, longitude: 13.18), CLLocationCoordinate2D(latitude: 46.605, longitude: 13.22),
            ], color: Color(.sRGB, red: 0, green: 1, blue: 0), width: 6)]
            let snapshot = try await snapshotter.snapshot(request)
            try keep(snapshot, "areas-\(dark ? "dark" : "light")")
            let drawn = try Pixels(snapshot.image)
            func color(_ pixels: Pixels, _ latitude: Double, _ longitude: Double) throws -> Pixels.Color {
                try pixels.color(at: snapshot.point(for: CLLocationCoordinate2D(latitude: latitude, longitude: longitude)))
            }
            #expect(try color(drawn, 46.596, 13.19) == Pixels.Color(red: dark ? 0 : 255, green: 0, blue: dark ? 255 : 0))
            #expect(try color(drawn, 46.6, 13.19) == color(plain, 46.6, 13.19), "the hole shows the map")
            #expect(try color(drawn, 46.6, 13.188) == Pixels.Color(red: 0, green: 0, blue: 0), "the hole has an edge too")
            #expect(try color(drawn, 46.605, 13.19) == Pixels.Color(red: 0, green: 255, blue: 0), "the line lies on the fill")
            // Half of the colour and half of the map under it.
            let (tint, ground) = (try color(drawn, 46.6, 13.21), try color(plain, 46.6, 13.21))
            let expected = [(ground.red, dark ? 0 : 255), (ground.green, 0), (ground.blue, dark ? 255 : 0)].map {
                (Int($0.0) + $0.1) / 2
            }
            for (channel, wanted) in zip([tint.red, tint.green, tint.blue], expected) {
                #expect(abs(Int(channel) - wanted) <= 2)
            }
        }

        @Test func lightAndDarkDiffer() async throws {
            let snapshotter = try await offlineInTheRegion()
            var request = request()
            let light = try Pixels(try await snapshotter.snapshot(request).image)
            request.dark = true
            let dark = try await snapshotter.snapshot(request)
            try keep(dark, "dark")
            #expect(light.brightness > 170)
            #expect(try Pixels(dark.image).brightness < 85)
        }

        /// MapLibre draws while it still reads the style. The labels need the address of their letters by then, or the
        /// first tile that has any costs the picture: here thousands of layers after the labels leave it time to come.
        @Test func aStyleThatTakesLongToReadHasItsLabels() async throws {
            let hidden = (0..<4_000).map { #"{"id": "hidden \#($0)", "type": "background", "layout": {"visibility": "none"}}"# }
            let style = """
                {"version": 8, "sources": {"basemap": {"type": "vector"}}, "layers": [
                 {"id": "labels", "type": "symbol", "source": "basemap", "source-layer": "street_labels",
                  "layout": {"text-field": "A", "text-font": ["noto_sans_bold"], "text-size": 30,
                             "text-allow-overlap": true},
                  "paint": {"text-color": "#ff0000"}}, \(hidden.joined(separator: ",\n"))]}
                """
            let maqs = try await TestRegion.installEveryMapLayer(on: server, in: directory)
            let snapshotter = try MapSnapshotter(
                maqs: maqs, configuration: MapConfiguration(style: .custom(light: Data(style.utf8), dark: nil)),
                seams: seams(.offline))
            NetworkTripwire.install()
            let snapshot = try await snapshotter.snapshot(request())
            try keep(snapshot, "slow style")
            #expect(try Pixels(snapshot.image).colors.contains(Pixels.Color(red: 255, green: 0, blue: 0)))
        }

        /// The marker's image reaches the style, and a label in letters the bundled glyphs lack is left out, as on a map,
        /// rather than costing the picture.
        @Test(arguments: ["Belluno", "\u{41C}\u{43E}\u{441}\u{43A}\u{432}\u{430}"])
        func aMarkerIsDrawn(_ label: String) async throws {
            var request = request()
            request.markers = [MapMarker(id: "here", coordinate: TestRegion.center, content: .count(7), label: label)]
            let snapshotter = try await offlineInTheRegion()
            let snapshot = try await snapshotter.snapshot(request)
            try keep(snapshot, "marker")
            #expect(snapshot.isComplete)
            let accent = try #require(MapConfiguration().accent.resolved(dark: false).sRGBValue)
            let center = snapshot.point(for: TestRegion.center)
            // Beside the figure, inside the disc.
            let color = try Pixels(snapshot.image).color(at: CGPoint(x: center.x - 9, y: center.y))
            #expect(UInt32(color.red) << 16 | UInt32(color.green) << 8 | UInt32(color.blue) == accent)
        }

        /// An app's own image stands on its coordinate as on a map (`MapArtworkTests` has the same test), the later
        /// marker is on top, and one of no size is left out.
        @Test(arguments: [MarkerArtwork.Anchor.center, .bottom])
        func aStillPictureDrawsArtwork(anchor: MarkerArtwork.Anchor) async throws {
            let under = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 160)).image { context in
                UIColor.blue.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 120, height: 160))
            }
            var request = request()
            request.markers = [
                MapMarker(id: "under", coordinate: TestRegion.center, content: .artwork(MarkerArtwork(image: under))),
                MapMarker(id: "pin", coordinate: TestRegion.center,
                          content: .artwork(MarkerArtwork(image: ArtworkPlaces.image(), selectedImage: under, anchor: anchor))),
                MapMarker(id: "empty", coordinate: TestRegion.center, content: .artwork(MarkerArtwork(image: UIImage()))),
            ]
            let snapshot = try await offlineInTheRegion().snapshot(request)
            try keep(snapshot, "artwork-\(anchor)")
            #expect(snapshot.isComplete)
            let pixels = try Pixels(snapshot.image)
            let place = snapshot.point(for: TestRegion.center)
            for (right, down, isRed) in ArtworkPlaces.of(anchor) {
                #expect(try pixels.color(at: CGPoint(x: place.x + right, y: place.y + down))
                    == Pixels.Color(red: isRed ? 255 : 0, green: isRed ? 0 : 255, blue: 0), "\(right), \(down)")
            }
            #expect(try pixels.color(at: CGPoint(x: place.x - 57, y: place.y)) == Pixels.Color(red: 0, green: 0, blue: 255))
        }

        /// The later marker is on top also of one in another tile, whichever way round they stand.
        @Test(arguments: [false, true])
        func theLaterMarkerIsOnTopAcrossATileBorder(reversed: Bool) async throws {
            // At zoom 13 a tile of the markers' source, 512 points wide, begins at every 360 / 2^13 degrees.
            let tile = 360 / pow(2, 13.0)
            let border = CLLocationCoordinate2D(
                latitude: TestRegion.center.latitude, longitude: (TestRegion.center.longitude / tile).rounded() * tile)
            let markers = [(-10.0, UIColor.red), (10, .blue)].map { right, color in
                MapMarker(id: "\(right)", coordinate: CLLocationCoordinate2D(
                    latitude: border.latitude, longitude: border.longitude + right * tile / 512),
                    content: .artwork(MarkerArtwork(image: UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).image {
                        color.setFill()
                        $0.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
                    })))
            }
            var request = request(at: border)
            request.markers = reversed ? markers.reversed() : markers
            let snapshot = try await offlineInTheRegion().snapshot(request)
            #expect(try Pixels(snapshot.image).color(at: snapshot.point(for: border))
                == Pixels.Color(red: reversed ? 255 : 0, green: 0, blue: reversed ? 0 : 255))
        }

        @Test func theCreditsAreInTheImageUnlessTurnedOff() async throws {
            let snapshotter = try await offlineInTheRegion()
            let with = try await snapshotter.snapshot(request(drawsCredits: true))
            let without = try await snapshotter.snapshot(request())
            try keep(with, "credits")
            #expect(!with.credits.isEmpty)
            #expect(with.drawsCredits && !without.drawsCredits)
            #expect(with.credits == without.credits)
            let (drawn, plain) = (try Pixels(with.image), try Pixels(without.image))
            let corner = CGPoint(x: 1, y: Self.size.height - 1)
            #expect(try drawn.color(at: corner) != plain.color(at: corner))
            // Only along the bottom: the top half is the same map, but for the GPU's rounding.
            #expect(try drawn.largestDifference(from: plain, aboveRow: 200) <= 2)
        }

        /// Too small to write the credits on whole without covering the map: the picture says that they are not there.
        @Test(arguments: [CGSize(width: 120, height: 90), CGSize(width: 60, height: 50), CGSize(width: 60, height: 400),
                          CGSize(width: 7, height: 200)])
        func aPictureTooSmallForTheCreditsSaysSo(_ size: CGSize) async throws {
            let snapshotter = try await offlineInTheRegion()
            var request = request(drawsCredits: true)
            request.size = size
            let snapshot = try await snapshotter.snapshot(request)
            try keep(snapshot, "small-\(Int(size.width))x\(Int(size.height))")
            #expect(!snapshot.drawsCredits)
            #expect(!snapshot.credits.isEmpty)
            request.drawsCredits = false
            let plain = try Pixels(try await snapshotter.snapshot(request).image)
            #expect(try Pixels(snapshot.image).largestDifference(from: plain, aboveRow: plain.height) <= 2)
        }

        /// The sizes the documentation gives for the credits of today's sources.
        @Test(arguments: [(150.0, 120.0, true), (210, 80, true), (140, 100, false), (200, 70, false), (70, 400, false)])
        func theSizesTheCreditsFit(_ width: Double, _ height: Double, _ fits: Bool) {
            let text = CreditsLabel.text([
                "© OpenStreetMap contributors", "ESA WorldCover 2021 (CC BY 4.0)", "© Mapterhorn",
            ].map { MapCredit(text: $0, url: nil) })
            #expect((CreditsLabel.plate(for: text, in: CGSize(width: width, height: height)) != nil) == fits)
        }

        // MARK: Missing tiles

        /// The style asks for terrain up to zoom 12, the provider's, but a region's may end at 11. The gateway says there
        /// is no zoom 12 tile, MapLibre shades with the zoom 11 tile above it, and the picture misses nothing.
        @Test func hillshadeIsDrawnWhereTheTerrainEndsAtZoom11() async throws {
            func picture(hillshade: Bool, endingAt zoom: Int, _ name: String) async throws -> Pixels {
                GatewayState.shared.resetForTesting()
                let folder = try TemporaryDirectory()
                let maqs = try await TestRegion.installEveryMapLayer(on: server, in: folder)
                let pack = await maqs.installedPack(TestRegion.id)
                let terrain = try #require(pack?.files[.terrain]?.first?.url)
                try Fixtures.cutTerrain(terrain, toZoom: zoom, at: terrain)
                let snapshotter = try MapSnapshotter(
                    maqs: maqs, configuration: MapConfiguration(showsHillshade: hillshade), seams: seams(.offline))
                NetworkTripwire.install()
                if let error = await MapNetwork.clearAmbientCache() { throw error }
                let snapshot = try await snapshotter.snapshot(request())
                try keep(snapshot, name)
                #expect(snapshot.isComplete)
                #expect(GatewayState.shared.counters.failed == 0)
                if zoom == 11 { #expect(GatewayState.shared.counters.empty > 0) }
                return try Pixels(snapshot.image)
            }
            let flat = try await picture(hillshade: false, endingAt: 12, "flat")
            let fine = try await picture(hillshade: true, endingAt: 12, "zoom-12").meanDifference(from: flat)
            let coarse = try await picture(hillshade: true, endingAt: 11, "zoom-11").meanDifference(from: flat)
            #expect(fine > 1)
            // MapLibre shades a zoom 11 tile a little harder than the zoom 12 ones of the same slopes, not much.
            #expect(coarse > fine / 2)
            #expect(coarse < fine * 1.5)
            #expect(NetworkTripwire.requests.isEmpty)
        }

        /// A region whose basemap file cannot be read is drawn without it, and says so.
        @Test func aRegionWithADamagedBasemapIsNotComplete() async throws {
            let maqs = try await TestRegion.installEveryMapLayer(on: server, in: directory)
            let files = try #require(FileManager.default.enumerator(at: directory.url, includingPropertiesForKeys: nil))
            let basemap = try #require(files.compactMap { $0 as? URL }.first { $0.lastPathComponent.hasSuffix("basemap.v1.pmtiles") })
            try Data("damaged".utf8).write(to: basemap)
            let snapshot = try await snapshotter(maqs, seams(.offline)).snapshot(request())
            #expect(!snapshot.isComplete)
        }

        /// The provider never answers and a base pack holds the area: the picture is drawn from it when its time for the
        /// network is over.
        @Test func aLatePictureIsDrawnFromABasePack() async throws {
            let (asked, signal) = AsyncStream<Void>.makeStream()
            let snapshotter = try await online { _, _, _, _ in
                signal.yield()
                return nil
            }
            try await waitUntil { snapshotter.map.styles != nil }
            let pack = try Fixtures.url("test/test-basemap.v1.pmtiles")
            GatewayState.shared.setTable(RoutingTable(regions: [], basePacks: [LocalArchive(
                pack: .base("base-test"), layer: .basemap, url: pack, minZoom: 0, maxZoom: 14,
                bounds: BoundingBox(minLon: 12.21, minLat: 46.08, maxLon: 12.29, maxLat: 46.13), dataDate: nil)]))
            var request = request(zoom: 14)
            request.timeout = .seconds(60)
            let work = Task { [request] in try await snapshotter.snapshot(request) }
            for await _ in asked { break }
            SnapshotTiles.shared.stopWaiting()
            let snapshot = try await work.value
            try keep(snapshot, "late")
            #expect(snapshot.isComplete)
            #expect(try Pixels(snapshot.image).colors.count > Self.drawnColors)
        }

        @Test func missingTilesGiveAnIncompleteImage() async throws {
            let snapshotter = try await offlineInTheRegion()
            var request = request(at: Self.elsewhere)
            request.lines = [MapLine(id: "red", coordinates: [
                CLLocationCoordinate2D(latitude: 46.6, longitude: 13.19), CLLocationCoordinate2D(latitude: 46.6, longitude: 13.21),
            ], color: Color(.sRGB, red: 1, green: 0, blue: 0), width: 8)]
            let snapshot = try await snapshotter.snapshot(request)
            try keep(snapshot, "incomplete")
            #expect(!snapshot.isComplete)
            #expect(try Pixels(snapshot.image).color(at: snapshot.point(for: Self.elsewhere))
                == Pixels.Color(red: 255, green: 0, blue: 0))
            #expect(NetworkTripwire.requests.isEmpty)
            // The empty tiles MapLibre has cached by now do not pass for the map.
            #expect(try await !snapshotter.snapshot(request).isComplete)
            // One that misses nothing after one that did.
            #expect(try await snapshotter.snapshot(self.request()).isComplete)
        }

        /// The provider never answers: there is a picture all the same, so it stopped waiting before its time was up,
        /// which would have failed it.
        @Test func tilesThatDoNotComeInTimeAreLeftOut() async throws {
            let snapshotter = try await online { _, _, _, _ in nil }
            try await waitUntil { snapshotter.map.styles != nil }
            // The first two pictures of a process can take long on a slow machine: drawn before the time counts.
            GatewayState.shared.setOffline(true)
            for _ in 0..<2 { _ = try await snapshotter.snapshot(request()) }
            GatewayState.shared.setOffline(false)
            var request = request()
            request.timeout = .seconds(30)
            let snapshot = try await snapshotter.snapshot(request)
            #expect(!snapshot.isComplete)
            #expect(AnyTileServer.asked > 0)
        }

        /// A tile that came with an earlier picture is on the next one with no network; the rest still are not.
        @Test func anEarlierPicturesTilesAreDrawnOffline() async throws {
            let archive = try PMTilesArchive(url: Fixtures.url("test/test-basemap.v1.pmtiles"))
            let snapshotter = try await online { request, z, x, y in
                guard let tile = try? archive.tile(z: z, x: x, y: y) else { return (204, [:], Data()) }
                return (200, ["ETag": "\"\(z)-\(x)-\(y)\""], tile)
            }
            let first = try await snapshotter.snapshot(request())
            #expect(first.isComplete)
            #expect(try Pixels(first.image).colors.count > Self.drawnColors)
            let asked = AnyTileServer.asked
            GatewayState.shared.setOffline(true)
            let again = try await snapshotter.snapshot(request())
            #expect(again.isComplete)
            #expect(try Pixels(again.image).colors.count > Self.drawnColors)
            #expect(AnyTileServer.asked == asked)
            #expect(try await !snapshotter.snapshot(request(at: Self.elsewhere)).isComplete)
        }

        /// MapLibre keeps the tiles of a region's picture, which have no expiry. Once the region is gone it asks before it
        /// uses them; if it did not, the picture would never finish.
        @Test func aRemovedRegionsTilesAreNotDrawnAgain() async throws {
            let maqs = try await TestRegion.install(on: server, layers: [.basemap], in: directory)
            let snapshotter = try await snapshotter(maqs, seams(.offline))
            #expect(try Pixels(try await snapshotter.snapshot(request()).image).colors.count > Self.drawnColors)
            GatewayState.shared.setTable(RoutingTable(regions: [], basePacks: []))
            let again = try await snapshotter.snapshot(request())
            #expect(!again.isComplete)
            #expect(try Pixels(again.image).colors.count < Self.drawnColors)
        }

        /// The empty tiles of a picture drawn offline do not stand in for the map once there is a network.
        @Test func aPictureDrawnOfflineIsDrawnInFullOnline() async throws {
            let archive = try PMTilesArchive(url: Fixtures.url("test/test-basemap.v1.pmtiles"))
            let snapshotter = try await online { _, z, x, y in
                (try? archive.tile(z: z, x: x, y: y)).map { (200, [:], $0) } ?? (204, [:], Data())
            }
            GatewayState.shared.setOffline(true)
            #expect(try await !snapshotter.snapshot(request()).isComplete)
            GatewayState.shared.setOffline(false)
            let again = try await snapshotter.snapshot(request())
            #expect(again.isComplete)
            #expect(try Pixels(again.image).colors.count > Self.drawnColors)
        }

        /// The provider would confirm the empty tiles MapLibre kept, which leaves it nothing to draw: the picture would wait
        /// until its time is up. Offline nothing can say whether they are still empty.
        @Test(arguments: [204, 404, 200]) func aPictureOfEmptyTilesIsDrawnAgain(_ status: Int) async throws {
            let snapshotter = try await online { request, _, _, _ in
                (request.value(forHTTPHeaderField: "If-None-Match") == "\"empty\"" ? 304 : status, ["ETag": "\"empty\""], Data())
            }
            var request = request()
            // It may be the first picture of the process, which takes long on a slow machine.
            #expect(try await snapshotter.snapshot(request).isComplete)
            request.timeout = .seconds(20)
            #expect(try await snapshotter.snapshot(request).isComplete)
            GatewayState.shared.setOffline(true)
            #expect(try await !snapshotter.snapshot(request).isComplete)
        }

        /// Until the provider's expiry has passed MapLibre uses its empty copy and does not ask.
        @Test func anEmptyTileStandsInUntilItExpires() async throws {
            let snapshotter = try await online { _, _, _, _ in (204, ["Cache-Control": "max-age=21600"], Data()) }
            #expect(try await snapshotter.snapshot(request()).isComplete)
            GatewayState.shared.setOffline(true)
            #expect(try await snapshotter.snapshot(request()).isComplete)
        }

        /// The copy of a tile that came without a tag, a date and an expiry stands in offline as any other of the provider's.
        @Test func aTileWithoutATagStandsInOffline() async throws {
            let archive = try PMTilesArchive(url: Fixtures.url("test/test-basemap.v1.pmtiles"))
            let snapshotter = try await online { _, z, x, y in
                (try? archive.tile(z: z, x: x, y: y)).map { (200, [:], $0) } ?? (204, ["Cache-Control": "max-age=21600"], Data())
            }
            #expect(try await snapshotter.snapshot(request()).isComplete)
            GatewayState.shared.setOffline(true)
            let again = try await snapshotter.snapshot(request())
            #expect(again.isComplete)
            #expect(try Pixels(again.image).colors.count > Self.drawnColors)
        }

        /// A base pack's tile takes the place of the provider's in MapLibre's cache, but not its tag: the provider would
        /// confirm it.
        @Test func aBasePacksTileInAPictureGivesWayOnceOnlineIsBack() async throws {
            let maqs = try TestRegion.maqs(on: server, layers: [.basemap], in: directory)
            try await maqs.registerBundledBasePack(id: "triveneto", basemap: try Fixtures.url("test/test-basemap.v1.pmtiles"))
            let session = AnyTileServer.configuration { request, _, _, _ in
                (request.value(forHTTPHeaderField: "If-None-Match") == "\"provider\"" ? 304 : 200, ["ETag": "\"provider\""],
                 vectorTile(from: "provider"))
            }
            let snapshotter = try await snapshotter(maqs, seams(.online, session))
            #expect(try Pixels(try await snapshotter.snapshot(request()).image).colors.count < Self.drawnColors)
            GatewayState.shared.setOffline(true)
            #expect(try Pixels(try await snapshotter.snapshot(request()).image).colors.count > Self.drawnColors)
            GatewayState.shared.setOffline(false)
            #expect(try Pixels(try await snapshotter.snapshot(request()).image).colors.count < Self.drawnColors)
        }

        // MARK: The call

        @Test func aRequestThatCannotBeDrawnIsRefusedAtOnce() async throws {
            let snapshotter = try await offlineInTheRegion()
            var request = request()
            request.size = .zero
            // Nothing is waited for: the queue is held.
            #expect(await SnapshotQueue.shared.enter())
            defer { SnapshotQueue.shared.leave() }
            await #expect(throws: MapError.invalidSnapshotRequest) { try await snapshotter.snapshot(request) }
        }

        @Test func aStyleThatIsNotValidIsItsOwnError() async throws {
            let maqs = try TestRegion.maqs(on: server, layers: [.basemap], in: directory)
            let snapshotter = try MapSnapshotter(
                maqs: maqs, configuration: MapConfiguration(style: .custom(light: Data("{".utf8), dark: nil)), seams: seams(.offline))
            await #expect(throws: MapError.invalidStyle("the style is not valid JSON")) {
                try await snapshotter.snapshot(request())
            }
        }

        /// A source of the style's own is out of the gateway's hands. One that fails costs the picture at once: with an
        /// hour for it, only that can end this test in time. One that never answers costs the time given and no more.
        /// Either way the file goes, and the next picture has its turn.
        @Test(arguments: [("failing.invalid", Duration.seconds(3600)), (NetworkTripwire.silentHost, .seconds(5))])
        func aSourceOfTheStylesOwnCanFailThePicture(_ host: String, _ timeout: Duration) async throws {
            let style = """
                {"version": 8, "sources": {"basemap": {"type": "vector"},
                 "own": {"type": "vector", "tiles": ["https://\(host)/{z}/{x}/{y}"]}},
                 "layers": [{"id": "own", "type": "line", "source": "own", "source-layer": "a"}]}
                """
            let maqs = try TestRegion.maqs(on: server, layers: [.basemap], in: directory)
            let snapshotter = try MapSnapshotter(
                maqs: maqs, configuration: MapConfiguration(style: .custom(light: Data(style.utf8), dark: nil)),
                seams: seams(.offline))
            NetworkTripwire.install()
            try await waitUntil { snapshotter.map.styles != nil }
            var request = request()
            request.timeout = timeout
            await #expect(throws: MapError.snapshotFailed) { try await snapshotter.snapshot(request) }
            #expect(!NetworkTripwire.requests.isEmpty)
            #expect(styleFolderIsGone)
            #expect(await SnapshotQueue.shared.enter())
            SnapshotQueue.shared.leave()
        }

        @Test func cancellingStopsTheWork() async throws {
            // No other test asks at this zoom, so what is asked and cancelled here is this picture's.
            let (asked, signal) = AsyncStream<Void>.makeStream()
            let snapshotter = try await online { _, z, _, _ in
                if z == 9 { signal.yield() }
                return nil
            }
            let work = Task { try await snapshotter.snapshot(request(zoom: 9)) }
            for await _ in asked { break }
            #expect(!styleFolderIsGone)
            work.cancel()
            await #expect(throws: MapError.snapshotFailed) { try await work.value }
            #expect(styleFolderIsGone)
            // The gateway cancels its own requests too.
            for await url in AnyTileServer.cancellations where url.pathComponents.suffix(3).first == "9" { break }
            // The turn went on to the next one.
            #expect(await SnapshotQueue.shared.enter())
            SnapshotQueue.shared.leave()
        }

        @Test func theStyleFileGoesWithThePicture() async throws {
            _ = try await offlineInTheRegion().snapshot(request())
            #expect(styleFolderIsGone)
        }

        /// What a killed process left behind goes with the next snapshotter, but not the file of a picture being drawn.
        @Test func aNewSnapshotterClearsWhatWasLeftBehind() async throws {
            let maqs = try TestRegion.maqs(on: server, layers: [.basemap], in: directory)
            _ = try SnapshotStyleFile.write(Data("{}".utf8))
            _ = try MapSnapshotter(maqs: maqs, configuration: MapConfiguration(), seams: seams(.offline))
            #expect(styleFolderIsGone)
            #expect(await SnapshotQueue.shared.enter())
            defer { SnapshotQueue.shared.leave() }
            _ = try SnapshotStyleFile.write(Data("{}".utf8))
            defer { SnapshotStyleFile.remove() }
            _ = try MapSnapshotter(maqs: maqs, configuration: MapConfiguration(), seams: seams(.offline))
            #expect(!styleFolderIsGone)
        }

        @Test func aPictureOutOfTimeFailsAndLeavesNothing() async throws {
            let (asked, signal) = AsyncStream<Void>.makeStream()
            let snapshotter = try await online { _, _, _, _ in
                signal.yield()
                return nil
            }
            var request = request()
            request.timeout = .zero
            await #expect(throws: MapError.snapshotFailed) { try await snapshotter.snapshot(request) }
            #expect(styleFolderIsGone)
            signal.finish()
            for await _ in asked { Issue.record("a picture with no time asked the network") }
        }

        /// The wait for a turn is part of the timeout, so a call never lasts longer than it says.
        @Test func theTimeoutIncludesTheWaitForATurn() async throws {
            let snapshotter = try await offlineInTheRegion()
            #expect(await SnapshotQueue.shared.enter())
            var request = request()
            request.timeout = .milliseconds(50)
            await #expect(throws: MapError.snapshotFailed) { try await snapshotter.snapshot(request) }
            #expect(SnapshotQueue.shared.waitingCount == 0)
            SnapshotQueue.shared.leave()
            #expect(try await snapshotter.snapshot(self.request()).isComplete)
        }

        /// Ten asked for at once all wait in the one queue, from two snapshotters too, and all are drawn.
        @Test func tenAtOnceRunOneByOne() async throws {
            let maqs = try await TestRegion.installEveryMapLayer(on: server, in: directory)
            let snapshotters = [try await snapshotter(maqs, seams(.offline)), try await snapshotter(maqs, seams(.offline))]
            #expect(await SnapshotQueue.shared.enter())
            let work = (0..<10).map { number in
                Task {
                    var request = request(zoom: 12 + Double(number) / 10)
                    request.timeout = .seconds(60)
                    return try await snapshotters[number % 2].snapshot(request)
                }
            }
            while SnapshotQueue.shared.waitingCount < 10 { await Task.yield() }
            SnapshotQueue.shared.leave()
            for task in work { #expect(try await task.value.isComplete) }
        }
    }
}
#endif
