#if canImport(MapLibre)
import CoreLocation
import Foundation
import MapLibre
import MaqsTestSupport
import Testing
import UIKit

@testable import MaqsCore
@testable import MaqsUI

extension SharedGatewaySuite {
    /// `MaqsMap` and `MaqsMapView` with real MapLibre views in a window, over the `test` region's fixtures. Every request
    /// the map's gateway sends goes to a stub server; every other request of MapLibre's session lands on the tripwire.
    @MainActor @Suite(.timeLimit(.minutes(1))) struct MapLoadingTests {
        private let server = StubServer()
        private let directory: TemporaryDirectory

        init() throws {
            directory = try TemporaryDirectory()
            GatewayState.shared.resetForTesting()
            NetworkTripwire.reset()
        }

        /// The gateway talks to the stub server; the device reports `connectivity` and nothing else.
        private func seams(_ connectivity: Connectivity = .online) -> MapSeams {
            MapSeams(
                gatewaySession: server.configuration,
                connectivity: { AsyncStream { $0.yield(connectivity) } },
                gatewayReadInterval: .milliseconds(20))
        }

        private var counters: GatewayCounters { GatewayState.shared.counters }

        /// A tile's URL under a `sources.json` template.
        private func tileURL(_ template: String, z: Int, x: Int, y: Int) throws -> URL {
            try #require(URL(string: template.replacingOccurrences(of: "{z}", with: String(z))
                .replacingOccurrences(of: "{x}", with: String(x)).replacingOccurrences(of: "{y}", with: String(y))))
        }

        /// The ids of the `maqs-` sources an installed region added to the loaded style.
        private func regionSources(_ host: MapHost, _ region: String) -> [String] {
            (host.mapView.style?.sources ?? []).map(\.identifier)
                .filter { $0.hasPrefix("maqs-") && $0.hasSuffix("-\(region)") }.sorted()
        }

        @Test func aMapWithoutTheBasemapLayerIsRejected() throws {
            let maqs = try TestRegion.maqs(on: server, layers: [.terrain, .trails], in: directory)
            #expect(throws: MapError.basemapNotConfigured) { _ = try MaqsMap(maqs: maqs) }
        }

        @Test func mapLibresSessionAsksTheGatewayFirstWithTheAppsUserAgent() throws {
            let maqs = try TestRegion.maqs(on: server, layers: [.basemap], in: directory)
            _ = try MaqsMap(maqs: maqs, configuration: MapConfiguration(), seams: seams())
            let configuration: URLSessionConfiguration = MLNNetworkConfiguration.sharedManager.sessionConfiguration
            let first: AnyClass = try #require(configuration.protocolClasses?.first)
            #expect(ObjectIdentifier(first) == ObjectIdentifier(TileGateway.self))
            #expect(configuration.httpAdditionalHeaders?["User-Agent"] as? String == maqs.configuration.fullUserAgent)
        }

        @Test func insideTheInstalledTestRegionTheMapMakesNoNetworkRequest() async throws {
            let maqs = try await TestRegion.installEveryMapLayer(on: server, in: directory)
            let requestsAfterInstall = server.requests.count
            let map = try TestRegion.mapShowingEveryOverlay(maqs, seams: seams())
            let host = try await MapHost.show(map)
            defer { host.close() }
            host.mapView.setCenter(TestRegion.center, zoomLevel: 13, animated: false)

            try await waitUntil { map.gatewayCounters.local > 0 }
            try await host.waitUntilDrawn()

            #expect(regionSources(host, "test") == ["maqs-places-test", "maqs-trails-test"])
            #expect(host.coordinator.renderedFully)
            #expect(!host.mapView.visibleFeatures(in: host.mapView.bounds).isEmpty)
            #expect(counters.local > 0)
            #expect(counters.online == 0 && counters.passedThrough == 0 && counters.base == 0)
            #expect(server.requests.count == requestsAfterInstall)
            #expect(NetworkTripwire.requests.isEmpty)
            #expect(map.lastError == nil)
        }

        @Test func offlineAtFirstLaunchWithNothingInstalledTheMapLoadsAndAsksForNothing() async throws {
            let maqs = try TestRegion.maqs(on: server, layers: [.basemap, .terrain], in: directory)
            let map = try MaqsMap(maqs: maqs, configuration: MapConfiguration(), seams: seams(.offline))
            let host = try await MapHost.show(map)
            defer { host.close() }

            // MapLibre keeps retrying tiles that fail, so the map never becomes idle here: wait for the gateway instead.
            try await host.waitForStyle { $0.source(withIdentifier: "basemap") != nil }
            try await waitUntil { map.gatewayCounters.failed > 0 }
            #expect(map.lastError == nil)
            #expect(map.connectivity == .offline)
            #expect(server.requests.isEmpty)
            #expect(NetworkTripwire.requests.isEmpty)
            #expect(counters.online == 0 && counters.local == 0)

            try await maqs.registerBundledBasePack(
                id: "triveneto", basemap: try Fixtures.url("test/test-basemap.v1.pmtiles"))
            try await waitUntil { !map.routingTable.basePacks.isEmpty }
            host.mapView.setCenter(TestRegion.center, zoomLevel: 9, animated: false)
            try await waitUntil { map.gatewayCounters.base > 0 }
            #expect(server.requests.isEmpty)
            #expect(NetworkTripwire.requests.isEmpty)
            #expect(map.lastError == nil)
        }

        /// With online tiles off the map sends no tile request anywhere, even with a network and nothing installed: its
        /// sources name the reserved host, and the gateway fails their tiles without asking the network.
        @Test func withOnlineTilesOffTheMapMakesNoNetworkRequest() async throws {
            let maqs = try TestRegion.maqs(on: server, layers: [.basemap, .landcover, .terrain], in: directory,
                                           onlineTiles: false)
            let map = try MaqsMap(maqs: maqs, configuration: MapConfiguration(), seams: seams())
            let host = try await MapHost.show(map)
            defer { host.close() }

            // MapLibre keeps retrying tiles that fail, so the map never becomes idle here: wait for the gateway instead.
            try await host.waitForStyle { $0.source(withIdentifier: "basemap") != nil }
            try await waitUntil { map.gatewayCounters != GatewayCounters() }
            // The gateway is shared, and right after this test's reset it can still settle a previous test's last
            // requests, counted as passed through. What this map asks for from here on is its own.
            let before = counters
            host.mapView.setCenter(TestRegion.center, zoomLevel: 6, animated: false)
            try await waitUntil {
                _ = map.gatewayCounters
                return counters != before
            }

            #expect(map.connectivity == .online)
            #expect(server.requests.isEmpty)
            #expect(NetworkTripwire.requests.isEmpty)
            #expect(counters.failed > before.failed)
            #expect(counters.passedThrough == before.passedThrough)
            #expect(counters.online == 0)
            #expect(map.lastError == nil)
        }

        /// The download offer follows the settled camera and the packs: the region under the centre is offered until
        /// it is installed. The map needs no view for that, so the camera is reported as the view reports it.
        @Test func theRegionUnderTheCameraIsOfferedUntilItIsInstalled() async throws {
            try Fixtures.serveRelease(on: server)
            let maqs = try TestRegion.maqs(on: server, layers: [.basemap], in: directory)
            let map = try MaqsMap(maqs: maqs, configuration: MapConfiguration(), seams: seams())
            _ = try await maqs.refreshCatalog()

            map.cameraDidSettle(MapCamera(
                center: TestRegion.center, zoom: 13, heading: 0, pitch: 0,
                visibleBounds: BoundingBox(minLon: 12.22, minLat: 46.09, maxLon: 12.28, maxLat: 46.12)))
            try await waitUntil { map.uninstalledRegion?.id == TestRegion.id }

            try await maqs.install(TestRegion.id)
            try await waitUntil { map.uninstalledRegion == nil }
        }

        @Test func installingAPackWhileTheMapShowsChangesItsSources() async throws {
            try Fixtures.serveRelease(on: server)
            let maqs = try TestRegion.maqs(on: server, layers: [.basemap, .trails], in: directory)
            let map = try MaqsMap(maqs: maqs, configuration: MapConfiguration(), seams: seams())
            let host = try await MapHost.show(map)
            defer { host.close() }
            try await host.waitForStyle { $0.source(withIdentifier: "basemap") != nil }
            let view = ObjectIdentifier(host.mapView)
            #expect(regionSources(host, "test").isEmpty)

            _ = try await maqs.refreshCatalog()
            try await maqs.install(TestRegion.id)

            try await host.waitForStyle { $0.source(withIdentifier: "maqs-trails-test") != nil }
            #expect(ObjectIdentifier(host.mapView) == view)
            #expect(map.routingTable.regions.map(\.id) == ["test"])
        }

        /// SwiftUI makes a representable's coordinator once per view identity, so a `MaqsMapView` handed another map in
        /// the same place needs a new map view for it: the shown view then serves the new map, and the first lets go.
        @Test func aMapViewHandedAnotherMapServesTheNewMap() async throws {
            let maqs = try TestRegion.maqs(on: server, layers: [.basemap], in: directory)
            let first = try MaqsMap(maqs: maqs, configuration: MapConfiguration(), seams: seams())
            let second = try MaqsMap(maqs: maqs, configuration: MapConfiguration(), seams: seams())
            var firstTaps = 0
            var secondTaps = 0
            first.onTap = { _ in firstTaps += 1 }
            second.onTap = { _ in secondTaps += 1 }
            let host = try await MapHost.show(first)
            defer { host.close() }
            try await host.waitUntilDrawn()

            host.replaceMap(with: second)

            let coordinator = try #require(second.coordinator, "no map view serves the new map")
            #expect(first.coordinator == nil)
            #expect(coordinator.mapView.window != nil, "the new map's view is not the one shown")
            #expect(host.mapView.window == nil, "the first map's view is still shown")
            try await waitUntil { coordinator.styleLoads > 0 }
            let mapView = coordinator.mapView
            coordinator.tap(at: CGPoint(x: mapView.bounds.midX, y: mapView.bounds.midY))
            #expect(secondTaps == 1 && firstTaps == 0)

            let target = CLLocationCoordinate2D(latitude: TestRegion.center.latitude + 0.01,
                                                longitude: TestRegion.center.longitude + 0.01)
            second.show(target, zoom: 14)

            try await waitUntil {
                abs(second.camera.center.latitude - target.latitude) < 1e-6
                    && abs(second.camera.center.longitude - target.longitude) < 1e-6
            }
            #expect(abs(mapView.centerCoordinate.latitude - target.latitude) < 1e-6)
            #expect(abs(mapView.centerCoordinate.longitude - target.longitude) < 1e-6)
            #expect(abs(mapView.zoomLevel - 14) < 0.01, "zoom \(mapView.zoomLevel)")
        }

        /// What one map does stays with it: two maps of one `Maqs`, one light and following the
        /// location, the other dark and moved by the app, both drawn from the installed region.
        @Test func twoMapsKeepTheirOwnCameraStyleAndFollowMode() async throws {
            let maqs = try await TestRegion.install(on: server, layers: [.basemap], in: directory)
            let light = try MaqsMap(maqs: maqs, configuration: MapConfiguration(), seams: seams())
            let dark = try MaqsMap(maqs: maqs, configuration: MapConfiguration(), seams: seams())
            light.userLocation = .provided
            let lightHost = try await MapHost.show(light)
            defer { lightHost.close() }
            let darkHost = try await MapHost.show(dark)
            defer { darkHost.close() }
            darkHost.setInterfaceStyle(.dark)
            for host in [lightHost, darkHost] {
                host.mapView.setCenter(TestRegion.center, zoomLevel: 13, animated: false)
            }
            func near(_ map: MaqsMap, lat: Double, lon: Double) -> Bool {
                abs(map.camera.center.latitude - lat) < 1e-5 && abs(map.camera.center.longitude - lon) < 1e-5
            }

            light.follow(.position)
            light.provide(CLLocation(latitude: 46.10, longitude: 12.24))
            dark.show(CLLocationCoordinate2D(latitude: 46.11, longitude: 12.26), zoom: 14)
            try await waitUntil {
                near(light, lat: 46.10, lon: 12.24) && near(dark, lat: 46.11, lon: 12.26)
                    && dark.styles != nil && darkHost.coordinator.loadedStyle == dark.styles?.dark
            }
            dark.zoom(by: 1)
            try await waitUntil { abs(dark.camera.zoom - 15) < 0.01 }

            #expect(near(light, lat: 46.10, lon: 12.24))
            #expect(abs(light.camera.zoom - 13) < 0.01)
            #expect(light.followMode == .position && dark.followMode == .none)
            #expect(lightHost.coordinator.loadedStyle == light.styles?.light)
            #expect(light.styles?.light != dark.styles?.dark)
            for host in [lightHost, darkHost] {
                let coordinator = host.coordinator
                let idles = coordinator.idlesSinceStyleLoad
                host.mapView.triggerRepaint()
                try await waitUntil { coordinator.idlesSinceStyleLoad > idles }
                #expect(!host.mapView.visibleFeatures(in: host.mapView.bounds).isEmpty)
            }
        }

        @Test func removingAPackDropsItsOverlayAndItsTiles() async throws {
            let maqs = try await TestRegion.install(on: server, layers: [.basemap, .trails, .places], in: directory)
            let map = try MaqsMap(maqs: maqs, configuration: MapConfiguration(), seams: seams())
            map.overlays = MapOverlays(trails: true, places: nil)
            let host = try await MapHost.show(map)
            defer { host.close() }
            host.mapView.setCenter(TestRegion.center, zoomLevel: 13, animated: false)
            try await waitUntil { map.gatewayCounters.local > 0 }
            try await host.waitForStyle { $0.source(withIdentifier: "maqs-trails-test") != nil }
            #expect(regionSources(host, "test") == ["maqs-places-test", "maqs-trails-test"])

            try await maqs.remove(TestRegion.id)

            try await host.waitForStyle { style in
                !style.sources.contains { $0.identifier.hasPrefix("maqs-") && $0.identifier.hasSuffix("-test") }
            }
            #expect(map.routingTable.regions.isEmpty)
            host.mapView.setCenter(TestRegion.center, zoomLevel: 14, animated: false)
            // Each answer changes the counters, so the stub's requests are looked at again after every one: the next
            // z14 tile of the old box goes to the provider, through the stub. The stub sees a request before its answer
            // is counted, so the counter is waited for as well.
            let template = try #require(await maqs.onlineSources?.basemap.first?.tiles)
            var oldBox: Set<URL> = []
            for x in 8747...8751 {
                for y in 5820...5823 { oldBox.insert(try tileURL(template, z: 14, x: x, y: y)) }
            }
            let server = server
            try await waitUntil {
                map.gatewayCounters.online > 0
                    && server.requests.contains { $0.url.map(oldBox.contains) == true }
            }
        }

        /// Hillshade is one map's choice, the gateway every map's: a second map without hillshade leaves the terrain
        /// tiles of the first one claimed, so they never reach the network unclaimed.
        @Test func aSecondMapWithoutHillshadeLeavesTheTerrainTilesClaimed() async throws {
            let maqs = try TestRegion.maqs(on: server, layers: [.basemap, .terrain], in: directory)
            let shown = try MaqsMap(maqs: maqs, configuration: MapConfiguration(), seams: seams())
            let host = try await MapHost.show(shown)
            defer { host.close() }
            try await host.waitForStyle { $0.source(withIdentifier: "terrain") != nil }
            let template = try #require(await maqs.onlineSources?.terrain.first?.tiles)
            let terrainTile = URLRequest(url: try tileURL(template, z: 12, x: 2187, y: 1455))
            #expect(TileGateway.canInit(with: terrainTile))

            let second = try MaqsMap(maqs: maqs, configuration: MapConfiguration(showsHillshade: false), seams: seams())
            try await waitUntil { second.styles != nil }

            let light = try #require(second.styles?.light)
            let style = try #require(try JSONSerialization.jsonObject(with: Data(light.utf8)) as? [String: Any])
            #expect((style["sources"] as? [String: Any])?["terrain"] == nil)
            #expect(TileGateway.canInit(with: terrainTile))
        }

        @Test func aRateLimitedTilePausesOnlineTilesAndTheMapSaysSo() async throws {
            let maqs = try TestRegion.maqs(on: server, layers: [.basemap], in: directory)
            let map = try MaqsMap(maqs: maqs, configuration: MapConfiguration(), seams: seams())
            try await waitUntil { map.styles != nil }
            let template = try #require(await maqs.onlineSources?.basemap.first?.tiles)
            let url = try #require(URL(string: template
                .replacingOccurrences(of: "{z}", with: "14").replacingOccurrences(of: "{x}", with: "8749")
                .replacingOccurrences(of: "{y}", with: "5822")))
            server.route(url) { _ in StubResponse(status: 429) }
            #expect(!map.onlineTilesPaused)

            let mapLibre = URLSessionConfiguration.ephemeral
            mapLibre.protocolClasses = [TileGateway.self]
            await #expect(throws: URLError.self) { _ = try await URLSession(configuration: mapLibre).data(from: url) }

            try await waitUntil { map.onlineTilesPaused }
            #expect(GatewayState.shared.isPaused)
        }

        @Test func anInvalidCustomStyleIsReportedAndThePreviousStyleStays() async throws {
            let maqs = try TestRegion.maqs(on: server, layers: [.basemap], in: directory)
            let map = try MaqsMap(maqs: maqs, configuration: MapConfiguration(), seams: seams())
            try await waitUntil { map.styles != nil }
            let styles = map.styles

            map.configuration.style = .custom(light: Data(#"{"version":8,"sources":{},"layers":[]}"#.utf8), dark: nil)

            try await waitUntil { map.lastError != nil }
            #expect(map.lastError == .invalidStyle("the style has no \"basemap\" source"))
            #expect(map.styles == styles)
        }

        /// MapLibre's parser fails only on JSON it cannot read, which the assembler never writes; the coordinator is
        /// handed some directly. MapLibre keeps drawing the old style but drops its `MLNStyle`, so the coordinator loads
        /// the last good style again, and never hands over the failed JSON a second time.
        @Test func aStyleMapLibreCannotParseIsReportedAndTheLoadedStyleComesBack() async throws {
            let maqs = try TestRegion.maqs(on: server, layers: [.basemap], in: directory)
            let map = try MaqsMap(maqs: maqs, configuration: MapConfiguration(), seams: seams())
            let host = try await MapHost.show(map)
            defer { host.close() }
            try await host.waitForStyle { $0.source(withIdentifier: "basemap") != nil }
            let coordinator = host.coordinator
            let loaded = coordinator.loadedStyle
            let loads = coordinator.styleLoads

            coordinator.apply("{", dark: false)

            try await waitUntil { coordinator.styleLoads > loads }
            #expect(map.lastError == .styleFailedToLoad)
            #expect(coordinator.loadedStyle == loaded)
            #expect(host.mapView.style?.source(withIdentifier: "basemap") != nil)
            let reloads = coordinator.styleLoads
            coordinator.apply("{", dark: false)
            #expect(coordinator.styleLoads == reloads)
            #expect(host.mapView.style?.source(withIdentifier: "basemap") != nil)
        }

        /// The app's style can be invalid for a while; the packs are still followed, from the last base style that
        /// built, so a removed pack's overlay never stays in the style pointing at a deleted file. Styles are built off
        /// the main actor, so the test waits for each build to be published.
        @Test func whileTheAppsStyleIsInvalidARemovedPacksOverlayStillGoes() async throws {
            let maqs = try await TestRegion.install(on: server, layers: [.basemap, .trails], in: directory)
            let map = try MaqsMap(maqs: maqs, configuration: MapConfiguration(), seams: seams())
            try await waitUntil { map.styles?.light.contains("maqs-trails-test") == true }
            map.configuration.style = .custom(light: Data(#"{"version":8,"sources":{},"layers":[]}"#.utf8), dark: nil)
            try await waitUntil { map.lastError != nil }
            #expect(map.lastError == .invalidStyle("the style has no \"basemap\" source"))
            let styles = map.styles

            try await maqs.remove(TestRegion.id)

            try await waitUntil { map.routingTable.regions.isEmpty && map.styles != styles }
            #expect(map.styles?.light.contains("maqs-trails-test") == false)
            #expect(map.styles?.dark.contains("maqs-trails-test") == false)
            #expect(map.lastError == .invalidStyle("the style has no \"basemap\" source"))
        }

        /// Styles are built off the main actor, and a change made while an earlier one builds supersedes it: the earlier
        /// build is never published, whether it ends first or last. Here the first change builds quickly and the second,
        /// a style padded to about 2 MB, slowly: the first style published after them is the second one's.
        @Test func backToBackChangesPublishOnlyTheLastOnesStyle() async throws {
            let maqs = try TestRegion.maqs(on: server, layers: [.basemap, .terrain], in: directory)
            let map = try MaqsMap(maqs: maqs, configuration: MapConfiguration(), seams: seams())
            try await waitUntil { map.styles != nil }
            let before = map.styles
            var padded = try #require(try JSONSerialization.jsonObject(with: BundledAssets.defaultStyle(dark: false))
                as? [String: Any])
            padded["metadata"] = ["padding": Array(0..<300_000)]
            let slow = try JSONSerialization.data(withJSONObject: padded)

            map.configuration.showsHillshade = false
            map.configuration.style = .custom(light: slow, dark: nil)

            try await waitUntil { map.styles != before }
            let light = try #require(map.styles?.light)
            let style = try #require(try JSONSerialization.jsonObject(with: Data(light.utf8)) as? [String: Any])
            #expect((style["metadata"] as? [String: Any])?["padding"] != nil, "a superseded style was published")
            #expect((style["sources"] as? [String: Any])?["terrain"] == nil)
            #expect(map.lastError == nil)
        }

        /// A pack change starts a new read of the packs, which cancels the read it supersedes: that one stops at its next
        /// pack or archive instead of reading on for a result that is never published. A finished read reads as
        /// cancelled too, once superseded.
        @Test func aNewPackReadCancelsTheOneItSupersedes() async throws {
            try Fixtures.serveRelease(on: server)
            let maqs = try TestRegion.maqs(on: server, layers: [.basemap], in: directory)
            let map = try MaqsMap(maqs: maqs, configuration: MapConfiguration(), seams: seams())
            try await waitUntil { map.styles != nil }
            let first = try #require(map.readTask)
            #expect(!first.isCancelled)

            _ = try await maqs.refreshCatalog()
            try await maqs.install(TestRegion.id)

            try await waitUntil { !map.routingTable.regions.isEmpty }
            #expect(map.readTask != first)
            #expect(first.isCancelled)
        }

        /// A region's box comes from the catalog, so a new catalog can move it; no pack changes for that.
        @Test func aCatalogChangeUpdatesTheInstalledRegionsBox() async throws {
            let maqs = try await TestRegion.install(on: server, layers: [.basemap], in: directory)
            let map = try MaqsMap(maqs: maqs, configuration: MapConfiguration(), seams: seams())
            try await waitUntil { !map.routingTable.regions.isEmpty }
            #expect(map.routingTable.regions.first?.bbox
                == BoundingBox(minLon: 12.21, minLat: 46.08, maxLon: 12.29, maxLat: 46.13))
            let wider = BoundingBox(minLon: 12.0, minLat: 46.0, maxLon: 12.5, maxLat: 46.3)
            let manifest = try Fixtures.manifestJSON { object in
                var regions = object["regions"] as? [[String: Any]] ?? []
                regions[0]["bbox"] = [wider.minLon, wider.minLat, wider.maxLon, wider.maxLat]
                object["regions"] = regions
            }
            server.route(Fixtures.manifestURL, headers: ["Content-Type": "application/json"], body: manifest)

            _ = try await maqs.refreshCatalog(policy: .always)

            try await waitUntil { map.routingTable.regions.first?.bbox == wider }
        }
    }
}
#endif
