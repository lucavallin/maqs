#if canImport(MapLibre)
import MapLibre

/// Stands between MapLibre and the map's own delegate, which it hands everything on to. A subclass keeps for itself what it
/// implements. MapLibre holds its delegate weakly, so a test holds on to this.
class MapDelegateProxy: NSObject, MLNMapViewDelegate {
    // Set once and only handed to the Objective-C runtime, which is why `unsafe` holds.
    nonisolated(unsafe) fileprivate let delegate: any MLNMapViewDelegate

    init(_ delegate: any MLNMapViewDelegate) {
        self.delegate = delegate
    }

    override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || delegate.responds(to: selector)
    }

    override func forwardingTarget(for selector: Selector!) -> Any? { delegate }
}

/// Has a test look at the map at the start and the end of every frame, the end before the map's own delegate hears whether
/// it is done or idle.
final class FrameWatcher: MapDelegateProxy {
    var onFrame: () -> Void = {}

    @objc(mapViewWillStartRenderingFrame:) func mapViewWillStartRenderingFrame(_ mapView: MLNMapView) { onFrame() }

    @objc(mapViewDidFinishRenderingFrame:fullyRendered:)
    func mapViewDidFinishRenderingFrame(_ mapView: MLNMapView, fullyRendered: Bool) {
        onFrame()
        delegate.mapViewDidFinishRenderingFrame?(mapView, fullyRendered: fullyRendered)
    }
}

/// Has a test change the map right after a style has loaded, in the same turn, so before any frame of the new style.
final class StyleWatcher: MapDelegateProxy {
    var onLoad: () -> Void = {}

    @objc(mapView:didFinishLoadingStyle:) func mapView(_ mapView: MLNMapView, didFinishLoading style: MLNStyle) {
        delegate.mapView?(mapView, didFinishLoading: style)
        onLoad()
    }
}

/// Has a test look at the map at the end of every frame that leaves it idle, once the map's own delegate has heard of it.
/// MapLibre sends an idle from inside the frame, so no tile has changed since that frame was drawn.
final class IdleWatcher: MapDelegateProxy {
    var onIdle: () -> Void = {}

    @objc(mapViewDidBecomeIdle:) func mapViewDidBecomeIdle(_ mapView: MLNMapView) {
        delegate.mapViewDidBecomeIdle?(mapView)
        onIdle()
    }
}

/// Makes a map look as if it never became idle to its own delegate, as one can that something keeps drawing.
final class IdleKeeper: MapDelegateProxy {
    private(set) var idles = 0

    @objc(mapViewDidBecomeIdle:) func mapViewDidBecomeIdle(_ mapView: MLNMapView) { idles += 1 }
}
#endif
