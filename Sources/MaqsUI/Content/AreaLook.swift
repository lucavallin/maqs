/// The colours of an area as the style writes them, for the light or the dark scheme.
///
/// They travel twice: in the area's data, which the outlines come with, and as MapLibre's state of the feature when only
/// they change (``AreaPaint``).
struct AreaLook: Equatable {
    /// The fill, with the area's opacity in it.
    var fill: String
    /// The edge; nil for an area without one.
    var edge: String?

    /// The look by the names the data and the state have for it.
    var properties: [String: String] {
        var properties = [AreaPaint.fillKey: fill]
        properties[AreaPaint.edgeKey] = edge
        return properties
    }
}
