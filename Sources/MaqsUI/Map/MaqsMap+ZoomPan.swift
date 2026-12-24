#if canImport(MapLibre)
import CoreGraphics
import os

extension MaqsMap {
    /// Zooms by `levels`, in when positive, out when negative, and stops at the closest and the farthest the map goes. One
    /// level doubles or halves the scale. The centre stays, and so does ``followMode``.
    ///
    /// For buttons, hardware keys and screens without touch. Calls of this and ``pan(by:)`` that come while an earlier one
    /// still moves the map add up, so three quick taps on a button zoom three levels; they add to a running
    /// ``show(_:zoom:)`` and to a flight to the followed location in the same way. Such a flight ends at zoom 14 when it
    /// starts below zoom 10.5, and at the zoom it starts with otherwise.
    ///
    /// They do not add up with ``show(_:)``, nor with ``setPitch(_:)`` and ``resetNorth()`` on a map that does not follow:
    /// while the map glides, the later call stops the earlier one where the camera is then, so a tilt and a zoom made in
    /// one turn leave the map without the tilt. Make the next call once ``camera`` changes.
    ///
    /// The map jumps instead of gliding while the user has Reduce Motion on, and while the camera follows the location, as
    /// ``resetNorth()`` turns. It works on a map that is not interactive (``isInteractive``). A value that is not finite
    /// does nothing, and nothing happens before a view with a size shows the map.
    public func zoom(by levels: Double) {
        guard levels.isFinite else {
            logger.debug("map zoom ignored: not a finite number")
            return
        }
        guard let coordinator, coordinator.canFitBounds else { return }
        coordinator.zoom(by: levels)
    }

    /// Moves the map by `offset` points of screen and stops following: a positive width shows what lies to the right, a
    /// positive height what lies below, whichever way the map is turned. On a tilted map it covers the ground it would
    /// cover on a flat one, so opposite pans cancel out.
    ///
    /// It adds up with other quick calls, respects Reduce Motion and works on a map that is not interactive, as
    /// ``zoom(by:)`` does. An offset of zero, or one that is not finite, does nothing, and nothing happens before a view
    /// with a size shows the map.
    public func pan(by offset: CGSize) {
        guard offset.width.isFinite, offset.height.isFinite else {
            logger.debug("map pan ignored: not finite numbers")
            return
        }
        guard offset != .zero, let coordinator, coordinator.canFitBounds else { return }
        coordinator.pan(by: offset)
    }
}
#endif
