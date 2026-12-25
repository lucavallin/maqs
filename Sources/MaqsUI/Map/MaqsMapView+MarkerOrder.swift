#if canImport(MapLibre)
import CoreLocation
internal import MapLibre
import UIKit

extension MaqsMapView.Coordinator {
    /// The tiles of the markers' source that the view covers; nil where that is not known.
    var tilesCovered: Set<MarkerTile>? {
        let bounds = mapView.bounds
        let corners = [CGPoint(x: bounds.minX, y: bounds.minY), CGPoint(x: bounds.maxX, y: bounds.minY),
                       CGPoint(x: bounds.maxX, y: bounds.maxY), CGPoint(x: bounds.minX, y: bounds.maxY)]
            .map { mapView.convert($0, toCoordinateFrom: mapView) }
        return MarkerTile.covered(by: corners, zoom: mapView.zoomLevel)
    }

    /// Tells ``markerOrder`` which tiles the view covers, and whether it `moved` to them.
    func noteTilesCovered(moved: Bool) {
        guard unrankedMarkers.count > 1, canFitBounds else { return }
        markerOrder.covers(tilesCovered, moved: moved, at: .now)
    }

    /// Does for the other markers what the map does for them once it is idle, which it may never be while the moving marker
    /// moves: puts them in order, and has VoiceOver's elements made again. Each once, when the tiles that a camera move or
    /// new markers asked for have had time to come.
    func settleMarkers() {
        let now = ContinuousClock.now
        if markerOrder.tilesCame(at: now) { restoreMarkerOrder() }
        guard let markersChanged, now - markersChanged >= MarkerOrder.tileTime else { return }
        self.markersChanged = nil
        mapView.invalidateMarkerElements()
    }

    /// Has MapLibre put the unranked markers of all tiles in the app's order again, unless a single tile holds them all.
    ///
    /// Any change of a layer makes MapLibre prepare all the layer's tiles for the next frame, and sort across them. The
    /// anchor of a translation the markers do not have changes nothing one can see, and is not worth laying the tiles
    /// out again. It alternates, starting from the style's `map`, because setting the same value again is no change.
    func restoreMarkerOrder() {
        guard markerOrder.isAtStake(for: unrankedMarkers, zoom: mapView.zoomLevel),
              let layer = mapView.style?.layer(withIdentifier: "maqs-markers") as? MLNSymbolStyleLayer else { return }
        markerOrderRepairs += 1
        layer.iconTranslationAnchor = NSExpression(forConstantValue: markerOrderRepairs.isMultiple(of: 2) ? "map" : "viewport")
    }
}
#endif
