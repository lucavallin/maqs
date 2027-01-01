import sqlite3
from datetime import UTC, datetime
from hashlib import sha256
from pathlib import Path

import pytest

from maqs.config import RowRange, load_config
from maqs.context import BuildContext
from maqs.sqlite_out import COUNT_TABLES, TABLES, Metadata, write_sqlite
from maqs.steps.base import Anomaly, SourceDownError, Step, StepError, StepOutcome, run_step
from maqs.tools import ToolError, ToolMissing
from maqs.validate import Expectation, SqliteExpectation
from tests.helpers import write_pmtiles
from tests.step_fixtures import serve

REAL = Path(__file__).resolve().parents[2] / "config" / "regions.yaml"


class FakeStep(Step):
    name = "fake"
    layer = "basemap"

    def __init__(self, fail=False, raises=None, writes=True, anomalies=None):
        self.calls = 0
        self.fail = fail
        self.raises = raises
        self.writes = writes
        self.anomalies = anomalies or []

    def outputs(self, ctx):
        return [ctx.out_dir / f"{ctx.label}-fake.pmtiles"]

    def expectation(self, ctx, output):
        return Expectation(0, 14, frozenset({"mvt"}))

    def build(self, ctx):
        self.calls += 1
        if self.fail:
            raise ToolError(["versatiles", "convert"], 1, "kaboom")
        if self.raises:
            raise self.raises
        if self.writes:
            write_pmtiles(self.outputs(ctx)[0], max_zoom=14)
        return StepOutcome(["versatiles", "convert", "x"], list(self.anomalies))


@pytest.fixture
def ctx(tmp_path):
    cfg = load_config(REAL)
    return BuildContext(
        config=cfg,
        dist=tmp_path / "dist",
        cache=tmp_path / ".cache",
        force=False,
        region=cfg.region("test"),
    )


def test_out_dir_and_label_for_region(ctx):
    assert ctx.out_dir == ctx.dist / "test"
    assert ctx.label == "test"


def test_builds_then_skips_then_forces(ctx):
    step = FakeStep()
    first = run_step(step, ctx)
    assert first.status == "built"
    assert step.calls == 1
    assert first.outputs[0].tiles == 1
    assert first.command == ["versatiles", "convert", "x"]
    assert first.seconds >= 0
    second = run_step(step, ctx)
    assert second.status == "skipped"
    assert step.calls == 1
    assert second.outputs[0].file == "test-fake.pmtiles"
    ctx.force = True
    third = run_step(step, ctx)
    assert third.status == "built"
    assert step.calls == 2


def test_skipped_output_is_still_validated(ctx):
    step = FakeStep()
    run_step(step, ctx)
    out = step.outputs(ctx)[0]
    out.write_bytes(out.read_bytes()[:50])  # a crashed earlier run left a truncated file
    result = run_step(step, ctx)
    assert result.status == "failed"
    assert "truncated" in result.error
    assert "--force" in result.error


def test_tool_error_becomes_failed_result(ctx):
    result = run_step(FakeStep(fail=True), ctx)
    assert result.status == "failed"
    assert "kaboom" in result.error
    assert result.outputs == []
    assert result.command == ["versatiles", "convert"]


def test_os_error_in_build_becomes_failed_result(ctx):
    error = PermissionError(13, "Permission denied", "/dist/test/test-fake.pmtiles")
    result = run_step(FakeStep(raises=error), ctx)
    assert result.status == "failed"
    assert result.outputs == []
    assert result.command == []
    assert result.error == str(error)
    assert "Permission denied" in result.error


def test_missing_tool_becomes_failed_result(ctx):
    result = run_step(FakeStep(raises=ToolMissing("versatiles")), ctx)
    assert result.status == "failed"
    assert result.outputs == []
    assert result.error == "versatiles not found on PATH"


def test_unwritable_out_dir_becomes_failed_result(ctx):
    ctx.dist.mkdir(parents=True)
    (ctx.dist / "test").write_text("a file where the output directory should be", encoding="utf-8")
    step = FakeStep()
    result = run_step(step, ctx)
    assert result.status == "failed"
    assert step.calls == 0
    assert "test" in result.error


def test_build_that_writes_nothing_fails_validation(ctx):
    result = run_step(FakeStep(writes=False), ctx)
    assert result.status == "failed"
    assert result.command == ["versatiles", "convert", "x"]
    assert "No such file or directory" in result.error
    assert "test-fake.pmtiles" in result.error


def test_unexpected_errors_still_propagate(ctx):
    with pytest.raises(KeyError):
        run_step(FakeStep(raises=KeyError("bug")), ctx)


class SqliteWriterStep(FakeStep):
    """Writes a trails database whose `fill` runs the given SQL statements."""

    def __init__(self, *statements):
        super().__init__()
        self.statements = statements

    def outputs(self, ctx):
        return [ctx.out_dir / "test-trails.v1.sqlite"]

    def build(self, ctx):
        def fill(conn):
            for statement in self.statements:
                conn.execute(statement)

        write_sqlite(self.outputs(ctx)[0], "trails", Metadata("trails", "test", "d", None), fill)
        return StepOutcome([])


def test_a_full_disk_while_writing_sqlite_fails_the_step(ctx):
    # max_page_count stands in for the disk: SQLite answers SQLITE_FULL when the file reaches it.
    step = SqliteWriterStep(
        "PRAGMA max_page_count = 20",
        "CREATE TABLE filler (blob BLOB)",
        "INSERT INTO filler VALUES (zeroblob(1000000))",
    )
    result = run_step(step, ctx)
    assert result.status == "failed"
    assert result.command == []
    assert "database or disk is full" in result.error


def test_a_database_file_sqlite_cannot_open_fails_the_step(ctx):
    class UnopenableStep(FakeStep):
        def build(self, ctx):
            sqlite3.connect(ctx.out_dir / "missing-directory" / "x.sqlite")
            return StepOutcome([])

    result = run_step(UnopenableStep(), ctx)
    assert result.status == "failed"
    assert "unable to open database file" in result.error


@pytest.mark.parametrize(
    ("step", "message"),
    [
        pytest.param(SqliteWriterStep("SELEC 1"), "syntax error", id="syntax-error"),
        pytest.param(SqliteWriterStep("SELECT * FROM nowhere"), "no such table", id="no-table"),
        pytest.param(
            FakeStep(raises=sqlite3.OperationalError("no result code")),
            "no result code",
            id="no-result-code",
        ),
    ],
)
def test_a_sqlite_error_that_is_not_the_disk_is_a_bug_and_propagates(ctx, step, message):
    with pytest.raises(sqlite3.OperationalError, match=message):
        run_step(step, ctx)


def test_a_step_error_becomes_a_failed_result_with_no_command(ctx):
    error = StepError("nothing to build for test: drop the layer from --layers")
    result = run_step(FakeStep(raises=error), ctx)
    assert result.status == "failed"
    assert result.command == []
    assert result.outputs == []
    assert result.error == str(error)


def test_anomalies_are_kept_and_capped(ctx):
    found = [Anomaly("gap", f"relation/{i}", "gap of 12 m") for i in range(1200)]
    result = run_step(FakeStep(anomalies=found), ctx)
    assert result.status == "built"
    assert result.anomaly_count == 1200
    assert len(result.anomalies) == 1000
    assert result.anomalies[0] == Anomaly("gap", "relation/0", "gap of 12 m")


def test_anomaly_kinds_count_every_anomaly_not_just_the_capped_sample(ctx):
    found = [Anomaly("reversed", f"relation/{i}", "x") for i in range(1100)]
    found += [Anomaly("gap", f"relation/{i}", "y") for i in range(100)]
    result = run_step(FakeStep(anomalies=found), ctx)
    assert result.anomaly_count == 1200
    assert len(result.anomalies) == 1000
    assert result.anomaly_kinds == {"gap": 100, "reversed": 1100}
    assert list(result.anomaly_kinds) == ["gap", "reversed"]


def test_failed_validation_keeps_the_anomalies(ctx):
    found = [Anomaly("gap", "relation/1", "gap of 12 m")]
    result = run_step(FakeStep(writes=False, anomalies=found), ctx)
    assert result.status == "failed"
    assert result.anomalies == found
    assert result.anomaly_count == 1
    assert result.anomaly_kinds == {"gap": 1}


def test_each_output_gets_its_own_expectation(ctx):
    class TwoOutputs(FakeStep):
        def outputs(self, ctx):
            return [ctx.out_dir / "a.pmtiles", ctx.out_dir / "b.pmtiles"]

        def expectation(self, ctx, output):
            return Expectation(0, 14 if output.name == "a.pmtiles" else 12, frozenset({"mvt"}))

        def build(self, ctx):
            write_pmtiles(ctx.out_dir / "a.pmtiles", max_zoom=14)
            write_pmtiles(ctx.out_dir / "b.pmtiles", max_zoom=12)
            return StepOutcome(["x"])

    result = run_step(TwoOutputs(), ctx)
    assert result.status == "built"
    assert [o.max_zoom for o in result.outputs] == [14, 12]


def test_row_count_outside_expected_range_fails_and_keeps_the_file(ctx):
    class SqliteStep(FakeStep):
        def outputs(self, ctx):
            return [ctx.out_dir / "test-trails.v1.sqlite"]

        def expectation(self, ctx, output):
            return SqliteExpectation(
                "trails",
                "test",
                TABLES["trails"],
                COUNT_TABLES["trails"],
                {"trails": RowRange(5, 10)},
            )

        def build(self, ctx):
            meta = Metadata("trails", "test", "2026-10-15", None)
            write_sqlite(self.outputs(ctx)[0], "trails", meta, lambda conn: None)
            return StepOutcome(["x"])

    step = SqliteStep()
    result = run_step(step, ctx)
    assert result.status == "failed"
    assert "trails has 0 rows, expected 5..10" in result.error
    assert step.outputs(ctx)[0].exists()


def test_malformed_sqlite_output_becomes_a_failed_result(ctx):
    class BadMetadataStep(FakeStep):
        def outputs(self, ctx):
            return [ctx.out_dir / "test-trails.v1.sqlite"]

        def expectation(self, ctx, output):
            return SqliteExpectation("trails", "test", TABLES["trails"], COUNT_TABLES["trails"])

        def build(self, ctx):
            write_sqlite(
                self.outputs(ctx)[0],
                "trails",
                Metadata("trails", "test", "d", None),
                lambda c: None,
            )
            conn = sqlite3.connect(self.outputs(ctx)[0])
            conn.execute("DROP TABLE metadata")
            conn.execute("CREATE TABLE metadata (layer TEXT)")
            conn.commit()
            conn.close()
            return StepOutcome(["x"])

    result = run_step(BadMetadataStep(), ctx)
    assert result.status == "failed"
    assert "no such column" in result.error


def test_base_pack_context(tmp_path):
    ctx = BuildContext(config=load_config(REAL), dist=tmp_path, cache=tmp_path, force=False)
    assert ctx.region is None
    assert ctx.out_dir == tmp_path / "base"
    assert ctx.label == "base"


def test_validated_outputs_carry_layer_version_and_build_date(ctx):
    ctx.data_date = "2026-10-16"
    result = run_step(FakeStep(), ctx)
    assert result.status == "built"
    info = result.outputs[0]
    assert (info.layer, info.layer_schema_version, info.data_date) == ("basemap", 1, "2026-10-16")


def test_a_context_defaults_to_todays_utc_date(tmp_path):
    before = datetime.now(UTC).strftime("%Y-%m-%d")
    ctx = BuildContext(config=load_config(REAL), dist=tmp_path, cache=tmp_path, force=False)
    after = datetime.now(UTC).strftime("%Y-%m-%d")
    assert ctx.data_date in {before, after}


def test_every_output_of_a_run_carries_the_context_date_not_the_clock(ctx):
    ctx.data_date = "2000-01-01"
    built = run_step(FakeStep(), ctx)
    skipped = run_step(FakeStep(), ctx)
    assert (built.status, skipped.status) == ("built", "skipped")
    assert [o.data_date for o in built.outputs + skipped.outputs] == ["2000-01-01", "2000-01-01"]


KEY = "ab" * 32
PREVIOUS_URL = (
    "https://github.com/lucavallin/maqs/releases/download/data-2026-11/test-basemap.v1.pmtiles"
)


class KeyedStep(FakeStep):
    """A step whose build key is `key`."""

    def __init__(self, key=KEY, **kwargs):
        super().__init__(**kwargs)
        self.key = key

    def outputs(self, ctx):
        return [ctx.out_dir / "test-basemap.v1.pmtiles"]

    def build_key(self, ctx):
        return self.key


def archive(tmp_path, max_zoom=14):
    """The bytes of a published archive, unlike the ones FakeStep builds."""
    path = tmp_path / "published.pmtiles"
    return write_pmtiles(path, max_zoom=max_zoom, metadata={"of": "last month"}).read_bytes()


def previous_with(body, **changes):
    """What run_step reads of a previous manifest: one region's basemap entry for `body`."""
    entry = {
        "layer_schema_version": 1,
        "file": "test-basemap.v1.pmtiles",
        "url": PREVIOUS_URL,
        "bytes": len(body),
        "sha256": sha256(body).hexdigest(),
        "data_date": "2026-11-01",
        "osm_timestamp": None,
        "build_key": KEY,
        **changes,
    }
    layers = {"basemap": [entry]}
    return {"release": "data-2026-11", "regions": [{"id": "test", "layers": layers}], "base": []}


def test_an_unchanged_file_is_taken_from_the_previous_release(ctx, tmp_path, monkeypatch):
    body = archive(tmp_path)
    serve(monkeypatch, files={PREVIOUS_URL: body})
    ctx.previous = previous_with(body)
    step = KeyedStep()
    result = run_step(step, ctx)
    assert (result.status, step.calls, result.command) == ("reused", 0, [])
    info = result.outputs[0]
    assert (info.data_date, info.build_key) == ("2026-11-01", KEY)
    assert (info.layer, info.layer_schema_version) == ("basemap", 1)
    assert info.sha256 == sha256(body).hexdigest() and info.metadata == {"of": "last month"}
    assert [p.read_bytes() for p in ctx.out_dir.iterdir()] == [body]


def test_a_built_file_records_its_key_and_the_runs_date(ctx):
    ctx.data_date = "2026-12-01"
    result = run_step(KeyedStep(), ctx)
    assert result.status == "built"
    assert (result.outputs[0].build_key, result.outputs[0].data_date) == (KEY, "2026-12-01")


def test_a_skipped_file_has_no_key(ctx):
    """An earlier run cut it, maybe from an older source, so today's key could be a wrong one."""
    run_step(KeyedStep(), ctx)
    result = run_step(KeyedStep(), ctx)
    assert (result.status, result.outputs[0].build_key) == ("skipped", None)


def test_the_key_is_read_before_the_build(ctx):
    """A source replaced during the build must not lend its new version to the old one's tiles."""
    order = []

    class Ordered(KeyedStep):
        def build_key(self, ctx):
            order.append("key")
            return KEY

        def build(self, ctx):
            order.append("build")
            return super().build(ctx)

    run_step(Ordered(), ctx)
    assert order == ["key", "build"]


@pytest.mark.parametrize("key", [None, "cd" * 32])
def test_a_step_without_the_same_key_builds_and_downloads_nothing(ctx, tmp_path, monkeypatch, key):
    seen = serve(monkeypatch)
    ctx.previous = previous_with(archive(tmp_path))
    result = run_step(KeyedStep(key), ctx)
    assert (result.status, result.outputs[0].build_key) == ("built", key)
    assert seen == []


def test_a_manifest_without_keys_builds_everything(ctx, tmp_path, monkeypatch):
    seen = serve(monkeypatch)
    ctx.previous = previous_with(archive(tmp_path))
    del ctx.previous["regions"][0]["layers"]["basemap"][0]["build_key"]
    assert run_step(KeyedStep(), ctx).status == "built"
    assert seen == []


def test_force_never_reuses(ctx, tmp_path, monkeypatch):
    body = archive(tmp_path)
    seen = serve(monkeypatch, files={PREVIOUS_URL: body})
    ctx.previous = previous_with(body)
    ctx.force = True
    result = run_step(KeyedStep(), ctx)
    assert (result.status, result.outputs[0].build_key, seen) == ("built", KEY, [])


@pytest.mark.parametrize(
    ("served", "changes", "warning"),
    [
        pytest.param(False, {}, "404", id="missing"),
        pytest.param(True, {"bytes": 1}, "bytes, the manifest says 1", id="wrong-size"),
        pytest.param(True, {"sha256": "0" * 64}, "sha256", id="wrong-hash"),
    ],
)
def test_a_missing_or_damaged_previous_file_builds(
    ctx, tmp_path, monkeypatch, caplog, served, changes, warning
):
    body = archive(tmp_path)
    serve(monkeypatch, files={PREVIOUS_URL: body} if served else {})
    ctx.previous = previous_with(body, **changes)
    step = KeyedStep()
    result = run_step(step, ctx)
    assert (result.status, step.calls) == ("built", 1)
    assert result.outputs[0].metadata == {}  # FakeStep's own archive
    assert [r.levelname for r in caplog.records] == ["WARNING"] and warning in caplog.text
    assert [p.name for p in ctx.out_dir.iterdir()] == ["test-basemap.v1.pmtiles"]


def test_a_previous_file_that_fails_validation_is_built_again(ctx, tmp_path, monkeypatch, caplog):
    body = archive(tmp_path, max_zoom=9)  # published before the layer went to z14, say
    serve(monkeypatch, files={PREVIOUS_URL: body})
    ctx.previous = previous_with(body)
    result = run_step(KeyedStep(), ctx)
    assert (result.status, result.outputs[0].max_zoom) == ("built", 14)
    assert "zoom range 0-9, expected 0-14" in caplog.text


def test_a_refused_previous_file_is_gone_when_the_build_fails_too(ctx, tmp_path, monkeypatch):
    """Left behind, the next run would skip the step and fail on the file."""
    body = archive(tmp_path, max_zoom=9)
    serve(monkeypatch, files={PREVIOUS_URL: body})
    ctx.previous = previous_with(body)
    assert run_step(KeyedStep(fail=True), ctx).status == "failed"
    assert list(ctx.out_dir.iterdir()) == []


class DownStep(KeyedStep):
    """A step whose source is down, for a file the region can do without."""

    def build(self, ctx):
        raise SourceDownError("the host is down")


def test_with_its_source_down_a_step_takes_the_last_release_whatever_it_was_made_from(
    ctx, tmp_path, monkeypatch
):
    body = archive(tmp_path)
    serve(monkeypatch, files={PREVIOUS_URL: body})
    ctx.previous = previous_with(body, build_key="cd" * 32)
    # A source that doesn't answer gives no key either.
    result = run_step(DownStep(key=None), ctx)
    assert (result.status, result.error) == ("reused", None)
    info = result.outputs[0]
    # Its own key and day, so that the next build cuts it again if something changed.
    assert (info.build_key, info.data_date) == ("cd" * 32, "2026-11-01")
    assert result.anomaly_kinds == {"source_down": 1}
    assert result.anomalies[0].message == "taken from the last release: the host is down"


@pytest.mark.parametrize("why", ["same build key", "source down"])
def test_a_released_overlay_from_before_the_credits_can_still_be_taken(
    ctx, tmp_path, monkeypatch, why
):
    def expectation(self, ctx, output):
        return Expectation(0, 14, frozenset({"mvt"}), credits=True)

    step = KeyedStep() if why == "same build key" else DownStep(key=None)
    monkeypatch.setattr(type(step), "expectation", expectation)
    body = archive(tmp_path)
    serve(monkeypatch, files={PREVIOUS_URL: body})
    ctx.previous = previous_with(body)
    assert run_step(step, ctx).status == "reused"


def test_an_overlay_of_an_earlier_local_build_without_credits_is_not_skipped(ctx):
    class Overlay(FakeStep):
        def expectation(self, ctx, output):
            return Expectation(0, 14, frozenset({"mvt"}), credits=True)

    step = Overlay()
    ctx.out_dir.mkdir(parents=True)
    write_pmtiles(step.outputs(ctx)[0], max_zoom=14)
    result = run_step(step, ctx)
    assert (result.status, step.calls) == ("failed", 0)
    assert result.error.endswith(
        "metadata has no attribution, credits Rerun with --force to rebuild it."
    )


@pytest.mark.parametrize("published", ["never", "with other zooms", "out of reach"])
def test_with_its_source_down_and_no_file_to_take_a_step_is_left_out(
    ctx, tmp_path, monkeypatch, published
):
    if published != "never":
        body = archive(tmp_path, max_zoom=13 if published == "with other zooms" else 14)
        serve(monkeypatch, files={PREVIOUS_URL: body} if published == "with other zooms" else {})
        ctx.previous = previous_with(body)
    result = run_step(DownStep(key=None), ctx)
    assert (result.status, result.outputs, result.error) == ("omitted", [], None)
    assert result.anomalies[0].message == "left out: the host is down"
    assert list(ctx.out_dir.iterdir()) == []


def test_a_step_the_region_does_not_need_is_omitted_without_a_word(ctx):
    class Needless(KeyedStep):
        def build(self, ctx):
            return StepOutcome(omitted=True)

    result = run_step(Needless(), ctx)
    assert (result.status, result.outputs, result.anomalies) == ("omitted", [], [])
