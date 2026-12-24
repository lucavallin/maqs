/// One thing a tap on the map touched.
public enum MapHit: Hashable, Sendable {
    /// A marker the app added, by its id.
    case marker(String)
    /// A line or a track the app added, by its id.
    case line(String)
    /// An area the app added, by its id: the one on top at the very point touched.
    case area(MapArea.ID)
    /// A trail of an installed region's overlay.
    case trail(OverlayFeature)
    /// A place of an installed region's overlay.
    case place(OverlayFeature)
}
