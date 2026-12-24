import MaqsUI
import SwiftUI

/// A still picture of what the map shows, for the share sheet.
struct SharePicture {
    let snapshot: MapSnapshot

    /// What to ask the snapshotter for: the middle of the map as `camera` last settled on it, looking straight down,
    /// with the app's areas, lines, tracks and markers on it. A still knows no tracks, so each goes in as a line with
    /// its points, in the look a track has: `accent` where it has no colour of its own, and 5 points wide.
    static func request(camera: MapCamera, areas: [MapArea], lines: [MapLine], tracks: [MapTrack], markers: [MapMarker],
                        accent: Color, dark: Bool) -> MapSnapshotRequest {
        let recorded = tracks.map { track in
            MapLine(id: "track " + track.id, segments: track.segments, glows: track.glows, color: track.color ?? accent,
                    width: track.width ?? 5)
        }
        return MapSnapshotRequest(frame: .center(camera.center, zoom: camera.zoom), size: CGSize(width: 360, height: 360),
                                  scale: 3, dark: dark, areas: areas, lines: lines + recorded, markers: markers)
    }
}
