#if canImport(MapLibre)
internal import MapLibre
import SwiftUI
import UIKit

/// Shows a ``MaqsMap``. The view follows the colour scheme of its environment: the light style in light mode, the dark
/// one in dark mode. It draws no controls, no compass, logo or scale; the app places its own chrome, and
/// ``MaqsMap`` reports what it needs. Handed another map in the same place, the view replaces its map view, so
/// everything from then on goes to the new map.
///
/// Show one ``MaqsMap`` in one view at a time: with two, only the last one gets the app's changes and calls, and only
/// its touches and camera reach the map. The earlier view does not take over again when the later one goes, as under a
/// full-screen cover. For a second view of the same place make a second map, or a still picture with
/// ``MapSnapshotter``.
public struct MaqsMapView: View {
    private let map: MaqsMap
    @Environment(\.colorScheme) private var colorScheme

    /// Creates a view of `map`.
    public init(map: MaqsMap) {
        self.map = map
    }

    /// The map, drawn by MapLibre.
    public var body: some View {
        let dark = colorScheme == .dark
        // makeCoordinator runs once per identity, so another map needs a new map view.
        Representable(map: map, style: map.styles?.json(dark: dark), dark: dark)
            .id(ObjectIdentifier(map))
    }
}

extension MaqsMapView {
    /// Hosts the MapLibre view; the coordinator owns it.
    struct Representable: UIViewRepresentable {
        let map: MaqsMap
        /// The style for the current scheme; `nil` until the map has read its packs.
        let style: String?
        /// Whether that style is the dark one.
        let dark: Bool

        func makeCoordinator() -> Coordinator {
            Coordinator(map: map)
        }

        func makeUIView(context: Context) -> MLNMapView {
            context.coordinator.setLayoutDirection(context.environment.layoutDirection)
            context.coordinator.apply(style, dark: dark)
            return context.coordinator.mapView
        }

        func updateUIView(_ mapView: MLNMapView, context: Context) {
            context.coordinator.setLayoutDirection(context.environment.layoutDirection)
            context.coordinator.apply(style, dark: dark)
        }

        static func dismantleUIView(_ mapView: MLNMapView, coordinator: Coordinator) {
            coordinator.detach()
        }
    }
}
#endif
