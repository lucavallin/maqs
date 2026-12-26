#if canImport(MapLibre)
internal import MapLibre
import SwiftUI
import UIKit

/// Draws the app's tracks in one loaded style: per chunk of a track one source, `maqs-track-<n>-<chunk>`, and its layers,
/// named after it. A style load drops them all, so each load makes a new `TrackLayers`, which draws every track whole;
/// from then on a new point sets only the data of the chunk it is in.
///
/// The tracks lie right above the app's lines, wherever the style has those: below the markers, or below the labels too
/// (``MapLineLook/liesUnderLabels``). All their casings lie below all their lines, so a chunk's casing never covers the
/// line of another where they meet or cross.
@MainActor final class TrackLayers: MapTrackObserver {
    private struct Chunk {
        let source: MLNShapeSource
        let layers: [MLNStyleLayer]
    }

    private struct DrawnTrack {
        let track: MapTrack
        /// The `n` of its ids.
        let number: Int
        var chunks: [Chunk] = []
    }

    private let mapView: MLNMapView
    private weak var style: MLNStyle?
    private let dark: Bool
    /// The colour of a track without one of its own.
    private let accent: UInt32
    private let look: MapLineLook
    /// What each group of layers goes right below: two layers that draw nothing, added here, and the layer the style has
    /// right above the app's lines. Without them the place of a new casing would depend on which tracks are there.
    private let edgesTop: MLNStyleLayer
    private let casingsTop: MLNStyleLayer
    private let linesTop: MLNStyleLayer
    private var drawn: [DrawnTrack] = []
    private var nextNumber = 0

    /// Prepares `style`, which `mapView` just loaded. Nil when it lacks the layers of the app's lines or has none above
    /// them, which every assembled style has.
    init?(style: MLNStyle, of mapView: MLNMapView, accent: Color, look: MapLineLook, dark: Bool) {
        let layers = style.layers
        guard let lines = layers.firstIndex(where: { $0.identifier == "maqs-lines-active" }), lines + 1 < layers.count
        else { return nil }
        self.mapView = mapView
        self.style = style
        self.dark = dark
        self.accent = accent.resolved(dark: dark).sRGBValue ?? 0
        self.look = look
        linesTop = layers[lines + 1]
        casingsTop = MLNBackgroundStyleLayer(identifier: "maqs-tracks-casings-top")
        edgesTop = MLNBackgroundStyleLayer(identifier: "maqs-tracks-edges-top")
        for (top, above) in [(casingsTop, linesTop), (edgesTop, casingsTop)] {
            top.isVisible = false
            style.insertLayer(top, below: above)
        }
    }

    /// The style, while the map still shows it. After a style MapLibre could not load the map has none until the last good
    /// one is back, and touching a source of the old one would raise an exception; that load draws every track again.
    private var currentStyle: MLNStyle? {
        guard let style, mapView.style === style else { return nil }
        return style
    }

    /// The tracks' ids by the number in their sources' ids, for taps.
    var trackIDs: [Int: MapTrack.ID] {
        Dictionary(uniqueKeysWithValues: drawn.map { ($0.number, $0.track.id) })
    }

    /// Draws `tracks` and takes the others off. Of two with one id the last is drawn, as with the lines.
    func show(_ tracks: [MapTrack]) {
        guard let style = currentStyle else { return }
        let shown = GeoJSONInput.lastWins(tracks, id: \.id)
        for gone in drawn where !shown.contains(where: { $0 === gone.track }) {
            gone.track.removeObserver(self)
            for chunk in gone.chunks {
                for layer in chunk.layers { style.removeLayer(layer) }
                style.removeSource(chunk.source)
            }
        }
        drawn.removeAll { gone in !shown.contains { $0 === gone.track } }
        for track in shown where !drawn.contains(where: { $0.track === track }) {
            drawn.append(DrawnTrack(track: track, number: nextNumber))
            nextNumber += 1
            track.addObserver(self)
            update(drawn.count - 1, chunks: IndexSet(integersIn: 0..<track.chunkCount), in: style)
        }
    }

    func trackDidChange(_ track: MapTrack, chunks: IndexSet) {
        guard let style = currentStyle, let index = drawn.firstIndex(where: { $0.track === track }) else { return }
        update(index, chunks: chunks, in: style)
    }

    /// Sets the data of `chunks`, in ascending order, adding the ones that are new.
    private func update(_ index: Int, chunks: IndexSet, in style: MLNStyle) {
        let track = drawn[index].track
        for chunk in chunks {
            if chunk == drawn[index].chunks.count {
                let id = "\(TapTarget.trackPrefix)\(drawn[index].number)-\(chunk)"
                drawn[index].chunks.append(addChunk(id, of: track, to: style))
            }
            MaqsMapView.Coordinator.setShape(track.geoJSON(chunk: chunk), of: drawn[index].chunks[chunk].source)
        }
    }

    /// Adds an empty source and the layers that draw it, in the look the assembled style gives the active line: the glow
    /// on the dark style or the casing's edge on the light one, the casing, and the line.
    private func addChunk(_ id: String, of track: MapTrack, to style: MLNStyle) -> Chunk {
        let source = MLNShapeSource(identifier: id, shape: nil, options: nil)
        style.addSource(source)
        let palette = MapPalette.scheme(dark: dark)
        let color = UIColor(hex: track.color?.resolved(dark: dark).sRGBValue ?? accent)
        // What lies under a line without a width of its own counts 4 points for it, as in the assembled style.
        let base = track.width ?? 4
        var layers: [MLNStyleLayer] = []
        func add(_ suffix: String, color: UIColor, width: Double, below top: MLNStyleLayer) -> MLNLineStyleLayer {
            let layer = MLNLineStyleLayer(identifier: "\(id)-\(suffix)", source: source)
            layer.lineCap = NSExpression(forConstantValue: "round")
            layer.lineJoin = NSExpression(forConstantValue: "round")
            layer.lineColor = NSExpression(forConstantValue: color)
            layer.lineWidth = NSExpression(forConstantValue: width)
            style.insertLayer(layer, below: top)
            layers.append(layer)
            return layer
        }
        if !dark {
            let edge = add("casing-edge", color: UIColor(hex: palette.text), width: base + look.edgeMargin, below: edgesTop)
            edge.lineOpacity = NSExpression(forConstantValue: look.edgeOpacity)
        } else if track.glows {
            let glow = add("glow", color: color, width: base + look.glowMargin, below: edgesTop)
            glow.lineOpacity = NSExpression(forConstantValue: look.glowOpacity)
            glow.lineBlur = NSExpression(forConstantValue: look.glowBlur)
        }
        _ = add("casing", color: UIColor(hex: palette.casing), width: base + look.casingMargin, below: casingsTop)
        _ = add("line", color: color, width: track.width ?? 5, below: linesTop)
        return Chunk(source: source, layers: layers)
    }
}

extension MaqsMapView.Coordinator {
    // MARK: Tracks

    /// Draws the map's tracks and takes the others off. Nothing happens before an assembled style has loaded: the load
    /// draws them.
    func showTracks() {
        guard let map else { return }
        trackLayers?.show(map.tracks)
    }

    /// Starts over in a style that just loaded, which holds none of the tracks yet.
    func loadTracks(into style: MLNStyle, dark: Bool) {
        guard let map else { return }
        trackLayers = TrackLayers(style: style, of: mapView, accent: map.configuration.accent,
                                  look: map.configuration.lineLook, dark: dark)
        showTracks()
    }
}
#endif
