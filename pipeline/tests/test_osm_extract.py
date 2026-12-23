import dataclasses
import hashlib
import json
import re
import subprocess
from pathlib import Path

import osmium
import osmium.osm.mutable as mutable
import pytest

from maqs import tools
from maqs.cache import FetchError
from maqs.config import load_config
from maqs.context import BuildContext
from maqs.osm import extract

REAL = Path(__file__).resolve().parents[2] / "config" / "regions.yaml"
NORD_EST = "europe-italy-nord-est"


@pytest.fixture
def cfg():
    return load_config(REAL)


def make_ctx(cfg, tmp_path, region_id):
    return BuildContext(
        config=cfg,
        dist=tmp_path / "dist",
        cache=tmp_path / ".cache",
        force=False,
        region=cfg.region(region_id),
    )


@pytest.fixture
def veneto(cfg, tmp_path):
    return make_ctx(cfg, tmp_path, "veneto")


@pytest.fixture
def test_region(cfg, tmp_path):
    return make_ctx(cfg, tmp_path, "test")


@pytest.fixture
def osmium_bin(monkeypatch):
    monkeypatch.setattr(tools, "find_tool", lambda name: Path(f"/usr/bin/{name}"))


@pytest.fixture
def no_download(monkeypatch):
    def refuse(*args, **kwargs):
        raise AssertionError("no download expected")

    monkeypatch.setattr(extract, "download", refuse)


def seed_geofabrik(ctx, kind="latest"):
    path = ctx.cache / "geofabrik" / f"{NORD_EST}-{kind}.osm.pbf"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(b"pbf")
    return path


def record_runs(monkeypatch):
    calls: list[list[str]] = []

    def fake_run(argv, **kw):
        argv = [str(a) for a in argv]
        calls.append(argv)
        for i, a in enumerate(argv):
            if a == "-o":  # every osmium command here writes its -o path
                Path(argv[i + 1]).parent.mkdir(parents=True, exist_ok=True)
                Path(argv[i + 1]).write_bytes(b"osm")
        return None

    monkeypatch.setattr(tools, "run", fake_run)
    return calls


def partial_file(argv, dst):
    """The `-o` file of an osmium run into `dst`, checked to end the command as
    `-o <it> --overwrite` and to be `<name>.<random>.tmp.osm.pbf` next to `dst`."""
    assert argv[-3] == "-o" and argv[-1] == "--overwrite"
    partial = Path(argv[-2])
    stem = re.escape(dst.name.removesuffix(".osm.pbf"))
    assert partial.parent == dst.parent
    assert re.fullmatch(rf"{stem}\.[^./]+\.tmp\.osm\.pbf", partial.name), partial.name
    return partial


def test_an_extract_id_becomes_a_dashed_file_name():
    assert extract.extract_name("europe/italy/nord-est") == NORD_EST


def test_require_region_returns_region_or_raises(cfg, tmp_path):
    ctx = make_ctx(cfg, tmp_path, "veneto")
    assert ctx.require_region().id == "veneto"
    base = dataclasses.replace(ctx, region=None)
    with pytest.raises(ValueError, match="needs a region"):
        base.require_region()


def test_region_extract_ids_require_osm(cfg, tmp_path):
    ctx = make_ctx(cfg, tmp_path, "veneto")
    assert extract.region_extract_ids(ctx) == ("europe/italy/nord-est",)
    no_osm = dataclasses.replace(cfg.region("veneto"), osm=None)
    ctx2 = dataclasses.replace(ctx, region=no_osm)
    with pytest.raises(FetchError, match="no osm.geofabrik"):
        extract.region_extract_ids(ctx2)


def test_geofabrik_pbf_downloads_once_with_md5_check(veneto, monkeypatch):
    payload = b"pbf-bytes"
    digest = hashlib.md5(payload).hexdigest()
    fetched: list[str] = []

    def fake_download(url, dest, **kw):
        fetched.append(url)
        dest.parent.mkdir(parents=True, exist_ok=True)
        sidecar = f"{digest}  nord-est-latest.osm.pbf\n".encode()
        dest.write_bytes(sidecar if url.endswith(".md5") else payload)

    monkeypatch.setattr(extract, "download", fake_download)
    path = extract.geofabrik_pbf(veneto)
    assert path == veneto.cache / "geofabrik" / f"{NORD_EST}-latest.osm.pbf"
    assert path.read_bytes() == payload
    assert fetched == [
        "https://download.geofabrik.de/europe/italy/nord-est-latest.osm.pbf.md5",
        "https://download.geofabrik.de/europe/italy/nord-est-latest.osm.pbf",
    ]
    extract.geofabrik_pbf(veneto)
    veneto.force = True
    extract.geofabrik_pbf(veneto)
    assert len(fetched) == 2  # reused, even with --force


def test_fetch_extract_downloads_once_and_reuses(tmp_path, monkeypatch):
    payload = b"pbf-bytes"
    digest = hashlib.md5(payload).hexdigest()
    fetched: list[str] = []

    def fake_download(url, dest, **kw):
        fetched.append(url)
        dest.parent.mkdir(parents=True, exist_ok=True)
        sidecar = f"{digest}  nord-est-latest.osm.pbf\n".encode()
        dest.write_bytes(sidecar if url.endswith(".md5") else payload)

    monkeypatch.setattr(extract, "download", fake_download)
    cache = tmp_path / "cache"
    path = extract.fetch_extract(cache, "europe/italy/nord-est")
    assert path == cache / "geofabrik" / f"{NORD_EST}-latest.osm.pbf"
    assert path.read_bytes() == payload
    assert len(fetched) == 2  # sidecar + file
    assert extract.fetch_extract(cache, "europe/italy/nord-est") == path
    assert len(fetched) == 2  # reused, not downloaded again


def test_geofabrik_pbf_rejects_md5_mismatch_and_caches_nothing(veneto, monkeypatch):
    def fake_download(url, dest, **kw):
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_bytes(b"0" * 32 + b"  x\n" if url.endswith(".md5") else b"corrupt")

    monkeypatch.setattr(extract, "download", fake_download)
    with pytest.raises(FetchError, match="md5 mismatch"):
        extract.geofabrik_pbf(veneto)
    assert not [p for p in (veneto.cache / "geofabrik").iterdir()]


def test_hiking_pbf_runs_tags_filter_once(veneto, osmium_bin, no_download, monkeypatch):
    calls = record_runs(monkeypatch)
    src = seed_geofabrik(veneto)
    out = extract.hiking_pbf(veneto)
    assert out == src.with_name(f"{NORD_EST}-hiking.osm.pbf")
    expected = ["/usr/bin/osmium", "tags-filter", str(src), "r/route=hiking"]
    assert len(calls) == 1 and calls[0][:-3] == expected
    tmp = partial_file(calls[0], out)
    assert out.exists()
    assert not tmp.exists()
    extract.hiking_pbf(veneto)
    assert len(calls) == 1


def test_write_poly_from_geojson_features(tmp_path):
    triangle = [[12.2, 46.0], [12.3, 46.0], [12.3, 46.1], [12.2, 46.0]]
    hole = [[12.21, 46.01], [12.22, 46.01], [12.22, 46.02], [12.21, 46.01]]
    other = [[13.0, 46.0], [13.1, 46.0], [13.1, 46.1], [13.0, 46.0]]
    features = [
        {
            "type": "Feature",
            "geometry": {"type": "MultiPolygon", "coordinates": [[triangle, hole]]},
            "properties": {},
        },
        {
            "type": "Feature",
            "geometry": {"type": "Polygon", "coordinates": [other]},
            "properties": {},
        },
    ]
    path = tmp_path / "clip.poly"
    assert extract.write_poly(features, path, "veneto") == 3
    text = path.read_text(encoding="utf-8")
    assert text.startswith("veneto\n")
    assert text.count("END\n") == 4  # three sections + the file terminator
    assert "!" in text.split("END")[1]  # second section is the inner ring
    assert "   12.2 46.0\n" in text
    assert "   13.1 46.1\n" in text


def test_write_poly_rejects_non_polygons(tmp_path):
    point = {"type": "Feature", "geometry": {"type": "Point", "coordinates": [1, 2]}}
    with pytest.raises(FetchError, match="no polygon rings"):
        extract.write_poly([point], tmp_path / "x.poly", "x")


def test_clip_poly_runs_getid_and_export(veneto, osmium_bin, no_download, monkeypatch):
    calls: list[list[str]] = []
    ring = [[12.2, 46.0], [12.3, 46.0], [12.3, 46.1], [12.2, 46.0]]
    feature = {
        "type": "Feature",
        "geometry": {"type": "Polygon", "coordinates": [ring]},
        "properties": {"@id": 43648},
    }

    def fake_run(argv, **kw):
        argv = [str(a) for a in argv]
        calls.append(argv)
        out = Path(argv[argv.index("-o") + 1])
        out.parent.mkdir(parents=True, exist_ok=True)
        if argv[1] == "export":
            out.write_text("\x1e" + json.dumps(feature) + "\n", encoding="utf-8")
        else:
            out.write_bytes(b"pbf")

    monkeypatch.setattr(tools, "run", fake_run)
    seed_geofabrik(veneto)
    poly = extract.clip_poly(veneto)
    admin_pbf = veneto.cache / "veneto" / "admin.osm.pbf"
    assert poly == veneto.cache / "veneto" / "clip.poly"
    assert poly.read_text(encoding="utf-8").startswith("veneto\n")
    assert calls[0][:3] == ["/usr/bin/osmium", "getid", "-r"]
    assert "r43648" in calls[0]
    assert calls[1][1:4] == ["export", str(admin_pbf), "-f"]
    assert "geojsonseq" in calls[1]
    assert not admin_pbf.exists()  # intermediates removed


def box(west, south, east, north):
    return [[west, south], [east, south], [east, north], [west, north], [west, south]]


def relation(osm_id, *rings):
    return {
        "type": "Feature",
        "geometry": {"type": "MultiPolygon", "coordinates": [list(rings)]},
        "properties": {"@id": osm_id},
    }


@pytest.mark.parametrize(
    "inner",
    [
        pytest.param(box(4.2, 45.2, 4.4, 45.4), id="inside"),
        pytest.param(box(4.0, 45.2, 4.4, 45.4), id="inside-on-the-border"),
        pytest.param(box(4.5, 45.5, 5.5, 46.5), id="across-the-border"),
        pytest.param(box(4.0, 45.0, 5.0, 46.0), id="the-same-outline"),
    ],
)
def test_refuses_relations_that_overlap(inner):
    # osmium extract takes a point in two rings for one outside, so the overlap would be cut out
    features = [relation(7378, box(4.0, 45.0, 5.0, 46.0)), relation(4850450, inner)]
    with pytest.raises(FetchError, match="relations 7378 and 4850450 overlap near"):
        extract.refuse_overlaps(features)


def test_accepts_relations_that_share_a_border():
    # the same slanted border, drawn in opposite directions as two neighbours' rings draw it
    west = [[4.0, 45.0], [5.1, 45.0], [4.9, 45.7], [5.3, 46.0], [4.0, 46.0], [4.0, 45.0]]
    east = [[6.0, 45.0], [6.0, 46.0], [5.3, 46.0], [4.9, 45.7], [5.1, 45.0], [6.0, 45.0]]
    extract.refuse_overlaps([relation(1, west), relation(2, east)])


def test_accepts_a_relation_that_fills_the_hole_of_another():
    hole = box(4.4, 45.4, 4.6, 45.6)
    extract.refuse_overlaps([relation(1, box(4.0, 45.0, 5.0, 46.0), hole), relation(2, hole)])


@pytest.fixture
def two_relations(cfg, tmp_path, osmium_bin, no_download, monkeypatch):
    """The context of a region clipped by relations 7378 and 4850450, and the features osmium
    export writes for them, for the test to fill."""
    region = dataclasses.replace(cfg.region("veneto"), clip={"admin": [7378, 4850450]})
    ctx = dataclasses.replace(make_ctx(cfg, tmp_path, "veneto"), region=region)
    features = []

    def fake_run(argv, **kw):
        out = Path(argv[argv.index("-o") + 1])
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_text("".join(f"\x1e{json.dumps(f)}\n" for f in features), encoding="utf-8")

    monkeypatch.setattr(tools, "run", fake_run)
    seed_geofabrik(ctx)
    return ctx, features


def test_clip_poly_leaves_no_clip_when_relations_overlap(two_relations):
    ctx, features = two_relations
    features += [
        relation(7378, box(4.0, 45.0, 5.0, 46.0)),
        relation(4850450, box(4.2, 45.2, 4.4, 45.4)),
    ]
    with pytest.raises(FetchError, match="relations 7378 and 4850450 overlap"):
        extract.clip_poly(ctx)
    assert not list((ctx.cache / "veneto").iterdir())


def line(osm_id):
    """What an outline that does not close can come out as: no area."""
    geometry = {"type": "LineString", "coordinates": [[4.0, 45.0], [5.0, 45.0]]}
    return {"type": "Feature", "geometry": geometry, "properties": {"@id": osm_id}}


@pytest.mark.parametrize("rest", [[], [line(4850450)]], ids=["absent", "no-area"])
def test_clip_poly_leaves_no_clip_when_one_of_two_relations_is_missing(two_relations, rest):
    ctx, features = two_relations
    features += [relation(7378, box(4.0, 45.0, 5.0, 46.0)), *rest]
    with pytest.raises(FetchError, match=r"veneto: clip.admin 4850450 produced no polygon rings"):
        extract.clip_poly(ctx)
    assert not list((ctx.cache / "veneto").iterdir())


def test_clip_poly_names_every_missing_relation(two_relations):
    ctx, _ = two_relations
    with pytest.raises(FetchError, match="clip.admin 7378, 4850450 produced no polygon rings"):
        extract.clip_poly(ctx)


def test_clip_poly_names_the_only_relation_when_it_is_missing(two_relations):
    ctx, _ = two_relations
    ctx.region = dataclasses.replace(ctx.region, clip={"admin": [42611]})
    with pytest.raises(FetchError, match="clip.admin 42611 produced no polygon rings"):
        extract.clip_poly(ctx)


def fail_getid(monkeypatch, stderr, returncode=1):
    """Let `osmium getid` write its file and still exit 1, as it does when an object is missing."""
    export = tools.run

    def fake_run(argv, **kw):
        export(argv, **kw)
        if argv[1] == "getid":
            raise tools.ToolError([str(a) for a in argv], returncode, stderr)

    monkeypatch.setattr(tools, "run", fake_run)


def test_clip_poly_names_the_relation_whose_border_way_getid_did_not_find(
    two_relations, monkeypatch
):
    # osmium getid says nothing about what is missing, only exits 1
    ctx, features = two_relations
    features.append(relation(7378, box(4.0, 45.0, 5.0, 46.0)))
    fail_getid(monkeypatch, stderr="")
    with pytest.raises(FetchError, match="clip.admin 4850450 produced no polygon rings"):
        extract.clip_poly(ctx)
    assert not list((ctx.cache / "veneto").iterdir())


def test_clip_poly_warns_of_a_missing_member_that_no_outline_needs(
    two_relations, monkeypatch, caplog
):
    # a label node or a subarea outside the extract: getid exits 1 as for a border way, but both
    # areas come out whole
    ctx, features = two_relations
    features += [
        relation(7378, box(4.0, 45.0, 5.0, 46.0)),
        relation(4850450, box(5.0, 45.0, 6.0, 46.0)),
    ]
    fail_getid(monkeypatch, stderr="")
    text = extract.clip_poly(ctx).read_text(encoding="utf-8")
    assert text.count("END\n") == 3  # two rings + the file terminator
    [warning] = [r.getMessage() for r in caplog.records if r.levelname == "WARNING"]
    assert "veneto: clip.admin 7378, 4850450" in warning
    assert "a member that isn't part of the outline is missing" in warning


@pytest.mark.parametrize(
    ("returncode", "stderr"),
    [
        pytest.param(1, "PBF error: truncated data", id="getid-says-why"),
        pytest.param(2, "", id="another-exit-code"),
        pytest.param(-9, "", id="killed"),
    ],
)
def test_clip_poly_still_fails_when_getid_breaks_and_every_relation_has_its_area(
    two_relations, monkeypatch, returncode, stderr
):
    ctx, features = two_relations
    features += [
        relation(7378, box(4.0, 45.0, 5.0, 46.0)),
        relation(4850450, box(5.0, 45.0, 6.0, 46.0)),
    ]
    fail_getid(monkeypatch, stderr, returncode)
    with pytest.raises(tools.ToolError, match=f"exited {returncode}"):
        extract.clip_poly(ctx)
    assert not list((ctx.cache / "veneto").iterdir())


def test_clip_poly_passes_on_what_getid_says_when_it_breaks(two_relations, monkeypatch):
    # no area came out here either, but the extract is broken and the relations may be fine
    ctx, _ = two_relations
    fail_getid(monkeypatch, stderr="PBF error: truncated data")
    with pytest.raises(tools.ToolError, match="truncated data"):
        extract.clip_poly(ctx)


def test_clip_poly_writes_a_ring_for_each_relation_when_all_are_there(two_relations):
    ctx, features = two_relations
    features += [
        relation(4850450, box(5.0, 45.0, 6.0, 46.0)),
        relation(7378, box(4.0, 45.0, 5.0, 46.0)),
    ]
    text = extract.clip_poly(ctx).read_text(encoding="utf-8")
    assert text.count("END\n") == 3  # two rings + the file terminator


def test_clip_poly_is_none_without_clip(test_region, osmium_bin, monkeypatch):
    record_runs(monkeypatch)
    assert extract.clip_poly(test_region) is None


def test_region_pbf_uses_polygon_or_bbox(veneto, test_region, osmium_bin, no_download, monkeypatch):
    calls = record_runs(monkeypatch)
    for ctx in (veneto, test_region):
        seed_geofabrik(ctx)
    (veneto.cache / "veneto" / "clip.poly").parent.mkdir(parents=True)
    (veneto.cache / "veneto" / "clip.poly").write_text("veneto\nEND\n", encoding="utf-8")
    out = extract.region_pbf(veneto)
    assert out == veneto.cache / "veneto" / "region.osm.pbf"
    src = veneto.cache / "geofabrik" / f"{NORD_EST}-latest.osm.pbf"
    poly = veneto.cache / "veneto" / "clip.poly"
    assert calls[-1][:-3] == [
        *["/usr/bin/osmium", "extract", "--polygon", str(poly), "-s", "complete_ways"],
        str(src),
    ]
    tmp = partial_file(calls[-1], out)
    assert out.exists()
    assert not tmp.exists()
    out2 = extract.region_pbf(test_region)
    assert calls[-1][2:4] == ["--bbox", "12.21,46.08,12.29,46.13"]
    assert out2.name == "region.osm.pbf"


def test_region_hiking_pbf_uses_smart_strategy(cfg, tmp_path, osmium_bin, no_download, monkeypatch):
    calls = record_runs(monkeypatch)
    bbox_only = dataclasses.replace(cfg.region("veneto"), clip=None)
    ctx = dataclasses.replace(make_ctx(cfg, tmp_path, "veneto"), region=bbox_only)
    seed_geofabrik(ctx)
    out = extract.region_hiking_pbf(ctx)
    assert out == ctx.cache / "veneto" / "hiking.osm.pbf"
    assert [c[1] for c in calls] == ["tags-filter", "extract"]
    assert calls[-1][4:8] == ["-s", "smart", "-S", "types=route"]
    assert calls[-1][2] == "--bbox"
    extract.region_hiking_pbf(ctx)
    assert len(calls) == 2  # everything reused
    ctx.force = True
    extract.region_hiking_pbf(ctx)
    assert [c[1] for c in calls[2:]] == ["tags-filter", "extract"]


def test_filtered_region_pbf_filters_the_region_cut_once(
    test_region, osmium_bin, no_download, monkeypatch
):
    calls = record_runs(monkeypatch)
    seed_geofabrik(test_region)
    roads = ["w/highway=primary,secondary"]
    out = extract.filtered_region_pbf(test_region, "roads", roads)
    region = test_region.cache / "test" / "region.osm.pbf"
    assert out == test_region.cache / "test" / "roads.osm.pbf"
    assert [c[1] for c in calls] == ["extract", "tags-filter"]
    assert calls[-1][:-3] == ["/usr/bin/osmium", "tags-filter", str(region), *roads]
    assert not partial_file(calls[-1], out).exists()
    assert extract.filtered_region_pbf(test_region, "roads", roads) == out
    assert len(calls) == 2  # reused
    test_region.force = True
    extract.filtered_region_pbf(test_region, "roads", roads)
    assert [c[1] for c in calls[2:]] == ["extract", "tags-filter"]


def fail_after_writing(monkeypatch):
    """An osmium run that writes part of its -o file and then exits non-zero."""

    def fake_run(argv, **kw):
        argv = [str(a) for a in argv]
        Path(argv[argv.index("-o") + 1]).write_bytes(b"trunc")
        raise tools.ToolError(argv, 1, "interrupted")

    monkeypatch.setattr(tools, "run", fake_run)


def test_failed_cuts_leave_neither_the_output_nor_a_partial_file(
    test_region, osmium_bin, no_download, monkeypatch
):
    seed_geofabrik(test_region)
    fail_after_writing(monkeypatch)
    region_dir = test_region.cache / "test"
    with pytest.raises(tools.ToolError, match="interrupted"):
        extract.region_pbf(test_region)
    assert list(region_dir.iterdir()) == []
    region_dir.joinpath("region.osm.pbf").write_bytes(b"osm")
    with pytest.raises(tools.ToolError, match="interrupted"):
        extract.filtered_region_pbf(test_region, "roads", ["w/highway=primary"])
    assert sorted(p.name for p in region_dir.iterdir()) == ["region.osm.pbf"]


def test_failed_tags_filter_leaves_no_file_and_a_retry_runs_again(
    veneto, osmium_bin, no_download, monkeypatch
):
    src = seed_geofabrik(veneto)
    fail_after_writing(monkeypatch)
    with pytest.raises(tools.ToolError, match="interrupted"):
        extract.hiking_pbf(veneto)
    assert [p.name for p in src.parent.iterdir()] == [src.name]
    calls = record_runs(monkeypatch)
    out = extract.hiking_pbf(veneto)
    assert len(calls) == 1
    assert out.read_bytes() == b"osm"
    assert sorted(p.name for p in src.parent.iterdir()) == sorted([src.name, out.name])


def test_a_second_run_into_the_same_cut_meanwhile_writes_its_own_partial_file(
    tmp_path, osmium_bin, monkeypatch
):
    """Two builds sharing one cache: a second run into the same cut starts while the first is
    still writing. Each writes its own partial file, and both leave a complete cut."""
    src, dst = tmp_path / "in.osm.pbf", tmp_path / "out.osm.pbf"
    src.write_bytes(b"pbf")
    partials: list[Path] = []

    def fake_run(argv, **kw):
        partial = Path(argv[-2])
        partials.append(partial)
        partial.write_bytes(b"first" if len(partials) == 1 else b"second")
        if len(partials) == 1:
            extract.tags_filter(src, dst, ["r/route=hiking"])  # the other build, mid-run
            assert partial.read_bytes() == b"first"

    monkeypatch.setattr(tools, "run", fake_run)
    extract.tags_filter(src, dst, ["r/route=hiking"])
    assert partials[0] != partials[1]
    assert dst.read_bytes() == b"first"
    assert sorted(p.name for p in tmp_path.iterdir()) == ["in.osm.pbf", "out.osm.pbf"]


def test_successful_cut_leaves_only_the_final_file(
    test_region, osmium_bin, no_download, monkeypatch
):
    record_runs(monkeypatch)
    seed_geofabrik(test_region)
    out = extract.region_pbf(test_region)
    assert [p.name for p in out.parent.iterdir()] == ["region.osm.pbf"]
    assert out.read_bytes() == b"osm"


def test_the_extract_timestamp_is_its_replication_header_or_none_when_blank(
    osmium_bin, monkeypatch
):
    def reply(stdout):
        return lambda argv, **kw: subprocess.CompletedProcess(argv, 0, stdout, "")

    monkeypatch.setattr(tools, "run", reply("2026-10-06T20:21:06Z\n"))
    assert extract.osm_timestamp(Path("/x.pbf")) == "2026-10-06T20:21:06Z"
    monkeypatch.setattr(tools, "run", reply("\n"))
    assert extract.osm_timestamp(Path("/x.pbf")) is None


def seed_extract(ctx, extract_id):
    path = ctx.cache / "geofabrik" / f"{extract.extract_name(extract_id)}-latest.osm.pbf"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(b"pbf")
    return path


def test_places_pbf_cuts_every_extract_by_the_box_and_merges_them(
    cfg, tmp_path, osmium_bin, no_download, monkeypatch
):
    calls = record_runs(monkeypatch)
    region = dataclasses.replace(
        cfg.region("veneto"), places_extent="bbox", places_neighbours=("europe/austria",)
    )
    ctx = dataclasses.replace(make_ctx(cfg, tmp_path, "veneto"), region=region)
    nord_est = seed_extract(ctx, "europe/italy/nord-est")
    seed_extract(ctx, "europe/austria")
    peaks = ["n/natural=peak"]
    out = extract.places_pbf(ctx, peaks)
    assert out == ctx.cache / "veneto" / "places-box.osm.pbf"
    assert [c[1] for c in calls] == ["tags-filter", "extract", "tags-filter", "extract", "merge"]
    filtered = ctx.cache / "veneto" / f"places-filtered-{NORD_EST}.osm.pbf"
    assert calls[0][2:4] == [str(nord_est), *peaks]
    assert calls[1][2:4] == ["--bbox", "10.6231,44.7923,13.1021,46.6806"]
    assert calls[1][4] == str(filtered)
    cuts = [
        ctx.cache / "veneto" / f"places-{NORD_EST}.osm.pbf",
        ctx.cache / "veneto" / "places-europe-austria.osm.pbf",
    ]
    assert calls[-1][:-3] == ["/usr/bin/osmium", "merge", *map(str, cuts)]
    tmp = partial_file(calls[-1], out)
    assert out.exists()
    assert not tmp.exists()
    extract.places_pbf(ctx, peaks)
    assert len(calls) == 5  # everything reused
    ctx.force = True
    extract.places_pbf(ctx, peaks)
    assert [c[1] for c in calls[5:]] == [
        "tags-filter",
        "extract",
        "tags-filter",
        "extract",
        "merge",
    ]


def test_places_pbf_keeps_the_region_cut_without_a_box_extent(
    test_region, osmium_bin, no_download, monkeypatch
):
    calls = record_runs(monkeypatch)
    seed_geofabrik(test_region)
    out = extract.places_pbf(test_region, ["n/natural=peak"])
    assert out == test_region.cache / "test" / "places.osm.pbf"
    assert [c[1] for c in calls] == ["extract", "tags-filter"]


ALPINE = ("europe/switzerland", "europe/liechtenstein")
SAME_DAY = "2026-12-01T20:21:06Z"


@pytest.fixture
def merged_region(cfg, tmp_path):
    """A context whose region is cut from two extracts."""
    region = dataclasses.replace(cfg.region("test"), osm={"geofabrik": list(ALPINE)})
    return dataclasses.replace(make_ctx(cfg, tmp_path, "test"), region=region)


def write_extract(ctx, extract_id, node_ids, timestamp):
    """A cached extract of bare nodes, with the replication timestamp Geofabrik writes."""
    path = ctx.cache / "geofabrik" / f"{extract.extract_name(extract_id)}-latest.osm.pbf"
    path.parent.mkdir(parents=True, exist_ok=True)
    header = osmium.io.Header()
    if timestamp is not None:
        header.set("osmosis_replication_timestamp", timestamp)
    with osmium.SimpleWriter(str(path), overwrite=True, header=header) as writer:
        for node_id in node_ids:
            writer.add_node(mutable.Node(id=node_id, version=1, location=(9.5, 47.1)))
    return path


def node_ids_of(pbf):
    return [node.id for node in osmium.FileProcessor(str(pbf), osmium.osm.NODE)]


def run_osmium_in_python(monkeypatch):
    """The suite runs without the osmium command, so `fileinfo` and `merge` are done here by
    pyosmium. Like the command, merge writes an object the inputs share once and carries over
    none of their headers, only what --output-header names. tags-filter copies its input."""
    calls: list[list[str]] = []

    def fake_run(argv, **kw):
        argv = [str(a) for a in argv]
        calls.append(argv)
        if argv[1] == "fileinfo":
            option = argv[argv.index("-g") + 1].removeprefix("header.option.")
            with osmium.io.Reader(argv[-1]) as reader:
                value = reader.header().get(option)
            return subprocess.CompletedProcess(argv, 0, f"{value}\n", "")
        out = argv[argv.index("-o") + 1]
        inputs = [a for a in argv[2 : argv.index("-o")] if a.endswith(".osm.pbf")]
        header = osmium.io.Header()
        for a in argv:
            if a.startswith("--output-header="):
                header.set(*a.removeprefix("--output-header=").split("=", 1))
        with osmium.SimpleWriter(out, overwrite=True, header=header) as writer:
            for node_id in sorted({n for pbf in inputs for n in node_ids_of(pbf)}):
                writer.add_node(mutable.Node(id=node_id, version=1, location=(9.5, 47.1)))
        return subprocess.CompletedProcess(argv, 0, "", "")

    monkeypatch.setattr(tools, "run", fake_run)
    return calls


def test_geofabrik_pbf_of_one_extract_is_the_download_itself(
    veneto, osmium_bin, no_download, monkeypatch
):
    calls = record_runs(monkeypatch)
    src = seed_geofabrik(veneto)
    assert extract.geofabrik_pbf(veneto) == src
    assert calls == []


def test_geofabrik_pbf_merges_several_extracts_into_the_regions_cache(
    merged_region, osmium_bin, no_download, monkeypatch
):
    calls = run_osmium_in_python(monkeypatch)
    write_extract(merged_region, ALPINE[0], [1, 2], SAME_DAY)
    write_extract(merged_region, ALPINE[1], [2, 3], SAME_DAY)
    out = extract.geofabrik_pbf(merged_region)
    assert out == merged_region.cache / "test" / "source.osm.pbf"
    assert node_ids_of(out) == [1, 2, 3]
    merges = [c for c in calls if c[1] == "merge"]
    assert len(merges) == 1
    assert extract.geofabrik_pbf(merged_region) == out
    assert [c for c in calls if c[1] == "merge"] == merges  # reused
    merged_region.force = True
    extract.geofabrik_pbf(merged_region)
    assert len([c for c in calls if c[1] == "merge"]) == 2


def test_a_merged_file_keeps_the_date_its_extracts_share(
    merged_region, osmium_bin, no_download, monkeypatch
):
    run_osmium_in_python(monkeypatch)
    write_extract(merged_region, ALPINE[0], [1], SAME_DAY)
    write_extract(merged_region, ALPINE[1], [2], SAME_DAY)
    assert extract.osm_timestamp(extract.geofabrik_pbf(merged_region)) == SAME_DAY


def test_extracts_without_a_date_merge_into_a_file_without_one(
    merged_region, osmium_bin, no_download, monkeypatch
):
    run_osmium_in_python(monkeypatch)
    write_extract(merged_region, ALPINE[0], [1], None)
    write_extract(merged_region, ALPINE[1], [2], None)
    assert extract.osm_timestamp(extract.geofabrik_pbf(merged_region)) is None


@pytest.mark.parametrize(
    "other, shown", [("2026-12-02T20:21:06Z", "2026-12-02T20:21:06Z"), (None, "no date")]
)
def test_extracts_of_different_dates_are_refused(
    merged_region, osmium_bin, no_download, monkeypatch, other, shown
):
    run_osmium_in_python(monkeypatch)
    write_extract(merged_region, ALPINE[0], [1], SAME_DAY)
    write_extract(merged_region, ALPINE[1], [2], other)
    with pytest.raises(FetchError) as exc:
        extract.geofabrik_pbf(merged_region)
    assert f"europe/switzerland ({SAME_DAY})" in str(exc.value)
    assert f"europe/liechtenstein ({shown})" in str(exc.value)
    assert not (merged_region.cache / "test" / "source.osm.pbf").exists()


def test_hiking_pbf_of_a_merged_region_sits_in_the_regions_cache(
    merged_region, osmium_bin, no_download, monkeypatch
):
    calls = run_osmium_in_python(monkeypatch)
    write_extract(merged_region, ALPINE[0], [1], SAME_DAY)
    write_extract(merged_region, ALPINE[1], [2], SAME_DAY)
    out = extract.hiking_pbf(merged_region)
    assert out == merged_region.cache / "test" / "source-hiking.osm.pbf"
    assert out.exists()
    source = merged_region.cache / "test" / "source.osm.pbf"
    assert calls[-1][:-3] == ["/usr/bin/osmium", "tags-filter", str(source), "r/route=hiking"]


def test_places_pbf_reads_each_of_a_regions_extracts_then_the_neighbours(
    merged_region, osmium_bin, no_download, monkeypatch
):
    calls = record_runs(monkeypatch)
    region = dataclasses.replace(
        merged_region.region, places_extent="bbox", places_neighbours=("europe/austria",)
    )
    ctx = dataclasses.replace(merged_region, region=region)
    sources = [seed_extract(ctx, e) for e in (*ALPINE, "europe/austria")]
    extract.places_pbf(ctx, ["n/natural=peak"])
    assert [c[2] for c in calls if c[1] == "tags-filter"] == [str(s) for s in sources]
    assert len([c for c in calls if c[1] == "merge"]) == 1  # the cuts only, not the extracts
