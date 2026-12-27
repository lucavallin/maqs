#if canImport(MapLibre)
import CoreLocation
internal import MapLibre
import SwiftUI
import UIKit

/// Draws the app's one moving marker in one loaded style. The assembled style has its source and its layer, both
/// `maqs-moving`; a style load empties the source and drops the image, so each load makes a new `MovingMarkerLayer`.
///
/// A move sets one point of data and does not look at the marker's image, because it comes many times a second.
@MainActor final class MovingMarkerLayer {
    private let mapView: MLNMapView
    private weak var style: MLNStyle?
    private let source: MLNShapeSource
    private let accent: UIColor
    private let dark: Bool
    /// The marker the source holds, and what its data came from.
    private var shown: (marker: MapMarker, key: MarkerKey)?
    /// Where the marker is drawn; nil when none is, also for one with a bad coordinate or nothing to draw.
    var coordinate: CLLocationCoordinate2D? {
        guard let key = shown?.key, key.coordinate.isOnEarth, !key.imageName.isEmpty else { return nil }
        return key.coordinate
    }
    /// The marker's images in the style: the shown one's, and those of looks whose data MapLibre could not parse.
    private var images: Set<String> = []

    /// Takes over `style`, which `mapView` just loaded. Nil when it has no source for the marker, which every assembled
    /// style has.
    init?(style: MLNStyle, of mapView: MLNMapView, accent: UIColor, dark: Bool) {
        guard let source = style.source(withIdentifier: "maqs-moving") as? MLNShapeSource else { return nil }
        self.mapView = mapView
        self.style = style
        self.source = source
        self.accent = accent
        self.dark = dark
    }

    /// Draws `marker` and nothing else. While the map has no style, after one that MapLibre could not load, nothing
    /// happens: touching a source of the old one would raise an exception, and the load of the last good one draws it.
    func show(_ marker: MapMarker?) {
        guard let style, mapView.style === style, marker != nil || shown != nil else { return }
        if let marker, let last = shown, marker.looksTheSame(as: last.marker) {
            var key = last.key
            key.coordinate = marker.coordinate
            if key != last.key, setData(key) { shown = (marker, key) }
            return
        }
        let next = marker.map { (marker: $0, key: key(for: $0, in: style)) }
        guard setData(next?.key) else { return }
        shown = next
        // Removed once the data that named them is replaced, as a new image went in before the data naming it.
        for name in images where name != next?.key.imageName {
            style.removeImage(forName: name)
            images.remove(name)
        }
    }

    /// What the source is to hold of `marker`, whose image is added to `style` unless it is there. The image has a name of
    /// its own, so that `maqs-markers` can drop the image of a marker with the same look.
    private func key(for marker: MapMarker, in style: MLNStyle) -> MarkerKey {
        let appImages = AppImages()
        var name = MarkerImages.name(
            for: marker.content, hidden: marker.isHidden, selected: false, accent: accent, dark: dark, images: appImages)
        if !name.isEmpty { name = "maqs-moving-" + name }
        if !name.isEmpty, images.insert(name).inserted {
            let image = MarkerImages.image(
                for: marker.content, hidden: marker.isHidden, selected: false, accent: accent, dark: dark, images: appImages)
            style.setImage(image, forName: name)
        }
        return MarkerKey(marker, imageName: name, selected: false, dark: dark, images: appImages)
    }

    private func setData(_ key: MarkerKey?) -> Bool {
        MaqsMapView.Coordinator.setShape(MarkerFeatures.geoJSON(key.map { [$0] } ?? [], selectedID: nil), of: source)
    }
}

extension MapMarker {
    /// Whether both are drawn with the same image, told without looking into it. Two images are the same only if they
    /// are one instance.
    fileprivate func looksTheSame(as other: MapMarker) -> Bool {
        guard isHidden == other.isHidden else { return false }
        return switch (content, other.content) {
        case (.dot, .dot): true
        case (.count(let number), .count(let last)): number == last
        case (.plate(let text), .plate(let last)): text == last
        case (.image(let image), .image(let last)): image === last
        case (.symbol(let image, let fill), .symbol(let last, let lastFill)): image === last && fill == lastFill
        case (.artwork(let artwork), .artwork(let last)): artwork.image === last.image && artwork.anchor == last.anchor
        default: false
        }
    }
}

extension MaqsMapView.Coordinator {
    // MARK: Moving marker

    /// Draws the map's moving marker where it is now, and looks after the other markers, for which the map may not be idle
    /// in a long time. Nothing happens before an assembled style has loaded: the load draws it.
    func showMovingMarker() {
        guard let map, let movingMarkerLayer else { return }
        movingMarkerLayer.show(map.movingMarker)
        settleMarkers()
    }

    /// Starts over in a style that just loaded, which does not hold the marker yet.
    func loadMovingMarker(into style: MLNStyle, dark: Bool) {
        guard let map else { return }
        movingMarkerLayer = MovingMarkerLayer(style: style, of: mapView, accent: map.accentColor(dark: dark), dark: dark)
        showMovingMarker()
    }

    /// Tells the app where the marker is in the frame that was just drawn, if it asked and that is another place. Until a
    /// view has its size and a style, it says nothing: the app keeps what it heard of the view before.
    func tellMovingMarkerPoint() {
        guard let map, let tell = map.onMovingMarkerPoint, canFitBounds, let movingMarkerLayer else { return }
        let point = movingMarkerLayer.coordinate.flatMap(point(of:))
        if map.movingMarkerPoint.move(to: point, in: mapView.bounds) { tell(map.movingMarkerPoint.value) }
    }

    /// Where `place` is in the map view; nil when it is behind the camera (``MovingMarkerPoint/isSame(_:_:atZoom:)``).
    private func point(of place: CLLocationCoordinate2D) -> CGPoint? {
        let point = mapView.convert(place, toPointTo: mapView)
        guard point.x.isFinite, point.y.isFinite else { return nil }
        let there = mapView.convert(point, toCoordinateFrom: mapView)
        return MovingMarkerPoint.isSame(place, there, atZoom: mapView.zoomLevel) ? point : nil
    }

    /// Asks for a frame, on a map that may have nothing new to draw.
    func drawFrame() {
        mapView.triggerRepaint()
    }
}
#endif
