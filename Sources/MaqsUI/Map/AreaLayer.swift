#if canImport(MapLibre)
internal import MapLibre
import SwiftUI
import UIKit

/// Draws the app's areas in one loaded style. The assembled style has the source and the layer of the fills, both
/// `maqs-areas`; a style load empties the one, and drops the layers of the edges, which are added right above the fills'
/// as the areas need them (``AreaPaint/edges(of:)``). So each load makes a new `AreaLayer`, which sets it all.
///
/// Three kinds of change cost differently. Other outlines are written out here on the main actor and parsed by MapLibre,
/// all of them. Other widths or dashes, or an edge more or less, change the filters of the edges' layers, and MapLibre lays
/// out the tiles in view again. Other colours are a state per area that has them, which MapLibre writes into the tiles it
/// has.
@MainActor final class AreaLayer {
    private let mapView: MLNMapView
    private weak var style: MLNStyle?
    private let source: MLNShapeSource
    private let layer: MLNStyleLayer
    private let dark: Bool
    /// The colour of an area without one of its own.
    private let accent: UInt32
    /// The areas whose outlines the source holds.
    private var shown: [MapArea] = []
    /// The outlines the source holds.
    private(set) var outlines: [AreaOutline] = []
    /// The looks the map draws, or will with its next frame.
    private var looks: [MapArea.ID: AreaLook] = [:]
    /// What the source's states say, by area. A state goes before the data, so one that was set has to be set again
    /// whenever the look is another.
    private var states: [MapArea.ID: AreaLook]
    /// The edges the style has layers for, from the bottom up. One without areas is only there until the tiles no longer
    /// have what it drew.
    private var edges: [AreaEdges] = []
    /// Whether a frame has been drawn since the style loaded. Before, MapLibre has not made its own source of the new
    /// style's yet, and drops a state or sets it on the old one.
    private(set) var hasDrawn = false

    /// Takes over `style`, which `mapView` just loaded, from `previous`, the layer of the style before: a source with the
    /// same name keeps its states over a load. Nil when it has no areas layer, which every assembled style has.
    init?(style: MLNStyle, of mapView: MLNMapView, after previous: AreaLayer?, accent: Color, dark: Bool) {
        guard let source = style.source(withIdentifier: "maqs-areas") as? MLNShapeSource,
              let layer = style.layer(withIdentifier: "maqs-areas") else { return nil }
        self.mapView = mapView
        self.style = style
        self.source = source
        self.layer = layer
        self.dark = dark
        self.accent = accent.resolved(dark: dark).sRGBValue ?? 0
        states = previous?.states ?? [:]
    }

    /// Draws `areas` and nothing else. While the map has no style, after one that MapLibre could not load, nothing
    /// happens: touching a source of the old one would raise an exception, and the load of the last good one draws
    /// them.
    func show(_ areas: [MapArea]) {
        guard let style, mapView.style === style else { return }
        let looks = AreaFeatures.looks(of: areas, accent: accent, dark: dark)
        let isSameGround = shown.elementsEqual(areas) { $0.hasSameOutline(as: $1) }
        if !isSameGround || !setStates(looks) {
            let outlines = AreaFeatures.outlines(of: areas)
            guard MaqsMapView.Coordinator.setShape(AreaFeatures.geoJSON(outlines, looks: looks), of: source) else { return }
            (shown, self.outlines, self.looks) = (areas, outlines, looks)
            for id in states.keys { if let look = looks[id] { setState(look, of: id) } }
        }
        showEdges(of: areas, in: style)
    }

    /// Notes that a frame was drawn: from now on a colour can change as a state.
    func didDrawFrame() {
        hasDrawn = true
    }

    // MARK: Colours

    /// Changes the areas whose look is not what the map draws; false when MapLibre did not take the states, and nothing
    /// has changed.
    private func setStates(_ looks: [MapArea.ID: AreaLook]) -> Bool {
        let changed = looks.filter { self.looks[$0.key] != $0.value }
        guard let first = changed.keys.first else { return true }
        guard hasDrawn else { return false }
        for (id, look) in changed { setState(look, of: id) }
        // MapLibre says yes also when it has no such source and drops the state, so it is read back.
        guard source.featureState(featureID: AreaFeatures.key(first)) != nil else { return false }
        self.looks = looks
        return true
    }

    private func setState(_ look: AreaLook, of id: MapArea.ID) {
        guard states[id] != look else { return }
        source.setFeatureState(featureID: AreaFeatures.key(id), state: look.properties)
        states[id] = look
    }

    // MARK: Edges

    /// Gives the style the layers the areas' edges need. A layer that stays keeps its place and what it has drawn until
    /// its tiles are laid out for the new filter, so an edge does not vanish while another area gets one.
    ///
    /// A layer no area needs any more stays too, with none of them in its filter. MapLibre lays out a tile for all layers at
    /// once, so it goes on drawing the old edge up to the frame that has the new one, where a layer taken out of the style
    /// would be gone at once. ``didBecomeIdle()`` takes it out.
    private func showEdges(of areas: [MapArea], in style: MLNStyle) {
        let wanted = AreaPaint.edges(of: areas)
        guard wanted != edges.filter({ !$0.areas.isEmpty }) else { return }
        // A map that is never idle must not collect them.
        if edges.count > AreaPaint.mostLayers { removeEdges(from: style) { $0.areas.isEmpty } }
        let old = Dictionary(uniqueKeysWithValues: edges.map { ($0.look, $0) })
        let looks = Set(wanted.map(\.look))
        let left = edges.filter { !looks.contains($0.look) }.map { AreaEdges(look: $0.look, areas: []) }
        let next = (wanted + left).sorted { $0.look < $1.look }
        var below = layer
        for edge in next {
            let present = old[edge.look].flatMap { style.layer(withIdentifier: $0.look.layerID) as? MLNLineStyleLayer }
            let line = present ?? edgeLayer(edge.look)
            if present == nil || old[edge.look] != edge { line.predicate = NSPredicate(mglJSONObject: edge.filter) }
            if present == nil { style.insertLayer(line, above: below) }
            below = line
        }
        edges = next
    }

    /// Takes the layers out of the style that no area needs any more, once the tiles in view have nothing of theirs. The
    /// first idle can come before the tiles are laid out again, so the tiles are asked; the new ones end in an idle too.
    func didBecomeIdle() {
        guard let style, mapView.style === style, edges.contains(where: \.areas.isEmpty) else { return }
        removeEdges(from: style) { edge in
            edge.areas.isEmpty
                && mapView.visibleFeatures(in: mapView.bounds, styleLayerIdentifiers: [edge.look.layerID]).isEmpty
        }
    }

    private func removeEdges(from style: MLNStyle, where isDone: (AreaEdges) -> Bool) {
        edges.removeAll { edge in
            guard isDone(edge) else { return false }
            if let line = style.layer(withIdentifier: edge.look.layerID) { style.removeLayer(line) }
            return true
        }
    }

    /// The layer ``AreaEdges/styleLayer`` describes, without its filter.
    private func edgeLayer(_ look: AreaEdgeLook) -> MLNLineStyleLayer {
        let line = MLNLineStyleLayer(identifier: look.layerID, source: source)
        line.lineColor = NSExpression(mglJSONObject: AreaPaint.edgeColor)
        line.lineWidth = NSExpression(mglJSONObject: AreaPaint.width(look.width))
        line.lineOpacity = NSExpression(mglJSONObject: AreaPaint.edgeOpacity)
        line.lineJoin = NSExpression(forConstantValue: "round")
        if let dash = AreaPaint.dash(look) { line.lineDashPattern = NSExpression(forConstantValue: dash) }
        return line
    }
}

extension MaqsMapView.Coordinator {
    // MARK: Areas

    /// Draws the map's areas. Nothing happens before an assembled style has loaded: the load draws them.
    func showAreas() {
        guard let map else { return }
        areaLayer?.show(map.areas)
    }

    /// Starts over in a style that just loaded, which holds none of the areas yet.
    func loadAreas(into style: MLNStyle, dark: Bool) {
        guard let map else { return }
        areaLayer = AreaLayer(style: style, of: mapView, after: areaLayer, accent: map.configuration.accent, dark: dark)
        showAreas()
    }
}
#endif
