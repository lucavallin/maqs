#if canImport(MapLibre)
internal import MapLibre
import SwiftUI
import UIKit

/// Fills the app's areas in one loaded style. The assembled style has the source and the layer, both `maqs-areas`; a
/// style load empties them, so each load makes a new `AreaLayer`, which sets both. From then on it sets the outlines
/// only when they change, which are then written out here on the main actor and parsed by MapLibre. A new colour spares
/// both; MapLibre still lays out the tiles in view again, because each area's colour is part of their data.
@MainActor final class AreaLayer {
    private let mapView: MLNMapView
    private weak var style: MLNStyle?
    private let source: MLNShapeSource
    private let layer: MLNFillStyleLayer
    private let dark: Bool
    /// The colour of an area without one of its own.
    private let accent: UInt32
    /// The areas whose outlines the source holds.
    private var shown: [MapArea] = []
    /// The outlines the source holds.
    private(set) var outlines: [AreaOutline] = []

    /// Takes over `style`, which `mapView` just loaded. Nil when it has no areas layer, which every assembled style
    /// has.
    init?(style: MLNStyle, of mapView: MLNMapView, accent: Color, dark: Bool) {
        guard let source = style.source(withIdentifier: "maqs-areas") as? MLNShapeSource,
              let layer = style.layer(withIdentifier: "maqs-areas") as? MLNFillStyleLayer else { return nil }
        self.mapView = mapView
        self.style = style
        self.source = source
        self.layer = layer
        self.dark = dark
        self.accent = accent.resolved(dark: dark).sRGBValue ?? 0
    }

    /// Fills `areas` and nothing else. While the map has no style, after one that MapLibre could not load, nothing
    /// happens: touching a source of the old one would raise an exception, and the load of the last good one fills
    /// them.
    func show(_ areas: [MapArea]) {
        guard let style, mapView.style === style else { return }
        let colors = AreaFeatures.colors(of: areas, accent: accent, dark: dark)
        // Without areas the colour does not matter, and MapLibre takes a constant only as a UIColor.
        if !colors.isEmpty { layer.fillColor = NSExpression(mglJSONObject: AreaFeatures.fillColor(colors)) }
        guard !shown.elementsEqual(areas, by: { $0.hasSameOutline(as: $1) }) else { return }
        let outlines = AreaFeatures.outlines(of: areas)
        if MaqsMapView.Coordinator.setShape(AreaFeatures.geoJSON(outlines), of: source) {
            (shown, self.outlines) = (areas, outlines)
        }
    }
}

extension MaqsMapView.Coordinator {
    // MARK: Areas

    /// Fills the map's areas. Nothing happens before an assembled style has loaded: the load fills them.
    func showAreas() {
        guard let map else { return }
        areaLayer?.show(map.areas)
    }

    /// Starts over in a style that just loaded, which holds none of the areas yet.
    func loadAreas(into style: MLNStyle, dark: Bool) {
        guard let map else { return }
        areaLayer = AreaLayer(style: style, of: mapView, accent: map.configuration.accent, dark: dark)
        showAreas()
    }
}
#endif
