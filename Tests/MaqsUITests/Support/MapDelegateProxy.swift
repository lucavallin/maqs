#if canImport(MapLibre)
import MapLibre

/// Stands between MapLibre and the map's own delegate, which it hands everything on to. A subclass keeps for itself what it
/// implements. MapLibre holds its delegate weakly, so a test holds on to this.
class MapDelegateProxy: NSObject, MLNMapViewDelegate {
    // Set once and only handed to the Objective-C runtime, which is why `unsafe` holds.
    nonisolated(unsafe) private let delegate: any MLNMapViewDelegate

    init(_ delegate: any MLNMapViewDelegate) {
        self.delegate = delegate
    }

    override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || delegate.responds(to: selector)
    }

    override func forwardingTarget(for selector: Selector!) -> Any? { delegate }
}

/// Makes a map look as if it never became idle to its own delegate, as one can that something keeps drawing.
final class IdleKeeper: MapDelegateProxy {
    private(set) var idles = 0

    @objc(mapViewDidBecomeIdle:) func mapViewDidBecomeIdle(_ mapView: MLNMapView) { idles += 1 }
}
#endif
