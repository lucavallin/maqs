import sqlite3
from datetime import UTC, datetime
from pathlib import Path

import pytest

from maqs.config import RowRange, load_config
from maqs.context import BuildContext
from maqs.sqlite_out import COUNT_TABLES, TABLES, Metadata, write_sqlite
from maqs.steps.base import Anomaly, StepError, StepOutcome, run_step
from maqs.tools import ToolError, ToolMissing
from maqs.validate import Expectation, SqliteExpectation
from tests.helpers import write_pmtiles

REAL = Path(__file__).resolve().parents[2] / "config" / "regions.yaml"


class FakeStep:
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
