---
description: Add a region to config/regions.yaml and build it locally. Use when the user asks for a new region. A real region's build downloads its Geofabrik extract and its VersaTiles extracts, so it runs only when the user asks.
disable-model-invocation: true
---

# Add a region

A region is one entry in `config/regions.yaml`; the build matrix, the manifest, the release and the docs derive from it. Region ids are lowercase kebab-case and stable forever once released.

1. `cd pipeline && uv run maqs propose --extract <extract>` prints the entry (ADR 0048), after telling the user that it downloads the extract; `--admin <relation id>`, repeated, makes a region of a part of it. Settle what its comments ask: the names of a region of several relations, and which `admin_level` is the municipality. It sets `terrain_max_zoom: 11` by itself where ADR 0049 says so. `docs/architecture.md` has the fields. By hand, from the closest existing entry: a region that no single extract covers, whose borders the command refuses as incomplete.
2. If the entry names a Geofabrik extract no other region uses, no workflow edit is needed: `build-maps.yml`'s `extract` job downloads every extract its targets need, and each region's leg keeps only its own (ADR 0013). Say how much a new extract adds to the run's downloads (the job stops under 9 GB free, enough for the thirteen extracts' 6 GB, and has five hours), and check the size of the region's own set, neighbours included: its leg fails under 9 GB free beside them. The `release` job downloads the files of every region the run built, all of them with `region=all`, and stops under 27 GB free, so raise that figure in `build-maps.yml`, with its test, by the size of the new region's files (ADR 0013).
3. Check the config: `cd pipeline && uv run maqs check-config && uv run maqs regions && uv run pytest`.
4. Build it once, telling the user first that this downloads the extract (cached afterwards): `uv run maqs build --region <id>`. Read `dist/<id>/build-report.json`: every asset under 1.9 GiB; flagged trails and other data anomalies are reported, not failures. `maqs propose` with `--report dist/<id>/build-report.json` then prints `expect`, which every published region has.
5. Update the README where it lists regions. The region reaches users with the next scheduled `build-maps.yml` run, which builds a new region on top of the third that is due, or at once by hand with `-f region=<id> -f publish=true` (skill `/dispatch-build-maps`).
