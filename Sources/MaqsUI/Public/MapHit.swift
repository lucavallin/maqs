/// One thing a tap on the map touched.
///
/// A later version can add a case, also a minor one: give a `switch` over it a `default`.
public enum MapHit: Hashable, Sendable {
    /// A marker the app added, by its id.
    case marker(String)
    /// A line the app added, by its id.
    case line(MapLine.ID)
    /// A track the app added, by its id.
    case track(MapTrack.ID)
    /// An area the app added, by its id: the one on top at the very point touched.
    case area(MapArea.ID)
    /// A trail of an installed region's overlay.
    case trail(OverlayFeature)
    /// A place of an installed region's overlay.
    case place(OverlayFeature)
}
