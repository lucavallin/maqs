---
paths:
  - "Sources/MaqsData/**"
  - "Tests/MaqsDataTests/**"
  - "pipeline/src/maqs/sqlite_out.py"
  - "pipeline/src/maqs/geometry.py"
  - "pipeline/src/maqs/trails/**"
  - "pipeline/src/maqs/places/**"
  - "pipeline/src/maqs/curvature/**"
  - "pipeline/src/maqs/boundaries/**"
---

# SQLite layers and MaqsData

The SQLite outputs the pipeline writes and the read-only readers that query them.

## Rules

- Storage: SQLite with FTS5 (`unicode61`, `remove_diacritics`) and R*Tree on the system library; one geometry encoding (ADR 0010). Every SQLite output carries the `metadata` table (`schema_version`, `layer`, `region`, `data_date`, `osm_timestamp`, `attribution`) and uses FTS5 and R*Tree as `docs/data-format.md` describes; every format change bumps `layer_schema_version` and documents the compatibility rule.
- Readers are read-only and tolerant: `MaqsData` opens any installed region's SQLite read-only, returns typed empty results when nothing is installed, and never writes. It imports no other Maqs module (no `MaqsCore`, no `MaqsTerrain`) [ENFORCED: guard-edit.py S06]. Query APIs stay simple (bbox, FTS, id, bearing corridor, corners ahead) and bounded, each by a count limit or a distance cap: the cone by its `maxDistance` (at most 500 km) and an optional limit (ADR 0016, decision 5), the lookahead by its distance (at most 10 km); `Areas.children(of:)` and `Areas.areas(level:in:)` have no limit, because a level of the open files is at most a few thousand small values. `RoadMatcher` says which road a position is on (ADR 0041); what follows from that, such as what counts as ridden, is the app's. A fix's update stays bounded by `MatchModel`'s limits (8 places, 1,500 m of search) and `RoadGraph.maximumSize`. Queries are parameterised: never build SQL or an FTS5 expression from user text.
- Curvature segment: a road way (or run of ways) with a curvature score computed by our own pipeline step (three-point-circle radius per segment, summed per way with the same bands the `curvature` project uses, ADR 0005), plus name, ref, highway class, surface, length and geometry. Corner: a discrete curve on a segment: apex position, minimum radius (three-point circle over the way geometry), direction (left or right), entry and exit distance along the segment.

## Traps

- **`|` is a character of the encoded-polyline alphabet** (codes 63–126), so it can never separate polylines in text. Trail legs are joined by `;`.
- **FTS5 and R*Tree on Apple's system SQLite** were verified by a compiled probe on macOS and the iOS simulator (ADR 0001); `SQLITE_OMIT_LOAD_EXTENSION` is set, so no loadable extensions, ever.
- **libsqlite3 fails reads from a database file that was unlinked or renamed over while open** ("BUG IN CLIENT OF libsqlite3.dylib ... vnode unlinked while in use", then `SQLITE_IOERR_VNODE` on reads that miss the page cache). `immutable=1`, `mode=ro` and mmap do not avoid it, and `MaqsCore`'s install and removal trigger it. `MaqsData` reports `unreadable`; the app passes the current files to `setFiles(_:)` after every install, update or removal (ADR 0016).
- **The immutable URI needs the path percent-encoded.** `file:<path>?immutable=1` with a raw `#`, `?` or `%` in the path, or a space left unencoded, is misread and the open fails or misses the file.
- **A layer file is untrusted, and SQLite trusts it.** A view named like a table, or like an FTS5 shadow table, passes `pragma_table_info` and runs its own query, an endless one included, so `LayerFile.open` rejects any file with a view, found with `type LIKE 'view'` on `sqlite_schema` (ADR 0026). SQLite loads a schema row as a view whenever its type, read as text up to the first NUL, is `view` in any ASCII case (`VIEW`, `View`, a blob, `view\0x`: `OpeningTests.viewTypeSpelling`), and `=`, `COLLATE NOCASE` and `lower()` miss the blob and NUL spellings. Never `pragma_table_list`: it connects every virtual table first, FTS5 reads its `_config` table when it connects, and an endless view hidden as `places_fts_config` hung the check. Apple's SQLite reads values up to 2 GB, so `Connection` sets `SQLITE_LIMIT_LENGTH` to 16 MiB; the limit also refuses a longer bound parameter as `SQLITE_TOOBIG`, which reads as a damaged file, so `Statement.bind` throws `invalidInput` first. Apple's SQLite runs in defensive mode, where `PRAGMA writable_schema` cannot change the schema table: tests craft such files byte by byte (`LayerFileWriter.rewriteAsView`).
- **R\*Tree boxes are float32, rounded outward.** A stored `min_lon` of 12.2029055 reads back 12.2029037. Boxes still contain the geometry, but a probe needs a margin: ±1e-5° around a way's own end node, and 10 m more around a junction row's point, because the 5 m vertex merge can drop the node's vertex.
- **FTS5 words must be quoted and bound.** Unquoted user text (`AND`, `NEAR(`, `-`, `*`, a quote) is syntax. A quoted word with no tokens (`—`) makes a phrase that matches nothing: ignore it among other words, and treat a lone one as no results.
- **OSM does not split ways at junctions**, so a side road ends at a node inside another way and no `start_node`/`end_node` matches. The curvature layer's `junctions` table carries those links; `data-2026-10` files lack it, and the lookahead then follows end nodes only.
- **`oneway` 0 cannot tell `oneway=no` from no tag.** Readers infer one-way for `junction=roundabout` and `highway=motorway` when it is 0, so an explicit `no` on a roundabout reads as one-way.
