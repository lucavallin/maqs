/// How the map draws the app's lines and tracks, beyond their own colour and width: how far the casing, its edge and
/// the glow reach past the line, how strong they are, and what a hidden line looks like.
///
/// Every line and track of a map has the same look, on the map (``MapConfiguration/lineLook``), in a still picture and
/// in a legend (``MaqsMap/strokes(of:active:dark:)``). A margin is what a line's width grows by, both sides together, and
/// what lies under a line without a ``MapLine/width`` of its own counts 4 points for it.
///
/// Every number has a range and is kept within it. One that is not finite counts as its default.
public struct MapLineLook: Sendable, Equatable {
    /// How much wider than the line its casing is, both sides together, in points, 0…20.
    public var casingMargin: Double { didSet { casingMargin = Self.casingMargins.kept(casingMargin) } }
    /// How much wider than the line the edge under its casing is, both sides together, in points, 0…20. The light style
    /// draws it, in the colour of the labels, and it shows as far as it is wider than the casing.
    public var edgeMargin: Double { didSet { edgeMargin = Self.edgeMargins.kept(edgeMargin) } }
    /// How opaque the casing's edge is, 0…1.
    public var edgeOpacity: Double { didSet { edgeOpacity = Self.edgeOpacities.kept(edgeOpacity) } }
    /// How much wider than the line its glow is, both sides together, in points, 0…40. The dark style draws it, under a
    /// line or track that glows.
    public var glowMargin: Double { didSet { glowMargin = Self.glowMargins.kept(glowMargin) } }
    /// How opaque the glow is, 0…1.
    public var glowOpacity: Double { didSet { glowOpacity = Self.glowOpacities.kept(glowOpacity) } }
    /// How far the glow's edge is blurred, in points, 0…20.
    public var glowBlur: Double { didSet { glowBlur = Self.glowBlurs.kept(glowBlur) } }
    /// The width of a hidden line (``MapLine/Style/hidden``) in points, 1…20. Its dashes grow with it.
    public var hiddenWidth: Double { didSet { hiddenWidth = Self.hiddenWidths.kept(hiddenWidth) } }
    /// How opaque a hidden line is, 0…1.
    public var hiddenOpacity: Double { didSet { hiddenOpacity = Self.hiddenOpacities.kept(hiddenOpacity) } }
    /// Whether the names on the map are drawn over the app's lines and tracks: every label of the base map and of the
    /// trails and places overlays, their icons too. The lines still lie above the roads, the areas and the overlays'
    /// trails, below the markers and the user's location, and a tap still finds them.
    ///
    /// They go right below the style's first label, so in a style of the app's own that draws a road above one, that road
    /// covers them too.
    public var liesUnderLabels: Bool

    /// Creates a look; every value has a default, and together the defaults are the map's own look.
    ///
    /// - Parameters:
    ///   - casingMargin: How much wider than the line its casing is, in points, kept within 0…20.
    ///   - edgeMargin: How much wider than the line the edge under the casing is, in points, kept within 0…20.
    ///   - edgeOpacity: How opaque that edge is, kept within 0…1.
    ///   - glowMargin: How much wider than the line its glow is, in points, kept within 0…40.
    ///   - glowOpacity: How opaque the glow is, kept within 0…1.
    ///   - glowBlur: How far the glow's edge is blurred, in points, kept within 0…20.
    ///   - hiddenWidth: The width of a hidden line in points, kept within 1…20.
    ///   - hiddenOpacity: How opaque a hidden line is, kept within 0…1.
    ///   - liesUnderLabels: Whether the names on the map are drawn over the lines and tracks.
    public init(
        casingMargin: Double = 4, edgeMargin: Double = 5, edgeOpacity: Double = 0.25, glowMargin: Double = 8,
        glowOpacity: Double = 0.6, glowBlur: Double = 6, hiddenWidth: Double = 3, hiddenOpacity: Double = 0.5,
        liesUnderLabels: Bool = false
    ) {
        self.casingMargin = Self.casingMargins.kept(casingMargin)
        self.edgeMargin = Self.edgeMargins.kept(edgeMargin)
        self.edgeOpacity = Self.edgeOpacities.kept(edgeOpacity)
        self.glowMargin = Self.glowMargins.kept(glowMargin)
        self.glowOpacity = Self.glowOpacities.kept(glowOpacity)
        self.glowBlur = Self.glowBlurs.kept(glowBlur)
        self.hiddenWidth = Self.hiddenWidths.kept(hiddenWidth)
        self.hiddenOpacity = Self.hiddenOpacities.kept(hiddenOpacity)
        self.liesUnderLabels = liesUnderLabels
    }

    /// What one value can be, and what it is when the app gives none that is finite.
    private struct Limits {
        let range: ClosedRange<Double>
        let standard: Double

        func kept(_ value: Double) -> Double {
            value.isFinite ? min(max(value, range.lowerBound), range.upperBound) : standard
        }
    }

    private static let casingMargins = Limits(range: 0...20, standard: 4)
    private static let edgeMargins = Limits(range: 0...20, standard: 5)
    private static let edgeOpacities = Limits(range: 0...1, standard: 0.25)
    private static let glowMargins = Limits(range: 0...40, standard: 8)
    private static let glowOpacities = Limits(range: 0...1, standard: 0.6)
    private static let glowBlurs = Limits(range: 0...20, standard: 6)
    private static let hiddenWidths = Limits(range: 1...20, standard: 3)
    private static let hiddenOpacities = Limits(range: 0...1, standard: 0.5)
}
