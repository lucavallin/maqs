#if canImport(MapLibre)
import CoreLocation
internal import MapLibre
import UIKit

extension MaqsMapView.Coordinator {
    /// Adds the images of the map's markers that the style lacks, sets the `maqs-markers` data unless the markers and
    /// the selection are those last set, then removes the images no marker uses any more.
    func showMarkers() {
        guard let style = mapView.style else { return }
        showMarkers(on: style)
        mapView.invalidateMarkerElements()
    }

    func showMarkers(on style: MLNStyle) {
        guard let map, let source = style.source(withIdentifier: "maqs-markers") as? MLNShapeSource else { return }
        let dark = styleLoad.loadedDark
        let accent = map.accentColor(dark: dark)
        let images = AppImages()
        var used: Set<String> = []
        let keys = map.markers.map { marker in
            let selected = marker.id == map.selectedMarkerID
            let name = MarkerImages.name(
                for: marker.content, hidden: marker.isHidden, selected: selected, accent: accent, dark: dark, images: images)
            if !name.isEmpty, used.insert(name).inserted, !markerImages.contains(name) {
                let image = MarkerImages.image(
                    for: marker.content, hidden: marker.isHidden, selected: selected, accent: accent, dark: dark,
                    images: images)
                style.setImage(image, forName: name)
            }
            return MarkerKey(marker, imageName: name, selected: selected, dark: dark, images: images)
        }
        // The GeoJSON and MapLibre's parse of it grow with the markers. Equal keys name the images already set, so
        // none was added above and none has gone out of use.
        if let shown = shownMarkers, shown.keys == keys, shown.selectedID == map.selectedMarkerID { return }
        guard Self.setShape(MarkerFeatures.geoJSON(keys, selectedID: map.selectedMarkerID), of: source) else {
            // The source keeps its old data, and with it the images that data names.
            markerImages.formUnion(used)
            return
        }
        shownMarkers = (keys, map.selectedMarkerID)
        markerIDs = Set(keys.map(\.id))
        markerElements = markerElements.filter { markerIDs.contains($0.key) }
        unrankedMarkers = keys.filter { $0.isDrawnInOrder && $0.id != map.selectedMarkerID }.map(\.coordinate)
        // Now, because nothing else may note them before the order is put right: a new style and new markers are no
        // move, and for fewer than two unranked markers none is noted.
        noteTilesCovered(moved: false)
        markerOrder.tilesWillCome(at: .now)
        markersChanged = .now
        // Removed once the data that named them is replaced, as a new image went in before the data naming it.
        for name in markerImages.subtracting(used) {
            style.removeImage(forName: name)
        }
        markerImages = used
    }
}
#endif
