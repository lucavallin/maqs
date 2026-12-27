#if canImport(MapLibre)
internal import MapLibre
import UIKit

extension MaqsMapView.Coordinator {
    // MARK: Taps

    @objc func handleTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        tap(at: recognizer.location(in: mapView))
    }

    // MARK: Markers for VoiceOver

    /// One element per marker drawn in the view, labelled with its `accessibilityLabel`, else its label, else the
    /// number or plate it shows, else its id: a button whose activation taps the map on it, or text when the app
    /// handles no tap, the map takes no touches or the marker is to be read as text (``MapMarker/readsAsText``).
    ///
    /// A marker keeps its element for as long as the map has it, drawn or not, so VoiceOver does not lose its place: the
    /// list is made again after every frame the map draws, many times a second while something on it moves.
    func markerAccessibilityElements() -> [Any] {
        guard let style = mapView.style else { return [] }
        let layers = Set(["maqs-markers-ranked", "maqs-markers", "maqs-markers-selected"].filter {
            style.layer(withIdentifier: $0) != nil
        })
        guard !layers.isEmpty else { return [] }
        let drawn = mapView.visibleFeatures(in: mapView.bounds, styleLayerIdentifiers: layers).compactMap {
            feature -> DrawnMarker? in
            // A marker the map no longer has can stay drawn for a few frames more.
            guard let id = feature.attribute(forKey: "maqs_id") as? String, markerIDs.contains(id)
            else { return nil }
            return DrawnMarker(
                id: id, label: feature.attribute(forKey: "maqs_label") as? String,
                spokenLabel: feature.attribute(forKey: "maqs_a11y") as? String,
                readsAsText: (feature.attribute(forKey: "maqs_a11y_text") as? NSNumber)?.boolValue ?? false,
                isSelected: (feature.attribute(forKey: "maqs_selected") as? NSNumber)?.boolValue ?? false,
                point: mapView.convert(feature.coordinate, toPointTo: mapView), lift: feature.lift)
        }
        let isActionable = map?.onTap != nil && mapView.takesTouches
        return MarkerAccessibility.items(drawn, in: mapView.bounds, isActionable: isActionable).map { item in
            let element = markerElements[item.id] ?? MarkerAccessibilityElement(accessibilityContainer: mapView)
            markerElements[item.id] = element
            element.accessibilityLabel = item.label
            element.accessibilityIdentifier = item.id
            let kind: UIAccessibilityTraits = item.isActionable ? .button : .staticText
            element.accessibilityTraits = item.isSelected ? [kind, .selected] : kind
            element.accessibilityFrameInContainerSpace = item.frame
            let point = CGPoint(x: item.frame.midX, y: item.frame.midY)
            element.onActivate = item.isActionable ? { [weak self] in self?.tap(at: point) } : nil
            return element
        }
    }

    @objc func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
        guard recognizer.state == .began else { return }
        longPress(at: recognizer.location(in: mapView))
    }

    /// Hands the app a long press at `point` of the map view, with what lies around it as for a tap.
    func longPress(at point: CGPoint) {
        guard mapView.takesTouches, let onLongPress = map?.onLongPress else { return }
        onLongPress(MapTap(coordinate: mapView.convert(point, toCoordinateFrom: mapView), hits: hits(at: point)))
    }

    /// Hands the app a tap at `point` of the map view with what lies in the ``tapSide`` square around it. A map that takes
    /// no touches reports none, not even from a marker's button that VoiceOver still holds.
    func tap(at point: CGPoint) {
        guard mapView.takesTouches, let onTap = map?.onTap else { return }
        onTap(MapTap(coordinate: mapView.convert(point, toCoordinateFrom: mapView), hits: hits(at: point)))
    }

    /// Asks MapLibre once per ``TapRun``, from the top of the style down, so the hits are topmost first and each knows
    /// its region, and looks up the area under the point itself. MapLibre returns a feature once per tile it lies in,
    /// so a hit is kept once.
    private func hits(at point: CGPoint) -> [MapHit] {
        guard let style = mapView.style else { return [] }
        let rect = CGRect(x: point.x - Self.tapSide / 2, y: point.y - Self.tapSide / 2,
                          width: Self.tapSide, height: Self.tapSide)
        let layers = style.layers.reversed().compactMap { layer -> (layer: String, source: String)? in
            guard let layer = layer as? MLNVectorStyleLayer, let source = layer.sourceIdentifier else { return nil }
            return (layer.identifier, source)
        }
        let trackIDs = trackLayers?.trackIDs ?? [:]
        var hits: [MapHit] = []
        var seen: Set<MapHit> = []
        for run in TapRuns.group(layers) {
            var features = mapView.visibleFeatures(in: rect, styleLayerIdentifiers: run.layers)
            // MapLibre returns the features of several layers in no order, and those of several tiles by tile.
            if run.target == .marker { features.sort { $0.stackOrder > $1.stackOrder } }
            for feature in features {
                guard let hit = run.target.hit(feature, trackIDs: trackIDs), isDrawn(feature, in: rect),
                      seen.insert(hit).inserted else { continue }
                hits.append(hit)
            }
        }
        // A line or a marker is hard to hit, an area is what the finger is on, so only the point itself counts. The
        // areas lie under everything a run holds.
        let touched = mapView.convert(point, toCoordinateFrom: mapView)
        if let area = AreaFeatures.top(areaLayer?.outlines ?? [], at: touched) { hits.append(.area(area)) }
        return hits
    }

    /// Whether what counts of a feature MapLibre found in `rect` lies there. MapLibre goes by a marker's whole image;
    /// of an app's own with alignment insets, the shadow or glow outside them is not the marker.
    private func isDrawn(_ feature: any MLNFeature, in rect: CGRect) -> Bool {
        guard let size = feature.attribute(forKey: "maqs_size") as? [Double], size.count == 2 else { return true }
        let point = mapView.convert(feature.coordinate, toPointTo: mapView)
        return rect.intersects(CGRect(x: point.x - size[0] / 2, y: point.y - feature.lift - size[1] / 2,
                                      width: size[0], height: size[1]))
    }

    /// MapLibre's own single tap, on the map view itself, begins only over an annotation, here the user's location,
    /// or while one is selected, and selects or deselects it. Alone, it and the map's tap compete, and a tap on the
    /// location, or the next tap after it, may never reach `onTap`. So both recognize: MapLibre's selection shows
    /// nothing, as the map gives no annotation a callout, and the app gets the tap with what lies under it. Taps
    /// an app adds to other views are left to UIKit.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === tapRecognizer, let tap = other as? UITapGestureRecognizer,
              tap.view === mapView else { return false }
        return tap.numberOfTapsRequired == 1 && tap.numberOfTouchesRequired == 1
    }
}

extension MLNFeature {
    /// How far above its coordinate the middle of a marker is drawn (`maqs_lift`), in points.
    fileprivate var lift: CGFloat {
        (attribute(forKey: "maqs_lift") as? NSNumber).map { CGFloat($0.doubleValue) } ?? 0
    }

    /// A marker's place from the bottom up: the ranked ones, the others in the app's order, the selected one.
    fileprivate var stackOrder: Int {
        if (attribute(forKey: "maqs_selected") as? NSNumber)?.boolValue == true { return .max }
        if attribute(forKey: "maqs_rank") != nil { return -1 }
        return (attribute(forKey: "maqs_order") as? NSNumber)?.intValue ?? 0
    }
}

extension TapTarget {
    /// The hit for one of these features; `nil` for a feature without the id this kind needs. A track's features carry none,
    /// so `trackIDs` gives it by the track's number.
    fileprivate func hit(_ feature: any MLNFeature, trackIDs: [Int: MapTrack.ID]) -> MapHit? {
        switch self {
        case .marker: (feature.attribute(forKey: "maqs_id") as? String).map(MapHit.marker)
        case .line: (feature.attribute(forKey: "maqs_id") as? String).map(MapHit.line)
        case .track(let number): trackIDs[number].map(MapHit.track)
        case .trail(let region): Self.featureID(feature).map { .trail(OverlayFeature(region: region, featureID: $0)) }
        case .place(let region): Self.featureID(feature).map { .place(OverlayFeature(region: region, featureID: $0)) }
        }
    }

    /// An overlay feature's `id` property, the row of its region's SQLite file. The tiles carry it as a property, not as
    /// the vector tile feature id.
    private static func featureID(_ feature: any MLNFeature) -> Int64? {
        (feature.attribute(forKey: "id") as? NSNumber)?.int64Value
    }
}
#endif
