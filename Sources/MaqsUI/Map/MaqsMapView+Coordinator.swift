#if canImport(MapLibre)
import CoreLocation
internal import MapLibre
import MaqsCore
import SwiftUI
import UIKit
import os

extension MaqsMapView {
    /// Owns the `MLNMapView`, hands it the styles `MaqsMap` assembles and reports back what MapLibre does. Every
    /// MapLibre call happens here, on the main actor.
    @MainActor @Observable final class Coordinator: NSObject, @preconcurrency MLNMapViewDelegate,
        UIGestureRecognizerDelegate {
        /// The style the view starts with. A real style comes once the delegate is set, because MapLibre loads a style
        /// synchronously inside its initialiser and inside the `styleJSON` setter, and a delegate set later never hears
        /// of the first load. A view created without a style would fetch MapLibre's demo style from its own host.
        private static let emptyStyle = #"{"version":8,"sources":{},"layers":[]}"#
        /// The user's location, `#1C6CF7` light and `#61D0FF` dark; the puck takes the view's tint.
        private static let locationColor = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0x61 / 255, green: 0xD0 / 255, blue: 0xFF / 255, alpha: 1)
                : UIColor(red: 0x1C / 255, green: 0x6C / 255, blue: 0xF7 / 255, alpha: 1)
        }

        /// The side of the square around a tap that counts as touched, in points.
        static let tapSide: CGFloat = 44

        let mapView: OrnamentlessMapView
        /// The map's own single tap. It waits for MapLibre's double tap and tap-and-drag zoom to fail, as MapLibre's own
        /// single tap does, so neither gesture is reported as a tap.
        let tapRecognizer: UITapGestureRecognizer
        /// The map's own long press, which ``MaqsMap/onLongPress`` hears.
        let longPressRecognizer: UILongPressGestureRecognizer
        @ObservationIgnored weak var map: MaqsMap?
        /// What MapLibre was handed and what loaded. SwiftUI applies the style on every update, so observation ignores
        /// it and sees ``loadedStyle`` instead.
        @ObservationIgnored private var styleLoad = StyleLoadState()
        /// The style that last loaded, for whoever waits on the map.
        private(set) var loadedStyle: String?
        /// The marker images in the loaded style: those of the markers last set, which a marker update keeps to. A style
        /// load drops every image added at run time.
        @ObservationIgnored private var markerImages: Set<String> = []
        /// The markers and selection last set on `maqs-markers`, so an update that changes neither sets nothing; `nil`
        /// after a style load, which drops the data.
        @ObservationIgnored private var shownMarkers: (keys: [MarkerKey], selectedID: String?)?
        /// The map's areas in the loaded style; `nil` before one loads.
        @ObservationIgnored var areaLayer: AreaLayer?
        /// The map's tracks in the loaded style; `nil` before one loads.
        @ObservationIgnored var trackLayers: TrackLayers?
        /// How often an assembled style loaded, and how often the map became idle since the last load, for whoever
        /// waits on the map.
        private(set) var styleLoads = 0
        private(set) var idlesSinceStyleLoad = 0
        /// What MapLibre last said when it finished rendering the map. It says `true` even when no tile could be parsed.
        private(set) var renderedFully = false
        /// The location manager of ``UserLocationMode/provided``, installed only in that mode.
        let providedLocationManager = ProvidedLocationManager()
        /// MapLibre's own location manager, kept while the provided one is installed so ``UserLocationMode/system``
        /// gets it back.
        @ObservationIgnored private var systemLocationManager: (any MLNLocationManager)?
        /// Where the running camera move ends, when that is known, so a zoom or a pan adds to it; `nil` once the camera
        /// settles.
        @ObservationIgnored private(set) var cameraStep: CameraTarget?
        /// Where the camera call being made now goes; ``cameraStep`` once its move starts.
        @ObservationIgnored var nextStep: CameraTarget?
        /// The mode MapLibre has flown to the location in. It flies once in a mode, and glides to the fixes after that.
        @ObservationIgnored var flownMode = MLNUserTrackingMode.none {
            didSet { map?.hasFlownToLocation = flownMode != .none }
        }
        /// Whether the view has been laid out with a size. Until then MapLibre counts 64 points a side, so the camera
        /// is neither set nor reported, and no location is handed over; ``didLayOut()`` does all three.
        @ObservationIgnored private var isLaidOut = false
        /// SwiftUI's layout direction, which says which side the leading and trailing insets are on.
        @ObservationIgnored private var layoutDirection = LayoutDirection.leftToRight

        init(map: MaqsMap) {
            mapView = OrnamentlessMapView(frame: .zero, styleJSON: Self.emptyStyle)
            tapRecognizer = UITapGestureRecognizer()
            longPressRecognizer = UILongPressGestureRecognizer()
            self.map = map
            super.init()
            mapView.delegate = self
            tapRecognizer.delegate = self
            tapRecognizer.addTarget(self, action: #selector(handleTap(_:)))
            for recognizer in mapView.gestureRecognizers ?? [] {
                if let doubleTap = recognizer as? UITapGestureRecognizer, doubleTap.numberOfTapsRequired == 2 {
                    tapRecognizer.require(toFail: doubleTap)
                }
                if let quickZoom = recognizer as? UILongPressGestureRecognizer, quickZoom.numberOfTapsRequired == 1 {
                    tapRecognizer.require(toFail: quickZoom)
                    longPressRecognizer.require(toFail: quickZoom)
                }
            }
            mapView.addGestureRecognizer(tapRecognizer)
            longPressRecognizer.minimumPressDuration = 0.5
            longPressRecognizer.addTarget(self, action: #selector(handleLongPress(_:)))
            mapView.addGestureRecognizer(longPressRecognizer)
            mapView.onLayout = { [weak self] in self?.didLayOut() }
            mapView.markerElements = { [weak self] in self?.markerAccessibilityElements() ?? [] }
            mapView.showsCompassView = false
            mapView.showsLogoView = false
            mapView.showsAttributionButton = false
            mapView.showsScale = false
            // Hidden from accessibility as well, and left out of the view's accessibility children
            // (OrnamentlessMapView): VoiceOver must not open MapLibre's own credits. The location stays.
            for ornament in [mapView.compassView, mapView.attributionButton, mapView.logoView] as [UIView] {
                ornament.isAccessibilityElement = false
                ornament.accessibilityElementsHidden = true
            }
            // The app asks for location permission; MapLibre asking itself raises an exception without the usage text.
            mapView.shouldRequestAuthorizationToUseLocationServices = false
            // The insets are the app's. Left unset, MapLibre puts the safe area over them on every layout whenever a
            // view controller holds the view directly, reading that controller's deprecated scroll-view setting.
            mapView.automaticallyAdjustsContentInset = false
            mapView.tintColor = Self.locationColor
            map.attach(self)
            showInteraction()
            showContentInsets()
            showUserLocation()
            follow(map.followMode)
        }

        /// Loads `style`, the dark one when `dark` says so, unless it is already loaded or MapLibre has rejected it.
        func apply(_ style: String?, dark: Bool) {
            guard let json = styleLoad.apply(style, dark: dark) else { return }
            mapView.styleJSON = json
        }

        func detach() {
            map?.detach(self)
        }

        /// Lets touches reach the map or pass it by. The markers' elements depend on it, so VoiceOver's list is made again
        /// and VoiceOver is told to read it.
        func showInteraction() {
            guard let map, mapView.takesTouches != map.isInteractive else { return }
            mapView.takesTouches = map.isInteractive
            mapView.invalidateMarkerElements()
            if mapView.window != nil { UIAccessibility.post(notification: .layoutChanged, argument: nil) }
        }

        // MARK: Camera and location

        /// At the first layout with a size the view takes up where the map's last one stopped, because SwiftUI makes a
        /// new view whenever a map comes back on screen. A camera the app asked for meanwhile goes on top, so that a
        /// `show` without a zoom keeps the old one. All of it comes before the first report of the camera, which would
        /// otherwise be of the whole world, where every view of MapLibre's starts.
        ///
        /// A camera asked for while a laid-out view had lost its size is applied when it gets one again.
        private func didLayOut() {
            guard let map, !mapView.bounds.isEmpty else { return }
            let isFirst = !isLaidOut
            isLaidOut = true
            if isFirst, let last = map.lastCamera {
                let altitude = MLNAltitudeForZoomLevel(last.zoom, last.pitch, last.center.latitude, mapView.frame.size)
                // `setCamera` keeps following; `setCenter` would stop it.
                mapView.setCamera(MLNMapCamera(lookingAtCenter: last.center, altitude: altitude, pitch: last.pitch,
                                               heading: last.heading), animated: false)
            }
            switch map.takePendingCamera() {
            case .bounds(let bounds)?:
                show(bounds, animated: false)
            case .center(let coordinate, let zoom)?:
                mapView.setCenter(coordinate, zoomLevel: zoom ?? mapView.zoomLevel, animated: false)
            case nil:
                break
            }
            guard isFirst else { return }
            reportCamera()
            if let location = map.providedLocation { provide(location) }
        }

        /// Tells the map where it looks now. A view without a size looks nowhere, and would overwrite the last camera.
        private func reportCamera() {
            guard canFitBounds else { return }
            let bounds = mapView.visibleCoordinateBounds
            map?.cameraDidSettle(MapCamera(
                center: mapView.centerCoordinate, zoom: mapView.zoomLevel, heading: mapView.direction,
                pitch: mapView.camera.pitch,
                visibleBounds: BoundingBox(minLon: bounds.sw.longitude, minLat: bounds.sw.latitude,
                                           maxLon: bounds.ne.longitude, maxLat: bounds.ne.latitude)))
        }

        func setLayoutDirection(_ direction: LayoutDirection) {
            guard direction != layoutDirection else { return }
            layoutDirection = direction
            showContentInsets()
        }

        /// Sets the map's content insets, leading and trailing as SwiftUI's layout direction reads them. A negative
        /// inset or one that is not finite counts as none. Under Reduce Motion the map jumps, also when it follows the
        /// location: here MapLibre does as `animated` says.
        func showContentInsets() {
            guard let insets = map?.contentInsets else { return }
            let rightToLeft = layoutDirection == .rightToLeft
            func usable(_ value: CGFloat) -> CGFloat { value.isFinite ? max(value, 0) : 0 }
            let edges = UIEdgeInsets(
                top: usable(insets.top), left: usable(rightToLeft ? insets.trailing : insets.leading),
                bottom: usable(insets.bottom), right: usable(rightToLeft ? insets.leading : insets.trailing))
            mapView.setContentInset(edges, animated: mapView.window != nil && glides, completionHandler: nil)
        }

        /// Shows or hides the user's location, with the manager the map's mode needs.
        func showUserLocation() {
            guard let map else { return }
            switch map.userLocation {
            case .hidden:
                mapView.showsUserLocation = false
            case .system where mapView.locationManager === providedLocationManager:
                install(systemLocationManager)
            case .provided where mapView.locationManager !== providedLocationManager:
                systemLocationManager = mapView.locationManager
                install(providedLocationManager)
            case .system, .provided:
                mapView.showsUserLocation = true
            }
        }

        /// Puts `manager` in, or MapLibre's default for `nil`, and shows the location. MapLibre starts a manager only
        /// when the location turns on, so the location goes off for the swap, which stops following; it resumes after.
        private func install(_ manager: (any MLNLocationManager)?) {
            let mode = map?.followMode ?? .none
            mapView.showsUserLocation = false
            mapView.locationManager = manager
            mapView.showsUserLocation = true
            follow(mode)
        }

        /// MapLibre reports the mode back through the delegate, which updates the map's ``MaqsMap/followMode``.
        ///
        /// A new view of a map whose last one had flown to the location does not fly again, which `animated: false`
        /// means here: a flight would zoom a map below 10.5 in to 14.
        func follow(_ mode: FollowMode) {
            let goesOn = !isLaidOut && map?.hasFlownToLocation == true
            mapView.setUserTrackingMode(MLNUserTrackingMode(mode), animated: !goesOn, completionHandler: nil)
        }

        /// Whether the app's camera calls glide: not while the user has Reduce Motion on, which MapLibre does not look at.
        var glides: Bool {
            map?.seams.reducesMotion() != true
        }

        func resetNorth() {
            guard mapView.userTrackingMode == .none else {
                let start = stepStart
                // The heading and the course would turn the map back.
                follow(.position)
                setCameraWhileFollowing(start, heading: 0)
                return
            }
            // `setDirection` without an animation does nothing below zoom 3.
            let camera = mapView.camera
            camera.heading = 0
            mapView.setCamera(camera, animated: glides)
        }

        /// Tilts the camera at the same distance from the centre, so the zoom stays.
        func setPitch(_ degrees: Double) {
            guard mapView.userTrackingMode == .none else {
                setCameraWhileFollowing(stepStart, pitch: degrees)
                return
            }
            let camera = mapView.camera
            mapView.setCamera(MLNMapCamera(lookingAtCenter: camera.centerCoordinate, acrossDistance: camera.viewingDistance,
                                           pitch: degrees, heading: camera.heading), animated: glides)
        }

        /// Whether the view has a size to fit a box to. MapLibre fits one to the size at the call, and below 64 points it
        /// counts 64, so a box fitted before the first layout comes out far too small.
        var canFitBounds: Bool {
            isLaidOut && !mapView.bounds.isEmpty
        }

        /// MapLibre adds the content inset to the edge padding, so the box fits inside the app's insets.
        func show(_ bounds: BoundingBox, animated: Bool) {
            let box = MLNCoordinateBounds(sw: CLLocationCoordinate2D(latitude: bounds.minLat, longitude: bounds.minLon),
                                          ne: CLLocationCoordinate2D(latitude: bounds.maxLat, longitude: bounds.maxLon))
            mapView.setVisibleCoordinateBounds(box, edgePadding: .zero, animated: animated && glides, completionHandler: nil)
        }

        /// Before the first layout it is left to ``didLayOut()``: a view without a size cannot fly to it.
        func provide(_ location: CLLocation) {
            guard isLaidOut else { return }
            providedLocationManager.provide(location)
        }

        // MARK: Content

        /// Sets the `maqs-lines` data from the map's lines. Nothing happens before an assembled style has loaded: the
        /// load sets it.
        func showLines() {
            guard let style = mapView.style else { return }
            showLines(on: style)
        }

        /// Adds the images of the map's markers that the style lacks, sets the `maqs-markers` data unless the markers and
        /// the selection are those last set, then removes the images no marker uses any more.
        func showMarkers() {
            guard let style = mapView.style else { return }
            showMarkers(on: style)
            mapView.invalidateMarkerElements()
        }

        /// Filters each region's selected-trail layer to the selected feature, or to nothing.
        func showSelectedOverlayFeature() {
            guard let style = mapView.style else { return }
            showSelectedOverlayFeature(on: style)
        }

        private func showLines(on style: MLNStyle) {
            guard let map, let source = style.source(withIdentifier: "maqs-lines") as? MLNShapeSource else { return }
            let colors = LineFeatures.colors(of: map.lines, dark: styleLoad.loadedDark)
            Self.setShape(LineFeatures.geoJSON(map.lines, activeID: map.activeLineID, colors: colors), of: source)
        }

        private func showMarkers(on style: MLNStyle) {
            guard let map, let source = style.source(withIdentifier: "maqs-markers") as? MLNShapeSource else { return }
            let dark = styleLoad.loadedDark
            let accent = map.accentColor(dark: dark)
            var used: Set<String> = []
            let keys = map.markers.map { marker in
                let selected = marker.id == map.selectedMarkerID
                let name = MarkerImages.name(
                    for: marker.content, hidden: marker.isHidden, selected: selected, accent: accent, dark: dark)
                if used.insert(name).inserted, !markerImages.contains(name) {
                    let image = MarkerImages.image(
                        for: marker.content, hidden: marker.isHidden, selected: selected, accent: accent, dark: dark)
                    style.setImage(image, forName: name)
                }
                return MarkerKey(marker, imageName: name)
            }
            // The GeoJSON and MapLibre's parse of it grow with the markers. Equal keys name the images already set, so
            // none was added above and none has gone out of use.
            if let shown = shownMarkers, shown.keys == keys, shown.selectedID == map.selectedMarkerID { return }
            guard Self.setShape(MarkerFeatures.geoJSON(keys, selectedID: map.selectedMarkerID), of: source) else {
                // The source keeps its old data, and with it the images that data names.
                markerImages.formUnion(used)
                return
            }
            shownMarkers = (keys, map.selectedMarkerID)
            // Removed once the data that named them is replaced, as a new image went in before the data naming it.
            for name in markerImages.subtracting(used) {
                style.removeImage(forName: name)
            }
            markerImages = used
        }

        /// The overlays' trails are `maqs-trails-<region>`, each with a `-selected` layer the assembled style filters to
        /// no feature (`-1`); the feature's `id` is a property of the tiles, the row of the region's SQLite file.
        private func showSelectedOverlayFeature(on style: MLNStyle) {
            let selected = map?.selectedOverlayFeature
            for source in style.sources where source.identifier.hasPrefix(TapTarget.trailsPrefix) {
                guard let layer = style.layer(withIdentifier: source.identifier + "-selected") as? MLNVectorStyleLayer
                else { continue }
                let region = String(source.identifier.dropFirst(TapTarget.trailsPrefix.count))
                let featureID = selected?.region == region ? selected?.featureID ?? -1 : -1
                layer.predicate = NSPredicate(mglJSONObject: ["==", ["get", "id"], featureID])
            }
        }

        /// The place-kind pictograms and the trail plate of the loaded style's scheme, which its overlay layers name.
        private func addOverlayImages(to style: MLNStyle, dark: Bool) {
            for kind in MarkerImages.placeKinds + ["other"] {
                style.setImage(MarkerImages.placeKindImage(kind, dark: dark), forName: MarkerImages.placeKindName(kind, dark: dark))
            }
            style.setImage(MarkerImages.plateImage(), forName: MarkerImages.plateName(dark: dark))
        }

        /// Whether the source now holds `geoJSON`; it keeps its old data when MapLibre cannot parse it.
        @discardableResult
        static func setShape(_ geoJSON: Data, of source: MLNShapeSource) -> Bool {
            do {
                source.shape = try MLNShape(data: geoJSON, encoding: String.Encoding.utf8.rawValue)
                return true
            } catch {
                // The message may quote the data, which holds the app's coordinates.
                logger.error("map \(source.identifier, privacy: .public) not updated: \(error.localizedDescription, privacy: .private)")
                return false
            }
        }

        // MARK: MLNMapViewDelegate

        /// A load drops every image and every GeoJSON payload added at run time, whoever started it (a new style, the
        /// scheme, or MapLibre itself), so the content comes back here.
        func mapView(_ mapView: MLNMapView, didFinishLoading style: MLNStyle) {
            guard let dark = styleLoad.didLoad() else { return }
            loadedStyle = styleLoad.loaded
            markerImages = []
            shownMarkers = nil
            addOverlayImages(to: style, dark: dark)
            loadAreas(into: style, dark: dark)
            showLines(on: style)
            loadTracks(into: style, dark: dark)
            showMarkers(on: style)
            showSelectedOverlayFeature(on: style)
            styleLoads += 1
            idlesSinceStyleLoad = 0
            map?.styleDidLoad()
        }

        /// MapLibre keeps drawing the previous style after a style it cannot parse, but drops its `MLNStyle` object,
        /// so the previous JSON is loaded again to bring it back; not from inside this callback, which can run inside
        /// the `styleJSON` setter.
        func mapViewDidFailLoadingMap(_ mapView: MLNMapView, withError error: any Error) {
            map?.styleDidFail(error)
            guard let reload = styleLoad.didFail() else { return }
            Task { @MainActor [weak self] in
                guard let self, self.styleLoad.applied == reload else { return }
                self.mapView.styleJSON = reload
            }
        }

        func mapViewDidFinishRenderingMap(_ mapView: MLNMapView, fullyRendered: Bool) {
            renderedFully = fullyRendered
        }

        func mapViewDidBecomeIdle(_ mapView: MLNMapView) {
            idlesSinceStyleLoad += 1
            // Markers are placed, or given way, once a frame is drawn: VoiceOver's buttons follow.
            self.mapView.invalidateMarkerElements()
        }

        /// Any new move, a drag or MapLibre's own included, replaces the one before.
        func mapView(_ mapView: MLNMapView, regionWillChangeWith reason: MLNCameraChangeReason, animated: Bool) {
            // Asked for a jump too: with Reduce Motion new insets turn MapLibre's flight into one, and that was it.
            let end = endOfStartingMove(reason)
            cameraStep = animated ? end : nil
        }

        func mapView(_ mapView: MLNMapView, regionDidChangeWith reason: MLNCameraChangeReason, animated: Bool) {
            cameraStep = nil
            self.mapView.invalidateMarkerElements()
            reportCamera()
        }

        /// Every change of MapLibre's tracking comes here: the map's own, a pan (none), a rotation or north-up
        /// (heading and course become follow), a hidden or denied location (none). Without an animation MapLibre leaves
        /// the flight out.
        func mapView(_ mapView: MLNMapView, didChange mode: MLNUserTrackingMode, animated: Bool) {
            if animated, startsWithAFlight(mode) { flownMode = .none } else { flownMode = mode }
            map?.followModeDidChange(FollowMode(mode))
        }

        /// MapLibre turns the location off when the system denies it and does not turn it on again when the user
        /// allows it later; with ``UserLocationMode/system`` the map does.
        func mapView(_ mapView: MLNMapView, didChangeLocationManagerAuthorization manager: any MLNLocationManager) {
            guard map?.userLocation == .system, !mapView.showsUserLocation,
                  [.authorizedWhenInUse, .authorizedAlways].contains(manager.authorizationStatus) else { return }
            mapView.showsUserLocation = true
        }
    }
}

extension MLNUserTrackingMode {
    fileprivate init(_ mode: FollowMode) {
        switch mode {
        case .none: self = MLNUserTrackingMode.none
        case .position: self = .follow
        case .heading: self = .followWithHeading
        case .course: self = .followWithCourse
        }
    }
}

extension FollowMode {
    /// A mode MapLibre adds later counts as none.
    fileprivate init(_ mode: MLNUserTrackingMode) {
        switch mode {
        case .follow: self = .position
        case .followWithHeading: self = .heading
        case .followWithCourse: self = .course
        default: self = FollowMode.none
        }
    }
}
#endif
