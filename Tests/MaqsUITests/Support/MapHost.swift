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

    /// Shows `map` in light mode, with MapLibre's tile cache emptied first. The map must exist first: its initialiser
    /// prepares MapLibre's network, which must happen before the first view.
    ///
    /// The cache is shared by every test and kept across runs, and what it holds changes what MapLibre asks for and
    /// draws, so each map starts from an empty one, unless `keepsTileCache` says it is to find the last map's tiles.
    static func show(_ map: MaqsMap, size: CGSize = CGSize(width: 390, height: 600),
                     layoutDirection: LayoutDirection = .leftToRight, keepsTileCache: Bool = false) async throws -> MapHost {
        NetworkTripwire.install()
        if keepsTileCache { return try MapHost(map: map, size: size, layoutDirection: layoutDirection) }
        let error: (any Error)? = try await waitForCallback {
            MLNOfflineStorage.shared.clearAmbientCache(completionHandler: $0)
        }
        if let error { throw error }
        return try MapHost(map: map, size: size, layoutDirection: layoutDirection)
    }

    private init(map: MaqsMap, size: CGSize, layoutDirection: LayoutDirection) throws {
        self.map = map
        window = UIWindow(frame: CGRect(origin: .zero, size: size))
        // Whatever appearance the simulator has: the view picks its style from the colour scheme.
        window.overrideUserInterfaceStyle = .light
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
}

/// What the host's window shows: a map, or nothing once the map has left the screen.
private struct HostedMap: View {
    let map: MaqsMap?

    var body: some View {
        if let map { MaqsMapView(map: map) }
    }
}
#endif
