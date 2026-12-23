---
description: Add a region to config/regions.yaml and build it locally. Use when the user asks for a new region. A real region's build downloads its Geofabrik extract and its VersaTiles extracts, so it runs only when the user asks.
disable-model-invocation: true
---

# Add a region

A region is one entry in `config/regions.yaml`; the build matrix, the manifest, the release and the docs derive from it. Region ids are lowercase kebab-case and stable forever once released.

1. Read `docs/architecture.md` for the fields and the closest existing entry. Write one entry: `id`, names in `it` and `en`, the bbox, the Geofabrik extract (a list when no single one covers the region), an optional `clip.admin` list of OSM relation ids (the pipeline turns them into one `.poly` with a section per ring), and `places.extent` if its places should cover the whole box from neighbouring extracts (ADR 0020).
2. If the entry names a Geofabrik extract no other region uses, no workflow edit is needed: `build-maps.yml`'s `prepare` job caches every extract `maqs regions --json` lists. Every region leg restores all of them, though, so say how much the new extract adds to the legs' disk use (each leg fails under 9 GB free, ADR 0013 and ADR 0020).
3. Check the config: `cd pipeline && uv run maqs check-config && uv run maqs regions && uv run pytest`.
4. Build it once, telling the user first that this downloads the extract (cached afterwards): `uv run maqs build --region <id>`. Read `dist/<id>/build-report.json`: every asset under 1.9 GiB; flagged trails and other data anomalies are reported, not failures.
5. Update the README where it lists regions. The region reaches users only through the next full `build-maps.yml` run on `main` (skill `/dispatch-build-maps`).
