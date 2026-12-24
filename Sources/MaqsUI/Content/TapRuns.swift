/// What the features of a `maqs-` layer are, told by the layer's source: the app's markers or lines, one of its
/// tracks (`maqs-track-<number>-<chunk>`), or one region's trails or places overlay (`maqs-trails-<region>`,
/// `maqs-places-<region>`).
enum TapTarget: Equatable {
    case marker
    case line
    case track(number: Int)
    case trail(region: String)
    case place(region: String)

    static let trackPrefix = "maqs-track-"
    static let trailsPrefix = "maqs-trails-"
    static let placesPrefix = "maqs-places-"

    init?(source: String) {
        if source == "maqs-markers" {
            self = .marker
        } else if source == "maqs-lines" {
            self = .line
        } else if source.hasPrefix(Self.trackPrefix) {
            guard let number = source.dropFirst(Self.trackPrefix.count).split(separator: "-").first.flatMap({ Int($0) })
            else { return nil }
            self = .track(number: number)
        } else if source.hasPrefix(Self.trailsPrefix) {
            self = .trail(region: String(source.dropFirst(Self.trailsPrefix.count)))
        } else if source.hasPrefix(Self.placesPrefix) {
            self = .place(region: String(source.dropFirst(Self.placesPrefix.count)))
        } else {
            return nil
        }
    }
}

/// Layers next to each other in the style, from the top down, whose features are one ``TapTarget``.
struct TapRun: Equatable {
    var target: TapTarget
    var layers: Set<String>
}

/// The layers a tap asks MapLibre about. MapLibre returns features topmost first but not which layer drew them, so it
/// is asked once per run of layers with one source, and each hit knows its region.
enum TapRuns {
    /// The runs of `layers`, given from the top of the style down: only `maqs-` layers whose source is a ``TapTarget``
    /// count, and a layer that does not leaves the run around it whole.
    static func group(_ layers: [(layer: String, source: String)]) -> [TapRun] {
        var runs: [TapRun] = []
        for (layer, source) in layers {
            guard layer.hasPrefix(StyleAssembler.reservedPrefix),
                  let target = TapTarget(source: source) else { continue }
            if runs.last?.target == target {
                runs[runs.count - 1].layers.insert(layer)
            } else {
                runs.append(TapRun(target: target, layers: [layer]))
            }
        }
        return runs
    }
}
