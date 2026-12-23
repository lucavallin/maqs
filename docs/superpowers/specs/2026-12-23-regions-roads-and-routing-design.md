# More regions, a fuller map, road matching, areas and routing: design

**Date:** 2026-12-23 · **Status:** draft, for the owner's review
**Builds on:** ADR 0004 (one map provider), 0008 (consumer requirements), 0011 (curvature formulas and size), 0012 (manifest), 0013 (release workflow), 0016 (`MaqsData`), 0017 (`MaqsUI`), 0020 (places cover the box)

## Intent

Apps need one map that streams online and keeps working from downloaded regions, plus the road data behind ride and trip features: which road am I on, which town is this, how much road does an area have, and a road-following route that prefers curves. This design adds all of it in one round, so that data formats and the public API settle together before version 1.0.

## Goals

- Eighteen regions instead of four, still free to build and host.
- `MaqsUI` can replace a platform map: still images, non-interactive maps, coloured lines, filled areas, cheap growing tracks, two maps at once.
- `MaqsData` answers "which road" and "which area", offline.
- Routes computed on the device, with a preference for curvy roads, across every installed region.

## Non-goals

- Turn-by-turn guidance, voice, live traffic, address search, satellite imagery, isochrones.
- A server of any kind, or a second map provider.
- Boundaries or roads outside the published regions.

## Anti-goals

- **Product rules in this repository.** When to warn about a corner, what counts as visited, names for road styles, and anything a user pays for belong to the apps. The package reports facts and takes parameters.
- **A cost for apps that don't route.** An app that doesn't link `MaqsRouting` must not carry the engine or be offered its files.
- **Guesses shown as facts.** A matcher that is unsure says so; a route that cannot be computed is an error, never a straight line.

## Approaches considered

1. **Everything in one round, routing as an optional product** (chosen by the owner, 2026-12-23). One set of format and API changes. Routing carries the most risk, so nothing else depends on it.
2. **Everything except routing.** Smaller, but the regions are rebuilt and the API reopened later.
3. **Only what an offline map needs, the rest per feature.** Fastest to a first map, with the format reopened each time.

## 1. Regions

New, beside the existing four:

| Country | Regions |
|---|---|
| Italy | Lombardy; Piedmont with Aosta Valley; Liguria; Emilia-Romagna; Tuscany |
| Austria | West (Vorarlberg, Tyrol, Salzburg); East (the other six states) |
| Switzerland | Switzerland with Liechtenstein |
| Slovenia | Slovenia |
| Germany | Bavaria; Baden-Württemberg; Rhineland-Palatinate |
| France | Rhône-Alpes; Provence-Alpes-Côte d'Azur |

- A region may name more than one Geofabrik extract and more than one clip boundary.
- **Each build job fetches only its own extracts.** Today every job restores one cache of all extracts; with these regions that is roughly 7 GB, and the job only checks for 9 GB of free disk.
- **A layer is rebuilt only when something behind it changed:** the source file (by its published date or, where there is none, its ETag, date and size), the region's box or clip, the layer's settings, or the pipeline code that makes it. Otherwise the job takes the file from the previous release and publishes it again in the new one. Each release therefore holds its own files, and the manifest's one-release carry window (`docs/data-format.md`) stays as it is. VersaTiles is a free service with no guarantees, its planet changes about quarterly, and eighteen regions must not download the same bytes every month.
- Every file stays under the 1.9 GiB limit. A region that would exceed it is split, not thinned.
- **No new base packs.** The Triveneto one stays. A region that isn't downloaded has no offline map.
- Places gain a French name (`name_fr`) for the French and Swiss regions.
- Expected size is 0.5 to 2 GB per region, extrapolated from Triveneto (about 0.8 GB). The build report gives the real numbers.
- **The 30 MB curvature target of ADR 0008 is withdrawn.** It existed so an app could bundle the file. Regions are now downloaded, and the file is part of the download.

## 2. The map (`MaqsUI`)

- **Still images.** Given a camera or bounds with insets, a pixel size and scale, a light or dark style, lines, areas and markers: an image, the credits it must show, and a function from coordinate to image point so an app can draw on top. It uses the same installed-then-online tile order as the live map. If tiles are missing it returns the image and says it is incomplete. An option draws the credits into the image. Works in the app process; extensions are given finished images.
- **Interaction switch.** A map can be made non-interactive as a whole.
- **Lines** take an optional colour, width and casing of their own; the accent stays the default. A few hundred lines at once must pan smoothly.
- **Growing tracks.** Appending a point must not rebuild the whole line. Target: the main-thread cost of an append is flat from the first point to 30,000 points, and under 2 ms on a recent iPhone.
- **Filled areas** (built with section 4, not with the rest of the map). An app passes area ids from section 4 with a colour and opacity each; the map fills them. Several thousand at once.
- **Several maps at once,** each with its own style, camera and follow mode, including one hosted in a CarPlay window. As touch is limited there, zoom and pan are also available as functions. The demo app gains a CarPlay scene, checked in the simulator's CarPlay window; the entitlement for a real car is each app's own.
- **Device check.** The map has never run on a real iPhone. Scrolling, hillshade seams, memory and battery on a long follow session are checked on one before the first tag.

## 3. Which road (`MaqsData`)

ADR 0016 left matching to the apps. Every consumer needs the same one, so it moves here; deciding what to do with the answer stays with them.

- **Live:** takes location fixes one at a time (position, accuracy, time, and course and speed when known) and answers with a `RoadPosition` ready for `cornersAhead`, or "not on a known road". It uses the recent fixes, not only the last one, so it doesn't jump to a parallel road, and it follows a U-turn.
- **"Not on a known road" is a normal answer.** The roads layer leaves out residential and unpaved roads, so a fix there must stay unmatched instead of being pulled onto the nearest main road.
- **Recorded track:** takes a whole track and returns the stretches of road covered, as OSM way id with from and to positions along it. Segment row ids change with every release, so they are never offered as something to store. OSM ways also get split and redrawn, so stretches are a cache: each result carries the date of the road data, and an app keeps its own track and matches it again after an update.
- **Covered length per area:** takes stretches, from one track or many, and returns the metres covered per area and highway class, counting a stretch ridden twice once and cutting ways at area borders. Apps don't have to do that geometry themselves.
- Tests use synthetic traces: road geometry with noise, gaps and offset added. Never a real person's track. A wrong road is worse than no road, so the tests count both.

## 4. Areas (`MaqsData`, new `boundaries` layer)

- Administrative areas from OSM: municipality, province or district, and region or state. `config/regions.yaml` maps each country's admin levels to those three. A country without one of them has none; nothing is invented.
- Each area has its OSM relation id (stable, safe to store), names in local and available languages, its parent, its land outline and a simplified outline for drawing.
- **Which areas contain this point,** which also gives an offline place name.
- **Road length per area and highway class,** counted from the same segments the matcher uses, so "covered" and "total" are comparable. A dual carriageway is two lines in OSM and counts as two in both.
- A region holds every area inside its clip boundary, whole. Regions overlap (`triveneto` contains three others), so an area can be in several installed files; it is returned once, by relation id.
- Searching places by name already exists (`Places.search`) and is enough for picking a stop; its order stays as decided.

## 5. Routing (`MaqsRouting`, new optional product)

### Engine

**Valhalla**, through the `valhalla-mobile` Swift package. Compared on 2026-12-23:

| Engine | On iOS | Curvy roads | Verdict |
|---|---|---|---|
| Valhalla 3.9.2 | maintained Swift package, MIT | `use_curvature` per request, since November 2026 | chosen |
| GraphHopper | Java; its iOS wrapper last changed in 2021 | yes, per request | no maintained way onto iOS |
| BRouter | Java; the ports found are Dart, inside AGPL or young apps | through a custom profile | no usable port |
| OSRM | C++, no maintained iOS package found | only fixed when the data is built | one data set per style |
| Wayfarer | Rust, ready iOS binary | none | five weeks old, one author; look again in a year |
| Own router over the curvature layer | Swift | yes | no turn restrictions, residential or unpaved roads; months of work to match an engine |

Measured on a Mac with Valhalla 3.9.3 and Trentino-South Tyrol data, seven town-to-town trips:

| Setting | Distance | Time | Share of the distance in curves under 175 m radius | Average compute time |
|---|---|---|---|---|
| Fastest | 638 km | 474 min | 11 % | 29 ms |
| No motorways | 634 km | 604 min | 21 % | 16 ms |
| Curvature 0.75 | 712 km | 694 min | 29 % | 16 ms |
| Curvature 1 | 782 km | 782 min | 32 % | 20 ms |

The routing data was 157 MB unpacked and 69 MB compressed, built in 17 s with a 0.66 GB memory peak. Not measured: speed and memory on an iPhone, and how much the engine adds to an app (the iOS library is a 23 MB static archive before linking).

### Regions must join up

Valhalla data is a grid of tiles whose ids only agree within one build. So **one graph is built for all regions together, and each region ships the tiles its boundary touches.** Checked by cutting the trial data into a southern and a northern half: with both installed, a route across the cut had the same length as on the uncut data (58.9 km fastest, 92.0 km curvy); with only one, the engine reported an error or stayed on that side.

- Shared border tiles are identical in both regions, so installing them twice is harmless.
- The engine doesn't notice a missing region: it can return another route without an error. The router checks the installed regions first.
- Files from different months never mix. The router uses the newest month installed for all the regions a trip needs, and otherwise reports which regions need an update.
- The graph build reads road data only, filtered from the extracts, to fit the CI runner. Measured on 2026-12-23: 24.5 GB of disk at the peak, against 85 to 89 GB free on past runs, so one graph stays the plan; memory on a runner is still to prove. If it does not fit, the regions are split into three groups that don't join (ADR 0035).

### What an app can ask

- Two or more stops, with **preferences per leg**: curvature, motorways, tolls, ferries, unpaved roads, each a plain value and not a named style.
- One result: the legs in order, each with its line, distance, expected time, and the preferences used. Optionally up to two alternatives for a two-stop trip.
- Typed errors: a stop is not near a road; a stop is outside the installed regions; no connection between stops; regions need an update; cancelled.
- Works with no network, always. The engine's own types never appear in the public API, so it can be replaced.
- Runs on iOS only, like MapLibre: the engine's package has no macOS build, so the target is conditional there (ADR 0003).
- The data is a separate layer in the manifest, `routing`, offered only when an app asks for it.

### Gate

Before the public API is written, a throwaway build runs the same seven trips on the owner's current iPhone. It passes when each takes under 0.3 s, which leaves room for the oldest phones iOS 18 supports, the app stays under 200 MB of extra memory, and the app grows by less than 20 MB. If it fails, sections 1 to 4 ship without routing and the owner decides what next.

## Order

1. The iPhone check of today's map, the routing gate, and the one-graph build in CI. These are the three unknowns.
2. Regions and the map, without filled areas.
3. Matching, areas and filled areas.
4. Routing.
5. The CarPlay scene.

Each step leaves `main` releasable. `0.1.0` is tagged after step 2, so apps can adopt the map while the rest is built. Until 1.0, after step 5, a minor version may change the public API: new layers add cases to the public `Layer` enum, for one.

## Compatibility

New layers are additive: the manifest lists them, and a client that doesn't know them ignores them (`docs/data-format.md`, compatibility rules). The pipeline's own strict schema has to learn them before they are published.

## Records and documents

New ADRs: routing in scope and its engine; a second third-party dependency and its transitive ones; matching moves into the package; the boundaries layer; the curvature target withdrawn. The README's out-of-scope list changes with them. Roadmap items are deleted once built.

## Left to the builder

File formats of the new layers, simplification tolerances, how months of routing data sit on disk, the matching algorithm, exact API names, and region boxes and relation ids.
