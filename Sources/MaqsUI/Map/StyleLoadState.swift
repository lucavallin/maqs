/// Which style JSON the map view hands MapLibre, and what a load or a failure changes. MapLibre keeps drawing the
/// previous style after one it cannot parse, but drops its `MLNStyle` object, so the last style that loaded is loaded
/// again; the rejected JSON is not handed over again until another style has been.
struct StyleLoadState {
    /// The style last handed to MapLibre, or handed back after a failure.
    private(set) var applied: String?
    /// The style that last loaded.
    private(set) var loaded: String?
    /// Whether the loaded style is the dark one. The images of the content follow the scheme of the style that loaded.
    private(set) var loadedDark = false
    private var appliedDark = false
    /// Whether the scheme the map was last asked for is the dark one, also while there is no style for it yet.
    private var askedDark = false
    /// A style MapLibre failed to load.
    private var failed: String?

    /// Whether an image over the map is the dark variant: as the loaded style, and until one has loaded as the scheme the
    /// map is asked for, so that it does not start in the other one.
    var isDark: Bool { loaded == nil ? askedDark : loadedDark }

    /// The JSON to hand MapLibre for `style`, the dark one when `dark` says so; `nil` when there is no style yet, when it
    /// is the one already handed over, or when MapLibre has rejected it.
    mutating func apply(_ style: String?, dark: Bool) -> String? {
        askedDark = dark
        guard let style, style != applied, style != failed else { return nil }
        applied = style
        appliedDark = dark
        failed = nil
        return style
    }

    /// Records that the applied style loaded, whoever started the load, and returns whether it is the dark one; `nil`
    /// when no style has been applied yet.
    mutating func didLoad() -> Bool? {
        guard let applied else { return nil }
        loaded = applied
        loadedDark = appliedDark
        return loadedDark
    }

    /// Records that MapLibre failed to load the applied style and returns the JSON to load again, the last one that
    /// loaded; `nil` when none has loaded yet or the one that failed is that one.
    mutating func didFail() -> String? {
        guard let loaded, applied != loaded else { return nil }
        failed = applied
        applied = loaded
        appliedDark = loadedDark
        return loaded
    }
}
