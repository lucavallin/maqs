/// The gestures with which a user moves the map. Taps and long presses are not among them.
///
/// A later version can add one, which ``all`` then holds too: name the ones you want, or take some away from ``all``.
public struct MapGestures: OptionSet, Sendable {
    public let rawValue: Int

    /// Creates a set from its raw value; the names below are the way to write one.
    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    /// Dragging the map with one finger.
    ///
    /// Without it the other gestures don't drag the map either: a pinch zooms, and two fingers rotate, about the middle
    /// of the map instead of the fingers. Only a double tap and a tap with two fingers still zoom about where they land.
    /// A touch no longer stops a camera move the app started, nor the map's first move to the location it follows.
    public static let pan = MapGestures(rawValue: 1 << 0)
    /// Pinching, double tapping, tapping with two fingers, and holding the second of two taps to drag up or down. With
    /// VoiceOver also the swipes up and down on the user's location.
    ///
    /// Without it each tap of a double tap is a tap of its own, and a hold right after a tap is a long press.
    public static let zoom = MapGestures(rawValue: 1 << 1)
    /// Turning the map with two fingers.
    ///
    /// Without it the map no longer snaps to north when another gesture ends with it almost there. It still turns to
    /// north once it is zoomed out so far that it shows the whole world.
    public static let rotate = MapGestures(rawValue: 1 << 2)
    /// Dragging two fingers up or down to tilt the map.
    public static let tilt = MapGestures(rawValue: 1 << 3)

    /// Every gesture.
    public static let all: MapGestures = [.pan, .zoom, .rotate, .tilt]
}
