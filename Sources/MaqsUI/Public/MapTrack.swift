import CoreLocation
import Foundation
import Observation
import SwiftUI
import os

/// A line that grows while the app shows it, such as the track of a recording. Give it to ``MaqsMap/tracks`` once and
/// append the points as they come: every map that shows it draws them at once. The cost of an append does not grow with
/// the track, unlike that of a ``MapLine``, which the map draws again whole.
///
/// ```swift
/// let track = MapTrack(id: "recording")
/// map.tracks = [track]
/// track.append([location.coordinate])   // for each new fix
/// track.startNewSegment()               // the signal was lost: a gap, not a line across it
/// ```
///
/// A track draws as the active line does, on a casing: in its own ``color`` or the map's accent, 5 points wide unless it
/// has a ``width``, with the map's ``MapLineLook``. Points can be appended at any time, before a map shows the track, while a style loads or while the app
/// is in the background; the map catches up when it draws again. Coordinates are WGS 84. A point with a value that is not
/// finite or off the earth is dropped, and a run of one point draws nothing.
@MainActor @Observable public final class MapTrack: Identifiable {
    /// The app's own identifier for the track, which a tap on it reports as ``MapHit/track(_:)``.
    public nonisolated let id: String
    /// The colour of the track; nil for the map's accent. A colour with a light and a dark variant follows the style. It is
    /// drawn opaque, whatever its opacity, and one with no sRGB value, such as a pattern, counts as nil.
    public let color: Color?
    /// The width of the track in points, kept within 1…20; nil for the map's own, 5. A width that is not finite counts as
    /// nil.
    public let width: Double?
    /// Whether the track gets a glow on the dark style, in its colour and wider than the track.
    public let glows: Bool

    private var chunks = TrackChunks()
    /// The maps that draw the track. Held weakly: a map that goes away needs no call, and the others go on.
    @ObservationIgnored private var observers: [WeakObserver] = []

    private struct WeakObserver {
        weak var observer: (any MapTrackObserver)?
    }

    /// Creates a track.
    ///
    /// - Parameters:
    ///   - id: The app's own identifier.
    ///   - segments: The runs the track already has, each one's points in order, with a gap between two runs. Appended
    ///     points go on from the last one.
    ///   - color: The colour of the track; nil for the map's accent.
    ///   - width: The width of the track in points, kept within 1…20; nil for the map's own.
    ///   - glows: Whether the track glows on the dark style.
    public init(
        id: String, segments: [[CLLocationCoordinate2D]] = [], color: Color? = nil, width: Double? = nil,
        glows: Bool = false
    ) {
        self.id = id
        self.color = color
        self.width = MapLine.usableWidth(width)
        self.glows = glows
        for segment in segments {
            chunks.startNewSegment()
            chunks.append(segment)
        }
        // Nobody draws the track yet, and a map draws every chunk when it starts to.
        _ = chunks.takeChanged()
    }

    /// Adds points to the end of the current run. Each call draws the end of the track again, so pass points that come
    /// together, such as those saved while the app was closed, in one call.
    public func append(_ coordinates: [CLLocationCoordinate2D]) {
        let before = chunks.pointCount
        let interval = signposter.beginInterval("track append", id: signposter.makeSignpostID(), "to \(before) points")
        defer { signposter.endInterval("track append", interval) }
        chunks.append(coordinates)
        let changed = chunks.takeChanged()
        guard !changed.isEmpty else { return }
        for entry in observers { entry.observer?.trackDidChange(self, chunks: changed) }
    }

    /// Ends the current run; the next points start a new one, with a gap between. Calling it again before a point comes
    /// changes nothing.
    public func startNewSegment() {
        chunks.startNewSegment()
    }

    /// How many points the track has, without the dropped ones.
    public var pointCount: Int { chunks.pointCount }

    /// The runs of the track, each one's points in order, to fit the camera to the track or to draw it elsewhere. Every
    /// read puts them together again from every point, about half a megabyte for 30,000 of them, so read it when it is
    /// needed and not for each new point; for the length alone there is ``pointCount``.
    public var segments: [[CLLocationCoordinate2D]] { chunks.segments }

    // MARK: Read by the maps

    /// How many chunks the track is drawn in.
    var chunkCount: Int { chunks.count }

    func geoJSON(chunk: Int) -> Data { chunks.geoJSON(chunk: chunk) }

    /// Tells `observer` about every change until it is removed or goes away.
    func addObserver(_ observer: any MapTrackObserver) {
        removeObserver(observer)
        observers.append(WeakObserver(observer: observer))
    }

    /// Stops telling `observer`, and forgets those that have gone away.
    func removeObserver(_ observer: any MapTrackObserver) {
        observers.removeAll { $0.observer == nil || $0.observer === observer }
    }
}

/// What draws a ``MapTrack`` and hears of its new points.
@MainActor protocol MapTrackObserver: AnyObject {
    /// `chunks` of `track` changed or are new.
    func trackDidChange(_ track: MapTrack, chunks: IndexSet)
}
