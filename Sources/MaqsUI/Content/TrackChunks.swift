import CoreLocation
import Foundation
import os

/// The points of a growing track, cut into chunks of a fixed size, each the data of one map source. A new point changes
/// only the last chunk, so showing it costs the same whatever came before.
///
/// A chunk that takes over in the middle of a run starts with the last point of the chunk before it, so the line has no
/// hole there. A run that starts anew repeats nothing, also when it starts a chunk. A chunk can hold several runs, so a
/// track with many short ones needs no more chunks than one long run.
struct TrackChunks {
    /// The most points a chunk holds, the repeated one included.
    static let size = 1024

    private struct Chunk {
        var runs: [[CLLocationCoordinate2D]]
        var count: Int
        /// Whether the first run goes on from the chunk before, whose last point it repeats.
        var continuesRun: Bool
    }

    private var chunks: [Chunk] = []
    private var changed = IndexSet()
    private var startsRun = true
    /// The points appended, without the dropped ones and without the repeats at the start of a chunk.
    private(set) var pointCount = 0

    /// How many chunks there are.
    var count: Int { chunks.count }

    /// Adds the usable points of `coordinates` to the current run; one that is not finite or off the earth is dropped.
    mutating func append(_ coordinates: [CLLocationCoordinate2D]) {
        var dropped = 0
        for coordinate in coordinates {
            if coordinate.isOnEarth { add(coordinate) } else { dropped += 1 }
        }
        if dropped > 0 { logger.debug("dropped \(dropped, privacy: .public) bad points from a track") }
    }

    /// Ends the current run: the next point starts one of its own.
    mutating func startNewSegment() {
        startsRun = true
    }

    private mutating func add(_ coordinate: CLLocationCoordinate2D) {
        // Indexed rather than read out: a copy of the last chunk alive during the append would copy its points.
        let last = chunks.count - 1
        if last < 0 || chunks[last].count >= Self.size {
            let joint = startsRun ? nil : chunks.last?.runs.last?.last
            let run = [joint, coordinate].compactMap(\.self)
            chunks.append(Chunk(runs: [run], count: run.count, continuesRun: joint != nil))
        } else {
            if startsRun {
                chunks[last].runs.append([coordinate])
            } else {
                let run = chunks[last].runs.count - 1
                chunks[last].runs[run].append(coordinate)
            }
            chunks[last].count += 1
        }
        startsRun = false
        pointCount += 1
        changed.insert(chunks.count - 1)
    }

    /// The chunks that changed since the last call.
    mutating func takeChanged() -> IndexSet {
        defer { changed = IndexSet() }
        return changed
    }

    /// Every run whole, across the chunks. It copies every point.
    var segments: [[CLLocationCoordinate2D]] {
        var segments: [[CLLocationCoordinate2D]] = []
        for chunk in chunks {
            for (index, run) in chunk.runs.enumerated() {
                if index == 0, chunk.continuesRun, !segments.isEmpty {
                    segments[segments.count - 1] += run.dropFirst()
                } else {
                    segments.append(run)
                }
            }
        }
        return segments
    }

    /// A chunk as one GeoJSON feature, a `MultiLineString` of its runs with two points or more; with none, as an empty
    /// collection.
    ///
    /// Written as text, not through `JSONSerialization`, because it runs for every new point and would otherwise box
    /// every number. The points are on the earth and so finite, and Swift writes a finite number as JSON does.
    func geoJSON(chunk: Int) -> Data {
        let runs = chunks[chunk].runs.filter { $0.count >= 2 }
        guard !runs.isEmpty else { return GeoJSONInput.featureCollection([]) }
        var text = #"{"type":"Feature","properties":{},"geometry":{"type":"MultiLineString","coordinates":["#
        for (index, run) in runs.enumerated() {
            text += index == 0 ? "[" : ",["
            var separator = "["
            for point in run {
                text += separator
                text += point.longitude.description
                text += ","
                text += point.latitude.description
                separator = "],["
            }
            text += "]]"
        }
        text += "]}}"
        return Data(text.utf8)
    }
}
