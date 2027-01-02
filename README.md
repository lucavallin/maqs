# maqs

Map data and a Swift package for native Apple apps: Shortbread basemap tiles,
land cover, terrarium terrain, hiking trails, places and road curvature, per
region. Online first, offline optional, zero hosting cost: code in this
repository, data as GitHub Release assets, compute in GitHub Actions. One map
provider, [VersaTiles](https://versatiles.org), serves every tile online and
offline.

Two halves live here:
- **The data pipeline** (`pipeline/`, Python): cuts each region from
  VersaTiles' planet archives and filters OpenStreetMap with pinned tools,
  writes PMTiles and SQLite files, validates them, and assembles a
  `manifest.json`. A GitHub Actions workflow builds a third of the regions on the
  1st of each month and publishes a `data-YYYY-MM` release that offers them all.
- **The `Maqs` Swift package** (`Sources/`): reads those releases on the device.
  `MaqsCore` discovers, downloads and installs region packs; `MaqsTerrain` reads
  elevations and tells which peaks the observer can see; `MaqsData` searches
  trails and places, finds the corners ahead on a road and says which
  municipality a position is in; `MaqsUI` is the map, which draws installed
  regions from their files and streams everywhere else.

**Status:** the pipeline builds all seven layers of a region (basemap, land
cover, terrain, trails, places, curvature, boundaries) and the bundled base
packs. The latest release is `data-2027-01`, with eighteen regions and every
layer. The package's four products are built and tested; no package version is
tagged yet.
[`docs/decisions.md`](docs/decisions.md) has every decision and the numbers
behind it.

| | |
|---|---|
| **Package** | `Maqs`, Swift tools 6.2, iOS 18 and macOS 15; four library products |
| **Dependencies** | one: MapLibre Native (7.1.x), linked by `MaqsUI` on iOS only; the other products use system frameworks only |
| **Map rendering** | iOS only; on macOS `MaqsUI` builds without MapLibre (ADR 0003) |
| **Warnings** | errors, from the CI commands (`-Xswiftc -warnings-as-errors`), not from `Package.swift` (ADR 0018) |
| **Pipeline** | Python 3.12 with uv; versatiles 5.16.0, pmtiles 1.31.2, osmium-tool 1.19.1, tippecanoe 2.79.0, pinned in `pipeline/bootstrap.sh` |
| **Regions** | nineteen: `triveneto`, `veneto`, `friuli-venezia-giulia`, `trentino-alto-adige`, `lombardia`, `piemonte-valle-d-aosta`, `liguria`, `emilia-romagna`, `toscana`, `austria-west`, `austria-east`, `switzerland` (with Liechtenstein), `slovenia`, `bayern`, `baden-wuerttemberg`, `rheinland-pfalz`, `rhone-alpes`, `provence-alpes-cote-d-azur` and `croatia`, which comes with the next release; and the `test` fixture, which is never published |
| **Data releases** | `data-YYYY-MM`, monthly, each region renewed every three months, on GitHub Releases; clients read `releases/latest/download/manifest.json` |
| **Licences** | code Apache-2.0; data ODbL, CC BY 4.0 and the licences of the height models, with every producer's credit in `DATA_LICENSE.md` |

> This README is how to use the data and the package, the developer overview,
> and the guide to the repository. `docs/decisions.md` records why things are
> the way they are.

## Table of contents

- [Data releases](#data-releases)
- [Swift package](#swift-package)
- [Demo app](#demo-app)
- [Architecture](#architecture)
- [Repository guide](#repository-guide)
- [Getting started](#getting-started)
- [Environment](#environment)
- [Building & testing](#building--testing)
- [Build a region locally](#build-a-region-locally)
- [Linting, formatting & checks](#linting-formatting--checks)
- [Continuous integration](#continuous-integration)
- [Releasing](#releasing)
- [Network & privacy](#network--privacy)
- [Conventions](#conventions)
- [Design docs](#design-docs)
- [Known limits](#known-limits)
- [Roadmap](#roadmap)
- [Licences](#licences)

## Data releases

A GitHub Actions workflow, [`build-maps.yml`](.github/workflows/build-maps.yml), runs at 03:00 UTC on the 1st of each month. It builds the third of the regions that was built longest ago, so that each is renewed every three months, and any region no release has yet. It publishes them as a GitHub Release tagged `data-YYYY-MM`, marked latest, with the base pack files and a `manifest.json`. The manifest lists every region in `config/regions.yaml` except the `test` fixture: one this run didn't build keeps its files, checksums and dates, at the URLs of the release that holds them, and is not an update to anybody. The first release was `data-2026-10`. Clients read `https://github.com/lucavallin/maqs/releases/latest/download/manifest.json`, which lists each file with its size, its SHA-256 and a URL pinned to its release. The online tile sources are in [`config/sources.json`](config/sources.json), which clients read from `main`. A client picks the files it can read by the [compatibility rule](docs/data-format.md#compatibility-rule).

To run the workflow by hand, for example after a failed month:

```sh
gh workflow run build-maps.yml                                   # the regions that are due and the base packs; publishes
gh workflow run build-maps.yml -f region=veneto -f publish=true  # one region now, out of turn; publishes
gh workflow run build-maps.yml -f region=all -f publish=true     # every region; publishes
gh workflow run build-maps.yml -f region=test                    # one region (or base, or all): uploads the dist-test artifact; publishes nothing
```

A run in a month that already has a release adds its regions to that release, and replaces a file of the same name when the content changed, the manifest last. It never touches an older release, and when it succeeds every file the new manifest names is there. **An older release can still hold a region's current files:** one may be deleted only when neither the latest manifest nor the one before it names it ([the command](docs/architecture.md#data-releases)). Only a run on `main` publishes. A dispatch with `-f region=…` without `publish`, with `-f layers=…`, or on another branch with `--ref`, only builds, and keeps its outputs as workflow artifacts for 7 days. [`docs/architecture.md`](docs/architecture.md#data-releases) explains the jobs, and ADRs 0013 and 0050 in [`docs/decisions.md`](docs/decisions.md) give the reasons.

### Regions with less hill detail

A region's terrain, which gives the hill shading and the heights, goes to zoom 12 or to zoom 11. All regions go to 12 except `croatia`, which goes to 11 and has a second terrain file, `croatia-terrain-detail.v1.pmtiles`, with zoom 12 over the ground of its box that has a precise survey.

- **Why:** the heights come from [Mapterhorn](https://mapterhorn.com), which has precise surveys for some countries and a world model with one height every 30 m for the rest. Where there is only the world model, zoom 12 is mostly zoom 11 enlarged. North of 60° N zoom 11 is already as fine as zoom 12 at the equator.
- **What you see:** from about map zoom 11.5 on, hills have less fine detail and their shading is a bit stronger, as MapLibre shades a tile of a lower zoom harder. Where such ground meets ground with zoom 12, that is a step: a faint straight line in steep mountains, from close by. A neighbour with a precise survey keeps zoom 12, so with `croatia` alone Slovenia's hills are as detailed as with `slovenia` installed. In and around Croatia the ground moves by 0.2 m in the median. Peaks and passes move by 0.8 m, and a few pointed summits by up to 30 m or so.
- **What it saves:** Croatia's terrain is 239 MB in the two files (156 and 83) instead of 501, and the whole region about 1,105 MB instead of 1,366.
- **What your code has to do:** for the map, nothing: `MaqsUI` reads both files. For heights, hand `MaqsTerrain` every file of `pack.files[.terrain]`, not only the first; then they come from zoom 12 where it is there. A package version from before this came in skips the second file, so it shows zoom 11 in the whole box, and says of a still picture from about map zoom 11.5 on that it is not complete, though nothing is missing. A reader of your own takes the zooms from each file's header ([data format](docs/data-format.md#tile-archives-pmtiles-v3)).
- **How to change it:** set `terrain_max_zoom: 12` (or `11`) on the region in `config/regions.yaml` and [build it](#build-a-region-locally). `maqs propose` picks the value for a new region: 12 when a survey covers at least half of its land south of 60° N, else 11. ADR 0049 in [`docs/decisions.md`](docs/decisions.md) has the numbers.

### Ask for an entry to be removed

The trails and places come from [OpenStreetMap](https://www.openstreetmap.org). Single homes are left out of the places (ADR 0019), but a mistake in the source can still put a name where it doesn't belong. If one of our files names something that shouldn't be public, such as your home:

1. **Correct it in OpenStreetMap,** or [leave a note](https://www.openstreetmap.org/note/new) there for somebody else to do it. Every build reads OpenStreetMap again, so what is only removed here comes back.
2. **Tell us in private** with ["Report a vulnerability"](https://github.com/lucavallin/maqs/security/advisories/new), never in a public issue. The link of the OpenStreetMap entry, or its position, is enough; you don't have to say who you are or why.

The entry is gone with the region's next build. That is at most about three months away, and we can build a region earlier for such a request. The files of older releases are not changed, and an app shows the new ones once it has updated the region.

## Swift package

The `Maqs` Swift package (iOS 18, macOS 15) reads these releases on the device. It has four products, so an app links only what it uses:

| Product | What it does | State |
|---|---|---|
| `MaqsCore` | the region catalog from the latest manifest, verified downloads and installs, the online tile sources | built and tested, unreleased |
| `MaqsTerrain` | elevation at a point, along a route, on a grid or along a profile, and line of sight, from installed packs or online tiles | built and tested, unreleased |
| `MaqsData` | trail search, places along a bearing, the road a user is on and the corners ahead, the roads a recorded track covered, administrative areas and their outlines, from the installed files | built and tested, unreleased |
| `MaqsUI` | a SwiftUI map over MapLibre Native, from installed packs or online, with the app's lines, growing tracks, markers and filled areas, the trails and places overlays and the credits, and still pictures of it; iOS only | built and tested, unreleased |

The package's versions are the `v` tags among [the repository's tags](https://github.com/lucavallin/maqs/tags), the first one `v0.1.0`; the `data-` tags are data releases. While there is no `v` tag, pin a revision. From `v0.1.0` on, depend on it like this:

```swift
.package(url: "https://github.com/lucavallin/maqs", .upToNextMinor(from: "0.1.0"))
```

Before 1.0 a new minor version may change the API, so `.upToNextMinor` keeps you on fixes until you choose to move. From 1.0 on only a major version changes it, with one exception that holds in every version: a minor version may add a case to a public enum, such as `MapHit`, `Layer` or `DownloadError`. Give a `switch` over one a `default`.

`MaqsCore` uses system frameworks only. A minimal use, from the main actor:

```swift
import MaqsCore

var configuration = MaqsConfiguration(layers: [.basemap, .terrain, .trails], userAgent: "MyApp/1.0 (iOS)")
configuration.backgroundSessionIdentifier = "com.example.myapp.maqs"  // iOS: downloads go on in the background
let maqs = try Maqs(configuration: configuration)                     // once per process, on the main actor

let catalog = try await maqs.refreshCatalog()                         // what the latest data release offers
for region in catalog.regions {
    print(region.names["en"] ?? "", region.totalBytes, region.status)
}
try await maqs.install(.region("veneto"))                             // size and SHA-256 checked, then moved into place
print(maqs.state.packs[.region("veneto")] ?? .notInstalled)           // the state SwiftUI observes
if let pack = await maqs.installedPack(.region("veneto")) {
    print(pack.files[.terrain, default: []].map(\.url))               // file URLs to hand to MaqsTerrain, all of them
}
```

`layers` is what your app needs: only those layers are listed and downloaded. Administrative areas come with `.boundaries`, which releases have since `data-2027-01`; a pack installs without a layer its release lacks. When a later release has it, the pack shows `partiallyInstalled`, or `updateAvailable` if other files changed too; it stays usable meanwhile, and `install` fetches what is missing. A region's `installedBytes` is what it takes on the device now, also while an update runs or after one failed. A region that a later release drops is no longer in the catalog, but stays installed and in `maqs.state.packs`, with the `names` and `bbox` it was installed with, so your app can still list and remove it.

A region can be hundreds of megabytes. `install(_:)` downloads it over any network, `install(_:network: .unmetered)` only over networks the system does not call expensive, so neither over mobile data nor over a personal hotspot. With a background session the download waits for such a network, and the pack shows `downloading` meanwhile; with a foreground session it fails. An install that is already running keeps its choice: to change it, call `cancelInstall` and install again.

The `userAgent` names your app, because the free tile providers ask for an identifying User-Agent. On iOS, forward `application(_:handleEventsForBackgroundURLSession:completionHandler:)` to `maqs.handleEventsForBackgroundURLSession(identifier:completionHandler:)`, UIKit's handler as it is. After a relaunch, call `install` again for the packs the user had asked for, with the same `network`, because the package remembers neither; the call joins a download that is still running, or reuses one that finished after a size and hash check, instead of downloading it again. Set `onlineTiles` to `false` and the package hands out no online tile source, so no position leaves the device through it. [`docs/architecture.md`](docs/architecture.md#swift-package) explains discovery and installs, and ADR 0014 in [`docs/decisions.md`](docs/decisions.md) gives the reasons.

`MaqsTerrain` also uses system frameworks only, and it never imports `MaqsCore`: the app hands it the terrain files of the installed packs and, for everywhere else, the online terrain source. Continuing the example:

```swift
import CoreLocation
import MaqsTerrain

let pack = await maqs.installedPack(.region("veneto"))
let archives = [Layer.terrain, .terrainHD].flatMap { pack?.files[$0] ?? [] }.map(\.url)

// nil when onlineTiles is false: then MaqsTerrain never makes a request
let online = try await maqs.onlineSources?.terrain.first.map { source in
    try OnlineTerrainSource(tiles: source.tiles, format: source.format, tileSize: source.tileSize ?? 512,
                            minZoom: source.minZoom, maxZoom: source.maxZoom)
}
let terrain = try Terrain(configuration: TerrainConfiguration(archives: archives, online: online,
                                                              userAgent: "MyApp/1.0 (iOS)"))

let here = CLLocationCoordinate2D(latitude: 46.10, longitude: 12.25)
print(try await terrain.elevation(at: here))                      // .elevation(metres) or .missing(reason)

let peak = SightTarget(coordinate: CLLocationCoordinate2D(latitude: 46.21, longitude: 12.18),
                       elevation: 2_145)                           // the summit's OSM ele, when known
for result in try await terrain.visibility(of: [peak], from: Observer(coordinate: here)) {
    switch result {
    case .visible(let distance, let bearing, let angle): print("visible", distance, bearing, angle)
    case .hidden(_, _, let blockedDistance, _, _, _): print("hidden by ground", blockedDistance, "m away")
    case .unknown(_, let reason, _): print("unknown", reason)      // ground missing, or online tiles failed
    case .outOfRange: print("too far")
    }
}

// The ridges ahead, band by band: 30° around north-north-east, every 0.5°, in bands to 200 km.
let fan = try PanoramaBearings(centre: 22, halfWidth: 15, step: 0.5)
let ridges = try await terrain.panorama(from: Observer(coordinate: here), bearings: fan,
                                        bands: [0, 10_000, 30_000, 60_000, 200_000])
print(ridges.columns.first?.ridges.map { $0?.angle } as Any)       // radians above the eye, nil where a band has no ground

// When the user erases the app's data: the online tiles on disk and the decoded tiles in memory go.
await terrain.clearTileCaches()
```

Inside an installed region the elevations come from the pack, and a look fetches online only the ground beyond the pack's border. Elsewhere the package fetches VersaTiles' tiles through the HTTP cache, at most four at a time and 128 per call, and pauses after a 429. The cache is in the app's Caches directory; `TerrainConfiguration.cacheDirectory` names another, such as one for each test that makes a `Terrain`. A missing value carries its reason, so an app can tell "no data here" from "try again later". Create one `Terrain` and share it: the pause after a 429, the limit of four requests and the HTTP cache directory belong to one instance, so a second instance would double the requests and ignore the first one's pause. The tiles of one online look give away roughly where the user stands, to about 500 m; an app that must not reveal that sets `onlineTiles` to `false`, and `onlineSources` is then nil. `terrain.clearTileCaches()` erases the tiles the terrain kept, including those an earlier launch fetched online; it cannot fail, and the archives stay. A terrain call that is running then still answers and stores nothing more. After an install, an update or a removal, pass the new file URLs to `terrain.setArchives(_:)`. [`docs/architecture.md`](docs/architecture.md#terrain) describes the sources, the results and the online path, and ADR 0015 in [`docs/decisions.md`](docs/decisions.md) gives the reasons.

`MaqsData` imports no other product either: it takes the SQLite files of the installed packs and works offline. Continuing the example (`MaqsCore` is imported only for `Layer` and the installed `pack`; `terrain`, `here` and `Observer` come from the `MaqsTerrain` block):

```swift
import MaqsCore
import MaqsData
import MaqsTerrain

// the SQLite files only: trails and places also list a tile overlay, with role "overlay"
let files = { (layer: Layer) in (pack?.files[layer] ?? []).filter { $0.role == nil }.map(\.url) }
// init(files:) opens and checks its files on the caller's thread; from the main actor, start empty and let
// each reader open them with setFiles, the call that also follows every install, update or removal
let trails = try Trails(files: [])
let places = try Places(files: [])
let roads = try Roads(files: [])
let areas = try Areas(files: [])
try await trails.setFiles(files(.trails))
try await places.setFiles(files(.places))
try await roads.setFiles(files(.curvature))
try await areas.setFiles(files(.boundaries))

// Trail search: the exact number first, then numbers inside a ref (926A, E926), then text.
for trail in try await trails.search("926", near: here, limit: 5) {
    print(trail.ref ?? "", trail.name ?? "", trail.geometryStatus)
}

// Places by name, in any of their languages; accents and case are ignored, the last word is a prefix.
let found = try await places.search("monte gra", kinds: [.peak], limit: 20)

// Places along a sight line: a cone from where the user stands, handed to MaqsTerrain.
let cone = try BearingCone(origin: here, bearing: 40, halfAngle: 5, maxDistance: 100_000)
let targets = try await places.places(in: cone, kinds: [.peak], limit: 20)
    .map { SightTarget(coordinate: $0.place.coordinate, elevation: $0.place.elevation) }
let looks = try await terrain.visibility(of: targets, from: Observer(coordinate: here))

// Everything around a position: the box about a circle, right at the poles and at ±180° too. Its corners lie further away.
let around = try QueryArea(around: here, reaching: 5_000)
let huts = try await places.places(in: around, kinds: [.alpineHut])

// Which road the user is on, from every position the app receives, and the bends ahead on it. One matcher per trip.
let matcher = RoadMatcher(roads: roads)
switch try await matcher.update(PositionFix(coordinate: here, accuracy: 5, time: .now, course: 40, speed: 14)) {
case .road(let position):
    let ahead = try await roads.cornersAhead(from: position, distance: 1_000)
    for bend in ahead.bends {                                             // 12 m of radius is a hairpin
        print(bend.turn, bend.radius, bend.angle, bend.entry, bend.afterFork)  // afterFork: on a guessed branch
    }
case .offKnownRoads: print("on no road the files hold")                   // such as a residential street
case .unsure: print("not clear yet")                                      // two roads that haven't parted, a first fix
}

// Which municipality, district and region this is, smallest first. An area's id is safe to store.
for area in try await areas.areas(containing: here) {
    print(area.level, area.name, area.localizedNames["de"] ?? "")
}
if let area = try await areas.search("belluno").first {
    let outline = try await areas.outline(of: area.id)           // simplified, for drawing; the full one on request
    let metres = try await areas.roadLengths(in: area.id)        // by highway class, the areas below included
    print(outline?.polygons.count ?? 0, metres["secondary"] ?? 0)
}

// Which roads a recorded track followed, and how much of each area's road that is.
let track: [PositionFix] = []                                    // every fix of the track, in the order recorded
let matched = try await roads.match(track)
print(matched.matchedLength, matched.offRoadLength, matched.unsureLength, matched.dataDate)
// The stretches are Codable: store them, and pass those of many tracks. Road travelled twice counts once.
let covered = try await areas.coveredRoads(by: matched.stretches)
for (area, metres) in covered.lengths {
    let total = try await areas.roadLengths(in: area)
    print(area, metres.values.reduce(0, +), "of", total.values.reduce(0, +))
}
print(covered.unknownWays.count, "ways are not in the installed files any more")
```

`RoadMatcher` weighs the positions of a trip together: give it every one, about one a second. The curvature layer holds the roads from `unclassified` up, so on a residential street, a service road or an unpaved one the answer is `offKnownRoads`. The roads near a position are also there to look up (`segments(near:)`). Where the road forks, the lookahead takes the likeliest branch (same `ref`, then `name`, then `highway`, then the smallest turn) and marks the corners after it. After an install, an update or a removal, pass the new URLs to `setFiles(_:)` on each reader: SQLite fails reads from a file that was replaced while open. Curvature files built before the `junctions` table (`data-2026-10`) only link roads at way ends, so the lookahead stops at many ordinary junctions until the region is updated. A position on the border between two municipalities is in exactly one of them; within about 5 m of a border that can be another one than the file counts the road in. `match(_:)` counts a tunnel or another gap in a track only when the road through it is the plain connection; what else it can't tell is in `unsureLength`. [`docs/architecture.md`](docs/architecture.md#data) describes the readers, and ADRs 0016 and 0041 in [`docs/decisions.md`](docs/decisions.md) give the rules and the measurements.

`MaqsUI` is the map, for iOS. It is the only product that links MapLibre Native, and apps never import MapLibre themselves. Continuing the example (`here` and `peak` come from the `MaqsTerrain` block, `trails` and `areas` from the `MaqsData` one):

```swift
import MaqsCore
import MaqsData
import MaqsUI
import SwiftUI

// Create the first MaqsMap before any map view exists in the process: it puts the tile gateway in front of MapLibre.
let map = try MaqsMap(maqs: maqs, configuration: MapConfiguration(accent: .orange))
map.overlays = MapOverlays(trails: true, places: nil)        // the installed regions' trails and every place kind
map.lines = [
    MapLine(id: "track", coordinates: [here, peak.coordinate]),
    MapLine(id: "ridge", coordinates: [peak.coordinate, CLLocationCoordinate2D(latitude: 46.23, longitude: 12.21)],
            color: .blue, width: 6),                          // its own look; without one, grey
]
map.activeLineID = "track"                                    // the one line drawn in the accent
let recording = MapTrack(id: "recording")                     // a line that grows, at the same cost however long it is
map.tracks = [recording]
recording.append([here])                                      // each new fix; startNewSegment() leaves a gap
if let area = try await areas.search("belluno").first, let outline = try await areas.outline(of: area.id) {
    map.areas = [MapArea(id: String(area.id), polygons: outline.polygons, color: .purple, opacity: 0.4)] // filled, below the roads
}
map.markers = [MapMarker(id: "peak", coordinate: peak.coordinate, label: "Peak", rank: 2565)] // ranked: gives way when crowded
if let pin = UIImage(named: "pin") {                          // the app's own drawing, on its tip; the last marker is on top
    map.markers.append(MapMarker(id: "start", coordinate: here, content: .artwork(MarkerArtwork(image: pin, anchor: .bottom)),
                                 label: "Start"))
}
map.movingMarker = MapMarker(id: "position", coordinate: here) // set again for every step of a playback, above the others
map.onTap = { [weak map] tap in                               // what the tap touched, topmost first
    guard case .trail(let feature)? = tap.hits.first else { return }
    map?.selectedOverlayFeature = feature                     // the trail in the accent
    Task { print(try await trails.trail(region: feature.region, featureID: feature.featureID) as Any) }
}
map.onLongPress = { tap in print("held at", tap.coordinate) }  // a half-second hold, reported once

let thumbnail = try MaqsMap(maqs: maqs)
thumbnail.isInteractive = false                               // a map nobody can move; the calls below still do
thumbnail.show(here, zoom: 12)

map.gestures = [.pan, .zoom]                                  // the user can't turn or tilt it; the app still can

// Zoom and pan without a finger: for buttons, hardware keys and screens without touch.
map.zoom(by: 1)                                               // one level in; keeps following the location
map.pan(by: CGSize(width: 100, height: 0))                    // shows 100 points more to the right; stops following

// A still picture for a list row or to share: the map's style, tiles and credits, with no view.
let snapshotter = try MapSnapshotter(maqs: maqs)              // keep one; pictures are drawn one at a time
let valley = BoundingBox(minLon: 12.21, minLat: 46.08, maxLon: 12.29, maxLat: 46.13)
let around = EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12)
Task {
    let picture = try await snapshotter.snapshot(MapSnapshotRequest(
        frame: .bounds(valley, insets: around), size: CGSize(width: 320, height: 200), scale: 3, lines: map.lines))
    print(picture.image.size, picture.isComplete)             // false: some tiles could not be had; ask again later
}

// When the user erases the app's data: MapLibre's tile cache, which every map of the process shares.
Task { try await map.clearTileCache() }                       // throws MapError.tileCacheNotCleared if MapLibre fails

struct MapScreen: View {
    let map: MaqsMap
    var body: some View {
        MaqsMapView(map: map)
            .ignoresSafeArea()
            .overlay(alignment: .bottomLeading) { MapAttributionView(map: map).padding() }
    }
}
```

Inside an installed region the map draws everything from the downloaded files and sends no tile request, even with signal; elsewhere it streams the `sources.json` provider's tiles, and with no network it shows what it cached earlier. Installing or removing a pack changes what it draws without a new view. The map draws only the layers the `Maqs` configuration names: the basemap always, land cover under it with `.landcover`, hillshade with `.terrain`, the overlays with `.trails` and `.places`. A 429 from the provider pauses online tiles for at least a minute, and `onlineTilesPaused` says so. What the map cached shows the areas it showed; `clearTileCache()` erases it through MapLibre, for every map of the process, and leaves the installed packs and the tiles a map is drawing. Tiles that are on their way at that moment are drawn and not kept.

The app draws its own controls: the map hides MapLibre's compass, logo and attribution button, and `follow(_:)`, `resetNorth()`, `setPitch(_:)`, `zoom(by:)`, `pan(by:)` and `show(_:)` are there for the app's buttons, hardware keys and screens without touch. Zooms and pans add up when they come faster than the map moves. Under Reduce Motion these calls and a change of `contentInsets` jump instead of gliding; only `follow(_:)` still glides, because MapLibre cannot be told otherwise. Keep the `MaqsMap` for as long as its screen lives, and show it in one view at a time: a view that goes away and comes back, as in a scrolling list, starts where the last one looked, or where it was going. `connectivity` and `uninstalledRegion` tell the app when to offer a download, and `credits` lists the sources the map draws, which `MapAttributionView` shows. Set `contentInsets` to the room your chrome takes, and count the status bar and the home indicator in when the map runs under them.

A line can be several runs drawn as one, `MapLine(id:segments:)`, so the active line can be every stretch of a sight line that is in view. A solid line can have a `color`, a `width` from 1 to 20 points and no casing; without them it takes the map's own look, the accent for the active line and grey for the others. A line's own colour stays when the line is active, and a colour with a light and a dark variant follows the scheme.

What lies under a line, and how a hidden line looks, is the same for all lines and tracks of a map: `MapConfiguration`'s `lineLook`. A `MapLineLook` says how much wider than the line its casing, the thin edge under the casing (light) and the glow (dark) are, how opaque the edge and the glow are, how wide and opaque a hidden line is, and with `liesUnderLabels` whether the names on the map are drawn over the lines. Without one the map keeps its own look. `map.configuration.lineLook = MapLineLook(edgeMargin: 5.5, edgeOpacity: 1, hiddenWidth: 5, liesUnderLabels: true)` gives a line an edge of 0.75 points a side, a wider hidden line and readable road names. It can change while the map shows, still pictures follow their own configuration's, and a legend's strokes have it too.

A `MapTrack` is for a line that grows, such as a recording: give it to `map.tracks` once and append points, also before the map shows or in the background. Only its end is drawn again, while changing a `MapLine` redraws every line whole. `startNewSegment()` leaves a gap where the signal was lost, several maps can show one track, and a tap reports it by its id, as `.track`. `segments` gives the points back, to fit the camera to them for example.

A `MapArea` fills polygons, holes left open: municipalities by a number of the app's, for example. The outlines come from `MaqsData`'s `outline(of:)` or anywhere else; the map knows nothing of area ids. The fill lies above the land cover, the hillshade and the water and below the roads and labels, in the area's `color`, or the accent, at its `opacity` (0.35 unless you say otherwise) times the colour's own. It ends in a hairline of the same colour, enough to tell neighbours of one colour apart. An `edge` draws a line along the outline in a colour, width and dash of its own, under the roads too: `MapArea(id: "a", polygons: polygons, opacity: 0.4, edge: MapArea.Edge(color: .white, width: 2))`. It thins out as the area gets small on the screen, and one a few points across has none (under 8 at a whole zoom). Where neighbours share a border the wider edge covers the other, so a wide edge marks one area among many. Each different pair of a width and a dash is a layer, and there are 16 at most: any further pair is drawn as the nearest of the first 16. Hand over a few thousand areas once; the map keeps the outlines, and changing the colour, opacity or edge of some leaves them alone, while a new or changed outline builds all of them again. A tap reports the one area under it, the topmost where several overlap. VoiceOver doesn't read areas, so say what they mean in your own views.

A marker shows its content inside the package's white circle, or is an image of the app's own: `.artwork(MarkerArtwork(image:selectedImage:anchor:))` is drawn at the image's size and shape, with nothing around it, and stands on its coordinate by its centre or its bottom edge. A side over 256 points is scaled down to that, and an image with a light and a dark variant follows the map's scheme. Where part of the image is only shadow or glow, say so with `withAlignmentRectInsets(_:)`: the rest is what stands on the coordinate and what a tap touches. For an image with a light and a dark variant, set the insets in the asset catalog instead (an image's Alignment), since the copy `withAlignmentRectInsets(_:)` makes no longer follows the scheme. Muted, an artwork is half transparent. Its label is not drawn, only read by VoiceOver. Markers without a rank are drawn in the order of the array, the last on top, and the selected one above them all.

For a legend, `image(of:selected:dark:)` gives the image the map draws for a marker, and `strokes(of:active:dark:)` the strokes it draws for a line, bottom first: each a colour, an opacity, a width, a blur and dashes, in points, along the middle of the line with round caps and joins. Both come from the code that draws the map, in its accent, so a legend made from them cannot disagree with it: `Image(uiImage: map.image(of: MapMarker(id: "hidden", coordinate: here, isHidden: true), dark: colorScheme == .dark))` shows what a muted marker looks like. Draw every stroke you get, since a later version may draw a line with more or fewer.

`movingMarker` is one more marker, for a position that plays back: set it as often as 30 times a second, and only it is drawn again. Give each step the same content, with the same `UIImage`, so the map looks at the image once. It lies above every other marker, takes no taps (`onTap` reports what lies under it), shows no label, and VoiceOver leaves it out, so say where the position is in your own views. It jumps from step to step, and nil removes it. Still pictures don't draw it. For a bubble over it, set `onMovingMarkerPoint`: at most once a frame the map tells you where the marker is in the `MaqsMapView`, as it or the map moves, and nil once it is off the screen or gone.

The user's location can be the app's own image too: set `userLocationImage`, and nil brings MapLibre's blue dot back. It is centred on the location, stays upright however the map turns or tilts, and follows the same rules as an artwork: its own size up to 256 points, the variant for the map's scheme, a shadow kept out of the middle by its alignment insets. It shows no arrow for the heading or course and no ring for an inaccurate location, which the dot does. It can change while the map follows the location.

VoiceOver reaches each marker the map draws, as a button that taps it, or as text when the app sets no `onTap` or makes the marker with `readsAsText: true`, for one it does nothing with, labelled with its `accessibilityLabel`, else its label, else the number or plate it shows, else its id.

`isInteractive = false` makes a map nobody can move, for a list row for example: touches go to what lies behind it, `onTap` and `onLongPress` stay silent, VoiceOver reads its markers as text, and the app's calls still move it. The licences ask for the credits on that map too. `MapAttributionView` still takes taps there, as a view of its own; where touches can't reach it either, under `allowsHitTesting(false)` for example, show every one of `credits` or put them one tap away.

`gestures` says which gestures move the map: `.pan`, `.zoom`, `.rotate` and `.tilt`, all of them at first. Taps, long presses, following and the app's own calls work whatever it says. A gesture that is off is off in the others too: without `.pan` a pinch zooms about the middle of the map and doesn't drag it, without `.rotate` the end of another gesture doesn't snap the map to north, and without `.zoom` VoiceOver can't zoom either. `isInteractive = false` still switches off everything.

`MapSnapshotter` draws still pictures: a `MapSnapshotRequest` says where to look (a centre and a zoom, or a box with room around it), the size in points and pixels per point, light or dark, and which areas, lines and markers to draw. They look as on a map where none is active or selected, so give the line that matters a `color`; a track goes in as a `MapLine` of its `segments`, and a line in several colours as several lines end to end. The trails and places of the installed regions are not drawn. The credits are written along the bottom, unless the request's `drawsCredits` is false or the picture is too small for them (today's fit on 150 by 120 points, or on 210 by 80); whenever the picture's own `drawsCredits` is false, show its `credits` beside it. `point(for:)` says where a coordinate is, for drawing on top. A picture inside an installed region needs no network. Where a tile could not be had the picture is still drawn, with a hole and `isComplete` false; a custom style's own remote source that can't be reached makes it fail instead, as running out of time or a cancelled task does. A call never takes longer than its `timeout` (15 s), the wait behind other pictures included. Ask while the app is in the foreground, for the size the picture is shown at: the largest, 4,096 pixels a side, takes some 200 MB while it is made. For a widget, draw it in the app and give the extension the image.

A custom style needs a vector source named `basemap`, a vector source named `landcover` for land cover, and a `raster-dem` source named `terrain` for hillshade; the package fills in the tiles, fonts and sprite. Any other source in it is fetched by MapLibre directly, so it needs the network even inside an installed region. [`docs/architecture.md`](docs/architecture.md#map) has the contract and the design rules, and ADR 0017 in [`docs/decisions.md`](docs/decisions.md) has the reasons.

`MaqsUI` never asks for location permission. An app that shows the user's location sets `NSLocationWhenInUseUsageDescription` in its Info.plist and asks for permission itself, with `CLLocationManager.requestWhenInUseAuthorization()`, before it sets the map's `userLocation` to `.system`; `.provided` shows the fixes the app passes to `provide(_:)` instead, the last one also in a view that comes later. One prompt can still come from MapLibre: if the app's Info.plist declares `NSLocationTemporaryUsageDescriptionDictionary` with an `MLNAccuracyAuthorizationDescription` purpose, MapLibre may ask for temporary full accuracy.

`swift build` and `swift test` run from a clean checkout: the tests read the `test` region's files committed under `Tests/MaqsTestSupport/Fixtures/`. `scripts/update-fixtures.sh` rebuilds them with the pipeline, writes the pipeline's terrain and data-layer values that the Swift tests compare against, and refreshes the copy of `sources.json` bundled in the package. The map's glyphs, sprite and default styles under `Sources/MaqsUI/MapAssets/` come from pinned VersaTiles releases through `scripts/update-map-assets.sh`. `swift test` on macOS runs the map's pure tests; the tests that draw a map or need UIKit, such as those of the marker images, run on the iOS Simulator, with the command in [`CONTRIBUTING.md`](CONTRIBUTING.md).

## Demo app

`Examples/MaqsDemo` is a small SwiftUI app for iOS 18. It uses the four products through the local package and nothing else. Open `Examples/MaqsDemo/MaqsDemo.xcodeproj` in Xcode and run it on a simulator. For a device, pick your own team under Signing, since the project names none, and change the bundle id to one your team can sign. CI builds it and runs its unit tests, `MaqsDemoTests`, which check the sight line's maths and the strings the demo stores for the packs it installs again after a relaunch:

```sh
xcodebuild -project Examples/MaqsDemo/MaqsDemo.xcodeproj -scheme MaqsDemo -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
xcodebuild -project Examples/MaqsDemo/MaqsDemo.xcodeproj -scheme MaqsDemo -destination 'platform=iOS Simulator,name=iPhone 17' CODE_SIGNING_ALLOWED=NO test
```

Before a package release, walk through it by hand on a simulator and on a device:

1. Online map. The map opens over Friuli-Venezia Giulia with VersaTiles tiles, the credits at the bottom. The buttons at the top right show and follow your location, turn the map north and start a growing track. The first tap on the location button brings up the system's permission prompt, which the app asks for.
2. Download a region. Regions lists the latest data release. Download `friuli-venezia-giulia` and watch the progress in its row. Its basemap, land cover, terrain, trails and places download, and the row shows their size from the live manifest (about 230 MB in `data-2026-10`, which had no land cover). When the map's centre is over a region that is not installed, a banner offers it.
3. Relaunch. Start downloading `friuli-venezia-giulia`, stop the app from Xcode and launch it again: the row shows the download's progress again, or Installed.
4. Airplane mode. On a device with the region installed, turn on airplane mode. The offline banner appears, and inside the region the map still draws everything from the downloaded files; outside it, you only see what the map cached earlier. The simulator shares the Mac's network and cannot go offline by itself. Launch it there with the argument `-onlineTiles NO` instead: the package then hands out no online source, and the map draws only from the installed files.
5. Trail search. Trails searches the installed regions by number, name or place. The trail you pick is drawn in the accent colour and shown whole. Tap a trail on the map to open its record.
6. Places along a bearing. Sight line starts at the map's centre, marked with a pin the demo draws itself, in one look for light and one for dark. Move the bearing slider: the line is solid where the ground is in sight, dashed where it isn't and broken where elevations are missing, and the places near it show as markers, greyed out unless they are in sight. The sheet lists each place as in sight, out of sight or elevation unknown, says under the profile why elevations are missing (rate limited, network failure, request cap or no data), and says why when there is no line at all. With `-onlineTiles NO` and no region installed under the line, every elevation is missing for lack of data.
7. Elevation profile. The same sheet charts the ground along the line.
8. Growing track. The round record button at the top right starts a synthetic recording that gets a point every tenth of a second, with a gap every 150 points; switch between light and dark while it runs. Launched with `-trackPoints 30000`, the demo starts with that many points already there. In Instruments, the `track append` interval (os_signpost, subsystem `com.lucavallin.maqs`) shows what each point costs.
9. Share picture. The button under the round record button draws the middle of the map as a still picture, with the lines, the growing track and the credits on it, and opens it with a share button; do it in light and in dark, and once in airplane mode outside the installed region, where the sheet says that parts are empty.
10. Filled areas. With a region installed that has areas, a button under the picture button fills every municipality in one of five colours by the length of its roads, and a tap names the one under it. No release has areas yet: until then launch the demo on a simulator with `-boundaries <path>` and the path of a `<region>-boundaries.v1.sqlite` built locally.
11. Accessibility. On the device, repeat steps 1, 5 and 6 with VoiceOver and the screen curtain on, then once at the largest accessibility text size: every control and marker is read, and the bottom bar shows its symbols only. Then start the growing track, open Sight line and move VoiceOver onto the marker of a place: it stays there while the track grows, and a swipe goes on to the next one.

## Architecture

Two halves joined by one contract: the file formats and the manifest in
[`docs/data-format.md`](docs/data-format.md). The pipeline writes them, the
package reads them, and neither knows anything else about the other.
[`docs/architecture.md`](docs/architecture.md) is the authoritative version of
this section.

### The pipeline

```mermaid
flowchart LR
    subgraph sources["Sources (no planet download)"]
        VT["VersaTiles planet archives<br/>basemap (Shortbread), land cover, terrain<br/>— remote range requests"]
        GF["Geofabrik extracts<br/>a region's own and its neighbours'<br/>— downloaded once into .cache/"]
    end

    subgraph pipeline["pipeline/ — Python, pinned CLIs"]
        Tiles["steps/tiles.py<br/>versatiles cuts the region's box"]
        Osm["osm/extract.py<br/>osmium tags-filter + extract"]
        Trails["trails/ — OSM route=hiking,<br/>merged by source priority"]
        Places["places/ — peaks, passes, huts,<br/>settlements, with a rank"]
        Curv["curvature/ — per-way score,<br/>corners, junctions"]
        Bounds["boundaries/ — administrative areas,<br/>cut at the shore, and their roads"]
        Out["sqlite_out.py · overlay.py (tippecanoe)<br/>validate.py · report.py"]
    end

    subgraph release["GitHub Release data-YYYY-MM"]
        Files["region-layer.v1.pmtiles / .sqlite<br/>base packs"]
        Manifest["manifest.json<br/>sizes, SHA-256, tag-pinned URLs"]
    end

    VT --> Tiles --> Out
    GF --> Osm --> Trails & Places & Curv & Bounds --> Out
    Curv --> Bounds
    Out --> Files
    Out -- "build-report.json per region" --> Manifest
```

- **Tile layers** (basemap, land cover, terrain, and optional HD terrain) are
  cut from VersaTiles' planet archives by remote range requests: no planet ever
  lands on the runner (ADR 0004).
- **Data layers** (trails, places, curvature, boundaries) read the
  region's Geofabrik extract (or several, merged), filtered and cut with osmium, then parsed with
  pyosmium. Each writes one SQLite file with an R\*Tree; all but
  curvature add an FTS5 index, and trails and places a vector overlay for the map.
- **Every output is validated** before it is reported, and every build writes
  a `build-report.json`: what was built, from what, with which tools. The
  manifest is assembled from the reports; `release.py` checks every asset
  before anything is published.
- **Regions** are entries in `config/regions.yaml`, loaded and checked by
  `pipeline/src/maqs/config.py` and against `config/schemas/regions.schema.json`,
  which refuses a misspelled key. `test` is a small box around Nevegal that builds
  every layer in under five minutes and is never published.

### The package

```mermaid
flowchart TB
    App["The app"]
    Core["MaqsCore<br/>catalog · verified installs · online sources"]
    Terrain["MaqsTerrain<br/>elevation · profiles · line of sight · panorama"]
    Data["MaqsData<br/>trails · places · roads and corners · areas"]
    UI["MaqsUI (iOS)<br/>the map · tile gateway · credits"]
    PM["MaqsPMTiles (internal)<br/>bounds-checked PMTiles v3 reader"]
    ML["MapLibre Native<br/>(only MaqsUI imports it)"]

    App --> Core & Terrain & Data & UI
    UI --> Core
    UI --> PM
    UI --> ML
    Terrain --> PM
    App -- "installed file URLs,<br/>online sources" --> Terrain
    App -- "installed file URLs" --> Data
```

| Module | Imports |
|---|---|
| `MaqsCore` | system frameworks only: Foundation, CryptoKit, Observation, Synchronization, os |
| `MaqsTerrain` | Foundation, CoreLocation, CoreGraphics, ImageIO, os; and `MaqsPMTiles` |
| `MaqsData` | system frameworks only: Foundation, SQLite3, CoreLocation, os |
| `MaqsUI` | MapLibre Native (the only module in `Sources/` that imports it, enforced in CI); `MaqsCore` and `MaqsPMTiles`; Foundation, SwiftUI, UIKit, Observation, CoreGraphics, CoreLocation, Network, CryptoKit, Synchronization, os |
| `MaqsPMTiles` | internal target, `package` access only: Foundation, Compression, Synchronization |

Dependencies point one way. `MaqsTerrain` and `MaqsData` import nothing from
`MaqsCore`: the app hands them the file URLs of an installed pack, so an app
can link `MaqsData` alone. Every reader is an actor or a `Sendable` struct over
a connection; `@MainActor` appears only on SwiftUI-facing state (`MaqsState`,
`MaqsMap`).

## Repository guide

Every directory and file, and what it does. The map's glyph and sprite files
and the binary test fixtures are listed by folder.

### Top level

```
maqs/
├── Package.swift            # the Maqs package: four products, the internal MaqsPMTiles, MaqsTestSupport, MapLibre
├── Package.resolved         # MapLibre Native's pinned revision
├── Sources/                 # the package's modules (below)
├── Tests/                   # the package's tests and the committed test-region fixtures (below)
├── Examples/MaqsDemo/       # a small SwiftUI app over the four products (below)
├── pipeline/                # the Python data pipeline (below)
├── config/                  # regions.yaml, sources.json, the JSON Schemas of both and of
│                            #   manifest.json (below)
├── scripts/                 # fixture, golden and map-asset generators (below)
├── docs/                    # architecture, data format, decisions, specs and plans
├── .github/workflows/       # swift.yml, pipeline.yml, claude-config.yml, build-maps.yml (see Continuous integration)
├── .github/rulesets/        # the GitHub rulesets for main and the v* tags, as applied
├── .github/dependabot.yml   # weekly, grouped update pull requests for the Swift package, the pipeline and the actions
├── .github/ISSUE_TEMPLATE/  # the bug report and feature request templates, beside pull_request_template.md and
│                            #   CODEOWNERS
├── .gitignore               # Xcode and Swift build output, .cache/, dist/, Python caches, machine-local tool state,
│                            #   environment files, private keys, certificates and provisioning profiles
├── .gitleaksignore         # findings of the secret scan that are not secrets, by fingerprint, with the reason
├── README.md                # this file
├── CONTRIBUTING.md          # the commands for the pipeline and the package; how to propose a change
├── SECURITY.md              # how to report a vulnerability
├── DATA_LICENSE.md          # the data's licences and credits, checked at the sources; every release page prints them
└── LICENSE                  # Apache-2.0, for the code
```

### `Sources/MaqsCore/` — discovery, downloads, installs

```
MaqsCore/
├── Maqs.swift                     # the entry point: one instance per process; the catalog, installs, removals,
│                                  #   installed packs, online sources, the background-session hand-off
├── Maqs+ProgressThrottle.swift    # which download progress reaches the state: rising, at most one value per
│                                  #   256 KiB and per 100 ms
├── MaqsState.swift                # the observable face for SwiftUI, written only on the main actor
├── MaqsVersion.swift              # the version sent in the User-Agent
├── Logging.swift                  # the module's os.Logger, and the signposts of an install's verify and move
├── MaqsError+CaseDescription.swift # an error as a public log line shows it: its case, no file or pack name
├── Duration+Seconds.swift         # a Duration as a TimeInterval, for the cache-age checks
├── DecodingError+FieldDescription.swift # a decoding failure as its field path and reason, never the content
├── MaqsCore.docc/MaqsCore.md      # the DocC landing page: what the module does, and its public types by topic
├── Catalog/CatalogBuilder.swift   # derives the catalog from the manifest, the layers and the installed packs
├── Install/
│   ├── Installer.swift            # one pack: download every file (two at once), verify size and SHA-256, move
│   │                              #   into place, write pack.json last, sweep what the record no longer names
│   └── FileHash.swift             # streaming SHA-256, 1 MiB at a time, each chunk freed before the next read
├── Manifest/
│   ├── Manifest.swift             # manifest.json as published (manifest_version 1); internal
│   └── ReadableVersions.swift     # the client half of the compatibility rule
├── Network/
│   ├── DownloadSession.swift      # delegate-driven URLSession downloads with async callers, background-capable
│   ├── HTTPClient.swift           # document fetches that always ask, with If-None-Match, so an unchanged
│   │                              #   document costs no body
│   ├── HTTPSOnlyRedirects.swift   # the document fetches follow a redirect only to another https URL
│   ├── ManifestClient.swift       # fetches, validates and caches manifest.json; a failure keeps the cache
│   ├── SourcesClient.swift        # sources.json: cached first, the bundled copy as the fallback
│   ├── SourcesDocument.swift      # strict decoding of sources.json: HTTPS, known hosts only, the schema's promises
│   └── TransferError.swift        # why one transfer did not complete
├── Storage/
│   ├── StorageLayout.swift        # every path under the storage root; nothing else builds a path
│   ├── PackStore.swift            # the storage root: out of backups, pack.json, atomic moves
│   ├── FileProtection.swift       # marks a file readable while the phone is locked
│   ├── PackRecord.swift           # pack.json: one pack's installed files by relative path, a region's
│   │                              #   names and box
│   ├── UnsupportedFormatVersion.swift # a pack.json or .meta.json in a format a newer package wrote
│   └── CachedDocument.swift       # a fetched document and its metadata, written atomically
├── Public/                        # the types the API takes and returns
│   ├── MaqsConfiguration.swift    # what the app says once: layers, user agent, storage, background session,
│   │                              #   online tiles on or off
│   ├── MaqsError.swift            # every error MaqsCore throws, by subsystem, with recovery text
│   ├── RefreshPolicy.swift        # when a cached manifest or sources.json is good enough
│   ├── Layer.swift                # a data layer of a region pack, as the manifest names it
│   ├── PackID.swift               # a region or a base pack
│   ├── PackState.swift            # where a pack is in its install lifecycle
│   ├── DownloadNetwork.swift      # which networks an install may download over: any, or no metered one
│   ├── DownloadProgress.swift     # bytes received and expected, over every file of a pack
│   ├── DiskUsage.swift            # bytes the package keeps on disk
│   ├── InstalledPack.swift        # an installed pack's files per layer, downloaded or bundled by the app,
│   │                              #   and a region's names and box
│   ├── InstalledFile.swift        # one file of an installed pack, for MaqsTerrain and MaqsData to open
│   ├── OnlineSources.swift        # the online tile providers from sources.json, per layer, in priority order
│   ├── TileSource.swift           # one provider entry of sources.json, verbatim
│   ├── Catalog.swift              # what the latest release offers, filtered to the app's layers, against what
│   │                              #   is installed
│   ├── PackSummary.swift          # one region or base pack as the catalog shows it, and how much of
│   │                              #   it is installed
│   ├── PackStatus.swift           # an installed pack against the latest release: not installed, installed,
│   │                              #   update available, partially installed
│   ├── LayerAvailability.swift    # what the latest release offers for one layer of one pack
│   ├── Attribution.swift          # a credit the data requires, from the manifest
│   └── BoundingBox.swift          # a WGS 84 box, longitude first as in the data files
└── Resources/sources.json         # the bundled fallback: a byte copy of config/sources.json, checked by CI
```

### `Sources/MaqsTerrain/` — elevation and line of sight

```
MaqsTerrain/
├── Terrain.swift                  # the actor: elevation at a point, along a route, on a grid, along a profile;
│                                  #   tiles from installed archives first, then online
├── Terrain+Visibility.swift       # visibility(of:from:): visible, hidden (with where), unknown, out of range
├── Terrain+Panorama.swift         # panorama(from:bearings:bands:): the highest ridge per distance band across a
│                                  #   fan, read in bounded chunks of samples
├── TerrainVersion.swift           # the version in the User-Agent; CI checks it equals MaqsCore's
├── Logging.swift
├── MaqsTerrain.docc/MaqsTerrain.md # the DocC landing page: what the module does, and its public types by topic
├── Geodesy/Geodesy.swift          # great-circle geometry on the mean-radius sphere
├── PMTiles/PMTilesError.swift     # why a PMTiles file could not be read (damaged, truncated, not PMTiles)
├── Providers/
│   ├── TileProvider.swift         # the provider protocol; online failures are values, local errors are thrown
│   ├── LocalTileProvider.swift    # tiles from an installed PMTiles archive
│   ├── OnlineTileProvider.swift   # a terrarium source online: identifying User-Agent, HTTP cache and its
│   │                              #   clearing, no cookies, four requests at once, one request per tile however
│   │                              #   many callers want it
│   ├── CachePass.swift            # whether a call may still keep its tiles: a clear of the caches ends that
│   ├── SameOriginRedirects.swift  # online tiles follow a redirect only to the same scheme, host and port
│   ├── AsyncLimiter.swift         # at most N bodies at once, in arrival order, cancellable while waiting
│   └── CoolDown.swift             # the pause after a 429: 60 s, doubling to 900 s
├── Public/
│   ├── TerrainConfiguration.swift # archives, the online source, the user agent, the cache sizes, the
│   │                              #   directory of the online tiles
│   ├── OnlineTerrainSource.swift  # an online source, checked once: HTTPS, the right host, sane zooms
│   ├── Observer.swift             # where the eye is, and how high above the ground or sea
│   ├── SightTarget.swift          # something to look at, with its elevation when known
│   ├── Visibility.swift           # the answer for one target, with the horizon of a hidden one
│   ├── VisibilityOptions.swift    # range, margin, target clearance, the Earth model
│   ├── EarthModel.swift           # curvature drop with refraction folded in (k = 0.13)
│   ├── ProfileOptions.swift       # profile spacing and the Earth model
│   ├── ElevationProfile.swift     # the samples along a profile, with the apparent elevation
│   ├── ElevationSample.swift      # an elevation, or why there is none
│   ├── ElevationGrid.swift        # samples on a regular grid
│   ├── Panorama.swift             # PanoramaBearings and the panorama's columns and ridges
│   ├── TerrainArea.swift          # a box of at most two degrees a side
│   ├── TerrainError.swift         # bad input or a damaged file, never a network failure
│   └── ZoomBands.swift            # coarser zooms with distance (z12 near, z9 beyond 40 km)
└── Tiles/
    ├── TileKey.swift              # an XYZ tile address
    ├── WebMercator.swift          # tile arithmetic, mirroring the pipeline's
    ├── Terrarium.swift            # metres = (R × 256 + G + B / 256) − 32768
    ├── TerrariumDecoder.swift     # WebP or PNG to an elevation tile through ImageIO
    ├── ElevationTile.swift        # a decoded tile, sampled with the pipeline's bilinear rule
    └── TileCache.swift            # the bounded LRU of decoded tiles, keyed by provider and tile
```

### `Sources/MaqsData/` — trails, places, roads, areas

```
MaqsData/
├── Trails/
│   ├── Trails.swift               # search and lookup over the installed trails files
│   ├── TrailSearch.swift          # the three tiers: exact number or name, numbers inside a ref, full text
│   └── TrailRows.swift            # the trails SQL and row decoding
├── Places/Places.swift            # places in a bearing cone, in an area, by name (FTS5), by id
├── Roads/
│   ├── Roads.swift                # segments near a position, by way id, and the bends ahead
│   ├── Roads+Track.swift          # the roads a recorded track followed, in pieces that let other calls in between
│   ├── SegmentRows.swift          # the segments SQL and row decoding
│   ├── LookaheadWalk.swift        # the walk behind cornersAhead: junction to junction, the likeliest branch
│   ├── LookaheadWalk+Branches.swift # the junction points on a segment and the branches found at each
│   ├── LookaheadWalk+Bends.swift  # the line of the road walked, and the bends on it
│   ├── LookaheadWalk+ForkRule.swift # the likeliest branch: same ref, name or highway, then the smallest turn
│   └── ForkTags.swift             # a segment's ref, name and highway as the fork rule compares them
├── Matching/
│   ├── MatchModel.swift           # what makes a road likely: the formulas and their weights
│   ├── RoadGraph.swift            # the roads near a fix and those that meet at a junction, kept between fixes
│   ├── RoadGraphSearch.swift      # the way along the roads from one place to another, and how long it is
│   ├── MatchState.swift           # what the fixes so far say, one step per fix, and the answer
│   └── TrackMatcher.swift         # the likeliest way through a whole track, and the stretches of road on it
├── Areas/
│   ├── Areas.swift                # the areas a position is in, by id, level or name; outlines, road lengths
│   ├── Areas+Covered.swift        # how much of each area's road a set of stretches covers
│   └── AreaRows.swift             # the boundaries SQL, row and outline decoding, and the order of areas
├── Curvature/
│   ├── Curvature.swift            # the pipeline's corner formula, for a recorded track
│   └── BendFinder.swift           # the bends of a line and how tight they are, by its turn per metre
├── Geometry/
│   ├── Geodesy.swift              # great-circle geometry on the pipeline's sphere
│   ├── PolygonContains.swift      # the point-in-outline test, exact on a border two areas share
│   └── Polyline6.swift            # decoding the files' encoded polylines
├── Store/
│   ├── SQLite.swift               # read-only immutable connections: no locks, no journal, no -wal or -shm
│   ├── Statement+Ranking.swift    # the rows with the highest values, sorted here and not by SQLite
│   ├── ReadBudget.swift           # the most one call may read, keep and do, whatever a file holds
│   ├── LayerFile.swift            # opening a layer file and checking its metadata, tables and schema version
│   └── FullText.swift             # the FTS5 rule every search shares: quoted words, the last a prefix, ss and ß
├── Logging.swift
├── MaqsData.docc/MaqsData.md      # the DocC landing page: what the module reads, and its public types by topic
└── Public/                        # the value types the readers return
    ├── Trail.swift · TrailSummary.swift · TrailID.swift · TrailDifficulty.swift · GeometryStatus.swift
    ├── Place.swift · PlaceID.swift · PlaceKind.swift · PlaceInCone.swift · BearingCone.swift · QueryArea.swift
    ├── RoadSegment.swift · NearbySegment.swift · RoadPosition.swift · RoadBranch.swift · OneWay.swift
    ├── TravelDirection.swift · Lookahead.swift · PathStep.swift · Fork.swift · UpcomingBend.swift
    ├── UpcomingCorner.swift
    ├── RoadMatcher.swift · PositionFix.swift · RoadMatch.swift
    ├── MatchedTrack.swift · RoadStretch.swift · CoveredRoads.swift
    ├── Area.swift · AreaOutline.swift
    ├── Corner.swift · Turn.swift · CurvatureAnalysis.swift
    └── QueryError.swift           # why a reader could not open its files or answer; names files, never paths
```

### `Sources/MaqsPMTiles/` — the shared reader (internal)

```
MaqsPMTiles/
├── PMTilesArchive.swift           # positioned reads on one descriptor; every offset and length checked first
├── PMTilesHeader.swift            # the 127-byte header and the compressions decoded
├── Directory.swift                # directory entries and leaf pointers
├── TileID.swift                   # Hilbert-curve tile ids
├── Gzip.swift                     # gzip members and CRC-32
└── PMTilesReadError.swift         # why a read failed; MaqsTerrain maps each case to its public error
```

### `Sources/MaqsUI/` — the map (iOS)

```
MaqsUI/
├── MaqsUI.swift                   # the module's name, for the package test
├── MaqsUI.docc/MaqsUI.md          # the DocC landing page: what the map draws on iOS, what drops out on macOS, and
│                                  #   its public types by topic
├── Map/
│   ├── MaqsMap.swift              # the map's model: style, lines, tracks, markers, overlays, camera, location, taps,
│   │                              #   connectivity, credits; the first one in a process sets up the gateway
│   ├── MaqsMap+Packs.swift        # reads the packs, their archive headers and the online sources; the offer
│   ├── MaqsMap+Style.swift        # builds the light and dark styles off the main actor; credits, gateway set-up
│   ├── MaqsMap+TileCache.swift    # clearTileCache(): erases MapLibre's tile cache, which every map shares
│   ├── MaqsMap+ZoomPan.swift      # zoom(by:) and pan(by:), for buttons, keys and screens without touch
│   ├── MaqsMap+Legend.swift       # image(of:) and strokes(of:): a marker and a line as the map draws them, for a legend
│   ├── MaqsMapView.swift          # the SwiftUI view; light or dark style by the environment; no ornaments
│   ├── MaqsMapView+Coordinator.swift # owns the MapLibre view: styles, camera, location, content, its delegate
│   ├── MaqsMapView+Markers.swift  # the markers in the loaded style, set only when they change, with their images
│   ├── MaqsMapView+MarkerOrder.swift # has MapLibre put the markers in order again once a tile of theirs may have come
│   ├── MaqsMapView+Taps.swift     # taps, long presses and the markers VoiceOver reads, with what lies there
│   ├── MaqsMapView+ZoomPan.swift  # moves the camera for them, quick calls adding up
│   ├── CameraTarget.swift         # where a zoom or a pan ends: the maths of a pan in points
│   ├── ViewStart.swift            # what a new view of a map starts with, and where a running camera move goes
│   ├── MapSnapshotter.swift       # still pictures: MapLibre's snapshotter with a map's style, one at a time
│   ├── SnapshotCamera.swift       # where a still picture looks: fitting a box, a coordinate's place on it
│   ├── SnapshotQueue.swift        # the turns of the pictures of the process; a value waited for once
│   ├── SnapshotStages.swift       # how far a picture got and when, for the log line of one that failed
│   ├── SnapshotStyleFile.swift    # the temporary file a picture starts from: where letters and icons are
│   ├── AreaLayer.swift            # the areas in the loaded style: the outlines when they change, else states and edge layers
│   ├── TrackLayers.swift          # the growing tracks in the loaded style: a source and its layers per chunk
│   ├── MovingMarkerLayer.swift    # the one moving marker in the loaded style: a move sets one point, not its image
│   ├── StyleLoadState.swift       # which style MapLibre is handed, and what a load or a failure changes
│   ├── OrnamentlessMapView.swift  # MapLibre's view without its ornaments in the accessibility tree, with the
│   │                              #   markers in it; the switch that lets touches pass it by
│   ├── MapNetwork.swift           # MapLibre's network set-up, once per process, before the first map view; the
│   │                              #   call that clears MapLibre's tile cache, only after it, and keeps it shut until
│   │                              #   the tiles on their way have come
│   ├── MapInputs.swift            # the online sources and installed packs turned into the style's templates, the
│   │                              #   gateway's routing table, the overlay sources and the credit inputs; each
│   │                              #   archive's zoom range and bounds
│   ├── LocationImageView.swift    # the user's location as the app's own image, set and changed while following
│   ├── ProvidedLocationManager.swift # the location the app passes itself (.provided); never asks permission
│   └── Connectivity+Monitor.swift # connectivity from NWPathMonitor
├── Gateway/
│   ├── TileGateway.swift          # answers MapLibre's tile requests: an installed archive, the network, or,
│   │                              #   when that cannot answer, a region's border or a base pack
│   ├── GatewayState.swift         # the decisions: templates, whether online is allowed, the pause; the
│   │                              #   count of loads under way
│   ├── TileTag.swift              # the ETag of the gateway's own answers, so MapLibre keeps a tile it has
│   ├── SnapshotTiles.swift        # what a still picture is told for a tile or a glyph file that cannot be had, and
│   │                              #   how many tiles it is missing
│   ├── TileRouter.swift           # which installed file serves a tile, and which to try without a network
│   ├── TileTemplates.swift        # which requests are tiles, of which layer, by exact template match; each
│   │                              #   tile's URL
│   └── RateLimitPause.swift       # the pause after a 429
├── Style/
│   ├── StyleAssembler.swift       # the one style JSON the map loads: base style, sources, overlays, content
│   ├── StyleAssembler+Snapshot.swift # that style for a still picture: the content in it, its URLs marked
│   ├── MapPalette.swift           # the package's own colours, light and dark, for the style and the markers
│   ├── AreaPaint.swift            # how the areas are drawn: the colours' expressions, the layers and the width of the edges
│   ├── LinePaint.swift            # how the app's lines are drawn besides the look the app sets: the widths, the
│   │                              #   dashes, and a legend's strokes from the values the style writes
│   ├── StyleInputs.swift          # what the assembler takes besides the base style: tile templates, overlay
│   │                              #   files, the content style
│   └── BundledAssets.swift        # the glyphs, sprite and default styles in the bundle
├── Content/
│   ├── AreaOutline.swift          # an area's rings as they are drawn, and whether a tap lies in them
│   ├── AreaFeatures.swift         # the app's areas: the outlines as GeoJSON with their colours in it
│   ├── AreaLook.swift             # an area's two colours, as its data and its state carry them
│   ├── LineFeatures.swift         # the app's lines as GeoJSON
│   ├── TrackChunks.swift          # a growing track's points in chunks, each as GeoJSON; which ones changed
│   ├── MarkerFeatures.swift       # the app's markers as GeoJSON, ranked or in the app's order
│   ├── MarkerOrder.swift          # when tiles may have mixed up the order of the markers: which ones a view covers
│   ├── MarkerImages.swift         # the markers' images, named by a stable SHA-256
│   ├── AppImage.swift             # an image the app draws itself: its size on the map, its variant for the scheme
│   ├── ImageDigests.swift         # one digest per image instance
│   ├── MovingMarkerPoint.swift    # where the app was last told the moving marker is on the screen
│   ├── MarkerAccessibility.swift  # the drawn markers read back for VoiceOver
│   ├── TapRuns.swift              # the map's own layers a tap asks MapLibre about, in runs by source
│   └── GeoJSONInput.swift         # input hygiene for areas, lines and markers; the one coordinate check
├── Attribution/
│   ├── Credits.swift              # the credits for the layers being drawn
│   ├── CreditsLabel.swift         # the credits written on a still picture
│   ├── MapAttributionView.swift   # the credits view the app places in its chrome
│   └── RegionOffer.swift          # the region to offer for the map's centre
├── Public/                        # MapConfiguration, MapStyle, MapArea and its Edge, MapLine and its Stroke, MapLineLook, MapTrack,
│                                  #   MapMarker, MarkerContent, MarkerArtwork, MapOverlays, OverlayFeature, MapTap, MapHit,
│                                  #   MapGestures, MapCamera, FollowMode, UserLocationMode, Connectivity, MapCredit,
│                                  #   MapError, PointOfInterest, MapSnapshotRequest and MapSnapshot
├── Logging.swift
└── MapAssets/                     # generated by scripts/update-map-assets.sh from pinned VersaTiles releases
    ├── glyphs/noto_sans_{regular,bold}/ # the label glyph ranges the styles use
    ├── sprite/base{,@2x}.{json,png}     # the icons
    ├── styles/default-{light,dark}.json # the package's muted default styles
    └── LICENSES.md                # the assets' licences
```

### `Tests/` — the package's tests

Swift Testing. The tests read the `test` region's outputs committed under
`Tests/MaqsTestSupport/Fixtures/` and stub every network request: no test needs
the network or Python. The map's tests that draw run on the iOS Simulator.

```
Tests/
├── MaqsTestSupport/                # a test-only target the test targets share
│   ├── Sources/                    # Fixtures (the committed outputs), StubServer (scripted HTTP),
│   │                               #   StubGate (a held response), PMTilesWriter, GzipMember, SHA256Hex,
│   │                               #   TemporaryDirectory
│   └── Fixtures/                   # the test region: basemap, land cover, terrain, trails, places,
│                                   #   curvature and boundaries files, manifest.json (the data-ci manifest), and the
│                                   #   pipeline's golden values (terrain-golden.json, data-golden.json)
├── MaqsCoreTests/                  # manifest and compatibility, catalog, base packs, storage and the goldens
│   │                               #   of every pack.json and .meta.json shape, downloads, installs (bad
│   │                               #   checksum rejected, atomic), removals, sources, errors, the stub server
│   └── Support/                    # Waiting, ManifestEdits, FixtureRelease
├── MaqsTerrainTests/               # terrarium decoding, Web Mercator, tiles and their cache, local and online
│   │                               #   providers, the limiter and cool-down, sampling and batching, elevation,
│   │                               #   grids, profiles, the Earth model, visibility, the panorama, zoom bands,
│   │                               #   clearing the caches, configuration and errors; FullLookMeasurement
│   │                               #   prints timings
│   └── Support/                    # SyntheticTerrain, GatedTerrain, Golden
├── MaqsDataTests/                  # trails and trail search, places in a cone, in an area and by name, place
│   │                               #   kinds, roads, the lookahead and both matchers, areas, the
│   │                               #   point-in-outline test, covered roads, curvature, bends, polylines, geodesy, files
│   │                               #   removed under an open reader, the limits of a call on crafted files, on
│   │                               #   files with long texts and in time, the order of rows, errors, the synthetic files'
│   │                               #   schema against the fixtures; QueryMeasurement prints timings
│   ├── BendsAhead/                 # the prototype behind docs/superpowers/specs/2026-12-26-bends-ahead-design.md,
│   │                               #   off unless MAQS_BENDS is set: RoadHorizon (the package's bends ahead, and those
│   │                               #   of every way on), RidePlanner and SimulatedRide (made-up trips), DrawnRoads
│   │                               #   (drawn ones), BendsAheadTrial (counts), BendsAheadMeasurement (prints them)
│   └── Support/                    # LayerFileWriter (+Database, +RTree) and LayerFileRows, RoadNetwork,
│                                   #   DrawnLine, SyntheticTrace, the lookahead networks and expectWalk,
│                                   #   Polyline6Encoder, DataGolden
├── MaqsPMTilesTests/               # the archive, directories, tile ids, gzip, against the pipeline's goldens;
│                                   #   the test writer's tile check
└── MaqsUITests/                    # the style assembler, the palette, bundled assets, credits, areas, lines,
    │                               #   growing tracks and markers, marker images and accessibility, the gateway, router and
    │                               #   templates, the pause, region offers, style loads, tap runs, pans, the camera,
    │                               #   the look of the lines, a legend's marker images and line strokes against the map's,
    │                               #   tiles and queue of still pictures; on the
    │                               #   simulator, real MapLibre views (loading, content, camera, attribution),
    │                               #   the tiles MapLibre cuts for the markers
    │                               #   and still pictures behind a network tripwire, and MapLibre's tile cache cleared;
    │                               #   TrackAppendMeasurement and AreaFillMeasurement print timings
    └── Support/                    # MapHost, TestRegion, NetworkTripwire, AnyTileServer, Pixels, MapPixels,
                                    #   ArtworkPlaces, AccessibilityTree, MapDelegateProxy, Waiting
```

### `Examples/MaqsDemo/` — the demo app

```
Examples/MaqsDemo/
├── MaqsDemo.xcodeproj/            # the project, the shared MaqsDemo scheme, MapLibre pinned as the root's
├── MaqsDemo-Info.plist            # the partial Info.plist (one scene)
├── MaqsDemo/
│   ├── MaqsDemoApp.swift          # one map screen with a few sheets, through the public API only
│   ├── AppDelegate.swift          # hands the background session's events to Maqs
│   ├── Demo.swift                 # the one Maqs, made on first use by the scene or the delegate, and the
│   │                              #   model, made by the scene alone
│   ├── DemoModel.swift            # one Maqs, one map, the readers over the installed files, the sheet
│   ├── RequestedPacks.swift       # the packs asked for whose install has not ended, installed again at launch
│   ├── MapScreen.swift            # the map and the app's own chrome
│   ├── DemoSheet.swift            # the sheets
│   ├── RegionsSheet.swift         # the catalog: download, cancel, remove
│   ├── TrailSearchSheet.swift     # trail search; the chosen trail in the accent
│   ├── TrailRecordSheet.swift · PlaceRecordSheet.swift # a tapped trail's or place's record
│   ├── SightLineSheet.swift       # places along a bearing, the sight line, the profile
│   ├── SightLine.swift            # the stretches in sight and the places near the line, with no UI import
│   ├── SightLine+Map.swift        # the sight line's stretches and places as map lines and markers
│   ├── ObserverPin.swift          # the observer's marker, a pin the demo draws itself
│   ├── AreaFill.swift             # every municipality in one of five colours by its roads; -boundaries <path> adds a file
│   ├── GrowingTrack.swift         # a synthetic recording, a point every 0.1 s, with gaps; -trackPoints <n> starts it
│   ├── SharePicture.swift · SharePictureSheet.swift # a still picture of the map, with a share button
│   ├── ProfileChart.swift         # the ground along the line
│   ├── LocationPermission.swift   # the app asks for location; the map never does
│   ├── LocationButton.swift       # the location button: show, follow the position, the heading, stop
│   ├── LengthFormat.swift         # the one format for distances and elevations
│   ├── SheetButton.swift · OptionalRow.swift · TrailSummaryRow.swift
│   ├── PackSummary+DisplayName.swift · PlaceKind+DisplayName.swift
│   └── Logging.swift
└── MaqsDemoTests/
    ├── AreaFillTests.swift        # the colour each municipality gets, the box around them
    ├── ObserverPinTests.swift     # the observer's pin has a light and a dark variant
    ├── SharePictureTests.swift    # what a picture to share is asked for with
    ├── SightLineTests.swift       # the sight line's maths: what is seen, the stretches, the destination
    └── RequestedPacksTests.swift  # the stored pack strings: the format, malformed entries, duplicates; which install drops a pack
```

### `pipeline/` — the data pipeline

```
pipeline/
├── pyproject.toml · uv.lock · .python-version (3.12)
├── bootstrap.sh                   # installs the pinned CLIs on macOS or Ubuntu 24.04, on Ubuntu each download
│                                  #   checked by SHA-256 and each source clone by commit; --check installs
│                                  #   nothing and prints each tool's version; maqs check-tools checks the pins
├── src/maqs/
│   ├── cli.py                     # maqs build, regions, fetch, propose, check-tools, check-config, manifest,
│   │                              #   previous-manifest, release-check, release-uploads: options, messages,
│   │                              #   exit codes
│   ├── build.py                   # a build run: --region resolved into targets, their steps run in
│   │                              #   layer order, one build report per target
│   ├── config.py                  # loads and validates config/regions.yaml
│   ├── propose.py                 # a new region's entry for regions.yaml, from the extract's own borders
│   ├── surveys.py                 # where Mapterhorn has a better survey than the 30 m world model
│   ├── context.py                 # what every step knows about the current build
│   ├── credits.py                 # the credits of a release page and an overlay, from DATA_LICENSE.md
│   ├── layers.py                  # layer names, schema versions, versioned output names
│   ├── tools.py                   # the only way external CLIs run: logged, pinned, shell-free
│   ├── cache.py                   # downloads into .cache/: identifying User-Agent, streamed, verified, atomic
│   ├── reuse.py                   # takes a tile file from the previous release when its build key is unchanged
│   ├── geometry.py                # polyline6, distances, resampling, circles
│   ├── steps/base.py              # the Step protocol and the runner: the skip rule, validation
│   ├── steps/tiles.py             # basemap, land cover, terrain from VersaTiles by range requests
│   ├── steps/terrain_hd.py        # optional HD terrain from Mapterhorn's regional archives
│   ├── steps/data.py              # what the SQLite steps share
│   ├── osm/extract.py             # Geofabrik input and the per-region osmium cuts
│   ├── osm/terrain_sampler.py     # elevation along a line from the region's own terrain
│   ├── trails/model.py · merge.py · sources/osm.py · step.py
│   │                              # the normalised record, merging by priority, the OSM adapter, the layer
│   ├── places/step.py             # peaks, passes, huts, shelters, settlements with a rank
│   ├── curvature/score.py · step.py # per-vertex radius, per-way score, corners; the layer
│   ├── boundaries/areas.py · coast.py · roads.py · step.py
│   │                              # administrative areas, their parents and simplified outlines; the cut
│   │                              #   at the shore; the roads cut at area borders; the layer
│   ├── sqlite_out.py              # the four SQLite schemas and the one way they are written
│   ├── overlay.py                 # tippecanoe: GeoJSONSeq in, MVT PMTiles out
│   ├── pmtiles_header.py · pmtiles_reader.py # the archive header and metadata, read to validate outputs;
│   │                              #   tile lookup for the terrain sampler and its golden file;
│   │                              #   the walk over every terrain tile's header for validation
│   ├── validate.py                # checks every output before it is reported or released
│   ├── report.py                  # build-report.json
│   ├── manifest.py                # assembles manifest.json from the reports
│   ├── schemas.py                 # JSON Schema validation of manifest.json, sources.json and regions.yaml
│   ├── release.py                 # pre-publish checks and release notes
│   ├── schedule.py                # which regions a scheduled run builds: the third built longest ago
│   ├── map_style.py               # the package's default styles from VersaTiles' styles
│   └── terrain_golden.py · data_golden.py # the values the Swift tests compare against
└── tests/                         # pytest, no network unless --run-network: one test file per module and
                                   #   step, the workflows' shape (pinned actions, least privilege), their
                                   #   plan and guard steps run against stubs and throwaway trees, the
                                   #   bootstrap's digest and commit checks, its tool pins equal to tools.py's
                                   #   and the workflows' cache keys, the golden comparisons, and a live
                                   #   test-region build; helpers build tiny PMTiles and OSM files so no binary
                                   #   is committed
```

### `config/`, `scripts/`, `docs/`, `.github/`

```
config/
├── regions.yaml                   # the curvature road classes, the base packs, and the regions: ids, names,
│                                  #   boxes, Geofabrik extracts, admin clips, the places' extent, the terrain's
│                                  #   highest zoom, expected counts
├── sources.json                   # the online tile providers clients read from main
└── schemas/                       # manifest.schema.json, regions.schema.json, sources.schema.json

scripts/
├── ci-changes.sh                  # which jobs of pipeline.yml, swift.yml and claude-config.yml a change runs
├── update-fixtures.sh             # rebuilds the test fixtures with the pipeline, the goldens, the bundled
│                                  #   sources.json
├── update-terrain-golden.sh       # only terrain-golden.json
├── update-data-golden.sh          # only data-golden.json
└── update-map-assets.sh           # MaqsUI's glyphs, sprite and styles from pinned VersaTiles releases

docs/
├── architecture.md                # the pipeline, the releases, the package's modules
├── data-format.md                 # every file's format, the manifest, the compatibility rule
├── decisions.md                   # every ADR in one file
└── superpowers/                   # historical: one dated spec and plan per piece of work, as written before it
                                   #   was built: pipeline skeleton, data layers, manifest and config formats,
                                   #   MaqsCore, release workflow, MaqsTerrain, MaqsData, MaqsUI

.github/workflows/
├── swift.yml                      # the package: guards, macOS, iOS Simulator and the demo build
├── pipeline.yml                   # the pipeline: unit tests and the test-region smoke build; the secret scan
├── claude-config.yml              # the Claude Code configuration's tests
└── build-maps.yml                 # the monthly data release

.github/rulesets/
├── main.json                      # main: pull requests, linear history, the required checks
└── release-tags.json              # v* tags: only the maintainer creates, moves or deletes one

.github/dependabot.yml             # Dependabot's weekly version updates, minor and patch grouped: Package.swift,
                                   #   the pipeline's pyproject.toml and uv.lock, the workflows' actions
.github/ISSUE_TEMPLATE/            # bug report and feature request; blank issues off
.github/pull_request_template.md   # summary, type of change, the verification commands
.github/CODEOWNERS                 # the owner of everything
```

## Getting started

- **Using the package:** add `https://github.com/lucavallin/maqs` as a Swift
  package dependency and link the products you need, then follow
  [Swift package](#swift-package), which also says which version to ask for.
- **Developing the package:** Xcode with the iOS 18 SDK or later. From a clean
  checkout, `swift build` and `swift test` work with no network and no Python:
  the tests read the committed fixtures. Open `Package.swift` in Xcode for the
  `Maqs-Package` scheme.
- **Developing the pipeline:** `pipeline/bootstrap.sh`, then `uv sync` in
  `pipeline/`, then `uv run maqs build --region test` (under five minutes); see
  [Build a region locally](#build-a-region-locally).

## Environment

Nothing reads environment variables, and there are no secrets in the
repository or needed to build it. The external resources are:

- **VersaTiles' planet archives and tile server**: the pipeline cuts from the
  archives by range requests; clients stream tiles from the server outside
  installed regions. It is a free demo server with a per-IP rate limit.
- **Geofabrik**: the OpenStreetMap extracts the data layers read, downloaded
  once into `.cache/` and checked by MD5.
- **GitHub**: Actions builds and tests, Releases hosts the data; the release
  workflow uses the repository's own token. Clients never call the GitHub API,
  only the `releases/latest/download/…` redirect and raw files on `main`.

## Building & testing

```sh
# The package — the "done" bar (build and every module's tests, warnings as errors)
swift build -Xswiftc -warnings-as-errors
swift test -Xswiftc -warnings-as-errors
swift test --filter MaqsDataTests                  # one target
swift test --filter PlaceSearchTests               # one suite, by its name alone
swift test --filter PlaceSearchTests/sharpS        # one test

# The map's tests that draw, on the iOS Simulator (any installed simulator)
xcodebuild -scheme Maqs-Package -destination 'platform=iOS Simulator,name=iPhone 17' \
  -skipPackagePluginValidation -collect-test-diagnostics never SWIFT_TREAT_WARNINGS_AS_ERRORS=YES test

# The pipeline
cd pipeline
uv run pytest -q                                   # unit tests, no network
uv run pytest --run-network -q                     # plus the live test-region build
uv run maqs check-config                           # regions.yaml (loaded and checked) and sources.json, each against its schema, and every region's credits
uv run maqs manifest --release data-ci --regions test  # a CI manifest from the test and base builds
```

- **Fixtures and goldens are generated, never hand-edited.**
  `scripts/update-fixtures.sh` rebuilds the test region's files, the pipeline's
  golden values the Swift tests compare against, and the bundled copy of
  `sources.json`; the two `update-*-golden.sh` scripts redo only their file.
  Commit them on their own.
- **The map's assets are generated too**: `scripts/update-map-assets.sh`
  downloads pinned VersaTiles releases, checks each one's SHA-256, and rewrites
  `Sources/MaqsUI/MapAssets/`.
- **The demo pins MapLibre as the root does.** After the root
  `Package.resolved` changes, delete the demo's and resolve again:
  `rm Examples/MaqsDemo/MaqsDemo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`,
  then `xcodebuild -resolvePackageDependencies -project Examples/MaqsDemo/MaqsDemo.xcodeproj`.
  CI fails while the two name a different MapLibre version or revision.
- **Swift Testing prints a fake XCTest summary** ("Executed 0 tests"): read the
  `Test run with N tests` line.

## Build a region locally

```sh
pipeline/bootstrap.sh            # installs versatiles, pmtiles, osmium-tool, tippecanoe (macOS or Ubuntu 24.04)
cd pipeline && uv sync
uv run maqs check-tools
uv run maqs build --region test  # all seven default layers and build-report.json in dist/test/ at the repository root
uv run maqs build --region veneto
uv run maqs build --region veneto --layers basemap,terrain  # only some layers
uv run maqs build --region base  # the base packs, in dist/base/
uv run maqs regions
uv run maqs propose --extract europe/croatia  # a new region's entry for config/regions.yaml, to look over and paste
```

Outputs go to `dist/<region>/` at the repository root, even when you run from `pipeline/`; `--dist` overrides it. A full build writes `<region>-basemap.v1.pmtiles`, `<region>-landcover.v1.pmtiles`, `<region>-terrain.v1.pmtiles`, `<region>-trails.v1.sqlite`, `<region>-trails.v1.pmtiles`, `<region>-places.v1.sqlite`, `<region>-places.v1.pmtiles`, `<region>-curvature.v1.sqlite`, `<region>-boundaries.v1.sqlite` and `build-report.json`, and for a region whose terrain ends at zoom 11 `<region>-terrain-detail.v1.pmtiles`, all described in [`docs/data-format.md`](docs/data-format.md). The `.v1` is the layer's schema version. The trails, places, curvature and boundaries layers read the region's Geofabrik extract, or several merged into one (about 625 MB for `europe/italy/nord-est` in October 2026), each downloaded once into `.cache/` and reused, `--force` included. To refresh one, delete it and rebuild with `--force`, because the cuts made from it (including `.cache/geofabrik/<extract>-hiking.osm.pbf`) are cached by name; `--force --layers trails,places,curvature,boundaries` does that without asking VersaTiles for the tile layers again. A region's places also cover its box across the border, read from the neighbouring extracts (ADR 0020). Adding a region is one entry in `config/regions.yaml`; the release workflow downloads every extract it names. [`docs/architecture.md`](docs/architecture.md) lists the fields.

## Linting, formatting & checks

- **Python:** `uv run ruff check . && uv run ruff format --check .` in
  `pipeline/`; `uv run maqs check-config` for the configuration.
- **Swift:** the compiler is the linter: warnings as errors from the command
  line, strict concurrency. The demo app also builds with default actor
  isolation `MainActor`, approachable concurrency, `ExistentialAny` and
  `MemberImportVisibility`. There is no SwiftLint or SwiftFormat here.
- **CI guards** (`swift.yml`'s `guards` job) check what a compiler cannot:
  - MapLibre is imported only by `MaqsUI` and its test target, inside `MaqsUI`
    only by the map view layer under `Map/`, and no public declaration names a
    MapLibre type;
  - no ViewModel type or file and no Combine-era observation
    (`ObservableObject`, `@Published` and the like) in the package, its tests
    or the demo;
  - no package source calls an API on Apple's required-reason list, since no
    target ships a privacy manifest;
  - a scan of the whole tree finds no module importing another that the
    module graph does not allow, no SQLite import in `MaqsCore`, no `public`
    declaration in `MaqsPMTiles`, no `try!`, `@testable import`, provider URL
    or `api.github.com` in the package or the demo (whose test target may use
    `@testable import`), no `URLSession.shared` in
    the package, no `invalidateAmbientCache` or `MLNMapView(frame:)`, no
    XCTest, no Swift file over 1,000 code lines, no warning flag, `unsafeFlags`
    or isolation setting, no language-mode downgrade to Swift 5 and no exact,
    branch or revision requirement in `Package.swift`, no `shell=True` in the
    pipeline or `scripts/`, no `subprocess` outside `tools.py` in the
    pipeline's source (`pipeline/src/maqs/`), no token-shaped secret and no
    TODO or FIXME without an issue link;
  - the bundled `sources.json` is a byte copy of `config/sources.json`;
  - `MaqsTerrain` and `MaqsCore` carry the same version;
  - the fixtures stay under their size cap;
  - no `.pmtiles`, `.sqlite` or `.pbf` file outside the fixtures, except the
    bundled glyphs;
  - the demo's `Package.resolved` pins the same MapLibre version and revision
    as the root's;
  - `pipeline/bootstrap.sh` and `scripts/*.sh` pass `shellcheck`;
  - the pipeline's golden tests pass against the committed fixtures, so a
    change to the fixtures alone is checked against the pipeline's decoder and
    sampler.

## Continuous integration

Public repository, so Actions minutes are free; macOS runners are slow and
queue, so the Swift jobs run only when the package can be affected.

Every push to `main` and every pull request starts `pipeline.yml`, `swift.yml`
and `claude-config.yml`; none has a `paths` filter, because a workflow a filter
skips leaves its checks Pending and `main`'s ruleset requires them. Instead,
each workflow's first job (`pipeline: detect changes` and so on) runs
[`scripts/ci-changes.sh`](scripts/ci-changes.sh) on the pull request's base or
the push's previous tip, and the jobs the change cannot affect skip themselves,
which reports Success. When the script cannot tell (a dispatch, no base, an
unreachable base, a failed diff), every job runs. For the same reason a pull
request's commits must not carry `[skip ci]`.

- **`pipeline.yml`**: `Secret scan (gitleaks)` scans the whole history on
  every run, with gitleaks downloaded by version and checked against its
  published digest. `unit` (ruff, and pytest with a text read, write or
  subprocess that names no encoding as an error) and `smoke` (the test region
  and the base packs built from cached tools and the cached extract, then a CI
  manifest assembled and validated) run when the change touches `pipeline/`,
  `config/`, `DATA_LICENSE.md`, a workflow, `.github/dependabot.yml`,
  `.github/rulesets/` or the script.
- **`swift.yml`**, when the change touches the package, the tests, the fixture,
  golden and map-asset scripts, the examples, `config/sources.json` or its schema:
  - `guards`: the checks above;
  - `macos`: `swift build` and `swift test` with warnings as errors;
  - `ios-simulator`: the tests on the iOS Simulator, then the demo app's build
    and its unit tests.
- **`claude-config.yml`**, when the change touches `.claude/`, `CLAUDE.md`,
  `.gitignore` or `.mcp.json`: the Claude Code configuration's tests, without
  the smoke job's requests to Geofabrik and VersaTiles.
- **`build-maps.yml`** (the 1st of each month at 03:00 UTC, or by hand): the
  data release — `prepare` plans the run from the regions that are due, `extract` downloads the Geofabrik
  extracts one after another in one job, `build` builds each region in a matrix
  from its own extracts, `release` assembles the manifest, checks every asset
  and publishes. See [Releasing](#releasing).

Every action, GitHub's own included, is pinned to a full commit SHA with its
version in a comment; the repository allows no other pin. A push to `main`
gets a concurrency group of its own, so a later push never cancels the run
that tests it; a pull request's runs cancel each other.

The pipeline's dependencies come from `pipeline/uv.lock` as committed: every
workflow's `uv sync` fails when the lock does not match
`pipeline/pyproject.toml`, so run `uv lock` in `pipeline/` after editing it.
pytest and ruff are pinned exactly and raised one at a time, each in a change
that fixes what the new version reports. uv itself is pinned too:
`required-version` in `pipeline/pyproject.toml`, which every `setup-uv` step
installs and which uv enforces locally (`uv self update <version>` to match).

Dependabot ([`.github/dependabot.yml`](.github/dependabot.yml)) checks once a
week for the Swift package, the pipeline and the workflows' actions. Each
ecosystem's minor and patch updates come in one grouped pull request, and a
major update in one of its own; pytest and ruff stay out of the pipeline's
group, so each arrives alone. None is merged automatically. A Swift update
changes only the root `Package.resolved`: resolve the demo's again in the same
pull request ([Building & testing](#building--testing)). A MapLibre update also
runs the checks in [`CONTRIBUTING.md`](CONTRIBUTING.md#updating-maplibre). Read
the release notes of a new `astral-sh/setup-uv` major before merging it.

### Branch protection & PR policy (GitHub settings)

Two repository rulesets, kept as JSON in `.github/rulesets/` (apply a change
with `gh api -X PUT repos/lucavallin/maqs/rulesets/<id> --input
.github/rulesets/<file>.json`; `gh api repos/lucavallin/maqs/rulesets` lists
the ids, and `gh api -X POST repos/lucavallin/maqs/rulesets --input …` creates
one that is not there yet):

- **main**: changes arrive by pull request (squash or rebase, linear history,
  conversations resolved), the CI checks must pass, and force-pushes and
  deletion are refused. The required checks are the names of every job in
  `pipeline.yml`, `swift.yml` and `claude-config.yml`, matched by name, so the
  names are unique and a renamed or added job changes `main.json` in the same
  commit (`pipeline/tests/test_workflows.py` checks that the two agree). A job
  skipped by its `if` counts as passed. No approving review is required: with
  one maintainer it would only block. "Up to date before merge" is off too: it
  would re-run the macOS jobs of every open pull request after each merge.
- **Release tags**: only the maintainer can create, move or delete a `v*` tag.

Both name the repository admin role as a bypass actor, always, which keeps a
direct push to `main` from the maintainer's clone working; anyone else,
Dependabot included, goes through the pull request and the checks. Also set:
Actions may use only GitHub's own actions and `astral-sh/setup-uv`, each
pinned to a full commit SHA (the repository refuses any other pin); GitHub
secret scanning and push protection are on, alongside the gitleaks job; and
Dependabot security updates are on.

## Releasing

### Data

Only `build-maps.yml` publishes; a release is never uploaded by hand. A run on
`main` with no `region` or `layers` builds the regions that are due (the third
built longest ago, and new ones) and the base packs, and publishes them in this
month's `data-YYYY-MM`, marked latest; the other regions stay in the manifest
with the files they have. `-f region=<id> -f publish=true` does the same for one
region at any time, `-f region=all -f publish=true` for all of them, as after a
schema change that can't wait a quarter. A run in a month that already has a
release leaves files with the same content alone, uploads new ones,
then deletes and re-uploads the changed ones, the manifest last; it never touches an older release, and when it succeeds every
file the new manifest names is there. A dispatch with `-f region=…` and no
`publish`, with `-f layers=…` or with `--ref` only builds and keeps its outputs
as artifacts for 7 days. Before an old release is deleted, check that neither the
latest `manifest.json` nor the one before it has a URL with its tag;
[`docs/architecture.md`](docs/architecture.md#data-releases) has the command. Each asset must stay under 1.9 GiB (GitHub's limit is 2 GiB), checked
before anything is uploaded. A tile file whose source and settings have not
changed is copied from the latest release instead of cut again;
`-f reuse=false` cuts everything the run builds. ADRs 0013, 0036 and 0050 have
the reasons.

### The package

What a version may change, and how an app asks for one, is under [Swift
package](#swift-package). `MaqsVersion` and `TerrainVersion` carry the version
the User-Agent sends, and CI checks they agree. A breaking format change bumps
the layer's `layer_schema_version`, and a release can carry both versions side
by side: a client takes the newest entry it can read and ignores what it does
not know (the compatibility rule in `docs/data-format.md`).

Before a version is tagged:

1. Walk through the demo app by hand, every step of [Demo app](#demo-app), on a
   simulator and on a device.
2. On an iPhone, install a region with `network: .unmetered`, which the demo has
   no button for: change the call in `DemoModel.install(_:)` for this step. On
   mobile data only, then on another phone's hotspot, the download must not
   start; on Wi-Fi it must go on by itself. Leave the Wi-Fi halfway through a
   download, and once relaunch the app while it waits. *Settings > Developer >
   Network Override* can call a Wi-Fi network expensive (ADR 0043).
3. Profile a Release build of the demo on a physical iPhone: Time Profiler with
   its Hangs instrument and the SwiftUI instrument over the walk's map steps;
   Allocations over a full sight-line look and a region install, for the peak
   memory and the behaviour under a memory warning; Power Profiler with the map
   idle and while panning. The simulator shows none of these realistically.
4. Record the device, the OS, the build and the results in a dated amendment to
   ADR 0017, until the package has a changelog.
5. In the commit to tag, change what stops being true in this README: *Status*
   at the top, "unreleased" in the product table of
   [Swift package](#swift-package) and the sentence about pinning a revision
   there, and the first item of the [Roadmap](#roadmap).

None of the device steps has run yet: the map has not been on a real device
(ADR 0017, *Not verified*).

## Network & privacy

The package makes these requests, and nothing else:

| Request | From | Carries |
|---|---|---|
| `manifest.json` via `releases/latest/download/` | `MaqsCore` | no position |
| `config/sources.json` from `main` | `MaqsCore` | no position |
| region-pack files from a release | `MaqsCore`, when the app installs a pack | no position |
| map tiles from the `sources.json` provider | `MaqsUI`, outside installed regions | the area on screen, or in a still picture |
| terrain tiles from the `sources.json` provider | `MaqsTerrain`, outside installed regions | for a line-of-sight look, the observer's position to about 500 m |

The `sources.json` provider can only be one of the hosts in
`MaqsConfiguration.tileHosts`: VersaTiles, and OpenStreetMap's and Mapterhorn's
own servers as a way out if it fails. A `sources.json` that names any other host
is refused. An app that reads its own `sources.json` (`sourcesURL`) adds its
host there.

Every request names the app (`userAgent`) and the package version. Inside an
installed region the map and the terrain make no request at all. An app that
must not reveal the user's position sets `onlineTiles` to `false`: then
`onlineSources` is nil, and neither `MaqsUI` nor `MaqsTerrain` makes a tile
request. `MaqsUI` never asks for location permission. Installed files are kept
out of iCloud backups, and a download is verified by size and SHA-256 before it
is installed.

The tiles fetched online stay on the device, in two caches that show roughly
where the user looked: `MaqsTerrain`'s HTTP cache under `Caches/Maqs/terrain-tiles`
(or `TerrainConfiguration.cacheDirectory`)
and MapLibre's tile cache of the areas the map showed. An app that lets the
user erase its data calls `Terrain.clearTileCaches()` and
`MaqsMap.clearTileCache()`, and `Maqs.removeAll()`, which deletes every
installed pack and download and throws if one is left. The cached
`manifest.json` and `sources.json` carry no position and stay.

## Conventions

- Swift API Design Guidelines; one primary type per file, file name = type
  name; the public surface explicit and DocC-documented, everything else
  `internal` (`package` for `MaqsPMTiles`).
- Swift 6 strict concurrency: value types `Sendable`, readers are actors or
  `Sendable` structs over a connection, `@MainActor` only on SwiftUI-facing
  state. No `try!`, no force unwraps outside tests, no `fatalError` on a
  recoverable path.
- Errors are typed per module (`MaqsError`, `TerrainError`, `QueryError`,
  `MapError`), with text that says what to do. A file is named by its last
  path component, never its full path.
- Untrusted bytes are checked before use: manifests and sources against their
  schemas and strict `Codable`, downloads by SHA-256, PMTiles headers and every
  offset before a read.
- Python: ruff for lint and format; every external CLI through `tools.py`,
  pinned and shell-free.
- Commits are conventional (`feat(data):`, `fix(terrain):`, `docs:`, `ci:`),
  with a body that records the diagnosis and the decision.
- This repository never names or references the apps that use it.

## Design docs

- [`docs/architecture.md`](docs/architecture.md) — how the pipeline, the
  releases and the package work.
- [`docs/data-format.md`](docs/data-format.md) — every file's format, the
  manifest, `sources.json` and the compatibility rule.
- [`docs/decisions.md`](docs/decisions.md) — every ADR in one file: the
  Phase 0 verification, Mapterhorn terrain, MaqsUI and macOS, VersaTiles as the
  one provider, road curvature, trail sources, the base pack, the consuming apps'
  requirements, regions, geometry encoding, the data-layer formulas, the
  manifest, the release workflow, then one per module (MaqsCore, MaqsTerrain,
  MaqsData, MaqsUI) with their amendments, warnings as errors, towns and cities,
  places across the border, land cover as its own layer, the build vs adopt
  review, the dependency inventory, pipeline infrastructure, what the package
  accepts from the network, what `MaqsData` accepts in a layer file, no privacy
  manifest in the package, and six proposed changes to what is stored or
  published (file protection, versioned records, the id length, the
  `sources.json` schema, lookup indexes, the demo's remembered downloads).
- `docs/superpowers/` — historical: one dated spec and plan per piece of work,
  as written before it was built.

## Known limits

Recorded where they are decided; collected here.

- **Map rendering is iOS only:** MapLibre's binary is iOS-only, so `MaqsUI`
  draws nothing on macOS (ADR 0003).
- **A region with no trails, or no places, fails that step:** tippecanoe
  refuses an empty input, so no overlay is written (`docs/architecture.md`).
- **Curvature files built before the `junctions` table** (`data-2026-10`) link
  roads only at way ends, so the lookahead stops at many ordinary junctions.
- **The overlay fixtures carry absolute local paths** in their PMTiles
  metadata (tippecanoe's), found while designing `MaqsData` (ADR 0016).
- **A still picture offline outside the installed regions has holes** where a
  map would show a coarser tile of a base pack or a region nearby (ADR 0039).
- **The hillshade has a thin step at tile borders,** online and offline, easiest
  to see zoomed in past 12: MapLibre shades each tile on its own
  (maplibre-native #4281, in no release yet; ADR 0017).
- **The online tiles come from a free demo server** with a per-IP rate limit
  and no guarantee; a 429 pauses online requests, and an installed region is
  the remedy.

## Roadmap

The pipeline, the monthly data releases and the package's four products are
built. Next:

- **Tag the first package version** once the walk and the measurements on a
  real iPhone in [Releasing](#the-package) are done, so consumers can pin a
  version rather than a revision.
- **Routes computed on the phone** with no network, curvy ones included. It is
  designed and measured on a Mac and the simulator (ADR 0035), and is only built
  once its speed and memory hold on an iPhone.
- **More trail sources beside OSM.** The Province of Bolzano's hiking routes,
  SAT, Regione del Veneto, Regione FVG and OSM2CAI were surveyed (ADR 0006);
  each needs its own ADR and adapter.

Out of scope: servers or anything with a bill, rendering tiles from scratch,
app-specific styles, third-party Swift dependencies beyond MapLibre,
map rendering on macOS, and a second map provider or terrain source.

Tried and dropped (ADR 0024): building `terrain-hd` with versatiles instead of
the `pmtiles` CLI (its archive carries metadata `MaqsTerrain` refuses, so
`pmtiles` stays), and osmium's own `--polygon` input for the admin clips (it
cuts holes where a clip relation holds closed municipal ways, so the `.poly`
writer stays).

## Licences

Code: Apache-2.0 ([`LICENSE`](LICENSE)). Data: OpenStreetMap under the ODbL,
ESA WorldCover under CC BY 4.0, and the height models under their producers'
licences. [`DATA_LICENSE.md`](DATA_LICENSE.md) names every producer, by region,
and says how to credit them; every release page repeats it. `MapAttributionView`
shows the display strings of the sources a map draws. To report a
vulnerability, follow [`SECURITY.md`](SECURITY.md).
