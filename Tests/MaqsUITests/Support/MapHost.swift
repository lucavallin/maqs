#if canImport(MapLibre)
import MapLibre
import SwiftUI
import Testing
import UIKit

@testable import MaqsUI

/// A map shown the way an app shows one: `MaqsMapView` in a hosting controller, in a key window the test creates.
/// Without a window MapLibre loads nothing and asks for no tile. Call ``close()`` when the test ends.
@MainActor final class MapHost {
    let map: MaqsMap
    let coordinator: MaqsMapView.Coordinator
    private let window: UIWindow
    /// Sets the hosting controller's root view to a `MaqsMapView` of the given map, or to nothing, keeping the root
    /// view's type.
    private let setRootMap: @MainActor (MaqsMap?) -> Void

    var mapView: MLNMapView { coordinator.mapView }

    /// Shows `map` in light mode, or in `interfaceStyle`, with MapLibre's tile cache emptied first. The map must exist first: its initialiser
    /// prepares MapLibre's network, which must happen before the first view.
    ///
    /// The cache is shared by every test and kept across runs, and what it holds changes what MapLibre asks for and
    /// draws, so each map starts from an empty one, unless `keepsTileCache` says it is to find the last map's tiles.
    static func show(_ map: MaqsMap, size: CGSize = CGSize(width: 390, height: 600),
                     layoutDirection: LayoutDirection = .leftToRight, interfaceStyle: UIUserInterfaceStyle = .light,
                     keepsTileCache: Bool = false) async throws -> MapHost {
        NetworkTripwire.install()
        if !keepsTileCache, let error = await MapNetwork.clearAmbientCache() { throw error }
        return try MapHost(map: map, size: size, layoutDirection: layoutDirection, interfaceStyle: interfaceStyle)
    }

    private init(
        map: MaqsMap, size: CGSize, layoutDirection: LayoutDirection, interfaceStyle: UIUserInterfaceStyle
    ) throws {
        self.map = map
        window = UIWindow(frame: CGRect(origin: .zero, size: size))
        // Whatever appearance the simulator has: the view picks its style from the colour scheme.
        window.overrideUserInterfaceStyle = interfaceStyle
        let controller = UIHostingController(
            rootView: HostedMap(map: map).environment(\.layoutDirection, layoutDirection))
        setRootMap = { controller.rootView = HostedMap(map: $0).environment(\.layoutDirection, layoutDirection) }
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.layoutIfNeeded()
        coordinator = try #require(map.coordinator, "the hosting controller created no map view")
    }

    func close() {
        window.isHidden = true
        window.rootViewController = nil
    }

    /// Hands the shown `MaqsMapView` another map in the same place, as an app does that replaces its model, and lays
    /// it out at once. ``map``, ``coordinator`` and ``mapView`` stay those of the first map.
    func replaceMap(with other: MaqsMap) {
        setRootMap(other)
        window.rootViewController?.view.layoutIfNeeded()
    }

    /// Takes the shown `MaqsMapView` off the screen, as SwiftUI does with a view its parent no longer has.
    func removeMap() {
        setRootMap(nil)
        window.rootViewController?.view.layoutIfNeeded()
    }

    /// Gives the window, and with it the map view, a new size and lays it out at once.
    func resize(to size: CGSize) {
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController?.view.layoutIfNeeded()
    }

    /// Switches the window to light or dark, which makes the view load the style of that scheme.
    func setInterfaceStyle(_ style: UIUserInterfaceStyle) {
        window.overrideUserInterfaceStyle = style
    }

    /// Waits until a style the map assembled has loaded and satisfies `check`.
    func waitForStyle(_ check: @escaping @MainActor (MLNStyle) -> Bool) async throws {
        let coordinator = coordinator
        try await waitUntil {
            coordinator.styleLoads > 0 && coordinator.mapView.style.map(check) == true
        }
    }

    /// Waits until a style the map assembled has loaded and the map has become idle after it: what it shows is drawn.
    /// MapLibre may draw from its own cache before the gateway answers, so this says nothing about the gateway; and
    /// it never becomes idle while tiles keep failing.
    func waitUntilDrawn() async throws {
        let coordinator = coordinator
        try await waitUntil { coordinator.styleLoads > 0 && coordinator.idlesSinceStyleLoad > 0 }
    }

    /// Runs `change` and waits until the map has drawn it: until the first frame that leaves the map idle and was drawn
    /// from tiles that hold what the GeoJSON sources were given.
    ///
    /// The next idle alone is not enough. The first frame after a source got new data only asks for its tiles, on another
    /// thread, and until the answer comes MapLibre takes the old ones for complete. If its last placement of symbols is
    /// then more than 300 ms old, that frame ends in an idle and shows the old data.
    ///
    /// Without `isDrawn` only points can be looked for in the tiles, so a source given anything else fails the test. Data
    /// that `change` does not set is looked for only while something keeps the source: an `MLNShapeSource` made anew does
    /// not know what it holds.
    ///
    /// For lines and areas `isDrawn` says what the tiles hold once the change is drawn, asked in the same place. Where
    /// they are to stay as they are it is true from the start and proves nothing: such a test holds on to the source and
    /// looks whether it still has the shape it had, which a map that sets it again replaces at once.
    func redraw(_ change: () throws -> Void, until isDrawn: (@MainActor () -> Bool)? = nil) async throws {
        let mapView = mapView
        let own = try #require(mapView.delegate)
        let watcher = IdleWatcher(own)
        let drawn = Flag()
        mapView.delegate = watcher
        // MapLibre does not keep its delegate, so the watcher is kept here.
        defer { withExtendedLifetime(watcher) { mapView.delegate = own } }

        // Kept from before the change, so that they know what it gave them.
        let sources = mapView.style?.sources.compactMap { $0 as? MLNShapeSource } ?? []

        try change()

        if isDrawn == nil { for source in sources { _ = try Self.points(of: source) } }
        let check = isDrawn ?? { sources.allSatisfy { Self.tilesHoldTheirData(of: $0, in: mapView) } }
        watcher.onIdle = { if check() { drawn.isSet = true } }
        mapView.triggerRepaint()
        try await waitUntil { drawn.isSet }
    }

    /// The points `source` was given; nil when it does not know.
    private static func points(of source: MLNShapeSource) throws -> [MLNPointFeature]? {
        guard let shape = source.shape else { return nil }
        let shapes = (shape as? MLNShapeCollection)?.shapes ?? [shape]
        return try shapes.map { try #require($0 as? MLNPointFeature, "\(source.identifier) holds more than points") }
    }

    /// Whether the tiles MapLibre draws of `source` hold its points and no others. They round a coordinate, and hold a
    /// point outside the view or not, as it falls.
    private static func tilesHoldTheirData(of source: MLNShapeSource, in mapView: MLNMapView) -> Bool {
        guard let points = try? Self.points(of: source) else { return true }
        func isSame(_ one: any MLNFeature, _ other: any MLNFeature) -> Bool {
            let places = [one, other].map { mapView.convert($0.coordinate, toPointTo: mapView) }
            return abs(places[0].x - places[1].x) < 1 && abs(places[0].y - places[1].y) < 1
                && NSDictionary(dictionary: one.attributes).isEqual(to: other.attributes)
        }
        let drawn = source.features(matching: nil)
        return drawn.allSatisfy { feature in points.contains { isSame($0, feature) } }
            && points.allSatisfy { point in
                !mapView.bounds.contains(mapView.convert(point.coordinate, toPointTo: mapView))
                    || drawn.contains { isSame($0, point) }
            }
    }
}

/// Something that has happened, for whoever waits for it.
@MainActor @Observable private final class Flag {
    var isSet = false
}

/// What the host's window shows: a map, or nothing once the map has left the screen.
private struct HostedMap: View {
    let map: MaqsMap?

    var body: some View {
        if let map { MaqsMapView(map: map) }
    }
}
#endif
