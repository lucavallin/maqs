#if canImport(MapLibre)
import CoreLocation
import Foundation
import MaqsCore
internal import MapLibre
import UIKit
import os

/// Draws still pictures of the map, for a list row, a widget or a picture to share, from the same style, tiles and
/// installed packs as a ``MaqsMap``, with no view.
///
/// Inside an installed region a picture needs no network. Elsewhere its tiles come through the same tile gateway as a
/// map's, under the same limits: a picture asks for a dozen or so, and keeps them in the map's tile cache apart from
/// the map's own, so the first picture of a place asks for tiles even where the map has just been. Offline outside the
/// installed regions a picture shows the tiles an earlier picture kept, or nothing where there are none: it does not
/// fill in with a coarser map, as a map does.
///
/// The pictures of a process are drawn one at a time, in the order they were asked for. Use the same `Maqs` as the
/// app's maps, and keep one snapshotter rather than making one per picture: each reads the installed packs and follows
/// their changes. Ask for pictures while the app is in the foreground, because iOS gives a background app no graphics
/// time.
///
/// A picture needs memory: up to three copies of 4 bytes a pixel while it is made, 64 MB each at the largest size,
/// besides what the graphics processor takes, and one copy as long as the app keeps it. So ask for the size it is shown
/// at. For a widget, draw it in the app and give the extension the image: an extension has too little memory to draw a
/// map.
@MainActor public final class MapSnapshotter {
    /// Never shown: it follows the packs and the connectivity, sets the gateway up and builds the styles, as every map does.
    let map: MaqsMap

    /// Creates a snapshotter that draws with `configuration`. Like a ``MaqsMap``, the first one goes before any map
    /// view in the process.
    ///
    /// - Throws: ``MapError/basemapNotConfigured`` when `maqs` was not configured with `.basemap`.
    public convenience init(maqs: Maqs, configuration: MapConfiguration = MapConfiguration()) throws(MapError) {
        // Nothing here shows the pause or the counters the map would read.
        try self.init(maqs: maqs, configuration: configuration, seams: MapSeams(gatewayReadInterval: .seconds(86_400)))
    }

    init(maqs: Maqs, configuration: MapConfiguration, seams: MapSeams) throws(MapError) {
        map = try MaqsMap(maqs: maqs, configuration: configuration, seams: seams)
        // What a process that was killed left behind. While a picture is being drawn the file there is its own.
        if !SnapshotQueue.shared.isBusy { SnapshotStyleFile.remove() }
    }

    /// Draws a picture. It takes at most the request's ``MapSnapshotRequest/timeout``, the wait behind other pictures
    /// included. Tiles that have not come after four fifths of it are taken from a base pack or the border of an
    /// installed region where one has them, and left out otherwise, so a slow network gives a picture that is not
    /// complete rather than none; ``MapSnapshot/isComplete`` says which.
    /// The gateway does not see the requests of a custom style's own remote sources: one that fails throws
    /// ``MapError/snapshotFailed`` where a missing tile of the package's gives a picture that is not complete.
    ///
    /// - Throws: ``MapError/invalidSnapshotRequest`` at once for a request that cannot be drawn: a side outside 1 to
    ///   4,096 pixels, a scale outside 1 to 3, a place off the earth, an inverted box or insets that leave it no room.
    ///   ``MapError/snapshotFailed`` when there is no picture in time, MapLibre could not draw it, or the task was
    ///   cancelled, which `Task.isCancelled` tells. The error of the style, such as ``MapError/invalidStyle(_:)``, when
    ///   the configuration's does not build.
    public func snapshot(_ request: MapSnapshotRequest) async throws(MapError) -> MapSnapshot {
        let camera = switch request.frame {
        case .center(let center, let zoom):
            try SnapshotCamera(center: center, zoom: zoom, size: request.size, scale: request.scale)
        case .bounds(let bounds, let insets):
            try SnapshotCamera(bounds: bounds, insets: insets, size: request.size, scale: request.scale)
        }
        let deadline = ContinuousClock.now + request.timeout
        let work = Task { await self.result(request, camera, deadline: deadline) }
        let limit = Task {
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            work.cancel()
        }
        defer { limit.cancel() }
        let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        return try result.get()
    }

    private func result(_ request: MapSnapshotRequest, _ camera: SnapshotCamera,
                        deadline: ContinuousClock.Instant) async -> Result<MapSnapshot, MapError> {
        let stages = SnapshotStages(deadline: deadline)
        do throws(MapError) {
            guard await SnapshotQueue.shared.enter() else { throw MapError.snapshotFailed }
            defer { SnapshotQueue.shared.leave() }
            stages.pass("turn")
            return .success(try await draw(request, camera, deadline: deadline, stages))
        } catch {
            if error == .snapshotFailed {
                let failure = stages.failure(isCancelled: Task.isCancelled, requests: SnapshotTiles.shared.requests)
                logger.log(level: stages.isGivenUp(isCancelled: Task.isCancelled) ? .debug : .error,
                           "map snapshot failed, \(failure, privacy: .public)")
            }
            return .failure(error)
        }
    }

    /// Draws one picture, alone in the process. Cancelling the task ends every wait in it.
    private func draw(_ request: MapSnapshotRequest, _ camera: SnapshotCamera,
                      deadline: ContinuousClock.Instant,
                      _ stages: SnapshotStages) async throws(MapError) -> MapSnapshot {
        let interval = signposter.beginInterval("snapshot", id: signposter.makeSignpostID())
        defer { signposter.endInterval("snapshot", interval) }
        let style = try await styles().json(dark: request.dark)
        stages.pass("style")
        let credits = map.credits
        let markers = markers(request)
        let areaLooks = AreaFeatures.looks(
            of: request.areas, accent: map.accentColor(dark: request.dark).sRGBValue ?? 0, dark: request.dark)
        let colors = LineFeatures.colors(of: request.lines, dark: request.dark)
        defer { SnapshotStyleFile.remove() }
        let (file, full) = try await Self.write(
            style, areas: request.areas, areaLooks: areaLooks, lines: request.lines, colors: colors,
            markers: markers.keys)
        guard !Task.isCancelled else { throw .snapshotFailed }

        SnapshotTiles.shared.begin()
        // Whatever is still on its way when the picture is done, or given up, is not worth having.
        defer { SnapshotTiles.shared.stopWaiting() }
        let settling = Task {
            do { try await Task.sleep(until: deadline - request.timeout / 5, clock: .continuous) } catch { return }
            let progress = stages.progress(SnapshotTiles.shared.requests)
            logger.notice("map snapshot not drawn yet after \(progress, privacy: .public)")
            SnapshotTiles.shared.stopWaiting()
        }
        defer { settling.cancel() }
        let drawing = SnapshotDrawing(start: file, style: full, camera: camera, images: markers.images, stages: stages)
        guard let drawn = await drawing.image() else { throw .snapshotFailed }
        let missing = SnapshotTiles.shared.missing
        let progress = stages.progress(SnapshotTiles.shared.requests)
        logger.info("map snapshot drawn: \(missing, privacy: .public) tiles missing, \(progress, privacy: .public)")
        let (image, drawsCredits) = await Self.finish(
            drawn, camera, credits: request.drawsCredits ? credits : [], dark: request.dark)
        return MapSnapshot(image: image, isComplete: missing == 0, credits: credits, drawsCredits: drawsCredits,
                           camera: camera)
    }

    /// The styles of the installed packs, once they have been read and built.
    private func styles() async throws(MapError) -> MapStyles {
        while !Task.isCancelled {
            if let styles = map.styles { return styles }
            if let error = map.lastError { throw error }
            let change = OneValue<Bool>()
            withObservationTracking {
                _ = (map.styles, map.lastError)
            } onChange: {
                // A short hop, not kept: onChange runs before the new value can be read.
                Task { @MainActor in change.settle(true) }
            }
            _ = await change.wait()
        }
        throw .snapshotFailed
    }

    /// The markers' GeoJSON keys and the images those name, made as a map view makes them.
    private func markers(_ request: MapSnapshotRequest) -> (keys: [MarkerKey], images: [String: UIImage]) {
        let accent = map.accentColor(dark: request.dark)
        let artworks = AppImages()
        var images: [String: UIImage] = [:]
        let keys = request.markers.map { marker in
            let name = MarkerImages.name(for: marker.content, hidden: marker.isHidden, selected: false, accent: accent,
                                         dark: request.dark, images: artworks)
            if !name.isEmpty, images[name] == nil {
                images[name] = MarkerImages.image(for: marker.content, hidden: marker.isHidden, selected: false,
                                                  accent: accent, dark: request.dark, images: artworks)
            }
            return MarkerKey(marker, imageName: name, selected: false, dark: request.dark, images: artworks)
        }
        return (keys, images)
    }

    /// Builds the style, and writes the file MapLibre starts from, off the main actor: a long line or many areas are
    /// megabytes of GeoJSON.
    @concurrent private nonisolated static func write(
        _ style: String, areas: [MapArea], areaLooks: [MapArea.ID: AreaLook], lines: [MapLine],
        colors: [MapLine.ID: String], markers: [MarkerKey]
    ) async throws(MapError) -> (start: URL, style: String) {
        let style = try StyleAssembler.snapshot(
            style, areas: AreaFeatures.geoJSON(AreaFeatures.outlines(of: areas), looks: areaLooks),
            areaEdges: AreaPaint.edges(of: areas),
            lines: LineFeatures.geoJSON(lines, activeID: nil, colors: colors),
            markers: MarkerFeatures.geoJSON(markers, selectedID: nil))
        return (try SnapshotStyleFile.write(style.start), style.full)
    }

    /// Cuts the picture out of what MapLibre drew and writes the credits on it, when they fit; off the main actor,
    /// because a picture can have 16 million pixels.
    @concurrent private nonisolated static func finish(
        _ drawn: UIImage, _ camera: SnapshotCamera, credits: [MapCredit], dark: Bool
    ) async -> (image: UIImage, drawsCredits: Bool) {
        let format = UIGraphicsImageRendererFormat()
        format.scale = camera.scale
        format.opaque = true
        format.preferredRange = .standard
        var drawsCredits = false
        let image = UIGraphicsImageRenderer(size: camera.size, format: format).image { _ in
            drawn.draw(at: CGPoint(x: -camera.origin.x, y: -camera.origin.y))
            drawsCredits = CreditsLabel.draw(credits, in: camera.size, dark: dark)
        }
        return (image, drawsCredits)
    }
}

/// One run of MapLibre's snapshotter, which calls its delegate and its completion on the main thread.
@MainActor private final class SnapshotDrawing: NSObject, @preconcurrency MLNMapSnapshotterDelegate {
    private let snapshotter: MLNMapSnapshotter
    /// The picture's style, until MapLibre has it.
    private var style: String?
    private let images: [String: UIImage]
    private let stages: SnapshotStages
    private let drawn = OneValue<UIImage>()

    init(start: URL, style: String, camera: SnapshotCamera, images: [String: UIImage], stages: SnapshotStages) {
        self.style = style
        self.stages = stages
        let options = MLNMapSnapshotOptions(
            styleURL: start,
            camera: MLNMapCamera(lookingAtCenter: camera.center, acrossDistance: 1, pitch: 0, heading: 0),
            size: camera.renderSize)
        // The zoom replaces the camera's distance.
        options.zoomLevel = camera.zoom
        options.scale = camera.scale
        options.showsLogo = false
        options.showsAttribution = false
        snapshotter = MLNMapSnapshotter(options: options)
        self.images = images
    }

    /// The map as MapLibre drew it; nil when it could not, or the task was cancelled.
    func image() async -> UIImage? {
        defer { snapshotter.cancel() }
        start()
        return await drawn.wait()
    }

    private func start() {
        stages.pass("started")
        stages.asksForTiles = true
        snapshotter.delegate = self
        // On a queue of MapLibre's, with the map drawn. `@Sendable`, or Swift takes it for the main actor's and traps.
        let rendered: @Sendable (MLNMapSnapshotOverlay) -> Void = { [rendered = stages.rendered] _ in
            rendered.time.withLock { $0 = .now }
        }
        snapshotter.start(overlayHandler: rendered) { snapshot, error in
            let image = snapshot?.image
            MainActor.assumeIsolated {
                if let error { self.note(error) }
                self.drawn.settle(image)
            }
        }
    }

    func mapSnapshotter(_ snapshotter: MLNMapSnapshotter, didFinishLoading style: MLNStyle) {
        if let full = self.style {
            // Calls back here when it has been read. Set at once, or MapLibre could take the start for the picture.
            self.style = nil
            style.styleJSON = full
            return
        }
        stages.pass("loaded")
        for (name, image) in images { style.setImage(image, forName: name) }
    }

    func mapSnapshotterDidFail(_ snapshotter: MLNMapSnapshotter, withError error: any Error) {
        note(error)
        drawn.settle(nil)
    }

    /// Kept for the log line of the failure.
    private func note(_ error: any Error) {
        let nsError = error as NSError
        stages.error = "\(nsError.domain) \(nsError.code)"
    }
}
#endif
