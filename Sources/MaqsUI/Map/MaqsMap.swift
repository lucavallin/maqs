#if canImport(MapLibre)
import CoreLocation
import Foundation
import MaqsCore
import SwiftUI
import UIKit
import os

/// What a map needs from its surroundings, replaced in tests: the base of the gateway's session, where connectivity
/// comes from, how often the gateway's pause and counters are read, what clears MapLibre's tile cache, and whether the
/// user asked for less motion.
struct MapSeams {
    var gatewaySession: URLSessionConfiguration = .ephemeral
    var connectivity: () -> AsyncStream<Connectivity> = { Connectivity.updates() }
    var gatewayReadInterval: Duration = .seconds(5)
    /// Clears MapLibre's tile cache and returns the error it reports, if any.
    var clearTileCache: @MainActor () async -> (any Error)? = { await MapNetwork.clearAmbientCache() }
    var reducesMotion: @MainActor () -> Bool = { UIAccessibility.isReduceMotionEnabled }
}

/// The two assembled styles; the view shows the one of its colour scheme.
struct MapStyles: Sendable, Equatable {
    var light: String
    var dark: String

    func json(dark: Bool) -> String { dark ? self.dark : light }
}

/// The map of one screen: what the app wants drawn and what the map reports. Show it with ``MaqsMapView``.
///
/// Inside an installed region the map draws from the downloaded files, even with signal; elsewhere it streams the
/// `sources.json` tiles, and with no network it shows what it cached from earlier viewing. A pack installed or removed
/// while the map shows changes what it draws, with no new view. Only the layers the app configured in `Maqs` are drawn
/// or requested: the basemap always, land cover under it with `.landcover`, hillshade with `.terrain`, the overlays with
/// `.trails` and `.places`.
///
/// Every map of a process shares one tile gateway, so all of them use the same `Maqs`. Create the first `MaqsMap`
/// before any map view exists in the process: its initialiser puts the gateway in front of MapLibre's network, which
/// MapLibre reads once, when its first view is created. A map view created earlier, even by other code, leaves every
/// tile of the process outside the gateway.
///
/// The online sources are read with the packs: a refreshed `sources.json` takes effect at the next pack change or in
/// a new `MaqsMap`. While a map exists, the main actor wakes every 5 s to read the gateway's pause and counters.
///
/// The camera actions, such as ``show(_:zoom:)`` and ``resetNorth()``, animate the view that shows the map and do
/// nothing before one does, with two exceptions: the mode of ``follow(_:)``, and the latest ``show(_:)`` or
/// ``show(_:zoom:)`` made before a view with a size shows the map, which is applied at that view's first layout.
///
/// Keep the map for as long as its screen lives. SwiftUI makes a new view each time the map comes back on screen, in a
/// list row that scrolls away and back for example. That view starts where the last one looked, or was going when it
/// left: the same centre, zoom, heading and pitch, still following if the map followed. Show one map in one view at a
/// time. With two, only the last one gets the app's changes and calls.
@MainActor @Observable public final class MaqsMap {
    /// The style, accent, line look, hillshade, label language and points of interest. A change rebuilds the style off
    /// the main actor, so the drawn style and ``lastError`` follow a moment later; a later change supersedes a rebuild
    /// still running.
    public var configuration: MapConfiguration {
        didSet { if configuration != oldValue { rebuildStyles() } }
    }

    /// The lines the app draws, such as routes. Replacing them redraws the lines without a style change, but the data of
    /// every line is built again on the main actor, so the cost grows with all their points. A line that grows point by
    /// point belongs in ``tracks``.
    public var lines: [MapLine] = [] {
        didSet { if lines != oldValue { coordinator?.showLines() } }
    }

    /// The tracks the app draws, above ``lines`` and below ``markers``. A track is an object: append points to it and every
    /// map that has it draws them, without setting this again. Of two tracks with one id the last is drawn. Each new
    /// stretch of a track goes on top, so which of two crossing tracks covers the other can change while they grow.
    public var tracks: [MapTrack] = [] {
        didSet { coordinator?.showTracks() }
    }

    /// The areas the app fills, under the roads, the labels and everything else the app draws. Of two that overlap the
    /// later one is on top. An app can hand over a few thousand at once: replacing them builds every outline again on
    /// the main actor, so the cost grows with all their points, while a change of colours, opacities or edges alone
    /// leaves the outlines as they are and spares the main actor that work. A tap reports the area under it as
    /// ``MapHit/area(_:)``. VoiceOver does not read areas, as it does not read lines: say what they mean in the app's
    /// own views.
    public var areas: [MapArea] = [] {
        didSet { if areas != oldValue { coordinator?.showAreas() } }
    }

    /// The one line drawn in the accent; every other solid line is grey. A line with a colour of its own keeps it, active
    /// or not. An id no line has marks none.
    public var activeLineID: MapLine.ID? {
        // Pushed rather than applied in `updateUIView`, as `lines` is: it only redraws the `maqs-lines` data, with no
        // style load.
        didSet { if activeLineID != oldValue { coordinator?.showLines() } }
    }

    /// The markers the app draws. Markers that look the same share one image, drawn when the first of them appears and
    /// removed once no marker shows it. Assigning the markers the map already shows, as they are and with the same
    /// selection, changes nothing.
    public var markers: [MapMarker] = [] {
        didSet { coordinator?.showMarkers() }
    }

    /// The one selected marker, drawn larger with an accent halo above the others. An id no marker has selects none.
    public var selectedMarkerID: MapMarker.ID? {
        // Pushed rather than applied in `updateUIView`, as `markers` is: it only redraws the `maqs-markers` data, with
        // no style load.
        didSet { if selectedMarkerID != oldValue { coordinator?.showMarkers() } }
    }

    /// One more marker, for a position that plays back or moves on its own; nil, as at first, for none. Set it as often
    /// as 30 times a second: a move redraws this marker and leaves ``markers`` alone.
    ///
    /// It is drawn above every other marker, the selected one too, and no marker or label gives way to it. It takes no
    /// taps: ``onTap`` and ``onLongPress`` report what lies under it. VoiceOver leaves it out, because it would not stand
    /// still to be read, so say where the position is in the app's own views. Its ``MapMarker/label``,
    /// ``MapMarker/rank`` and ``MapMarker/accessibilityLabel`` do nothing, and ``selectedMarkerID`` does not select it.
    ///
    /// Give each move the same content, with the same `UIImage` instance: the map then looks at the image once. A new
    /// instance is drawn and hashed on the main actor each time, however alike the pictures are.
    ///
    /// It jumps from place to place, so the app sets the steps between. A marker with a bad coordinate is not drawn until
    /// the next good one. ``MapSnapshotter`` does not draw it.
    public var movingMarker: MapMarker? {
        didSet { coordinator?.showMovingMarker() }
    }

    /// Called on the main actor with where ``movingMarker``'s coordinate is on the screen, for a view the app keeps over
    /// it, such as a bubble with a time: a point in the coordinates of the ``MaqsMapView``, from its top left corner, when
    /// the marker or the camera has moved, and nil once when the coordinate leaves the view or the marker goes. nil, as at
    /// first, for nobody: the map then works out no point.
    ///
    /// It is called at the end of a frame the map drew, so at most once a frame, and only when the point is another than
    /// last time. The first handler hears the point with the next frame, one that takes the place of another when it next
    /// changes. Each new ``MaqsMapView`` of the map tells it once more with its first frame, also when it is the same, for a
    /// screen that comes back and has forgotten it.
    ///
    /// A view the app moves with it is a frame behind while the camera moves, because the map has drawn by then. When the
    /// marker moves on a still map its new place can be told a frame or two before it is drawn, because MapLibre makes the
    /// marker's data ready on another thread.
    ///
    /// The point is the coordinate's, whatever the marker shows: the app knows its image, so it knows how far above that
    /// its bubble goes. Set the handler once, as you set ``onTap``. The bubble takes the touches on it, unless it is given
    /// `allowsHitTesting(false)`.
    @ObservationIgnored public var onMovingMarkerPoint: ((CGPoint?) -> Void)? {
        didSet {
            guard oldValue == nil, onMovingMarkerPoint != nil else { return }
            movingMarkerPoint = MovingMarkerPoint()
            coordinator?.drawFrame()
        }
    }

    /// The trails and places of the installed regions that the map draws.
    public var overlays: MapOverlays {
        didSet { if overlays != oldValue { rebuildStyles() } }
    }

    /// The trail drawn in the accent above the others, in the region the feature names; `nil` for none. Pass a trail:
    /// a ``MapHit/trail(_:)`` hit's feature, or a trail's region and feature id from `MaqsData`. Places count their ids
    /// apart, so a place's feature would name some other trail. The trails overlay must be shown (``overlays``) for the
    /// trail to be seen.
    public var selectedOverlayFeature: OverlayFeature? {
        // Pushed rather than applied in `updateUIView`: it only refilters each region's `-selected` trail layer, with
        // no style load.
        didSet { if selectedOverlayFeature != oldValue { coordinator?.showSelectedOverlayFeature() } }
    }

    /// Called on the main actor for every single tap on the map, with what the tap touched: the app's markers, tracks
    /// and lines and the overlays' trails and places in the 44-point square around the touch, topmost first, each once,
    /// and the one area on top at the touch itself. A tap on nothing has no hits. A tap on the user's location is
    /// reported like any other, with no hit for the location itself. A double tap zooms the map and is not reported,
    /// unless ``gestures`` has no ``MapGestures/zoom``.
    @ObservationIgnored public var onTap: ((MapTap) -> Void)?

    /// Called on the main actor once for each long press on the map (a half-second hold), when it begins, with where it
    /// landed and what it touched, as ``onTap`` reports a tap. A hold that moves before
    /// then is a pan, and MapLibre's one-tap-then-hold zoom is not reported.
    @ObservationIgnored public var onLongPress: ((MapTap) -> Void)?

    /// Whether touches reach the map: its pan, zoom, rotate and tilt gestures, ``onTap`` and ``onLongPress``. With `false`
    /// nobody can move the map by hand and a touch goes to what lies behind it, as for a map in a list row. The map
    /// still draws, follows the location and obeys the app's calls, such as ``show(_:zoom:)``. Turning it off ends a
    /// gesture under way, so it can be done from ``onLongPress``. VoiceOver then reads the markers and the user's
    /// location as text, with nothing to activate or adjust.
    ///
    /// The credits stay the app's to show: the data's licences ask for them on this map too. ``MapAttributionView`` is a
    /// view of its own, so it still takes taps over or beside such a map. Where touches cannot reach it either, under
    /// `allowsHitTesting(false)` for example, its list does not expand and its links do not open: show every one of
    /// ``credits`` there, or put them one tap away.
    public var isInteractive = true {
        // Applied to the view at once, not at SwiftUI's next update, so a touch in the same turn meets the new value.
        didSet { if isInteractive != oldValue { coordinator?.showInteraction() } }
    }

    /// The gestures with which the user can move the map: all of them, as at first, or for example `[.pan, .zoom]` for a
    /// map that stays north up and flat under the fingers. ``onTap`` and ``onLongPress`` work whatever is left, and so do
    /// the app's calls and ``follow(_:)``, which turns the map with the course also without ``MapGestures/rotate``.
    ///
    /// It can change at any time. Any change, also one that only adds a gesture, ends the one under way without coasting:
    /// the user lifts the fingers and starts again. While ``isInteractive`` is `false` the user has none, whatever this
    /// says, and it holds again afterwards.
    public var gestures: MapGestures = .all {
        // Applied to the view at once, as `isInteractive` is.
        didSet { if gestures != oldValue { coordinator?.showGestures() } }
    }

    /// Room the app's chrome takes at the map's edges, such as a card along the bottom. The map's centre, the followed
    /// location and ``show(_:)`` keep to the rest of the view. The map adds no safe area of its own: count
    /// the status bar or the home indicator in when the map runs under them. A change keeps the coordinate at the
    /// centre, which moves to the middle of what is left: it glides there, or jumps with Reduce Motion on.
    public var contentInsets = EdgeInsets() {
        // Applied to the view at once, not at SwiftUI's next update, because `show(_:)` and the followed location fit
        // to the inset in effect when they run.
        didSet { if contentInsets != oldValue { coordinator?.showContentInsets() } }
    }

    /// Whether and from where the map shows the user's location, in the location blue or as the app's own
    /// ``userLocationImage``. The map never asks for permission; the app does. One prompt can still come from
    /// MapLibre: when the app's Info.plist declares `NSLocationTemporaryUsageDescriptionDictionary` with an
    /// `MLNAccuracyAuthorizationDescription` purpose, MapLibre may ask for temporary full accuracy. With
    /// ``UserLocationMode/system`` the location shows once the app has permission, and again when the user allows it
    /// after denying it; with ``UserLocationMode/provided`` it is what the app passes to ``provide(_:)``. Hiding the
    /// location stops following it.
    public var userLocation: UserLocationMode = .hidden {
        // Applied to the view at once, not at SwiftUI's next update, because `follow(_:)` and `provide(_:)` act on
        // the view in the same turn and need its location manager in place.
        didSet {
            guard userLocation != oldValue else { return }
            if oldValue == .provided { providedLocation = nil }
            coordinator?.showUserLocation()
            if userLocation == .hidden { followOnceShown(.none) }
        }
    }

    /// The app's own image for the user's location; nil, as at first, for MapLibre's blue dot.
    ///
    /// The image is centred on the location and stays upright on the screen however the map turns or tilts. It is drawn as
    /// a ``MarkerArtwork``'s is: at its own size in points, up to 256 a side, in the variant for the map's scheme, and
    /// placed by its alignment rect, so that a shadow the image's `alignmentRectInsets` leave out does not count. An image
    /// of no size counts as none. VoiceOver reads the location as it reads the dot.
    ///
    /// An image shows the place and nothing else: not the arrow of ``FollowMode/heading`` and ``FollowMode/course``, nor
    /// the ring for a location that is not accurate. An app that needs them draws them into the image or says so in its
    /// own chrome.
    ///
    /// It can change at any time, also while the map follows the location, which goes on. Assigning the same instance
    /// again changes nothing.
    public var userLocationImage: UIImage? {
        // By identity: two images UIKit calls equal can have other alignment insets.
        didSet { if userLocationImage !== oldValue { coordinator?.showUserLocationImage() } }
    }

    /// How the camera follows the user's location now. It drops to ``FollowMode/none`` when the user or the app pans the
    /// map, the app shows a place or the location is hidden, and from heading or course to ``FollowMode/position`` when
    /// the map turns north or the user rotates it.
    public private(set) var followMode: FollowMode = .none

    /// Where the map looks, updated when the camera settles, not while it moves. While no view shows the map this stays
    /// as it was. The next view starts there, or where a move that still ran was going, and reports it at once.
    public private(set) var camera = MapCamera(
        center: CLLocationCoordinate2D(latitude: 0, longitude: 0), zoom: 0, heading: 0, pitch: 0,
        visibleBounds: BoundingBox(minLon: -180, minLat: -85.051_128_78, maxLon: 180, maxLat: 85.051_128_78))

    /// Whether the device has a network path. While offline the map asks for nothing.
    public private(set) var connectivity: Connectivity = .online

    /// The smallest catalog region under the map's centre that is not installed and not being installed, for the app
    /// to offer as a download; `nil` when an installed region covers the centre or no catalog region does.
    public internal(set) var uninstalledRegion: PackSummary?

    /// Whether online tiles are paused because the provider answered 429. The map then draws what it has and asks
    /// again when the pause ends. It is read from the gateway every 5 s, so it can trail the pause by up to that.
    public private(set) var onlineTilesPaused = false

    /// The credits of the sources the map draws, for ``MapAttributionView`` or the app's own credits: the basemap's
    /// always, the land cover's with `.landcover`, the hillshade's while it draws, the trails' and places' while their
    /// overlays show. A layer drawn from
    /// the online source carries the source's `sources.json` credits, one an installed pack provides the manifest's,
    /// each with its page when the manifest names one. They follow every style the map builds and the catalog.
    public internal(set) var credits: [MapCredit] = []

    /// The last thing that went wrong: an app style that is not valid (``MapError/invalidStyle(_:)``), the package's
    /// default style missing from the app bundle (``MapError/resourcesMissing(_:)``), or a style MapLibre failed to
    /// load (``MapError/styleFailedToLoad``). The map keeps drawing from the last style that built and still follows
    /// the packs. `nil` again once the style builds. The style is built off the main actor, so an invalid style is
    /// reported once its build ends, not when ``configuration`` is set.
    public internal(set) var lastError: MapError?

    // MARK: Read by the view and by tests

    /// The assembled styles for the current packs and configuration; `nil` until the packs have been read once.
    var styles: MapStyles?
    /// What the gateway routes: the installed regions and base packs.
    var routingTable = InstalledContent.none.table
    /// The gateway's counters as of its last read, every ``MapSeams/gatewayReadInterval``.
    private(set) var gatewayCounters = GatewayCounters()
    /// What ``credits`` comes from besides the manifest: the layers and sources of the latest style, set as its build
    /// starts once a style is published, and with the first style.
    @ObservationIgnored var creditInputs: CreditInputs?
    /// The drawn layers that get no credit at all, each logged when it first has none.
    @ObservationIgnored var uncreditedLayers: Set<Layer> = []
    /// What ``onMovingMarkerPoint`` last heard. It stays with the map when its view goes and another comes.
    @ObservationIgnored var movingMarkerPoint = MovingMarkerPoint()
    /// The coordinator of the view showing this map, which owns the MapLibre view.
    @ObservationIgnored private(set) weak var coordinator: MaqsMapView.Coordinator?

    // MARK: State

    @ObservationIgnored let maqs: Maqs
    @ObservationIgnored let seams: MapSeams
    /// The online sources and installed content of the last pack read; the style is rebuilt from these.
    @ObservationIgnored var sources: OnlineSources?
    @ObservationIgnored var installedPacks: [InstalledPack] = []
    @ObservationIgnored var content = InstalledContent.none
    /// The catalog last seen: a region's box comes from it.
    @ObservationIgnored var catalogSeen: Catalog?
    /// The base styles of the last published build that succeeded; the style is built from them while the app's is
    /// invalid.
    @ObservationIgnored var lastGoodBases: (light: Data, dark: Data)?
    @ObservationIgnored var packsRead = false
    /// What the packs said last time, with transient states (queued, downloading, failed) folded together, so download
    /// progress does not read the packs again.
    @ObservationIgnored var packSnapshot: [PackID: InstalledPack?]?
    @ObservationIgnored var archiveInfos: [URL: ArchiveInfo] = [:]
    @ObservationIgnored var readGeneration = 0
    @ObservationIgnored var styleGeneration = 0
    @ObservationIgnored var gatewayKey: GatewayKey?
    @ObservationIgnored private var observing = false
    @ObservationIgnored private var connectivityTask: Task<Void, Never>?
    @ObservationIgnored var readTask: Task<Void, Never>?
    @ObservationIgnored private var heartbeatTask: Task<Void, Never>?
    /// A camera request made before a view could apply it: none showed the map yet, or it had no size.
    @ObservationIgnored private var pendingCamera: CameraRequest?
    /// What the next view starts with; `nil` until a view has reported a camera.
    @ObservationIgnored private(set) var nextView: ViewStart?
    /// The last location the app provided, for a view that comes later. It is the user's position: never logged.
    @ObservationIgnored private(set) var providedLocation: CLLocation?

    /// What ``show(_:)`` or ``show(_:zoom:)`` asked for before a view could apply it; the latest one wins.
    enum CameraRequest {
        case bounds(BoundingBox)
        case center(CLLocationCoordinate2D, zoom: Double?)
    }

    /// What `GatewayState.configure` was last given, to configure it again only when something changed.
    struct GatewayKey: Equatable {
        var templates: TileTemplates
        var onlineAllowed: Bool
    }

    /// Creates the map for `maqs`, observing its packs and the device's connectivity.
    ///
    /// - Throws: ``MapError/basemapNotConfigured`` when `maqs` was not configured with `.basemap`.
    public convenience init(maqs: Maqs, configuration: MapConfiguration = MapConfiguration()) throws(MapError) {
        try self.init(maqs: maqs, configuration: configuration, seams: MapSeams())
    }

    init(maqs: Maqs, configuration: MapConfiguration, seams: MapSeams) throws(MapError) {
        guard maqs.configuration.layers.contains(.basemap) else { throw .basemapNotConfigured }
        self.maqs = maqs
        self.configuration = configuration
        self.overlays = MapOverlays()
        self.seams = seams
        MapNetwork.prepare(userAgent: maqs.configuration.fullUserAgent, ambientCacheBytes: configuration.ambientCacheBytes)
        start()
    }

    isolated deinit {
        connectivityTask?.cancel()
        readTask?.cancel()
        heartbeatTask?.cancel()
    }

    // MARK: Start

    /// Connectivity first: the gateway must know whether the device is offline before the first tile is asked for, so
    /// the packs, and with them the style, are read only after the first connectivity report.
    private func start() {
        let updates = seams.connectivity()
        connectivityTask = Task { [weak self] in
            for await value in updates {
                guard let self else { return }
                self.setConnectivity(value)
            }
        }
        let interval = seams.gatewayReadInterval
        heartbeatTask = Task { [weak self] in
            let clock = ContinuousClock()
            var lastLog = clock.now
            var logged = GatewayCounters()
            while true {
                do {
                    try await Task.sleep(for: interval)
                } catch {
                    return
                }
                guard let self else { return }
                self.readGateway()
                if clock.now - lastLog >= .seconds(60) {
                    lastLog = clock.now
                    logged = Self.logCounters(since: logged)
                }
            }
        }
    }

    private func setConnectivity(_ value: Connectivity) {
        if value != connectivity {
            logger.info("map connectivity: \(value == .online ? "online" : "offline", privacy: .public)")
            connectivity = value
        }
        GatewayState.shared.setOffline(value == .offline)
        if !observing {
            observing = true
            observePacks()
        }
    }

    // MARK: Camera actions

    /// Makes the camera follow the user's location, or stop with ``FollowMode/none``; ``followMode`` says what it
    /// does. The first move to the location is a flight, which ends at zoom 14 when it starts below zoom 10.5. From then on
    /// the map keeps its zoom, also in another mode, until it stops following. Following needs the location shown: while
    /// ``userLocation`` is ``UserLocationMode/hidden`` only `.none` does anything. A mode chosen before a ``MaqsMapView``
    /// shows the map applies when it does. The map glides to the location also under Reduce Motion, because MapLibre
    /// cannot be told to jump there; to get there without the flight, show the location with ``show(_:zoom:)`` first.
    public func follow(_ mode: FollowMode) {
        guard mode == .none || userLocation != .hidden else {
            logger.debug("map follow ignored: the user's location is hidden")
            return
        }
        if mode != .none { pendingCamera = nil }
        if let coordinator { coordinator.follow(mode) } else { followOnceShown(mode) }
    }

    /// Turns the map to north. Following the heading or the course becomes following the position. While the camera
    /// follows the location the map turns at once, because the next location would stop an animation partway, and is at
    /// the location then, also when it was still on the way there. Under Reduce Motion it turns at once too. Before a view
    /// with a size shows the map, a map that follows does not turn.
    public func resetNorth() {
        coordinator?.resetNorth()
    }

    /// Tilts the map `degrees` from looking straight down, kept within 0…60, at the same zoom; at once while the camera
    /// follows the location and under Reduce Motion, as ``resetNorth()`` turns. Not a number does nothing, and
    /// neither does a call on a map that follows before a view with a size shows it.
    public func setPitch(_ degrees: Double) {
        guard !degrees.isNaN else {
            logger.debug("map pitch ignored: not a number")
            return
        }
        coordinator?.setPitch(min(max(degrees, 0), 60))
    }

    /// Centres the map on `coordinate` at `zoom`, or at the current zoom when it is `nil`, and stops following. Before a
    /// view with a size shows the map, from `onAppear` for example, the centre is kept and applied at that view's first
    /// layout, unless a later ``show(_:)`` or ``show(_:zoom:)`` replaces it or ``follow(_:)`` starts following. The map
    /// glides there, or jumps while the user has Reduce Motion on. A coordinate off the earth or a zoom that is not
    /// finite does nothing.
    public func show(_ coordinate: CLLocationCoordinate2D, zoom: Double?) {
        guard coordinate.isOnEarth, zoom?.isFinite ?? true else {
            logger.debug("map show ignored: the coordinate or the zoom is not valid")
            return
        }
        if let coordinator, coordinator.canFitBounds {
            pendingCamera = nil
            coordinator.show(coordinate, zoom: zoom)
        } else {
            pendingCamera = .center(coordinate, zoom: zoom)
            follow(.none)
        }
    }

    /// Fits `bounds` in the view inside ``contentInsets`` and stops following. Before a view with a size shows the map,
    /// from `onAppear` for example, the box is kept and fitted at once at that view's first layout, unless a later
    /// ``show(_:)`` or ``show(_:zoom:)`` replaces it or ``follow(_:)`` starts following. The map glides there, or jumps
    /// while the user has Reduce Motion on. A box of one point zooms in as far as the map goes; an inverted box or one
    /// off the earth does nothing.
    public func show(_ bounds: BoundingBox) {
        let southWest = CLLocationCoordinate2D(latitude: bounds.minLat, longitude: bounds.minLon)
        let northEast = CLLocationCoordinate2D(latitude: bounds.maxLat, longitude: bounds.maxLon)
        guard southWest.isOnEarth, northEast.isOnEarth,
              bounds.minLat <= bounds.maxLat, bounds.minLon <= bounds.maxLon else {
            logger.debug("map show ignored: the box is not valid")
            return
        }
        if let coordinator, coordinator.canFitBounds {
            pendingCamera = nil
            coordinator.show(bounds, animated: true)
        } else {
            pendingCamera = .bounds(bounds)
            follow(.none)
        }
    }

    /// Moves the user's location to `location` while ``userLocation`` is ``UserLocationMode/provided``, and is
    /// ignored otherwise. Pass each fix the app records, so the map shows the same location as the app's data. A
    /// location off the earth is dropped.
    ///
    /// The map keeps the last one, in memory only, and a view that shows the map later starts with it, however long ago
    /// it was: call this again, or hide the location, when it is too old to show. The location is passed on as it is,
    /// with the app's own `timestamp`. Setting ``userLocation`` to another mode forgets it.
    public func provide(_ location: CLLocation) {
        guard userLocation == .provided else { return }
        guard location.coordinate.isOnEarth else {
            logger.debug("map location ignored: it is not valid")
            return
        }
        providedLocation = location
        coordinator?.provide(location)
    }

    // MARK: Called by the view

    /// Makes `coordinator` the one that shows the map. SwiftUI may still keep the view before it on screen.
    func attach(_ coordinator: MaqsMapView.Coordinator) {
        keepCamera()
        movingMarkerPoint.repeatNext()
        self.coordinator = coordinator
    }

    func detach(_ coordinator: MaqsMapView.Coordinator) {
        guard self.coordinator === coordinator else { return }
        keepCamera()
        self.coordinator = nil
    }

    /// Keeps where the view that leaves was looking or going, for the next one. A box still on the way there waits as if
    /// it had been asked for without a view, because where it ends depends on the next view's size.
    private func keepCamera() {
        guard let coordinator else { return }
        nextView = coordinator.nextView(after: nextView)
        if case .box(let bounds)? = coordinator.cameraMove, pendingCamera == nil { pendingCamera = .bounds(bounds) }
    }

    func styleDidLoad() {
        logger.info("map style loaded")
    }

    func styleDidFail(_ error: any Error) {
        // MapLibre's message may name a file path or URL, so only its domain and code are public.
        let nsError = error as NSError
        logger.error("map style failed to load: \(nsError.domain, privacy: .public) \(nsError.code, privacy: .public): \(nsError.localizedDescription, privacy: .private)")
        lastError = .styleFailedToLoad
    }

    func cameraDidSettle(_ camera: MapCamera) {
        nextView = ViewStart(camera)
        if camera != self.camera { self.camera = camera }
        updateOffer(catalog: maqs.state.catalog, packs: maqs.state.packs)
    }

    /// The camera request kept for a view that can apply it, once.
    func takePendingCamera() -> CameraRequest? {
        defer { pendingCamera = nil }
        return pendingCamera
    }

    /// MapLibre changed how it follows the location: asked to, or because the user moved the map.
    func followModeDidChange(_ mode: FollowMode) {
        if mode != followMode { followMode = mode }
    }

    /// Follows in `mode` once a view is laid out. A new mode is a first move again, so that view flies to the location.
    func followOnceShown(_ mode: FollowMode) {
        guard mode != followMode else { return }
        followMode = mode
        nextView?.hasFlownToLocation = false
    }

    /// The accent resolved for the scheme: the marker images are drawn in it, and the style's lines get its hex value.
    func accentColor(dark: Bool) -> UIColor {
        configuration.accent.resolved(dark: dark)
    }

    // MARK: The gateway's pause and counters

    private func readGateway() {
        let paused = GatewayState.shared.isPaused
        if paused != onlineTilesPaused { onlineTilesPaused = paused }
        let counters = GatewayState.shared.counters
        if counters != gatewayCounters { gatewayCounters = counters }
    }

    /// Logs what the gateway answered since `previous`, when it answered anything, and returns the current counts.
    private static func logCounters(since previous: GatewayCounters) -> GatewayCounters {
        let now = GatewayState.shared.counters
        let local = now.local - previous.local, empty = now.empty - previous.empty
        let online = now.online - previous.online, base = now.base - previous.base
        let failed = now.failed - previous.failed, passed = now.passedThrough - previous.passedThrough
        if [local, empty, online, base, failed, passed].contains(where: { $0 != 0 }) {
            logger.info("map tiles in the last minute: local \(local, privacy: .public), empty \(empty, privacy: .public), online \(online, privacy: .public), base \(base, privacy: .public), failed \(failed, privacy: .public), stale template \(passed, privacy: .public)")
        }
        return now
    }
}
#endif
