# Data formats

This document lists every file maqs publishes, with a version for each format. A format change bumps the version named in its section and states the compatibility rule. The pipeline builds the tile archives, the trails and places overlay archives, the four SQLite layers (trails, places, curvature, boundaries), the build report and `manifest.json`. `config/sources.json` is kept by hand and validated in CI.

Every layer file carries its layer's `layer_schema_version` in its name: `<label>-<layer>.v<N>.<ext>`, or `<label>-terrain-detail.v<N>.pmtiles` for the second file terrain can have. `<label>` is the region id, or `base-<pack>` for a base pack; `<layer>` is `basemap`, `landcover`, `terrain`, `terrain-hd`, `trails`, `places`, `curvature` or `boundaries`; `<ext>` is `pmtiles` or `sqlite` (`output_name` in `pipeline/src/maqs/layers.py`). Two versions of one layer can therefore sit side by side in a release (see the [compatibility rule](#compatibility-rule)). All files of a layer share its version: the trails SQLite file and the trails overlay are both `.v1.` today.

## Tile archives (PMTiles v3)

Every tile output is a [PMTiles v3](https://github.com/protomaps/PMTiles/blob/main/spec/v3/spec.md) archive with `tile_compression` and `internal_compression` each gzip or none. The archives `versatiles` writes (basemap, land cover, terrain, base packs) are clustered, with gzip internal compression. MapLibre Native reads gzip or uncompressed tiles only and rejects brotli and zstd, so the pipeline recompresses VersaTiles' brotli basemap and land cover tiles to gzip.

Version 1 of the tile layers, as `pipeline/src/maqs/layers.py` records it:

- **basemap** (`layer_schema_version` 1): Shortbread 1.x MVT, gzip tile compression, z0–14. A base pack is the same format up to its `max_zoom`. VersaTiles serves Shortbread 1.1 since November 2026; Shortbread's versioning policy makes a minor version forward-compatible with the styles of the one before, so a 1.0 style draws it and the version stays 1 ([ADR 0021](decisions.md)).
- **landcover** (1): VersaTiles' land cover, `tile_schema` `versatiles/landcover@1.0`: one MVT layer, `landcover`, with one attribute, `kind`, holding Shortbread `kind` values (`forest`, `farmland`, `residential`, `bare_rock`, `heath`, `scrub`, `grassland`, `marsh`, `swamp`, `glacier`, `water`). Gzip tile compression, z0–10. The sea is a hole the basemap's `ocean` fills.
- **terrain** (1): terrarium-encoded DEM, WebP, 512 px tiles, z0–12 or z0–11, tile compression none. The header's maximum zoom says which ([ADR 0049](decisions.md)); a reader takes the range from there and never assumes 12, so both are version 1. A region with a z0–11 file can have a second one, `<region>-terrain-detail.v1.pmtiles`, with role `detail`: zoom 12 alone, over the ground of the box that has a better survey. Its header's bounds are the box of that ground, and most of the tiles in them can be missing: where it has none, the first file's zoom 11 is the finest there is.
- **terrain-hd** (1): the same terrarium encoding at z13–`hd_max_zoom`, in the image format Mapterhorn stores (WebP or PNG).

A change of encoding, tile schema or zoom range bumps the layer's version. The table gives each archive's extent.

| File | Layer | Tile type | Zoom | Tile compression | Source and extent |
|---|---|---|---|---|---|
| `<region>-basemap.v1.pmtiles` | basemap | MVT, Shortbread 1.x (OSM) | 0–14 | gzip | `download.versatiles.org/osm-vector/osm-vector.versatiles`: the region's bbox plus a ring of `bbox_border` tiles at every zoom (default 1, 0 for `test`) |
| `<region>-landcover.v1.pmtiles` | landcover | MVT, `versatiles/landcover@1.0` (ESA WorldCover 2021 with OSM's land use) | 0–10 | gzip | `download.versatiles.org/landcover-vector/landcover-vector.versatiles`, same bbox and border as the basemap |
| `<region>-terrain.v1.pmtiles` | terrain | WebP 512 px, terrarium-encoded DEM | 0–`terrain_max_zoom` (12 by default, else 11) | none | `download.versatiles.org/elevation-raster/elevation-raster.versatiles` (Mapterhorn's build), same bbox and border as the basemap |
| `<region>-terrain-detail.v1.pmtiles` | terrain, role `detail`; only with `terrain_max_zoom` 11 and a better survey in the box | as terrain | 12 | none | the same archive; the tiles that touch better-surveyed ground south of 60° N, by the outlines in `download.mapterhorn.com/coverage.pmtiles`; no border |
| `<region>-terrain-hd.v1.pmtiles` | terrain-hd (opt-in) | terrarium, as Mapterhorn stores it (WebP or PNG accepted) | 13–`hd_max_zoom` (13 by default) | gzip or none | `download.mapterhorn.com/6-<x>-<y>.pmtiles`, the region's bbox, merged into one archive when the bbox spans several; no border |
| `base-<pack>-basemap.v1.pmtiles` | base pack, bundled inside apps | MVT, Shortbread 1.x | 0–`max_zoom` (10 by default) | gzip | as the basemap, over the union bbox of the pack's regions; no border. A base pack has no land cover |

Region outputs are written to `dist/<region>/`, every base pack to `dist/base/`.

The terrain tiles are 512 px, so at zoom 12 one pixel is about 13 m at 46° N (a z12 tile is about 6.8 km wide there), and at zoom 11 about 27 m. Terrain ends at zoom 11 in a region where no survey better than the 30 m world model covers at least half of the land south of 60° N; `croatia` is the first. Over the ground in its box that has such a survey, a neighbour's for example, the zoom 12 tiles are in its `detail` file. Where a map asks for a zoom 12 tile that isn't there, it draws with the zoom 11 tile above it. The manifest has no field for this: a client that has not downloaded the file doesn't need it. How a reader turns them into elevations is under [Elevation sampling](#elevation-sampling).

The bounds in the header of a `basemap`, `landcover`, `terrain` or base-pack file are the box it was cut for: the region's `bbox`, or the union of the pack's, without the border ring; those of a `terrain-detail` file are the box of the surveyed ground. `MaqsUI` takes them as the area the file answers for. Region files cut before 23 December 2026 (those of `data-2026-11`, and of `data-2026-12` until it was built again on 24 December) have wrong bounds there, 0–90° E and 0–66.5° N, so while such a region is installed the map stays blank everywhere else inside those bounds. Updating the region corrects it ([ADR 0009](decisions.md), amendment). The `bounds` inside the metadata are VersaTiles' own and stay wide in a file with a border; the package doesn't read them.

The archive metadata is a JSON object. Basemap archives carry `tile_schema: "shortbread@1.1"` (`shortbread@1.0` before November 2026), land cover archives `tile_schema: "versatiles/landcover@1.0"`, terrain archives `tile_schema: "dem/terrarium"` and `tile_size: 512`. All carry the upstream `attribution` string. VersaTiles' CLI reads the land cover's schema from 5.6.0 on; an older one writes the archive with an empty TileJSON. The basemap also carries `planetiler:osm:osmosisreplicationtime`, the date of the OSM data in the VersaTiles build, which the build report copies out as `source_data_date`. The terrain archive has no date key, so terrain's `source_data_date` is null. `versatiles probe` shows the metadata; the pipeline reads it with its own header reader (`pipeline/src/maqs/pmtiles_header.py`).

Measured sizes per region are in [`docs/decisions.md`](decisions.md), ADR 0009.

## Elevation sampling

One rule turns a terrarium tile into the elevation at a coordinate. The pipeline uses it for trail ascent and descent (`pipeline/src/maqs/osm/terrain_sampler.py`), and `MaqsTerrain` uses it for every sample it returns ([ADR 0015](decisions.md)). The Swift tests compare the two at 625 points of the `test` region, to 1e-6 m, against `Tests/MaqsTestSupport/Fixtures/test/terrain-golden.json`, which the pipeline writes.

1. **Position.** At zoom `z`, with `n = 2^z` tiles per side and a tile of `s` pixels, the coordinate's Web Mercator position is `x = (lon + 180) / 360 × n` and `y = (1 − ln(tan φ + 1 / cos φ) / π) / 2 × n`, where φ is the latitude in radians. The tile under the coordinate is `(⌊x⌋, ⌊y⌋)`, and the pixel position inside it is `px = (x − ⌊x⌋) × s`, `py = (y − ⌊y⌋) × s`. A coordinate has no elevation when it is not finite, when its latitude is 85.05° or more north or south, or when the source does not hold its tile. `MaqsTerrain` wraps the longitude into [−180°, 180°) first; the pipeline samples only inside its region, where the two agree.
2. **Pixel centres.** Pixel `(i, j)` holds the value at `(i + 0.5, j + 0.5)`.
3. **Bilinear within the tile.** Take `px − 0.5` and `py − 0.5`, clamp each to `[0, s − 1]`, and interpolate between the four pixel centres around that point: along the row first, then between the two rows. At the tile's edge the clamp holds the edge pixels' values. Values are never interpolated across tiles, and a neighbouring tile is never read.
4. **Terrarium.** A pixel's elevation in metres is `(R × 256 + G + B / 256) − 32768`, from its 8-bit red, green and blue values as stored, with no colour conversion.

The pipeline samples at the archive's maximum zoom, 12 or 11. `MaqsTerrain` chooses the zoom per call, as [`docs/architecture.md`](architecture.md#terrain) describes.

## Geometry encoding

Every line in the SQLite layers is a [Google encoded polyline](https://developers.google.com/maps/documentation/utilities/polylinealgorithm) at precision 6, stored as TEXT ([ADR 0010](decisions.md)). Each coordinate is multiplied by 10⁶ and rounded. Each value is stored as the difference from the previous vertex, zigzag-encoded and split into five-bit groups, one ASCII character per group (`?` to `~`, codes 63–126). A vertex is written latitude first, as the format specifies; decoders hand it back as lon/lat. Precision 6 resolves 10⁻⁶ degrees, about 0.11 m of latitude. `pipeline/src/maqs/geometry.py` holds the encoder and decoder, and its tests check them against Google's published precision-5 example.

Worked example: the point lon 12.25, lat 46.1 encodes as `_av|vA_xtjV`, where `_av|vA` is 46,100,000 and `_xtjV` is 12,250,000. A second point at lon 12.2501, lat 46.1002 appends `oKgE` (+200, then +100): `_av|vA_xtjVoKgE`.

The first point already contains `|`, so `|` cannot separate two polylines. A trail's legs are joined by `;` (code 59, outside the alphabet); a road segment is a single polyline. Points (places, corner apexes) are not encoded: they are REAL columns in WGS 84 degrees (`lon` and `lat`, `apex_lon` and `apex_lat`).

## Overlay tiles

Two PMTiles v3 archives of gzip-compressed MVT tiles, written by tippecanoe from a GeoJSONSeq file the step generates. A feature's `id` property is the `id` of its row in the matching SQLite file, so a tapped feature leads to the full record.

| File | MVT layer | Zoom | Features | Properties |
|---|---|---|---|---|
| `<region>-trails.v1.pmtiles` | `trails` | 6–14 | one per primary trail with geometry: a LineString, or a MultiLineString when the trail has several legs | `id`, `ref`, `name`, `difficulty`, `network`, `osmc_symbol` |
| `<region>-places.v1.pmtiles` | `places` | 8–14 | one Point per place | `id`, `kind`, `name`, `ele`, `rank_score` |

Secondary trails (`secondary_of` set) and trails without geometry are in the SQLite file only. Apart from the layer name and the zoom range, tippecanoe runs with its defaults, so trail lines are simplified to each tile's resolution. The places overlay adds `-r1` (drop rate 1): every place is in every zoom from 8 to 14, and the style decides which to label, with `rank_score` for priority. Without it tippecanoe would keep about one point in 2.5 per zoom level below 14, chosen by density, not by `rank_score`. Measured on Triveneto (2026-10-15): all 29,198 places are present at z8, z11 and z14, in 7,515,620 bytes and 15,410 tiles. An overlay has its layer's `layer_schema_version`, 1 for both: renaming the MVT layer, changing the zoom range, or renaming or removing a property bumps `trails` or `places`.

**Credits.** An overlay's metadata carries its credits, so a file passed on alone still has them. `attribution` is `<a href="https://www.openstreetmap.org/copyright">© OpenStreetMap contributors</a>`, the line map viewers show. `credits` is the text a release page prints for that region, in Markdown: the *Credits* of [DATA_LICENSE.md](../DATA_LICENSE.md) with the height models of the region alone, about 8 kB before compression. Files up to `data-2027-01` have neither key, and a region's have both from its first build after it. Both are additive, so the version stays 1. A build fails an overlay without them. A file taken over from an earlier release is not held to it.

## SQLite layers

Four files per region: `<region>-trails.v1.sqlite`, `<region>-places.v1.sqlite`, `<region>-curvature.v1.sqlite` and `<region>-boundaries.v1.sqlite`. The schemas live in `pipeline/src/maqs/sqlite_out.py`; the DDL below is copied from it.

Rules shared by all four:

- **Writing.** Python's `sqlite3` builds the file as `<name>.sqlite.tmp`: schema, rows, the metadata row, an FTS5 `rebuild`, a commit, then `VACUUM`. The finished file is renamed into place, so a crash never leaves a half-written file under the final name. Page size and journal mode are SQLite's defaults.
- **Metadata.** Every file has this table with exactly one row. `schema_version` is the layer's `layer_schema_version`; `layer` is `trails`, `places`, `curvature` or `boundaries`; `region` is the region id; `data_date` is the UTC date of the build run (`YYYY-MM-DD`), one value for the whole run and the same as the manifest entry's `data_date`; `osm_timestamp` is the `osmosis_replication_timestamp` in the Geofabrik extract's header (null when the header has none); `attribution` names the source, the licence and where the database is free: `© OpenStreetMap contributors (ODbL), https://www.openstreetmap.org/copyright. This database is under the ODbL too, and free at https://github.com/lucavallin/maqs/releases.` The trails are measured on the terrain as well, so theirs goes on with `Ascent and descent: © Mapterhorn, https://mapterhorn.com/attribution, from the height models listed in https://github.com/lucavallin/maqs/blob/main/DATA_LICENSE.md.`, then an empty line and the same text as an overlay's `credits`, about 8 kB. In files up to `data-2027-01` it is `© OpenStreetMap contributors (ODbL)` alone, in all four. It is text for people, so a reader doesn't compare it.

  ```sql
  CREATE TABLE metadata (
    schema_version INTEGER NOT NULL, layer TEXT NOT NULL, region TEXT NOT NULL,
    data_date TEXT NOT NULL, osm_timestamp TEXT, attribution TEXT NOT NULL
  );
  ```

- **Ids.** `id` is the row's position in write order, from 1. The R\*Tree tables use the same `id` and the FTS5 tables use it as `rowid`. An `id`, and the overlay feature `id` that points at it, is valid only within one build: the same trail, place or segment can get another `id` in the next release. A reader that keeps a reference across releases stores the source key instead: `source` and `source_id` (or `osm_type` and `osm_id`) for a trail, `osm_type` and `osm_id` for a place, `osm_way_id` for a segment, `osm_relation_id` for an area. OSM ids are stored as they are, with their type in a column (`osm_type`) or in the column name (`osm_way_id`, `start_node`), never folded into one number space.
- **Text search.** FTS5 with `tokenize='unicode61 remove_diacritics 2'`, as external-content tables over the main table (`content='…', content_rowid='id'`). The index keeps no copy of the text: match in the FTS table, then read the row from the main table by `rowid`.
- **Spatial search.** R\*Tree tables with columns `(id, min_lon, max_lon, min_lat, max_lat)` in WGS 84 degrees; a point is a box whose minimum equals its maximum.
- **Units.** Lengths and distances are metres along the Earth's surface, summed haversine distances with a radius of 6,371,008.8 m; elevation is ignored.
- **Readers** open the files read-only and never write to them. `MaqsData` refuses a value over 16 MiB in an outline and in the row of a trail or segment, and one over 4,096 bytes everywhere else. Only lines and outlines are long in a real build; the pipeline doesn't check either limit.

Compatibility rule, the same for every layer: adding a column or a table keeps the `layer_schema_version`, so readers select columns by name and ignore the ones they do not know. Renaming or removing a column or table, or changing what a column means, bumps it.

### Trails (`layer_schema_version` 1)

```sql
CREATE TABLE trails (
  id INTEGER PRIMARY KEY, source TEXT NOT NULL, source_id TEXT NOT NULL,
  source_licence TEXT, source_date TEXT,
  osm_type TEXT, osm_id INTEGER, ref TEXT, ref_rei TEXT, name TEXT,
  difficulty INTEGER, difficulty_scheme TEXT, difficulty_value TEXT,
  network TEXT, operator TEXT, osmc_symbol TEXT, from_name TEXT, to_name TEXT, roundtrip INTEGER,
  survey_date TEXT, website TEXT,
  length_m REAL NOT NULL, ascent_m REAL, descent_m REAL,
  min_lon REAL, min_lat REAL, max_lon REAL, max_lat REAL,
  -- geometry: one encoded polyline per leg, legs joined by ';' (outside the polyline alphabet)
  geometry TEXT NOT NULL, geometry_status TEXT NOT NULL,
  secondary_of INTEGER REFERENCES trails(id)
);
CREATE VIRTUAL TABLE trails_fts USING fts5(ref, name, from_name, to_name, operator,
  content='trails', content_rowid='id', tokenize='unicode61 remove_diacritics 2');
CREATE VIRTUAL TABLE trails_rtree USING rtree(id, min_lon, max_lon, min_lat, max_lat);
```

One row per trail record from the region's trail sources (`trails.sources` in `config/regions.yaml`, OSM only today): primaries first, in source-priority order, then secondaries. The OSM adapter writes one record per `route=hiking` relation in the region's hiking extract, by ascending relation id, and drops none. A trail without geometry has an empty `geometry`, null bbox columns, no R\*Tree row and no overlay feature.

| Column | Meaning |
|---|---|
| `source`, `source_id`, `source_licence`, `source_date` | provenance ([ADR 0006](decisions.md)). OSM: `osm`, `relation/<id>`, `ODbL 1.0` and the extract's `osm_timestamp` |
| `osm_type`, `osm_id` | `relation` and the relation id; null for a source other than OSM |
| `ref`, `ref_rei`, `name`, `network`, `osmc_symbol`, `from_name`, `to_name`, `survey_date`, `website` | the relation's `ref`, `ref:REI`, `name`, `network`, `osmc:symbol`, `from`, `to`, `survey:date` and `website` tags, as tagged |
| `operator` | the `operator` tag, trimmed. A value that is `AVS` or contains `Alpenverein Südtirol` (also spelt `Suedtirol` or `Sudtirol`, any case) becomes `Alpenverein Südtirol` |
| `roundtrip` | 1 for `yes`, `true` or `1`; 0 for `no`, `false` or `0`; otherwise null |
| `difficulty`, `difficulty_scheme`, `difficulty_value` | the grade 1–6, the scheme it came from, and the original value (below) |
| `length_m` | the summed length of the legs; gaps between legs are not counted |
| `ascent_m`, `descent_m` | metres climbed and descended along the legs (below); null when unknown, never 0 for unknown |
| `min_lon` … `max_lat` | the bbox of all legs |
| `geometry` | one polyline per leg, legs joined by `;` |
| `geometry_status` | `ordered`: one continuous leg that uses every member way that is walked. `gaps`: several legs, no member way missing. `incomplete`, whatever the number of legs: a member way is missing from the extract (or has fewer than two located nodes), or the relation has no way that is walked |
| `secondary_of` | null for a primary; for a secondary, the `id` of the primary it duplicates |

**Geometry assembly (OSM adapter).** Member ways are chained into legs by shared end nodes. A leg starts at the first member way not yet used and grows at either end with any unused way that shares an end node, until none fits; then the next leg starts. Each way is used once. A lift or a ferry is not walked and is left out before the chaining, so a trail that rides one has a gap there, or is only shorter when it starts or ends with the ride; the way is flagged `ride` ([ADR 0051](decisions.md)). Files of `data-2027-01` and earlier releases, except a region published again after that decision, still have these ways in the geometry and in the length. That is a way without a `highway` tag that has `route=ferry` or an `aerialway` other than `station`, also with a prefix such as `disused:`. Each finished leg is then turned to follow member order (a way listed twice counts at its first position). An open leg starts at whichever of its two end ways is listed first. A closed loop starts with its first-listed way and runs towards the earlier-listed of that way's two neighbours. A leg of one way, and a loop of two ways, keep the direction of the leg's first way as stored, because member order cannot tell their direction. A way the leg walks against its stored direction is flagged `reversed`. Ways with the role `alternative`, `excursion` or `connection` stay in the geometry and are flagged. Node members are ignored. Relation members (superroutes) are ignored and flagged. Nodes without a location are left out of a way. Every irregularity becomes an anomaly in the build report.

**Merge.** Records arrive per source, in `trails.sources` priority order. A record whose `ref` matches that of a primary from a higher-priority source (whitespace collapsed, case ignored) becomes a secondary of the first such primary it follows on the ground: both are resampled every 25 m, leg by leg, and more than half of the record's points must lie within 62.5 m (50 m plus half the step) of one of the primary's points. Records without a `ref`, and records from the same source, are never merged. With OSM as the only source, every row is a primary.

**Difficulty.** The relation's `cai_scale` wins (compared in upper case), then its `sac_scale`, then the hardest `sac_scale` on its member ways, with scheme `sac_scale:ways`. An unknown value on the relation keeps `difficulty_scheme` and `difficulty_value`, leaves `difficulty` null, adds a `difficulty` anomaly and does not fall back to the next scheme. Unknown values on member ways are ignored.

| `difficulty` | `cai_scale` | `sac_scale` |
|---|---|---|
| 1 | `T` | `hiking` |
| 2 | `E` | `mountain_hiking` |
| 3 | `EE`, `EAI` | `demanding_mountain_hiking` |
| 4 | `EEA`, `EEA:F` | `alpine_hiking` |
| 5 | `EEA:PD` | `demanding_alpine_hiking` |
| 6 | `EEA:D`, `EEA:MD`, `EEA:ED` | `difficult_alpine_hiking` |

**Ascent and descent.** Each leg is resampled every 25 m, plus its end points. A sample's elevation comes from `<region>-terrain.v1.pmtiles` in the same output directory, at the archive's maximum zoom (12, or 11 where the terrain ends there), by the rule in [Elevation sampling](#elevation-sampling). Along a leg, a reference elevation moves only when a sample is more than 5 m above or below it; the whole difference then counts as ascent or descent. The legs' totals are summed. Samples without a terrain tile are skipped, so:

- with no terrain archive in the output directory, both columns are null for every trail (anomaly `terrain_missing`); when the archive cannot be read, they are null from that point on: for every trail if it cannot be opened, otherwise for the trail being sampled and every later one (`terrain_unreadable`);
- when no sample of a trail has a tile, both are null (`terrain_no_coverage`);
- when only some samples have a tile, as for a relation that runs beyond the region's terrain coverage (its bbox plus the tile border), the values cover only those samples (`terrain_gap`), while `length_m` is the whole relation (decision open, ADR 0011).

### Places (`layer_schema_version` 1)

```sql
CREATE TABLE places (
  id INTEGER PRIMARY KEY, osm_type TEXT NOT NULL, osm_id INTEGER NOT NULL, kind TEXT NOT NULL,
  name TEXT, name_it TEXT, name_de TEXT, name_fur TEXT, name_sl TEXT, name_fr TEXT,
  ele REAL, wikidata TEXT, lon REAL NOT NULL, lat REAL NOT NULL, rank_score REAL NOT NULL
);
CREATE VIRTUAL TABLE places_fts USING fts5(name, name_it, name_de, name_fur, name_sl, name_fr,
  content='places', content_rowid='id', tokenize='unicode61 remove_diacritics 2');
CREATE VIRTUAL TABLE places_rtree USING rtree(id, min_lon, max_lon, min_lat, max_lat);
```

One row per OSM node of a kind below, by ascending node id; `osm_type` is always `node`. The first matching row of the table decides `kind`:

| Tags | `kind` |
|---|---|
| `mountain_pass=yes`, with or without `natural=saddle` | `pass` |
| `natural=peak`, `natural=volcano`, `natural=saddle` | `peak`, `volcano`, `saddle` |
| `tourism=alpine_hut`, `tourism=wilderness_hut` | `alpine_hut`, `wilderness_hut` |
| `amenity=shelter` | `shelter` |
| `place=city`, `place=town`, `place=village`, `place=hamlet`, with a `name` tag | `city`, `town`, `village`, `hamlet` (towns and cities since ADR 0019) |

A city, town, village or hamlet without a `name` tag is skipped (a `name:*` tag alone does not count); every other kind is kept with or without a name. A node without a location is skipped. `name`, `name_it`, `name_de`, `name_fur`, `name_sl` and `name_fr` are the `name`, `name:it`, `name:de`, `name:fur`, `name:sl` and `name:fr` tags; `wikidata` is the tag as written; `lon` and `lat` are the node's position.

**No single homes.** `place=isolated_dwelling` (one or two households) and `place=farm` are left out: their name and position would say where somebody lives ([ADR 0019](decisions.md), amendment of 2027-01-01). A node that is also one of the kinds above, such as a hut or a peak, is kept as that. Files built before this, up to `data-2027-01`, have rows of the kind `isolated_dwelling`, and a region has none from its first build after it. Columns and their meaning are the same, so `layer_schema_version` stays 1 and a reader still has to take the old kind.

**`ele`** is the `ele` tag in metres: an optional minus sign, digits, an optional decimal part, an optional unit `m`, `meters` or `metres` (any case), spaces around allowed. A comma followed by exactly three digits groups thousands (`1,763` is 1763); any other comma is a decimal comma (`1,5` is 1.5); a dot is always decimal. Anything else, such as `ca. 1700` or `5000 ft`, is null with an `ele` anomaly.

**`rank_score`** is the label priority:

```
rank_score = 1000 × [wikidata present] + ele
```

with `ele` taken as 0 when null and "wikidata present" meaning a non-empty `wikidata` tag. A 1,763 m peak with a `wikidata` tag scores 2763, the same peak without one 1763, an unnamed shelter with neither 0. A place tagged below sea level (`ele` < 0) can score below 0. Adding an input to the formula means changing this section and its ADR together ([ADR 0011](decisions.md)).

**Since which release.** `name_fr`, in the table and in `places_fts`, is additive, so `layer_schema_version` stays 1. Files built after this change carry it; a region has it from its first build after it. Earlier files have neither column and remain valid v1 files: readers treat `name_fr` as optional, and without it a place has no French name.

### Curvature (`layer_schema_version` 1)

```sql
CREATE TABLE segments (
  id INTEGER PRIMARY KEY, osm_way_id INTEGER NOT NULL, name TEXT, ref TEXT,
  highway TEXT NOT NULL, surface TEXT,
  oneway INTEGER NOT NULL DEFAULT 0, maxspeed TEXT, length_m REAL NOT NULL, score REAL NOT NULL,
  start_node INTEGER NOT NULL, end_node INTEGER NOT NULL,
  min_lon REAL, min_lat REAL, max_lon REAL, max_lat REAL, geometry TEXT NOT NULL,
  junction TEXT
);
CREATE TABLE corners (
  id INTEGER PRIMARY KEY, segment_id INTEGER NOT NULL REFERENCES segments(id),
  ordinal INTEGER NOT NULL,
  apex_lon REAL NOT NULL, apex_lat REAL NOT NULL, min_radius_m REAL NOT NULL,
  direction TEXT NOT NULL,
  entry_m REAL NOT NULL, apex_m REAL NOT NULL, exit_m REAL NOT NULL
);
CREATE INDEX corners_segment ON corners(segment_id, ordinal);
CREATE TABLE junctions (
  segment_id INTEGER NOT NULL REFERENCES segments(id),
  node INTEGER NOT NULL,
  along_m REAL NOT NULL
);
CREATE INDEX junctions_node ON junctions(node);
CREATE INDEX junctions_segment ON junctions(segment_id, along_m);
CREATE VIRTUAL TABLE segments_rtree USING rtree(id, min_lon, max_lon, min_lat, max_lat);
CREATE VIRTUAL TABLE corners_rtree USING rtree(id, min_lon, max_lon, min_lat, max_lat);
```

**`segments`** has one row per OSM way whose `highway` is one of `curvature.highways` and whose `surface` is not one of `curvature.exclude_surfaces` (a way without `surface` is kept). Both lists are in `config/regions.yaml`. Rows follow the extract's way order. A way with fewer than two located nodes is skipped (`too_short` anomaly); a way with some unlocated nodes is kept and joined over them (`unlocated_nodes`). Two-node ways and straight ways are kept with score 0 and no corners, because they carry the adjacency a lookahead follows. A closed way, such as a roundabout drawn as one ring, is scored like any other way: its vertices all turn the same way, so it becomes a tight corner (a 20 m ring scores as one corner of radius 20 m); its first and last vertex, the same node, have no radius. In a file without the `junction` column (see below), nothing marks a roundabout. The `oneway` column is never inferred from `junction=roundabout`; readers do that (see `oneway`).

| Column | Meaning |
|---|---|
| `osm_way_id` | the way id |
| `name`, `ref`, `highway`, `surface`, `junction`, `maxspeed` | the way's tags, as tagged; `junction` is null for a way without the tag |
| `oneway` | 1 for `oneway=yes`, `true` or `1` (traffic in the drawing direction), −1 for `oneway=-1` (against it), otherwise 0. Only the explicit tag counts: a roundabout or motorway without it is 0, and so is `oneway=no`, so 0 cannot tell `no` from no tag. Readers infer one-way in the drawing direction for `junction=roundabout` and `highway=motorway` when the column is 0 (OSM implies it for both); `junction=circular` and `motorway_link` follow their tag only |
| `start_node`, `end_node` | the OSM ids of the way's first and last located node. Segments that share a node id meet there; this is how a lookahead follows a road across way splits ([ADR 0008](decisions.md)). Neither column has an index: a reader finds the segments that end at a node through `segments_rtree` at the node's coordinate, in a box that allows for the 5 m vertex merge and the R\*Tree's float32 rounding, and filters by node id |
| `length_m` | the length of the stored geometry |
| `score` | the curvature score below, in metres of weighted length |
| `min_lon` … `max_lat`, `geometry` | the bbox and the polyline of the vertices left after the 5 m merge |

**`junctions`** records where roads meet in the middle of a way. OSM does not split a way at a junction and the pipeline keeps ways whole, so a side road usually ends at a node inside another way, where no `start_node` or `end_node` matches. There is one row for every located node inside a segment, not its first or last, that is also a located node of another kept segment, at its end or inside it. `node` is the OSM node id and `along_m` the distance along the stored geometry to the point nearest the node, because the vertex merge may have dropped the node's own vertex. A node a way passes twice gets two rows. Ends are not listed: `start_node` and `end_node` carry them. A node shared only with a way the layer leaves out (a residential or unpaved road) gives no row. A reader that follows roads takes the segments through a node from `junctions` by `node` and the segments ending at it from `start_node`/`end_node`.

**Since which release.** `segments.junction` and `junctions` are additive, so `layer_schema_version` stays 1. Files built after this change carry both; a region has them from its first build after it. The files of `data-2026-10` have neither and remain valid v1 files: readers treat both as optional, and without `junctions` they know end nodes only.

**`corners`** has one row per corner: `segment_id`, `ordinal` (0, 1, … in way order), the apex position `apex_lon`/`apex_lat`, `min_radius_m`, `direction` (`left` or `right`), and `entry_m`, `apex_m`, `exit_m`, the distances along the segment's stored geometry from its first vertex. All of it follows the way's drawing direction: for travel the other way, `left` and `right` swap and a distance d becomes `length_m − d`.

**Formula.** ADR 0008 makes this the one corner definition maqs uses. This text is normative; `pipeline/src/maqs/curvature/score.py` implements it.

1. **Vertex merge.** Walking from the first vertex, a vertex closer than 5 m to the last kept one is dropped; the last vertex is always kept. Then, from the end: while more than two vertices remain and the second-to-last is closer than 5 m to the last, the second-to-last is dropped. Consecutive vertices end up at least 5 m apart; the only exception is a way left with just its two end vertices, closer than 5 m to each other (a way shorter than 5 m, or one that doubles back, such as 0 m, 6 m, 4 m along a line). The stored geometry, `length_m`, the score and the corner distances all use the merged vertices.
2. **Radius.** At each interior vertex B, with neighbours A and C, the radius of the circle through A, B and C, computed in a local plane centred on B: x = Δlon × 111,320 × cos(lat_B), y = Δlat × 110,574, in metres. The turn is left when C lies to the left of the line from A through B, right otherwise. Collinear or coincident points (twice the triangle area under 10⁻⁹ m²) have an infinite radius and no turn.
3. **Band weight.** 4 under 30 m; 3 from 30 m to under 60 m; 2 from 60 m to under 100 m; 1 from 100 m to under 175 m; 0 from 175 m and for straight vertices.
4. **Score.** score = Σ over interior vertices B of weight(radius at B) × (|AB| + |BC|) / 2. Each vertex weighs half of each adjacent segment, so a way scores the same in both directions. The end vertices have no radius, so half of the first and half of the last segment weigh 0. With fewer than three merged vertices the score is 0.
5. **Corners.** A corner is a maximal run of consecutive interior vertices that turn the same way with a radius under 500 m. A straight vertex, a radius of 500 m or more, or a turn the other way ends the run; an opposite turn starts the next run at once. The apex is the run's vertex with the smallest radius (the first one on a tie); entry and exit are the vertices just before and just after the run. `min_radius_m` is the radius of the circle through entry, apex and exit (the apex's own radius if those three are collinear), so it can exceed both the apex vertex's radius and 500 m. `direction` is the run's turn. When the turn flips from one vertex to the next, the two corners overlap by one segment: the first corner's exit is the second run's first vertex, and the second corner's entry is the first run's last vertex.

### Boundaries (`layer_schema_version` 1)

```sql
CREATE TABLE areas (
  id INTEGER PRIMARY KEY, osm_relation_id INTEGER NOT NULL UNIQUE,
  level TEXT NOT NULL,              -- region | district | municipality
  name TEXT NOT NULL, name_it TEXT, name_de TEXT, name_fr TEXT, name_fur TEXT, name_sl TEXT,
  name_en TEXT,
  parent_relation_id INTEGER,       -- the smallest larger area that holds it, in this file
  min_lon REAL NOT NULL, min_lat REAL NOT NULL, max_lon REAL NOT NULL, max_lat REAL NOT NULL,
  -- polyline6 rings: ';' between the rings of a polygon (outer first), ',' between polygons
  outline TEXT NOT NULL, outline_simple TEXT NOT NULL
);
CREATE INDEX areas_parent ON areas(parent_relation_id);
CREATE VIRTUAL TABLE areas_rtree USING rtree(id, min_lon, max_lon, min_lat, max_lat);
CREATE VIRTUAL TABLE areas_fts USING fts5(name, name_it, name_de, name_fr, name_fur, name_sl,
  name_en, content='areas', content_rowid='id', tokenize='unicode61 remove_diacritics 2');
CREATE TABLE road_pieces (
  osm_way_id INTEGER NOT NULL, from_m REAL NOT NULL, to_m REAL NOT NULL,
  area_relation_id INTEGER NOT NULL,    -- the smallest area that holds the piece
  highway TEXT NOT NULL                 -- the way's class, as area_roads counts it
);
CREATE INDEX road_pieces_way ON road_pieces(osm_way_id, from_m);
CREATE TABLE area_roads (
  area_relation_id INTEGER NOT NULL, highway TEXT NOT NULL, length_m REAL NOT NULL,
  PRIMARY KEY (area_relation_id, highway)
) WITHOUT ROWID;                        -- the whole subtree
```

**`areas`** has one row per administrative area of the region: an OSM relation with `boundary=administrative` (type `boundary` or `multipolygon`) whose `admin_level` the region maps to a level. Rows are ordered by level, largest first, then by relation id. Why the rules are these is in [ADR 0040](decisions.md).

| Column | Meaning |
|---|---|
| `osm_relation_id` | the relation id, the key to keep across releases |
| `level` | `region` (`admin_level` 4), `district` (6) or `municipality` (8), unless the region's `areas` in `config/regions.yaml` maps other levels. A country without one of them has no such rows: Slovenia has municipalities only |
| `name`, `name_it` … `name_en` | the relation's `name`, `name:it`, `name:de`, `name:fr`, `name:fur`, `name:sl` and `name:en` tags, as tagged; null for a missing translation. Names are not unique: Bavaria has three municipalities called Kastl |
| `parent_relation_id` | the smallest area of a larger level, in this file, that holds at least 99 % of this one's land. A municipality without a district has its region; null when the file has no such area |
| `min_lon` … `max_lat` | the bounds of `outline` |
| `outline` | the area's land, every point of it |
| `outline_simple` | the same for drawing, with fewer points; it can be some hundred metres off (below) |

**Which areas.** An area is in the file when at least 99 % of its land lies inside the region's clip, and then it is there whole. A region without `clip.admin` (only `test`) holds every area that meets its box, whole too.

**Outlines.** A ring is an encoded polyline with six decimals, in the encoding the trails and segments use, closed (its last point repeats its first). `;` separates the rings of one polygon, the outer ring first and then its holes; `,` separates polygons. Neither character is in the polyline alphabet. Rounding to six decimals can make a ring touch or cross itself by about 0.1 m at a very narrow tip, so a reader must not require a strictly valid polygon; an even-odd point test works on all of them.

**Land only.** An outline ends at the shore: the part of an area seaward of OSM's `natural=coastline` is cut off, harbour basins included, and islands stay. A lake is not sea, so an area that reaches into a lake keeps that part. OSM's coastline runs outside the lagoons of Venice, Marano and Grado, so they count as land. An area the coastline does not meet keeps its border as mapped, and so does any part of the sea that no coastline in the area touches: nothing there tells it from land.

**Simplified outlines.** Each level is simplified as one coverage, so two neighbours of one level keep the same line between them, without gaps or overlaps. Lines of different levels are simplified apart, so a municipality's border and its district's can differ along the same stretch.

The tolerance of 50 m is not the furthest a line can move. A point is dropped when the triangle it makes with its two neighbours is smaller than about 50 m × 50 m, and a long, narrow triangle is small too. At its furthest point the median area moves by 34 to 59 m, depending on the region, but a narrow spit, pier or breakwater can disappear: 375 m in Toulon, 357 m in Vado Ligure and 604 m in Trieste, the most in the twelve regions measured. Inland the most is 303 m. For the question which area a point is in, use `outline`.

Areas of one level can overlap where OSM's do. In the regions checked this happens once, between two districts in the canton of Neuchâtel.

**`road_pieces`** says which stretch of a road lies in which area. The roads are the `segments` of the region's curvature file from the same build, which has one row per OSM way, so `osm_way_id` names a segment and `osm_way_id` with `from_m` names a piece. Rows are ordered by way id, then along the way.

| Column | Meaning |
|---|---|
| `osm_way_id` | the way, as in `segments` |
| `from_m`, `to_m` | where the piece starts and ends, in metres along the segment's stored geometry from its first vertex, measured as `length_m` is (great-circle metres from vertex to vertex). The end of a way is its `length_m` to the last digit. Two pieces that meet share the same number |
| `area_relation_id` | the area the piece belongs to |
| `highway` | the class of the way, as in `segments`. `area_roads` adds up the pieces by this value, so a share worked out from pieces fits its totals |

- **One area for every stretch.** Pieces of a way never overlap. A stretch belongs to the smallest area that holds it: a municipality before a district, a district before a region, and where two areas of one level overlap, the smaller one. So a piece belongs to a district only where the district has no municipality. The larger areas follow from `parent_relation_id`.
- **Outside every area there is no piece.** That is a stretch across the region's border, and a bridge, causeway or tunnel over or under open water, because outlines end at the shore. A segment none of which lies in an area has no row.
- **Roads along a border.** A road that is the border on the ground is drawn beside it or weaves across it. A way therefore stays in the area it is in, followed in drawing direction, as long as it is within 5 m of it. When it goes further, it changes area where it last crossed the border. The vertex merge moves a segment by up to 5 m, so a finer cut would not be more exact. The same holds at the shore: a quay drawn 3 m off it is still in its town.
- **A road along the border of two regions can be in both files.** Each file is made with the areas of its own region only, so a road within about 5 m of the border can belong to an area on this side in one file and to one on the other side in the other. Each area's lengths fit its own total. A sum over areas of two regions can count such a road twice.
- **Within about 5 m of a border, `road_pieces` and a point-in-outline test can name different areas.** The total of a small municipality can therefore differ from an exact cut at its outline by some percent: by more than 5 % in 5 of 330 municipalities in `emilia-romagna` and in 17 of 2,122 in `switzerland`; for half of them it is under 0.1 %. To work out which share of an area's roads a set of stretches is, intersect the stretches with `road_pieces`, not points with outlines: only then do the parts and the total fit.
- **No slivers.** A stretch shorter than 1 m joins its neighbour on the same way before the 5 m rule applies, so a way that starts a hair across a border is not in the area it starts in. Only a way shorter than 1 m has a shorter piece, and a way of length 0 has none.

**`area_roads`** is the length of road in each area by `highway` class, in metres: the pieces of the area itself and of every area below it, following `parent_relation_id`. A class an area has no road of has no row. Each piece counts once, so the areas without a parent add up to all of `road_pieces`. The classes are the curvature layer's; a dual carriageway is two ways and counts as two, and so do its pieces.

Both tables fit only the curvature file they were made from. The build refuses one from OSM data of another time (`osm_timestamp`), but does not notice every mismatch (see [architecture](architecture.md)). A reader that has a stretch of a way from another release must expect ids that are gone and lengths that changed.

## `manifest.json` (`manifest_version` 1)

One file per data release, uploaded as the release asset `manifest.json`. Clients read it from `https://github.com/lucavallin/maqs/releases/latest/download/manifest.json`, and that is the only file they fetch through `latest`: every `url` inside the manifest names the release tag its file was uploaded under, so a manifest keeps pointing at its own files after a newer release becomes latest.

`maqs manifest --release <tag>` writes it from the build reports in `dist/` (`pipeline/src/maqs/manifest.py`) and validates it against `config/schemas/manifest.schema.json` before writing. The schema is the format's single source of truth; the checks the command adds are under [Validation rules](#validation-rules).

The example is real, abridged: the manifest CI assembles from the `test` build and the `triveneto` base pack, written on 2026-10-16 by `maqs manifest --release data-ci --regions test`. A `data-ci` manifest exists only in CI and is never published (below). A real release is tagged `data-YYYY-MM` and lists every region that is not a fixture.

```jsonc
{
  "manifest_version": 1,
  "created_at": "2026-10-16T09:54:53Z",
  "release": "data-ci",
  "shortbread_version": "1.1",
  "attribution": [
    { "text": "© OpenStreetMap contributors", "licence": "ODbL 1.0", "url": "https://www.openstreetmap.org/copyright",
      "layers": ["basemap", "landcover", "trails", "places", "curvature"] },
    { "text": "ESA WorldCover 2021 (CC BY 4.0)", "licence": "CC BY 4.0", "url": "https://esa-worldcover.org/en/data-access",
      "layers": ["basemap", "landcover"] },
    { "text": "© Mapterhorn", "licence": "multiple open licences, listed at url", "url": "https://mapterhorn.com/attribution",
      "layers": ["terrain", "terrain-hd"] }
  ],
  "regions": [
    {
      "id": "test",
      "name": { "it": "Nevegal (test)", "en": "Nevegal (test)" },
      "bbox": [12.21, 46.08, 12.29, 46.13],
      "layers": {
        "basemap": [
          {
            "layer_schema_version": 1,
            "file": "test-basemap.v1.pmtiles",
            "url": "https://github.com/lucavallin/maqs/releases/download/data-ci/test-basemap.v1.pmtiles",
            "bytes": 1617480,
            "sha256": "748b46de5a711f228bbd3afcbecf2c7713a386d60cc2417dd46cceef65bdb952",
            "data_date": "2026-10-16",
            "osm_timestamp": "2026-06-07T23:59:58Z"
          }
        ],
        "terrain": [
          {
            "layer_schema_version": 1,
            "file": "test-terrain.v1.pmtiles",
            "url": "https://github.com/lucavallin/maqs/releases/download/data-ci/test-terrain.v1.pmtiles",
            "bytes": 1496730,
            "sha256": "e24d222d07bcd861eb9c66f73bc0e2c902f9f41b94d64cd9131c9105f062318d",
            "data_date": "2026-10-16",
            "osm_timestamp": null
          }
        ],
        "trails": [
          {
            "layer_schema_version": 1,
            "file": "test-trails.v1.sqlite",
            "url": "https://github.com/lucavallin/maqs/releases/download/data-ci/test-trails.v1.sqlite",
            "bytes": 126976,
            "sha256": "e1356b0d03031dbcfa714401fa65b3afbf299b9ed3c461343a23efeeba0fd137",
            "data_date": "2026-10-16",
            "osm_timestamp": "2026-10-14T20:21:12Z"
          },
          {
            "layer_schema_version": 1,
            "file": "test-trails.v1.pmtiles",
            "url": "https://github.com/lucavallin/maqs/releases/download/data-ci/test-trails.v1.pmtiles",
            "bytes": 190928,
            "sha256": "bad2caf361edea7d89305a485ae882782f3dd384d44125c0b9903dad431abb8d",
            "data_date": "2026-10-16",
            "osm_timestamp": null,
            "role": "overlay"
          }
        ],
        // "places": the same pair as trails, test-places.v1.sqlite then test-places.v1.pmtiles with "role": "overlay"
        // "curvature": one entry, test-curvature.v1.sqlite
      }
    }
  ],
  "base": [
    {
      "id": "triveneto",
      "regions": ["triveneto"],
      "max_zoom": 10,
      "layers": {
        "basemap": [
          {
            "layer_schema_version": 1,
            "file": "base-triveneto-basemap.v1.pmtiles",
            "url": "https://github.com/lucavallin/maqs/releases/download/data-ci/base-triveneto-basemap.v1.pmtiles",
            "bytes": 13165829,
            "sha256": "75430f171e1c1edc7a9678cb47becb02ecec94612335e19ccd319258b8dd0f91",
            "data_date": "2026-10-16",
            "osm_timestamp": "2026-06-07T23:59:58Z"
          }
        ]
      }
    }
  ]
}
```

The top level has exactly these fields. The schema sets `additionalProperties: false` on every object except region `name`, which allows further language keys: the producer is strict, while clients ignore what they do not know ([compatibility rule](#compatibility-rule)).

| Field | Rule |
|---|---|
| `manifest_version` | 1 |
| `created_at` | when `maqs manifest` ran, UTC, `YYYY-MM-DDTHH:MM:SSZ`; never older than the newest build report's `built_at` |
| `release` | the release tag: `data-YYYY-MM` with a month from 01 to 12, or `data-ci` in CI |
| `shortbread_version` | `"1.1"` (`"1.0"` before November 2026; the schema accepts both), the Shortbread version of the newest basemap entries ([ADR 0001](decisions.md), [ADR 0021](decisions.md)). While a basemap bump is carried over, the older entries can follow another Shortbread version, so a client picks basemap files by `layer_schema_version` and reads which Shortbread version each basemap version means under [Tile archives](#tile-archives-pmtiles-v3) |
| `attribution` | the credits, at least one entry |
| `regions` | at least one region, in `config/regions.yaml` order |
| `base` | the base packs, in `config/regions.yaml` order; may be empty |

**Attribution.** Each entry has `text`, the display string verbatim from [`DATA_LICENSE.md`](../DATA_LICENSE.md) (a test checks that they agree); `licence`; `url`, an HTTPS link; and `layers`, the layers that need the credit (at least one, no repeats). The three entries are constants in `manifest.py` and are the same in every manifest: OpenStreetMap for basemap, landcover, trails, places, curvature and boundaries, ESA WorldCover for basemap and landcover, Mapterhorn for terrain and terrain-hd.

**Region.** `id`, lowercase kebab-case (`^[a-z0-9]+(-[a-z0-9]+)*$`) of at most 64 characters; `name`, with non-empty `it` and `en` (the schema allows further language keys, the pipeline writes these two); `bbox`, the four numbers `[lon_min, lat_min, lon_max, lat_max]` from `regions.yaml`; `layers`, with a non-empty list of entries for each of `basemap`, `terrain`, `trails`, `places` and `curvature`, plus `landcover` (every region the pipeline builds since November 2026), `boundaries` (from the release after `data-2026-12` on; both are optional in the schema, so the releases before validate) and `terrain-hd` when the region was built with them, and no other key.

A `data-YYYY-MM` manifest lists every region in `regions.yaml` that is not `fixture: true`, and `maqs manifest` refuses `--regions` for such a tag. `data-ci` exists so that CI can assemble and validate a manifest from the `test` build. The `release` and `url` patterns accept it, and `maqs manifest --release data-ci` requires `--regions <ids>` and lists exactly those regions, fixtures included. Its URLs point at a release that does not exist, so a `data-ci` manifest is never published.

**Base pack.** `id`, lowercase kebab-case of at most 64 characters, like a region's; `regions`, the ids of the regions it covers (at least one); `max_zoom` (0–14); and `layers` with `basemap` only ([ADR 0007](decisions.md)), whose file is `base-<pack>-basemap.v<N>.pmtiles`. Every configured base pack is listed, in a `data-ci` manifest too.

**Entry.** One file of a layer:

| Field | Rule |
|---|---|
| `layer_schema_version` | integer ≥ 1, the version in the file name |
| `file` | the asset name, `<label>-<layer>.v<N>.<ext>`, matching `^[a-z0-9]+(-[a-z0-9]+)*-(basemap\|landcover\|terrain\|terrain-detail\|terrain-hd\|trails\|places\|curvature\|boundaries)\.v[1-9][0-9]*\.(pmtiles\|sqlite)$` (no `.v0.`) |
| `url` | `https://github.com/lucavallin/maqs/releases/download/<tag>/<asset>`, where `<tag>` is `data-YYYY-MM` (month 01 to 12) or `data-ci` and `<asset>` matches the `file` pattern; never `latest`. The schema cannot tie `url` to the entry's `file` or to `release`, so `maqs manifest` checks that the last path segment is `file`. It builds each new URL from `release` and `file`, and an entry carried over from the previous release keeps that release's tag |
| `bytes` | the file size, from 1 to 2,040,109,465 (1.9 GiB) |
| `sha256` | 64 lowercase hex digits |
| `data_date` | `YYYY-MM-DD`: the UTC date of the build run that wrote the region's report, also for an output that run skipped because it already existed. It is one value per build run, taken when the run starts, so a run that crosses midnight does not mix two dates. In CI `dist/` starts empty, so this is the date of the run that built the region, which can be up to a quarter older than the release ([Regions a release did not build](#regions-a-release-did-not-build)), except for a file [reused from the previous release](#reused-files), which keeps the date it was cut |
| `osm_timestamp` | `YYYY-MM-DDTHH:MM:SSZ` or null; the build report's `source_data_date`. Basemap and base packs: the OSM replication time of the VersaTiles build (`planetiler:osm:osmosisreplicationtime`), which lags the Geofabrik data by months ([ADR 0004](decisions.md)). The SQLite files: the Geofabrik extract's replication timestamp, as in their `metadata` row. Land cover, terrain, terrain-hd and the two overlays: null, because their archives carry no date |
| `role` | `"overlay"` on the trails and places tile archives, `"detail"` on a second terrain file with a finer zoom for a part of the region, absent on every other entry |
| `build_key` | optional: 64 lowercase hex digits that stand for everything the file was made from ([Reused files](#reused-files)). On basemap, land cover, terrain and base-pack files whose source gave a version; absent on every other entry and in older releases. For the pipeline alone; a client ignores it |

A layer's entries are sorted by `layer_schema_version`, highest first. Within one version the entry without a `role` comes first: the SQLite file before its overlay, the terrain before its `detail`.

### Reused files

A basemap, land cover, terrain or base-pack file is cut from a VersaTiles archive that changes a few times a year. When neither the archive nor the way the file is cut has changed since the latest release, `maqs build --previous <manifest.json>` downloads that release's file instead of cutting it again ([ADR 0036](decisions.md)).

`build_key` decides. It is the SHA-256 of a JSON object with sorted keys and no spaces: `layer`, `schema_version` (the `layer_schema_version`), `source` (the archive's URL), `version` (the ETag a HEAD request of that URL answers) and `settings` (the `versatiles` arguments except the source and the output path, then `versatiles <version>`, then `header bounds: the box`, which stands for what the step does to the file after the cut). The build works it out before it cuts the file. A file is reused when the previous manifest has an entry with the same `file` and the same `build_key`, the download has that entry's `bytes` and `sha256`, and it passes the [validation rules](#validation-rules) like a new one. In every other case it is built, and a source without an ETag gives no key.

The key of a `terrain-detail` file also holds the ETag of Mapterhorn's coverage and the region's box, so new surveys cut it again. No other file needs that host, `terrain-hd` aside, which no region has today. When the coverage can't be read, or its cut takes longer than 10 minutes, the last release's file is taken whatever its key, checked like any other, with its own `build_key` and `data_date`, so the region's next build cuts it again if something changed. Without such a file the region is built without one, and its hills end at zoom 11 there until its next build, up to a quarter later ([Regions a release did not build](#regions-a-release-did-not-build)). Either way the run goes on, and the build report has a `source_down` anomaly that says which.

The file is uploaded again under the new release, so its `url` names the new tag like any other entry's. `sha256`, `bytes`, `data_date`, `osm_timestamp` and `build_key` stay as they were. A client compares `sha256` with what it has installed, so a reused file is not an update.

### Regions a release did not build

A release builds some of the regions, and its manifest lists them all ([ADR 0050](decisions.md)). `maqs manifest --previous <manifest.json>` takes a region that has no directory in `dist/` from that manifest as it stands: name, box and every entry, with `file`, `url`, `bytes`, `sha256` and dates unchanged. So the entries of one manifest can name several releases, and a client takes each `url` as it is and doesn't work one out from `release`. The checksums are those a client has installed, so such a region is not an update. A region that is neither in `dist/` nor in the previous manifest has never been published and is left out, with a warning; without a previous manifest it stops the command, and so does one whose directory is there without a good build report. With `--releases` the command also compares every kept file with the size and digest GitHub gives for it, and stops when one differs.

### Compatibility rule

A client knows which `layer_schema_version`s it can read for each layer. When it gets a manifest it:

1. Checks `manifest_version`. An unknown value is a typed error: the client rejects the whole manifest and keeps using the last one it cached.
2. For each region and layer, takes the first entry whose `layer_schema_version` it can read. Entries are sorted highest first, so that is the newest version it understands. It takes every file of that version whose `role` it knows: for trails and places the SQLite file and the overlay, for terrain the `detail` file too. The file without a `role` is always enough on its own.
3. Treats a layer with no readable entry as not available in that region, and the client can tell the user to update. `MaqsCore` lists such a layer as unreadable and keeps the pack's other layers in the catalog, but refuses to install or update the pack while any configured layer is unreadable, and leaves the installed files as they are (ADR 0012, *Amendment 2026-12-03*).
4. Ignores fields and layer keys it does not know, and any entry whose `role` it does not know.

A new `kind` value in the places layer keeps its `layer_schema_version`: it adds rows, not columns, and a client reads a kind it does not know as other (`MaqsData`'s `.other`), which it can still filter on. A new `level` value in the boundaries layer bumps the version: `MaqsData` knows the three levels only, because their order is part of its answers, and a query that meets another one fails as damaged data.

Adding a field or a layer key keeps `manifest_version`. Renaming or removing a field, or changing what one means, bumps it. The schema is strict, so a new field goes into `config/schemas/manifest.schema.json` in the same change.

**Producer rule.** The build that bumps a layer of a region from version N to N+1 also lists the region's vN files, until the region's next build. With regions renewed every three months, a client that reads only vN keeps the layer for about a quarter, then sees it as not available until it updates. The regions get to version N+1 one share at a time, so for that quarter a manifest has regions at either version. `maqs manifest --previous <path to the latest manifest>` does the carry-over. For each region and base pack this run built, and each layer it has, the command appends the previous manifest's entries of the highest version it lists for that layer, the ones its last build made, when that version is below the lowest one the new build has. They are copied unchanged, so `url` still names the earlier release's tag and `sha256` its file; the format allows that because `url` is per entry. A version with a file that is no longer on its release as the manifest names it is not carried. Entries of the same or a higher version are not carried, nor are layers the new build lacks or regions and base packs no longer configured.

The lower versions beside them were carried by that build, so they are dropped, and the window ends with the region's second build after the bump. A second build of the region for the same release, where the previous manifest's newest entries already name the new tag, keeps every lower entry that manifest lists. Carried URLs are never rewritten: the files are on the release they name. The previous manifest is validated against the schema first, and for a `data-YYYY-MM` release it must be an earlier dated release or the same month; `data-ci` or a later month is refused. The command prints how many entries it carried. Keeping the carried files online is up to the release workflow, which never deletes or replaces an asset on an earlier release, and to whoever deletes old releases: only one that neither the latest manifest nor the one before it names. On the month's own release a re-run leaves an asset whose content is the same and replaces the others with `--clobber` (delete, then upload); after a successful run every file the new manifest names is present ([ADR 0013](decisions.md)).

## `sources.json` (`sources_version` 1)

`config/sources.json` lists the online tile sources per layer. Clients fetch it from `https://raw.githubusercontent.com/lucavallin/maqs/main/config/sources.json`, cache it, and carry a copy bundled in the package as a fallback (Phase 4). Shipped apps read the file on `main` at runtime, so editing it is a production change: it goes through review, and CI validates it with `maqs check-config` against `config/schemas/sources.schema.json`. The file today:

```json
{
  "sources_version": 1,
  "layers": {
    "basemap": [
      {
        "id": "versatiles-osm",
        "provider": "VersaTiles",
        "tiles": "https://tiles.versatiles.org/tiles/osm/{z}/{x}/{y}",
        "tilejson": "https://tiles.versatiles.org/tiles/osm/tiles.json",
        "schema": "shortbread-1.0",
        "format": "mvt",
        "min_zoom": 0,
        "max_zoom": 14,
        "attribution": ["© OpenStreetMap contributors"]
      }
    ],
    "landcover": [
      {
        "id": "versatiles-landcover",
        "provider": "VersaTiles",
        "tiles": "https://tiles.versatiles.org/tiles/landcover-vector/{z}/{x}/{y}",
        "tilejson": "https://tiles.versatiles.org/tiles/landcover-vector/tiles.json",
        "schema": "versatiles-landcover-1.0",
        "format": "mvt",
        "min_zoom": 0,
        "max_zoom": 10,
        "attribution": ["© OpenStreetMap contributors", "ESA WorldCover 2021 (CC BY 4.0)"]
      }
    ],
    "terrain": [
      {
        "id": "versatiles-elevation",
        "provider": "VersaTiles",
        "tiles": "https://tiles.versatiles.org/tiles/elevation/{z}/{x}/{y}",
        "tilejson": "https://tiles.versatiles.org/tiles/elevation/tiles.json",
        "schema": "terrarium",
        "format": "webp",
        "tile_size": 512,
        "min_zoom": 0,
        "max_zoom": 12,
        "attribution": ["© Mapterhorn"]
      }
    ]
  }
}
```

| Field | Rule |
|---|---|
| `sources_version` | 1 |
| `layers` | `basemap` and `terrain`, and optionally `landcover` ([ADR 0021](decisions.md)), each a non-empty list of sources in priority order. Each has one source today, VersaTiles ([ADR 0004](decisions.md)). A client reads a file without `landcover` as having no land cover source, so the bundled and cached copies from before it keep working |
| `id` | lowercase kebab-case |
| `provider` | the provider's display name |
| `tiles` | an HTTPS URL template in ASCII containing `{z}`, `{x}` and `{y}` once each, in that order, and no other `{` or `}`. Right after `https://` comes one of the hosts below, then `/`: no placeholder in the host, no user name, password or port. Besides the placeholders, the path holds only the characters RFC 3986 keeps as written in a path (letters, digits, `-._~!$&'()*+,;=:@` and `/`) and `%` followed by two hex digits, so no `?` or `#`, no space, no line terminator and no other character; and no digit or placeholder comes right after a placeholder. The map's tile gateway matches the rest of a template literally against a tile URL's path, where NSURL, through which MapLibre makes its requests, writes any other character percent-encoded; it takes a request with a query or fragment, or one whose placeholders repeat, for no tile; and it reads a placeholder's digits greedily. So it would never route such a template's tiles, and the map would fetch them online inside installed regions ([ADR 0031](decisions.md)) |
| `tilejson` | the HTTPS URL of the source's TileJSON, on one of the same hosts, followed by `/` |
| `schema` | `shortbread-1.0` for a basemap source (a style written for Shortbread 1.0 draws it: VersaTiles serves 1.1), `versatiles-landcover-1.0` for a land cover source, `terrarium` for a terrain source |
| `format` | `mvt` for a basemap or land cover source; `webp` or `png` for a terrain source |
| `tile_size` | terrain sources only, and required there: 256 or 512 |
| `min_zoom`, `max_zoom` | 0–22, with `min_zoom` ≤ `max_zoom`. JSON Schema cannot compare two fields, so `pipeline/src/maqs/schemas.py` checks the order after the schema |
| `attribution` | a non-empty list of display strings, each verbatim from `DATA_LICENSE.md` (a test checks) |

**Hosts.** A source is on `tiles.versatiles.org`, `vector.openstreetmap.org` or `tiles.mapterhorn.com`, in lowercase ([ADR 0052](decisions.md)). The package has this list built in (`MaqsConfiguration.defaultTileHosts`, which an app can add its own hosts to) and refuses a file that names any other, and the schema has the same one. Today's file uses only the first. A new host goes into both lists, and into `sources.json` only once the apps in use have a package version that knows it.

No other field is allowed, so a basemap source cannot carry `tile_size`. Every URL, zoom range, schema, format and attribution string in the file was checked against the live VersaTiles TileJSON on 2026-10-16, and the terrain tile size against a live tile ([ADR 0012](decisions.md)).

Clients check the URLs too: each must be HTTPS, on a host they know (package versions before ADR 0052 take any) and with no user name or password, `tiles` once `0` stands in for each placeholder, and a `tiles` template with a `?`, `#` or line terminator anywhere, a `{` in its host, braces other than `{z}`, `{x}` and `{y}` once each in that order, a character outside the path characters above or a digit or placeholder right after a placeholder is refused before that. The schema refuses each of these, so a file with such a URL fails in CI instead of in every client, which would keep its last good copy ([ADR 0031](decisions.md)).

Compatibility rule: clients ignore fields they do not know, and a structural change bumps `sources_version`. A client that meets an unknown `sources_version`, or cannot parse the file, keeps using its cached or bundled copy. From each layer's list, which is in priority order, a client uses the first source it can use.

## Build report (`build-report.json`, `report_version` 1)

Every run writes `dist/<region>/build-report.json`, also when a step fails. `--region base` writes one `dist/base/build-report.json` for all base packs, with one step per pack named `base-<pack>`.

| Field | Meaning |
|---|---|
| `report_version` | 1 |
| `region` | the region id, or `base` for the base packs |
| `built_at` | ISO 8601 UTC, `YYYY-MM-DDTHH:MM:SSZ` |
| `tools` | tool name → version found (`dev` for the Homebrew `pmtiles` build) |
| `steps[]` | `name`, `status` (`built`, `reused` from the previous release, `skipped`, `omitted` when the region needs none of the step's files or goes without them, or `failed`), `seconds`, `command` (the argv of the step's main tool run: the tile tool, or tippecanoe for trails and places; empty for curvature and boundaries and when skipped or reused), `outputs[]`, `anomalies`, `anomaly_count`, `anomaly_kinds`, and `error` when failed |
| `steps[].outputs[]` | `file`, `layer` (the step's layer; `basemap` for a base pack), `layer_schema_version` (the layer's version, as in the file name), `data_date` (the UTC date of this run, `YYYY-MM-DD`, one value for the whole run, also for the outputs of a skipped step; a reused output keeps the previous manifest's date), `build_key` (as in the manifest; null for a layer without one, for a source without an ETag and for a skipped step, whose file may come from an older source), `bytes`, `sha256`, `tile_type`, `min_zoom`, `max_zoom`, `tiles`, `compression`, `attribution`, `source_data_date` (both null when the archive metadata has no value), and `source`: the archive the output was cut from (`https://download.versatiles.org/osm-vector/osm-vector.versatiles` for basemap and base packs, `https://download.versatiles.org/landcover-vector/landcover-vector.versatiles` for land cover, `https://download.versatiles.org/elevation-raster/elevation-raster.versatiles` for terrain, `https://download.mapterhorn.com` for terrain-hd, which reads several archives there; null for the overlays and SQLite files). A SQLite output has `tile_type`, `min_zoom`, `max_zoom`, `tiles` and `compression` null, takes `attribution` and `source_data_date` from its metadata row (`attribution`, `osm_timestamp`), and adds `rows`: table → row count (`trails`; `places`; `segments`, `corners` and `junctions`; `areas`, `road_pieces` and `area_roads`) |
| `steps[].anomalies` | data problems the step recorded and built past, each `{kind, id, message}`, in the order found and capped at 1,000 entries. `id` names the object: `way/<id>`, `relation/<id>`, `node/<id>`, the region id (`terrain_missing`) the terrain file name (`terrain_unreadable`) or the step (`source_down`) |
| `steps[].anomaly_count` | the total before the cap |
| `steps[].anomaly_kinds` | kind → count over all anomalies, not capped, sorted by kind |
| `validation` | `ok`, and `failures`: a list of `<step>: <message>` |

A skipped or reused step builds nothing, so it reports no anomalies; they are in the report of the run that built its outputs. The tile steps record one kind, `source_down`: Mapterhorn's coverage could not be read, and the message says whether the `terrain-detail` file was taken from the last release or left out. The data steps record these kinds:

| Step | Kind | Recorded for |
|---|---|---|
| trails | `missing_member` | a member way missing from the extract or with fewer than two located nodes |
| trails | `reversed` | a relation with member ways stored against the route direction; one entry per relation, "`<k>` of `<n>` member ways reversed" |
| trails | `gap` | the first way of every leg after the first, with the gap in metres |
| trails | `role` | a member way with role `alternative`, `excursion` or `connection`, kept in the geometry |
| trails | `relation_member` | a relation with relation members (a superroute), which are ignored |
| trails | `no_geometry` | a relation with no way member in the extract, or none that is walked |
| trails | `ride` | a member way that is a lift or a ferry, left out of the geometry |
| trails | `difficulty` | an unknown `cai_scale` or `sac_scale` value on the relation |
| trails | `terrain_missing` | no terrain archive in the output directory; ascent and descent are null |
| trails | `terrain_unreadable` | a terrain archive or tile that cannot be read; ascent and descent are null from then on |
| trails | `terrain_no_coverage` | a trail none of whose samples has a terrain tile |
| trails | `terrain_gap` | a trail some of whose samples have no terrain tile |
| places | `ele` | an `ele` value that does not parse |
| curvature | `too_short` | a way with fewer than two located nodes, skipped |
| curvature | `unlocated_nodes` | a way with some unlocated nodes, kept and joined over them |
| boundaries | `incomplete` | an area some of whose border ways are not in the extract, skipped. Normal for the areas across the extract's edge, so a region has a few hundred |
| boundaries | `open_outline` | an area whose border ways are all there and do not close, skipped |
| boundaries | `unnamed` | an area without a `name`, skipped |
| boundaries | `open_coast` | an area in which the coastline does not separate land from sea, for example because it ends inside the area; kept uncut |
| boundaries | `coast_direction` | an area where a coastline looks drawn the wrong way round: one stretch of the shore has the land on the other side from the rest, or a closed coastline has the sea inside. The longer side decides; check the outline |
| boundaries | `no_land` | an area with no land on its side of the coastline, skipped |

Compatibility rule: readers ignore unknown fields. A new `report_version` means a field changed meaning or was removed. `maqs manifest` reads `layer`, `layer_schema_version` and `data_date`; a report written before outputs had them is refused (below).

## Validation rules

Every output is checked, including the outputs of a step skipped because they already exist. A file reused from the previous release that fails a check is built instead. Every tile archive, overlays included:

- smaller than 1.9 GiB (`1.9 × 2^30` bytes);
- a readable PMTiles v3 header, and every section (root directory, metadata, leaf directories, tile data) ends within the file, so a tail-truncated archive is rejected;
- tile compression gzip or none, internal compression gzip or none;
- metadata that parses as a JSON object; the stored metadata is at most 8 MiB and ends within the file, and gzip-compressed metadata may inflate to at most 8 MiB;
- metadata the apps' PMTiles reader (`MaqsPMTiles`, through Foundation's `JSONSerialization`) reads as the pipeline does. No key twice in one object, at any depth: Python's `json` keeps the last value and Foundation the first, and Swift counts canonically equivalent spellings (`é` as one character or as `e` and a combining accent) as one key. No `NaN`, `Infinity` or `-Infinity`, and no number of more than 38 digits or with an exponent beyond ±90: Python reads them, and Foundation refuses the whole archive over those and over some long or large numbers (a long literal becomes a decimal number whose exponent must stay within −128 to 127), so the rule bounds the literal and refuses a few numbers Foundation would read, such as `1e200`. No nesting deeper than 64 levels of arrays and objects, the top-level object counted: Foundation reads 512 and refuses the archive beyond that, and Python's `json` fails past about 1,000. No lone surrogate (an unpaired `\uD800` to `\uDFFF` escape) in a key or string, which Python reads and Foundation refuses with the archive;
- the zoom range exactly as the layer specifies: 6–14 for the trails overlay, 8–14 for the places overlay, and the ranges in the tile-archive table above;
- for `basemap`, `landcover`, `terrain` and base packs, header bounds equal to the region's or the pack's box, to within 1e-7°, the header's unit; for `terrain-detail`, bounds inside the region's box;
- the tile type the layer allows: MVT for the basemap, land cover, base packs and overlays, WebP or PNG for the terrain layers. MLT is rejected: the VersaTiles archive the basemap is cut from holds MVT, and whether MapLibre Native iOS 7.1.0 renders MLT is unverified;
- for every terrain archive, metadata `MaqsTerrain` opens (`LocalTileProvider`): a `tile_schema` that is a string must be `dem/terrarium`, and a `tile_size` entry must be 256 or 512 (without one, `MaqsTerrain` assumes 512). Otherwise the archive would ship and fail to open on every phone; `versatiles merge`, for one, writes `tile_schema: "rgba"` ([ADR 0024](decisions.md), change 6);
- for every terrain archive, once the checks above pass, every tile as many pixels wide and high as that `tile_size` (512 without one), which `MaqsTerrain` requires of each tile it decodes. The size comes from the tile's image header (WebP: its VP8, VP8L or VP8X chunk; PNG: its IHDR chunk), read without decoding the pixels, so a VP8X header's canvas size is taken without reading the frame inside it. The first tile in tile id order whose header is unreadable or gives another size fails the archive, named by its `z/x/y`;
- at least one tile;
- last, `pmtiles verify`, the format's own check, finds nothing wrong: a directory that adds up, and a header whose zoom range and counts are the tiles';
- clustered (the header's `clustered` flag set), as the archives `versatiles convert`, `pmtiles extract`, `pmtiles merge` and tippecanoe write are;
- its SHA-256 recorded.

Every SQLite file:

- smaller than 1.9 GiB;
- opens read-only and `PRAGMA integrity_check` answers `ok`;
- every table of its layer exists: `metadata`, `trails`, `trails_fts`, `trails_rtree`; `metadata`, `places`, `places_fts`, `places_rtree`; `metadata`, `segments`, `corners`, `junctions`, `segments_rtree`, `corners_rtree`; `metadata`, `areas`, `areas_fts`, `areas_rtree`, `road_pieces`, `area_roads`;
- `metadata` has exactly one row, its `layer` and `region` match the step and the region, and its `schema_version` is the layer's `layer_schema_version` (1 for all four today);
- the row counts of the counted tables are recorded, and a count outside the region's `expect` range in `config/regions.yaml` fails the step (`trails` for the `trails` table, `places` for `places`, `curvature_segments` for `segments`, `areas` for `areas`, `road_pieces` for `road_pieces`; `corners`, `junctions` and `area_roads` have no range). A region without an `expect` entry records its counts unchecked. A table with zero rows logs a warning, also when zero is inside the range. The boundaries step fails before it writes a file when there are roads and areas and no road lies in an area;
- its SHA-256 recorded.

Base packs must also be under 15 MB (15,000,000 bytes). For every `fixture: true` region (today `test`) the build prints a warning when its basemap plus terrain exceed 5,000,000 bytes. A failed check fails the step, and the build exits non-zero.

`maqs check-config` checks the configuration. It loads `config/regions.yaml` with the checks listed in [`docs/architecture.md`](architecture.md) and validates it against `config/schemas/regions.schema.json`; an invalid file, a key the schema does not name included, exits 1 with a message that names the region or base pack. It validates `config/sources.json` against `config/schemas/sources.schema.json` and then checks `min_zoom` ≤ `max_zoom` on every source. It then looks up every published region in the table of height models in `DATA_LICENSE.md`; a region that isn't there exits 1, before anything is built. With `--manifest <path>` it also validates that manifest against `config/schemas/manifest.schema.json`. A violation of either of those schemas exits 2 and names the file and the JSON Pointer of the offending value, for example `manifest.json: /regions/0/layers/trails/0/url: …`; when there are several, it reports the deepest.

Validation follows JSON Schema draft 2020-12, where `pattern` is an ECMA-262 regular expression. Python's `re` differs from it in three places the schemas would hit. `\d` matches any Unicode digit, so the patterns spell digits `[0-9]`. `$` also matches before a final newline, so `pipeline/src/maqs/schemas.py` makes a pattern's final `$` match only at the end of the string. A validator that hands the patterns to Python's `re` unchanged accepts a value ending in a newline that maqs rejects. `.` matches no line terminator in ECMA-262 (LF, CR, U+2028, U+2029) and every character but LF in Python, and `schemas.py` does not change it, so the patterns never use a bare `.`: where any character but a line terminator is meant they spell `[^\n\r\u2028\u2029]`, and the `tiles` pattern of `sources.schema.json` lists the characters it allows, and a test over `config/schemas/` refuses a bare `.` in any pattern ([ADR 0024](decisions.md), change 2, option B).

`maqs manifest` checks in code what the schema cannot express:

- every region it covers has `dist/<region>/build-report.json`: every non-fixture region for a `data-YYYY-MM` release, the `--regions` list for `data-ci`, where an unknown id fails;
- every report parses, has `validation.ok` true (otherwise the command lists its failures), and every output in it carries `layer`, `layer_schema_version` and `data_date`. A report from before the versioned file names is refused with a hint to rebuild with `--force`;
- every report belongs where it sits: its `region` is the name of its directory, and every output file starts with `<region>-`, or `base-<pack>-` for a base pack's step. A report copied into the wrong directory is refused;
- every covered region has entries for the seven standard layers (`basemap`, `landcover`, `terrain`, `trails`, `places`, `curvature`, `boundaries`); the outputs of a failed step do not count;
- when base packs are configured, `dist/base/build-report.json` exists and every pack's step built at least one output, all of layer `basemap`;
- with `--previous`, the previous manifest passes the schema and, for a `data-YYYY-MM` release, is an earlier dated release or the same month;
- after the carry-over, every entry's `url` ends in its `file`, and no entry of a `data-YYYY-MM` manifest points at `data-ci`;
- `created_at` is UTC and not older than the newest report's `built_at`, and a NaN or infinite number is never written.

The whole manifest, carried-over entries included, is then validated against the schema and written through a temporary file and a rename. A failure exits 1 with the reason. A `--release` that is neither `data-YYYY-MM` (month 01 to 12) nor `data-ci`, `data-ci` without `--regions`, or `--regions` with a dated release is a usage error and exits 2.
