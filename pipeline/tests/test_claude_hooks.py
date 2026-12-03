"""The Claude Code hooks in .claude/hooks/: each check acts on what an edit adds, and no more.

Every hook runs as a separate process with sample JSON on stdin, as Claude Code runs it. Sample
secrets, task markers and shell flags are built from pieces, so this file passes the guard itself.
"""

import importlib.util
import json
import os
import shutil
import subprocess
import sys
from pathlib import Path

import pytest
import yaml

REPO = Path(__file__).resolve().parents[2]
HOOKS = REPO / ".claude" / "hooks"
TOKEN = "ghp_" + "a" * 36
TASK = "TO" + "DO"
SHELL_TRUE = "shell" + "=True"


@pytest.fixture
def project(tmp_path: Path) -> Path:
    """A throwaway repository with both hooks in place and a few existing files to edit."""
    hooks = tmp_path / ".claude" / "hooks"
    hooks.mkdir(parents=True)
    for name in ("guard-edit.py", "format-python.py"):
        shutil.copy(HOOKS / name, hooks / name)
    files = {
        "Sources/MaqsCore/Old.swift": "import Foundation\nlet x = try! f()\nstruct A {}\n",
        "Sources/MaqsCore/B.swift": "import Foundation\n",
        "pipeline/pyproject.toml": '[dependency-groups]\ndev = ["pytest>=8.0", "ruff>=0.6"]\n',
        "CLAUDE.md": "# CLAUDE.md\n",
    }
    for rel, text in files.items():
        (tmp_path / rel).parent.mkdir(parents=True, exist_ok=True)
        (tmp_path / rel).write_text(text, encoding="utf-8")
    return tmp_path


def run_hook(script: Path, payload: object) -> subprocess.CompletedProcess:
    raw = payload if isinstance(payload, str) else json.dumps(payload)
    return subprocess.run(
        [sys.executable, str(script)],
        input=raw,
        capture_output=True,
        text=True,
        encoding="utf-8",
        timeout=30,
    )


def guard(project: Path, tool: str, rel: str, **tool_input: object) -> subprocess.CompletedProcess:
    tool_input["file_path"] = str(project / rel)
    event = {"hook_event_name": "PreToolUse", "tool_name": tool, "tool_input": tool_input}
    return run_hook(project / ".claude" / "hooks" / "guard-edit.py", event)


BLOCKED = [
    (
        "S01",
        "Write",
        "Sources/MaqsCore/M.swift",
        {"content": "final class M: ObservableObject {}\n"},
    ),
    ("S01", "Write", "Sources/MaqsUI/Map/Thing.swift", {"content": "struct ThingViewModel {}\n"}),
    ("S02", "Write", "Sources/MaqsUI/Map/ThingVM.swift", {"content": "struct Thing {}\n"}),
    (
        "S03",
        "Write",
        "Sources/MaqsCore/C.swift",
        {"content": "@preconcurrency internal import MapLibre\n"},
    ),
    ("S04", "Write", "Sources/MaqsUI/Style/S.swift", {"content": "import MapLibre\n"}),
    ("S04", "Write", "Sources/MaqsUI/Map/MaqsMap+Style.swift", {"content": "import MapLibre\n"}),
    (
        "S06",
        "Edit",
        "Sources/MaqsCore/B.swift",
        {
            "old_string": "import Foundation\n",
            "new_string": "import Foundation\nimport MaqsPMTiles\n",
        },
    ),
    (
        "S06",
        "Write",
        "Sources/MaqsCore/Store.swift",
        {"content": "import Foundation\ninternal import SQLite3\n"},
    ),
    ("S19", "Write", "Sources/MaqsPMTiles/P.swift", {"content": "public struct P {}\n"}),
    (
        "S19",
        "Write",
        "Sources/MaqsPMTiles/O.swift",
        {"content": "@MainActor\nopen class O {}\n"},
    ),
    (
        "S07",
        "Edit",
        "Sources/MaqsCore/B.swift",
        {
            "old_string": "import Foundation\n",
            "new_string": "import Foundation\nlet y = try! g()\n",
        },
    ),
    (
        "S17",
        "Write",
        "Examples/MaqsDemo/MaqsDemo/Probe.swift",
        {"content": "@testable import MaqsData\n"},
    ),
    ("S16", "Write", "Tests/MaqsCoreTests/X.swift", {"content": "import XCTest\n"}),
    ("T01", "Write", "pipeline/src/maqs/x.py", {"content": f"# {TASK}: later\n"}),
    (
        "P01",
        "Write",
        "pipeline/tests/t.py",
        {"content": f"import subprocess\nsubprocess.run('ls', {SHELL_TRUE})\n"},
    ),
    ("P02", "Write", "pipeline/src/maqs/y.py", {"content": "import subprocess\n"}),
    (
        "P03",
        "Edit",
        "pipeline/pyproject.toml",
        {"old_string": '"ruff>=0.6"', "new_string": '"ruff>=0.6", "mypy==2.4.1"'},
    ),
    ("G01", "Write", "_audit/r.md", {"content": f"token {TOKEN}\n"}),
    ("I01", "Write", "CLAUDE.md", {"content": "line\n" * 201}),
    ("I02", "Write", ".claude/rules/x.md", {"content": "# no frontmatter\n"}),
    (
        "I03",
        "Write",
        ".claude/skills/x/SKILL.md",
        {"content": "---\ndescription: d\n---\nrun gh workflow run x\n"},
    ),
    ("I04", "Write", "CLAUDE.md", {"content": "Use @MainActor here\n"}),
    ("S08", "Write", "Package.swift", {"content": 'swiftSettings: [.unsafeFlags(["-x"])]\n'}),
    ("N01", "Write", "Package.resolved", {"content": "{}\n"}),
    ("N01", "Write", "Tests/MaqsTestSupport/Fixtures/test/x.json", {"content": "{}\n"}),
    ("N01", "Write", "dist/x.txt", {"content": "x\n"}),
    # An edit in a worktree under .claude/worktrees/ gets the same checks as the main checkout.
    (
        "S01",
        "Write",
        ".claude/worktrees/agent-x/Sources/MaqsCore/W.swift",
        {"content": "final class W: ObservableObject {}\n"},
    ),
    ("N01", "Write", ".claude/worktrees/agent-x/Package.resolved", {"content": "{}\n"}),
]


@pytest.mark.parametrize(
    ("check", "tool", "rel", "tool_input"), BLOCKED, ids=[f"{c[0]}-{c[2]}" for c in BLOCKED]
)
def test_guard_blocks_what_an_edit_introduces(project, check, tool, rel, tool_input):
    result = guard(project, tool, rel, **tool_input)
    assert result.returncode == 2, result.stderr
    assert f"BLOCKED {rel}: {check}" in result.stderr


ALLOWED = [
    (
        "@testable import in the demo's test target",
        "Write",
        "Examples/MaqsDemo/MaqsDemoTests/SightLineTests.swift",
        {"content": "@testable import MaqsDemo\n"},
    ),
    (
        "MapLibre in the map layer",
        "Write",
        "Sources/MaqsUI/Map/MaqsMapView+Coordinator.swift",
        {"content": "import MapLibre\n"},
    ),
    (
        "MapLibre in the map view",
        "Write",
        "Sources/MaqsUI/Map/MaqsMapView.swift",
        {"content": "internal import MapLibre\n"},
    ),
    (
        "MapLibre in the map view's taps",
        "Write",
        "Sources/MaqsUI/Map/MaqsMapView+Taps.swift",
        {"content": "internal import MapLibre\n"},
    ),
    (
        "SQLite in MaqsData",
        "Write",
        "Sources/MaqsData/Store.swift",
        {"content": "import Foundation\ninternal import SQLite3\n"},
    ),
    (
        "package access and an open call in MaqsPMTiles",
        "Write",
        "Sources/MaqsPMTiles/P.swift",
        {"content": "package struct P {\n    let fd = open(path, O_RDONLY)\n}\n"},
    ),
    (
        "an existing try! is left alone",
        "Edit",
        "Sources/MaqsCore/Old.swift",
        {"old_string": "struct A", "new_string": "struct AA"},
    ),
    (
        "a linked task marker",
        "Write",
        "pipeline/src/maqs/x.py",
        {"content": f"# {TASK}: later https://github.com/o/maqs/issues/12\n"},
    ),
    (
        "a dev pin keeps its name",
        "Edit",
        "pipeline/pyproject.toml",
        {"old_string": '"ruff>=0.6"', "new_string": '"ruff==0.17.0"'},
    ),
    (
        "Swift words in an audit note",
        "Write",
        "_audit/r.md",
        {"content": f"class X: ObservableObject {TASK}\n"},
    ),
    (
        "a skill that publishes and says so",
        "Write",
        ".claude/skills/x/SKILL.md",
        {
            "content": "---\ndescription: d\ndisable-model-invocation: true\n---\n"
            "run gh workflow run x\n"
        },
    ),
    ("an attribute in a code span", "Write", "CLAUDE.md", {"content": "Use `@MainActor` here\n"}),
    (
        "the hand-written map asset licences",
        "Write",
        "Sources/MaqsUI/MapAssets/LICENSES.md",
        {"content": "# Licences\n"},
    ),
    (
        "a file outside the repository",
        "Write",
        "../elsewhere.swift",
        {"content": "class V: ObservableObject {}\n"},
    ),
]


@pytest.mark.parametrize(
    ("case", "tool", "rel", "tool_input"), ALLOWED, ids=[c[0] for c in ALLOWED]
)
def test_guard_lets_compliant_edits_through(project, case, tool, rel, tool_input):
    result = guard(project, tool, rel, **tool_input)
    assert result.returncode == 0, result.stderr
    assert "BLOCKED" not in result.stderr


def test_guard_warns_without_blocking(project):
    content = "func t() async throws { try await Task.sleep(for: .seconds(1)) }\n"
    result = guard(project, "Write", "Tests/MaqsCoreTests/T.swift", content=content)
    assert result.returncode == 0
    context = json.loads(result.stdout)["hookSpecificOutput"]
    assert context["hookEventName"] == "PreToolUse"
    assert "W04" in context["additionalContext"]


def test_guard_never_asks_for_permission(project):
    result = guard(project, "Write", "config/sources.json", content="{}\n")
    assert result.returncode == 0
    assert "permissionDecision" not in result.stdout


def test_guard_ignores_other_tools(project):
    event = {"hook_event_name": "PreToolUse", "tool_name": "Bash", "tool_input": {"command": "ls"}}
    assert run_hook(project / ".claude" / "hooks" / "guard-edit.py", event).returncode == 0


def test_guard_blocks_input_it_cannot_read(project):
    result = run_hook(project / ".claude" / "hooks" / "guard-edit.py", "not json")
    assert result.returncode == 2
    assert "blocking to stay safe" in result.stderr


def test_guard_finds_nothing_in_the_repository():
    """Every block-level check holds for the committed files, including those no hook saw."""
    result = subprocess.run(
        [sys.executable, str(HOOKS / "guard-edit.py"), "--scan", str(REPO)],
        capture_output=True,
        text=True,
        encoding="utf-8",
        timeout=120,
    )
    assert result.returncode == 0, result.stdout


@pytest.mark.parametrize(
    "rel", ["Sources/MaqsCore/Releases.swift", "Examples/MaqsDemo/ReleasesScreen.swift"]
)
def test_scan_refuses_the_github_rest_api_in_client_code(tmp_path, rel):
    """Clients reach GitHub only through releases/latest/download/ and raw main: the REST
    API allows 60 unauthenticated requests an hour per IP. swift.yml's scan step is the CI guard."""
    path = tmp_path / rel
    path.parent.mkdir(parents=True)
    path.write_text(
        'let url = URL(string: "https://api.github.com/repos/o/r/releases/latest")\n',
        encoding="utf-8",
    )
    result = subprocess.run(
        [sys.executable, str(HOOKS / "guard-edit.py"), "--scan", str(tmp_path)],
        capture_output=True,
        text=True,
        encoding="utf-8",
        timeout=60,
    )
    assert result.returncode == 1
    assert result.stdout.splitlines() == [
        f"{rel}: S10 clients never call the GitHub REST API (60 requests/hour); "
        "use releases/latest/download/"
    ]


def test_guard_and_swift_workflow_share_their_patterns():
    """swift.yml's guards job checks the same patterns in CI, which also sees edits made in Bash."""
    spec = importlib.util.spec_from_file_location("guard_edit", HOOKS / "guard-edit.py")
    guard_module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(guard_module)
    steps = yaml.safe_load(
        (REPO / ".github" / "workflows" / "swift.yml").read_text(encoding="utf-8")
    )
    runs = "\n".join(s.get("run", "") for s in steps["jobs"]["guards"]["steps"])
    for pattern in (
        guard_module.MAPLIBRE_IMPORT_ERE,
        guard_module.MAPLIBRE_DENIED_IN_UI_ERE,
        guard_module.MV_ERE,
    ):
        assert f"'{pattern}'" in runs, pattern


@pytest.fixture
def ruff_stub(project: Path) -> Path:
    """A stand-in for pipeline/.venv/bin/ruff: logs its arguments, reports one finding on check."""
    stub = project / "pipeline" / ".venv" / "bin" / "ruff"
    stub.parent.mkdir(parents=True)
    log = project / "ruff.log"
    stub.write_text(
        f"#!{sys.executable}\n"
        "import sys\n"
        f"open({str(log)!r}, 'a').write(' '.join(sys.argv[1:]) + '\\n')\n"
        "if sys.argv[1] == 'check':\n"
        "    print('x.py:1:1: F401 unused import')\n"
        "    sys.exit(1)\n",
        encoding="utf-8",
    )
    stub.chmod(0o755)
    return log


def format_hook(project: Path, rel: str) -> subprocess.CompletedProcess:
    target = project / rel
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text("import os\n", encoding="utf-8")
    event = {
        "hook_event_name": "PostToolUse",
        "tool_name": "Write",
        "tool_input": {"file_path": str(target)},
    }
    return run_hook(project / ".claude" / "hooks" / "format-python.py", event)


def test_format_hook_formats_and_reports_pipeline_python(project, ruff_stub):
    result = format_hook(project, "pipeline/src/maqs/x.py")
    assert result.returncode == 0
    calls = ruff_stub.read_text(encoding="utf-8").splitlines()
    assert calls[0].startswith("format ") and calls[1].startswith("check --no-fix ")
    assert not any("--fix" in call.split() for call in calls)
    context = json.loads(result.stdout)["hookSpecificOutput"]["additionalContext"]
    assert "F401" in context


def test_format_hook_leaves_other_files_alone(project, ruff_stub):
    result = format_hook(project, "docs/a.py")
    assert result.returncode == 0 and result.stdout == ""
    assert not ruff_stub.exists()


def test_format_hook_says_when_ruff_is_missing(project):
    result = format_hook(project, "pipeline/src/maqs/x.py")
    assert result.returncode == 0
    assert "ruff is missing" in json.loads(result.stdout)["hookSpecificOutput"]["additionalContext"]


def test_hook_scripts_are_executable():
    for name in ("guard-edit.py", "format-python.py"):
        assert os.access(HOOKS / name, os.X_OK), name
