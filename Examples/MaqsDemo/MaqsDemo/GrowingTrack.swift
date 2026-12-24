import CoreLocation
import Foundation
import MaqsCore
import MaqsUI
import Observation

/// A synthetic recording: a spiral around the middle of the start area that gets a point every tenth of a second. Every
/// 150 points it loses the signal, moves on without a point and starts a new segment, which leaves a gap.
@MainActor @Observable
final class GrowingTrack {
    private static let center = CLLocationCoordinate2D(latitude: 46.1145, longitude: 13.12)
    /// The points between two losses of the signal, and the steps the spiral moves on without one.
    private static let run = 150, gap = 12

    /// Whether the track is on the map and growing.
    private(set) var isRunning = false
    private let map: MaqsMap
    @ObservationIgnored private var task: Task<Void, Never>?

    init(map: MaqsMap) {
        self.map = map
    }

    /// Starts over with `count` points already recorded, shows them, or the first bends, and goes on recording.
    func start(with count: Int = 0) {
        stop()
        isRunning = true
        let recorded = stride(from: 0, to: count, by: Self.run).map { first in
            (first..<min(first + Self.run, count)).map(Self.point)
        }
        let track = MapTrack(id: "recording", segments: recorded, glows: true)
        map.tracks = [track]
        // The spiral's outermost bend so far, or that of the first 600 points, with a little room.
        let reach = Self.distance(max(count, 600)) * 1.2 / 111_000
        let width = reach / cos(Self.center.latitude * .pi / 180)
        map.show(BoundingBox(minLon: Self.center.longitude - width, minLat: Self.center.latitude - reach,
                             maxLon: Self.center.longitude + width, maxLat: Self.center.latitude + reach))
        task = Task {
            var next = count
            while true {
                if next.isMultiple(of: Self.run) { track.startNewSegment() }
                track.append([Self.point(next)])
                next += 1
                do {
                    try await Task.sleep(for: .milliseconds(100))
                } catch {
                    // Stopped, or started over.
                    return
                }
            }
        }
    }

    /// Stops recording and takes the track off the map.
    func stop() {
        task?.cancel()
        task = nil
        isRunning = false
        map.tracks = []
    }

    /// Starts at once when the demo is launched with `-trackPoints <count>`, with that many points already recorded.
    func startIfAsked() {
        let defaults = UserDefaults.standard
        guard !isRunning, defaults.object(forKey: "trackPoints") != nil else { return }
        start(with: max(defaults.integer(forKey: "trackPoints"), 0))
    }

    /// How far from the middle point `index` lies, in metres: the bends are 400 m apart and the steps about 25 m.
    private static func distance(_ index: Int) -> Double {
        400 / (2 * .pi) * turn(index)
    }

    private static func turn(_ index: Int) -> Double {
        let step = Double(index + index / run * gap)
        return (4 * .pi * 25 * step / 400).squareRoot()
    }

    private static func point(_ index: Int) -> CLLocationCoordinate2D {
        let north = distance(index) * cos(turn(index)) / 111_000
        let east = distance(index) * sin(turn(index)) / (111_000 * cos(center.latitude * .pi / 180))
        return CLLocationCoordinate2D(latitude: center.latitude + north, longitude: center.longitude + east)
    }
}
