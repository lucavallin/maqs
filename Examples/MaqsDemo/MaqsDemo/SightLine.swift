import CoreLocation
import Foundation
import MaqsData
import MaqsTerrain

/// A great-circle line from an observer along a bearing: which stretches of ground the observer sees, and the places
/// near the line with whether each can be seen. The maths here is the app's; the package gives the profile, the places
/// and the line-of-sight answers. This file holds no UI import, so the maths compiles without UIKit, SwiftUI or
/// MaqsUI; what the map draws is in `SightLine+Map.swift`.
nonisolated struct SightLine {
    /// How far the line reaches, in metres.
    static let length = 30_000.0
    /// How far either side of the line a place may lie, in degrees.
    static let halfAngle = 3.0
    /// The most places shown, the most notable first.
    private static let placeLimit = 15
    /// The observer's eye above the ground, in metres.
    private static let eyeHeight = 1.7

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
    let samples: [Sample]
    let sights: [Sight]
    /// Why elevations the profile or the places need are missing, the reason to act on first; `nil` when none is.
    let missing: MissingReason?
    /// The line's coordinates split where the answer for the ground changes. A stretch starts where the one before
    /// ends, so the drawn line has no gap, except after an unknown stretch, which is not drawn.
    let stretches: [(coordinates: [CLLocationCoordinate2D], seen: Seen)]

    /// Samples the terrain along the line, finds the places near it and asks which of them the observer sees.
    /// `@concurrent` keeps the loops over the profile off the caller's actor, the main one: under approachable
    /// concurrency, which the demo uses, a plain nonisolated async function runs on its caller's actor.
    @concurrent static func compute(from origin: CLLocationCoordinate2D, bearing: Double, terrain: Terrain,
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
        return SightLine(origin: origin, profile: profile, sights: sights, missing: mostActionable(gaps + unknowns))
    }

    private init(origin: CLLocationCoordinate2D, profile: ElevationProfile, sights: [Sight], missing: MissingReason?) {
        self.origin = origin
        self.sights = sights
        self.missing = missing
        let observerGround: Double? = if case .elevation(let metres)? = profile.points.first?.ground { metres } else { nil }
        let answers = Self.seen(observerGround: observerGround,
                                points: profile.points.map { ($0.distance, $0.apparentElevation) },
                                margin: VisibilityOptions().margin)
        let split = Self.stretches(profile.points.map(\.coordinate), seen: answers)
        var samples: [Sample] = []
        for (index, point) in profile.points.enumerated() {
            if case .elevation(let metres) = point.ground {
                samples.append(Sample(id: index, distance: point.distance, elevation: metres, seen: answers[index],
                                      stretch: split.stretchOf[index]))
            }
        }
        self.samples = samples
        self.stretches = split.stretches
    }

    /// For each profile point, whether the observer's eye sees the ground there: no nearer ground rises above the line
    /// from the eye to it by more than `margin`, the one `MaqsTerrain`'s line of sight uses, so a metre of terrain
    /// noise next to the eye does not hide the view. `points` are the profile's distances and apparent elevations,
    /// which already include the Earth's curvature and refraction. As in `MaqsTerrain`'s line of sight, known ground
    /// that hides a point wins over missing ground: a point with no elevation is unknown, and so is a point beyond
    /// missing ground that no known ground hides, because the missing ground might. When the observer's own ground is
    /// missing, the whole line is unknown.
    static func seen(observerGround: Double?, points: [(distance: Double, apparent: Double?)],
                     margin: Double) -> [Seen] {
        guard let ground = observerGround else { return points.map { _ in .unknown } }
        let eye = ground + eyeHeight
        // The steepest slope from the eye that nearer ground, lowered by the margin, reaches.
        var steepest = -Double.infinity
        // Whether some nearer ground is missing.
        var gap = false
        return points.map { point -> Seen in
            guard point.distance > 0 else { return .inSight }
            guard let apparent = point.apparent else {
                gap = true
                return .unknown
            }
            defer { steepest = max(steepest, (apparent - margin - eye) / point.distance) }
            if (apparent - eye) / point.distance < steepest { return .outOfSight }
            return gap ? .unknown : .inSight
        }
    }

    /// Splits the line where the answer changes, and gives each point the index of its stretch. A new stretch starts
    /// where the last one ends, so the drawn line has no gap, unless the last one is unknown: that one is not drawn,
    /// and the line breaks across it.
    static func stretches(_ coordinates: [CLLocationCoordinate2D], seen: [Seen])
        -> (stretches: [(coordinates: [CLLocationCoordinate2D], seen: Seen)], stretchOf: [Int]) {
        var stretches: [(coordinates: [CLLocationCoordinate2D], seen: Seen)] = []
        var stretchOf: [Int] = []
        for (coordinate, seen) in zip(coordinates, seen) {
            if let last = stretches.indices.last, stretches[last].seen == seen {
                stretches[last].coordinates.append(coordinate)
            } else {
                let joint = stretches.last.flatMap { $0.seen == .unknown ? nil : $0.coordinates.last }.map { [$0] } ?? []
                stretches.append((joint + [coordinate], seen))
            }
            stretchOf.append(stretches.count - 1)
        }
        return (stretches, stretchOf)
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
        // Rounding can push the sine just past ±1 near a pole, where `asin` gives NaN.
        let sine = sin(latitude) * cos(angle) + cos(latitude) * sin(angle) * cos(heading)
        let endLatitude = asin(min(max(sine, -1), 1))
        let endLongitude = longitude + atan2(sin(heading) * sin(angle) * cos(latitude),
                                             cos(angle) - sin(latitude) * sin(endLatitude))
        let degrees = endLongitude * 180 / .pi
        return CLLocationCoordinate2D(latitude: endLatitude * 180 / .pi,
                                      longitude: (degrees + 540).truncatingRemainder(dividingBy: 360) - 180)
    }
}
