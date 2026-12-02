import CoreLocation
import Foundation
import MaqsData
import MaqsTerrain
import MaqsUI
import SwiftUI
import UIKit

/// A great-circle line from an observer along a bearing: which stretches of ground the observer sees, and the places
/// near the line with whether each can be seen. The maths here is the app's; the package gives the profile, the places
/// and the line-of-sight answers.
struct SightLine {
    /// How far the line reaches, in metres.
    static let length = 30_000.0
    /// How far either side of the line a place may lie, in degrees.
    static let halfAngle = 3.0
    /// The most places shown, the most notable first.
    static let placeLimit = 15
    /// The observer's eye above the ground, in metres.
    static let eyeHeight = 1.7

    /// Whether the observer sees a point of the ground or a place.
    enum Seen: Equatable {
        case inSight
        case outOfSight
        /// An elevation the answer needs is missing, and no known ground hides it.
        case unknown

        /// The answer in words, as the sheet lists it and VoiceOver reads it.
        var words: String {
            switch self {
            case .inSight: "in sight"
            case .outOfSight: "out of sight"
            case .unknown: "elevation unknown"
            }
        }
    }

    /// One sample of the profile, for the chart.
    struct Sample: Identifiable {
        let id: Int
        /// Metres from the observer.
        let distance: Double
        /// Metres above sea level.
        let elevation: Double
        /// Whether the observer sees the ground here.
        let seen: Seen
        /// The run of samples with the same `seen` this one belongs to, so the chart draws each run on its own.
        let stretch: Int
    }

    /// A place near the line and whether the observer can see it.
    struct Sight: Identifiable {
        let found: PlaceInCone
        let seen: Seen
        var id: String { "place-\(found.place.region)-\(found.place.featureID)" }
        /// The place's name, or its kind for a place without one.
        var name: String { found.place.name ?? found.place.kind.displayName }
    }

    let origin: CLLocationCoordinate2D
    let bearing: Double
    let samples: [Sample]
    let sights: [Sight]
    /// Why elevations the profile or the places need are missing, the reason to act on first; `nil` when none is.
    let missing: MissingReason?
    /// The line's coordinates split where the answer for the ground changes. A stretch starts where the one before
    /// ends, so the drawn line has no gap, except after an unknown stretch, which is not drawn.
    private let stretches: [(coordinates: [CLLocationCoordinate2D], seen: Seen)]

    /// Samples the terrain along the line, finds the places near it and asks which of them the observer sees.
    static func compute(from origin: CLLocationCoordinate2D, bearing: Double, terrain: Terrain,
                        places: Places) async throws -> SightLine {
        let end = destination(from: origin, bearing: bearing, distance: length)
        let profile = try await terrain.profile(from: origin, to: end)
        try Task.checkCancellation()
        let cone = try BearingCone(origin: origin, bearing: bearing, halfAngle: halfAngle, maxDistance: length)
        let found = try await places.places(in: cone, limit: placeLimit)
        let targets = found.map { SightTarget(coordinate: $0.place.coordinate, elevation: $0.place.elevation) }
        let observer = Observer(coordinate: origin, height: .aboveGround(eyeHeight))
        let looks = try await terrain.visibility(of: targets, from: observer)
        try Task.checkCancellation()
        let sights = zip(found, looks).map { place, look in
            switch look {
            case .visible: Sight(found: place, seen: .inSight)
            // `.outOfRange` does not happen: the cone ends at `length`, inside the default `maxDistance`.
            case .hidden, .outOfRange: Sight(found: place, seen: .outOfSight)
            case .unknown: Sight(found: place, seen: .unknown)
            }
        }
        let gaps = profile.points.compactMap { point -> MissingReason? in
            if case .missing(let reason) = point.ground { reason } else { nil }
        }
        let unknowns = looks.compactMap { look -> MissingReason? in
            if case .unknown(_, let reason, _) = look { reason } else { nil }
        }
        return SightLine(origin: origin, bearing: bearing, profile: profile, sights: sights,
                         missing: mostActionable(gaps + unknowns))
    }

    private init(origin: CLLocationCoordinate2D, bearing: Double, profile: ElevationProfile, sights: [Sight],
                 missing: MissingReason?) {
        self.origin = origin
        self.bearing = bearing
        self.sights = sights
        self.missing = missing
        let answers = Self.seen(profile)
        var samples: [Sample] = []
        var stretches: [(coordinates: [CLLocationCoordinate2D], seen: Seen)] = []
        for (index, point) in profile.points.enumerated() {
            let seen = answers[index]
            if let last = stretches.indices.last, stretches[last].seen == seen {
                stretches[last].coordinates.append(point.coordinate)
            } else {
                // The new stretch starts where the last one ends, so the line has no gap, unless the last one is
                // unknown: that one is not drawn, and the line breaks across it.
                let joint = stretches.last.flatMap { $0.seen == .unknown ? nil : $0.coordinates.last }.map { [$0] } ?? []
                stretches.append((joint + [point.coordinate], seen))
            }
            if case .elevation(let metres) = point.ground {
                samples.append(Sample(id: index, distance: point.distance, elevation: metres, seen: seen,
                                      stretch: stretches.count - 1))
            }
        }
        self.samples = samples
        self.stretches = stretches
    }

    /// For each profile point, whether the observer's eye sees the ground there: no nearer ground rises above the line
    /// from the eye to it by more than the margin `MaqsTerrain`'s line of sight uses, so a metre of terrain noise next
    /// to the eye does not hide the view. The profile's apparent elevations already include the Earth's curvature and
    /// refraction. As in `MaqsTerrain`'s line of sight, known ground that hides a point wins over missing ground: a
    /// point with no elevation is unknown, and so is a point beyond missing ground that no known ground hides, because
    /// the missing ground might. When the observer's own ground is missing, the whole line is unknown.
    private static func seen(_ profile: ElevationProfile) -> [Seen] {
        guard case .elevation(let ground)? = profile.points.first?.ground else {
            return profile.points.map { _ in .unknown }
        }
        let eye = ground + eyeHeight
        let margin = VisibilityOptions().margin
        // The steepest slope from the eye that nearer ground, lowered by the margin, reaches.
        var steepest = -Double.infinity
        // Whether some nearer ground is missing.
        var gap = false
        return profile.points.map { point -> Seen in
            guard point.distance > 0 else { return .inSight }
            guard let apparent = point.apparentElevation else {
                gap = true
                return .unknown
            }
            defer { steepest = max(steepest, (apparent - margin - eye) / point.distance) }
            if (apparent - eye) / point.distance < steepest { return .outOfSight }
            return gap ? .unknown : .inSight
        }
    }

    /// The reason to name when several elevations are missing: the one most likely to go away first, by waiting or
    /// with the user's help, so a pause or a dropped connection is not hidden behind ground that has no data.
    private static func mostActionable(_ reasons: [MissingReason]) -> MissingReason? {
        [MissingReason.rateLimited, .networkFailure, .requestCap, .noData].first { reasons.contains($0) }
    }

    /// The point `distance` metres from `start` along the great circle that leaves it at `bearing` degrees.
    static func destination(from start: CLLocationCoordinate2D, bearing: Double,
                            distance: Double) -> CLLocationCoordinate2D {
        let radius = 6_371_008.8
        let angle = distance / radius
        let heading = bearing * .pi / 180
        let latitude = start.latitude * .pi / 180
        let longitude = start.longitude * .pi / 180
        let endLatitude = asin(sin(latitude) * cos(angle) + cos(latitude) * sin(angle) * cos(heading))
        let endLongitude = longitude + atan2(sin(heading) * sin(angle) * cos(latitude),
                                             cos(angle) - sin(latitude) * sin(endLatitude))
        let degrees = endLongitude * 180 / .pi
        return CLLocationCoordinate2D(latitude: endLatitude * 180 / .pi,
                                      longitude: (degrees + 540).truncatingRemainder(dividingBy: 360) - 180)
    }

    // MARK: On the map

    /// The stretches in sight as solid lines, those out of sight as hidden ones. Unknown stretches are left out, so the
    /// line breaks where elevations are missing.
    var mapLines: [MapLine] {
        stretches.enumerated().compactMap { index, stretch in
            guard stretch.seen != .unknown else { return nil }
            return MapLine(id: "sight-\(index)", coordinates: stretch.coordinates,
                           style: stretch.seen == .inSight ? .solid : .hidden)
        }
    }

    /// The observer as a dot, and each place as a marker with its pictogram, muted unless it is in sight. VoiceOver
    /// reads a place's name and its answer in the sheet's words, since muted alone says nothing to it.
    var mapMarkers: [MapMarker] {
        let observer = MapMarker(id: "observer", coordinate: origin, content: .dot, accessibilityLabel: "Observer")
        return [observer] + sights.map { sight in
            let place = sight.found.place
            return MapMarker(id: sight.id, coordinate: place.coordinate, content: Self.content(for: place.kind),
                             label: place.name, isHidden: sight.seen != .inSight,
                             accessibilityLabel: "\(sight.name), \(sight.seen.words)")
        }
    }

    private static func content(for kind: PlaceKind) -> MarkerContent {
        let symbol = switch kind {
        case .peak, .volcano: "mountain.2.fill"
        case .saddle, .pass: "arrow.left.and.right"
        case .alpineHut, .wildernessHut, .shelter: "house.fill"
        case .city, .town, .village, .hamlet, .isolatedDwelling: "building.2.fill"
        case .other: "mappin"
        }
        return symbolContents[symbol] ?? .dot
    }

    /// Each pictogram's marker, made once: the map draws and hashes a picture once per `UIImage` instance, and
    /// `withTintColor` makes a new instance on every call, so fresh images would cost that work on the main actor for
    /// every marker at every bearing. A symbol image draws as it is given, so it is tinted white for the brown disc.
    private static let symbolContents: [String: MarkerContent] = {
        var contents: [String: MarkerContent] = [:]
        for symbol in ["mountain.2.fill", "arrow.left.and.right", "house.fill", "building.2.fill", "mappin"] {
            if let image = UIImage(systemName: symbol)?.withTintColor(.white, renderingMode: .alwaysOriginal) {
                contents[symbol] = .symbol(image, fill: .brown)
            }
        }
        return contents
    }()
}
