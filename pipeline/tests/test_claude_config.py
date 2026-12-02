"""Shape assertions on the Claude Code setup: settings, hooks, rules, skills, agents, CLAUDE.md.

Claude Code drops a settings file that fails to parse, deny rules and all, so the file is loaded
strictly here. Each `[ENFORCED: …]` marker in CLAUDE.md and the rule files must name a check that
exists. Reads files only; spawns nothing.
"""

import json
import os
import re
from pathlib import Path

import pytest
import yaml

REPO = Path(__file__).resolve().parents[2]
CLAUDE_DIR = REPO / ".claude"
SKIP_DIRS = {
    ".git",
    ".build",
    ".venv",
    "node_modules",
    "__pycache__",
    ".pytest_cache",
    ".ruff_cache",
    "dist",
    ".cache",
    "DerivedData",
    ".swiftpm",
    "_audit",
    "xcuserdata",
}


def strict_json(path: Path) -> dict:
    def no_duplicates(pairs: list) -> dict:
        keys = [key for key, _ in pairs]
        duplicates = {key for key in keys if keys.count(key) > 1}
        assert not duplicates, f"{path.name}: duplicate keys {sorted(duplicates)}"
        return dict(pairs)

    return json.loads(path.read_text(encoding="utf-8"), object_pairs_hook=no_duplicates)


SETTINGS = strict_json(CLAUDE_DIR / "settings.json")
PERMISSIONS = SETTINGS["permissions"]


def repo_files() -> list[str]:
    """Every file under the repository except build state, as forward-slash paths."""
    found = []
    for directory, subdirs, files in os.walk(REPO):
        subdirs[:] = [d for d in subdirs if d not in SKIP_DIRS]
        for name in files:
            found.append(Path(directory, name).relative_to(REPO).as_posix())
    return found


def glob_regex(pattern: str) -> re.Pattern:
    """A rule-file `paths` glob as a regex: `**/` spans directories, `*` stays inside one."""
    out, i = "", 0
    while i < len(pattern):
        if pattern.startswith("**/", i):
            out, i = out + "(?:.*/)?", i + 3
        elif pattern.startswith("**", i):
            out, i = out + ".*", i + 2
        elif pattern[i] == "*":
            out, i = out + "[^/]*", i + 1
        else:
            out, i = out + re.escape(pattern[i]), i + 1
    return re.compile(out + r"\Z")


def frontmatter(text: str) -> dict:
    match = re.match(r"^---\n(.*?)\n---\n", text, re.S)
    assert match, "no frontmatter"
    return yaml.safe_load(match.group(1)) or {}


def prose(text: str) -> str:
    """Markdown without fenced blocks, HTML comments and code spans, where a bare @ is an import."""
    text = re.sub(r"```.*?```", "", text, flags=re.S)
    text = re.sub(r"<!--.*?-->", "", text, flags=re.S)
    return re.sub(r"`[^`\n]*`", "", text)


RULE_FILES = sorted((CLAUDE_DIR / "rules").glob("*.md"))
SKILL_FILES = sorted((CLAUDE_DIR / "skills").glob("*/SKILL.md"))
AGENT_FILES = sorted((CLAUDE_DIR / "agents").glob("*.md"))
BUILT_IN_AGENTS = {"Explore", "Plan", "general-purpose"}
INSTRUCTION_FILES = [REPO / "CLAUDE.md", *RULE_FILES]


def test_settings_name_their_schema():
    assert SETTINGS["$schema"] == "https://json.schemastore.org/claude-code-settings.json"


def test_commits_and_pull_requests_carry_no_claude_attribution():
    # The owner's rule (2026-12-02): Claude must not appear among the repository's contributors.
    assert SETTINGS["attribution"] == {"commit": "", "pr": "", "sessionUrl": False}


def test_bash_allow_rules_name_the_subcommand_and_end_in_a_spaced_wildcard():
    for rule in PERMISSIONS["allow"]:
        if rule.startswith("Bash("):
            assert re.fullmatch(r"Bash\([^*]+ \*\)|Bash\([^*]+\)", rule), rule


def test_generated_files_are_denied_to_the_edit_tools():
    expected = {
        "Edit(/Package.resolved)",
        "Edit(/pipeline/uv.lock)",
        "Edit(/Examples/MaqsDemo/MaqsDemo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved)",
        "Edit(/Sources/MaqsCore/Resources/sources.json)",
        "Edit(/Sources/MaqsUI/MapAssets/glyphs/**)",
        "Edit(/Sources/MaqsUI/MapAssets/sprite/**)",
        "Edit(/Sources/MaqsUI/MapAssets/styles/**)",
        "Edit(/Tests/MaqsTestSupport/Fixtures/**)",
        "Edit(/dist/**)",
        "Edit(/.cache/**)",
    }
    assert expected <= set(PERMISSIONS["deny"])
    assert not any("LICENSES.md" in rule for rule in PERMISSIONS["deny"])


def test_publishing_and_force_pushes_are_denied():
    expected = {
        "Bash(gh release create*)",
        "Bash(gh release upload*)",
        "Bash(gh release delete*)",
        "Bash(gh release edit*)",
        "Bash(git push --force*)",
        "Bash(git push -f*)",
        "Bash(git push * --force*)",
        "Bash(git push * -f*)",
    }
    assert expected <= set(PERMISSIONS["deny"])


def test_production_files_dispatches_and_dependency_changes_ask_first():
    expected = {
        "Bash(git push*)",
        "Bash(git tag *)",
        "Bash(gh pr merge *)",
        "Bash(gh workflow run *)",
        "Bash(gh run rerun *)",
        "Bash(gh run cancel *)",
        "Bash(gh api*-X*)",
        "Bash(gh api*--method*)",
        "Bash(uv lock --upgrade*)",
        "Bash(uv lock -U*)",
        "Bash(uv lock -P*)",
        "Bash(uv sync --upgrade*)",
        "Bash(uv sync -U*)",
        "Bash(uv sync -P*)",
        "Bash(uv add *)",
        "Bash(uv remove *)",
        "Bash(swift package update *)",
        "Bash(uv run *--run-network*)",
        "Edit(/config/sources.json)",
        "Edit(/.github/workflows/build-maps.yml)",
        "Edit(/Examples/MaqsDemo/MaqsDemo.xcodeproj/project.pbxproj)",
        "Edit(/Examples/MaqsDemo/MaqsDemo-Info.plist)",
        "Edit(**/*.entitlements)",
    }
    assert expected <= set(PERMISSIONS["ask"])
    # The lock and sync forms that keep the pins are the only ones allowed without asking.
    assert {r for r in PERMISSIONS["allow"] if r.startswith(("Bash(uv lock", "Bash(uv sync"))} == {
        "Bash(uv lock)",
        "Bash(uv lock --check)",
        "Bash(uv sync)",
        "Bash(uv sync --frozen)",
    }


def test_secret_files_are_unreadable():
    assert {"Read(./.env)", "Read(./.env.*)", "Read(**/*.p8)"} <= set(PERMISSIONS["deny"])


def test_bypass_mode_is_off_and_nothing_widens_the_session():
    assert PERMISSIONS["disableBypassPermissionsMode"] == "disable"
    assert "defaultMode" not in PERMISSIONS
    assert SETTINGS.get("enableAllProjectMcpServers") is not True
    assert not any(rule == "Workflow" for rule in PERMISSIONS["allow"])


def hook_entries(event: str) -> list[dict]:
    return [hook for group in SETTINGS.get("hooks", {}).get(event, []) for hook in group["hooks"]]


def test_the_edit_guard_runs_before_every_edit_and_fails_closed():
    groups = SETTINGS["hooks"]["PreToolUse"]
    guard = [h for g in groups if g["matcher"] == "Edit|Write" for h in g["hooks"]]
    assert [h["command"] for h in guard] == ["${CLAUDE_PROJECT_DIR}/.claude/hooks/guard-edit.py"]
    assert guard[0]["args"] == [] and guard[0]["onFailure"] == "block" and guard[0]["timeout"] <= 10


def test_python_is_formatted_after_edits_without_lint_fixes():
    commands = [h["command"] for h in hook_entries("PostToolUse")]
    assert "${CLAUDE_PROJECT_DIR}/.claude/hooks/format-python.py" in commands
    script = (CLAUDE_DIR / "hooks" / "format-python.py").read_text(encoding="utf-8")
    assert '"--no-fix"' in script and '"--fix"' not in script


def test_every_hook_script_exists_and_is_executable():
    for event in SETTINGS.get("hooks", {}):
        for hook in hook_entries(event):
            path = Path(hook["command"].replace("${CLAUDE_PROJECT_DIR}", str(REPO)))
            assert path.is_file() and os.access(path, os.X_OK), hook["command"]
            if event == "PreToolUse":
                assert hook.get("onFailure") == "block", hook["command"]


def test_no_stop_hook_builds_swift():
    for hook in hook_entries("Stop"):
        assert not re.search(
            r"swift (build|test)|xcodebuild", hook["command"] + " ".join(hook.get("args", []))
        )


def test_claude_md_stays_within_200_lines():
    assert len((REPO / "CLAUDE.md").read_text(encoding="utf-8").splitlines()) <= 200


@pytest.mark.parametrize("path", INSTRUCTION_FILES, ids=lambda p: p.name)
def test_instruction_files_have_no_bare_at_imports(path):
    assert not re.findall(r"(?:^|\s)@[A-Za-z0-9_./~-]+", prose(path.read_text(encoding="utf-8")))


def test_rule_files_exist():
    assert RULE_FILES


@pytest.mark.parametrize("path", RULE_FILES, ids=lambda p: p.name)
def test_rule_files_are_path_scoped_and_small(path):
    text = path.read_text(encoding="utf-8")
    assert len(text) < 40_000
    paths = frontmatter(text)["paths"]
    assert isinstance(paths, list) and paths
    files = repo_files()
    for pattern in paths:
        assert any(glob_regex(pattern).match(f) for f in files), (
            f"{path.name}: {pattern} matches nothing"
        )


def test_skills_exist():
    assert SKILL_FILES


@pytest.mark.parametrize("path", SKILL_FILES, ids=lambda p: p.parent.name)
def test_skills_describe_themselves_and_side_effects_are_user_invoked(path):
    text = path.read_text(encoding="utf-8")
    header = frontmatter(text)
    assert str(header.get("description", "")).strip()
    assert len(text.splitlines()) < 500
    if re.search(r"gh workflow run|gh release (create|upload|delete|edit)|git push|git tag", text):
        assert header.get("disable-model-invocation") is True


def agent_tools(header: dict) -> set[str]:
    """A subagent's `tools` field, a comma-separated string or a YAML list, as a set."""
    tools = header.get("tools") or []
    items = tools if isinstance(tools, list) else str(tools).split(",")
    return {str(item).strip() for item in items if str(item).strip()}


@pytest.mark.parametrize("path", AGENT_FILES, ids=lambda p: p.stem)
def test_agents_name_their_tools_and_model(path):
    # Without `tools` a subagent inherits every tool, and without `model` it gets whichever model
    # the subagent order picks (sub-agents doc).
    header = frontmatter(path.read_text(encoding="utf-8"))
    for key in ("name", "description", "model"):
        assert str(header.get(key, "")).strip(), f"{path.name}: no {key}"
    assert agent_tools(header), f"{path.name}: no tools list"
    assert header.get("permissionMode") != "bypassPermissions", path.name
    if re.search(r"review|verif", str(header["name"])):
        assert not agent_tools(header) & {"Edit", "Write", "NotebookEdit"}, path.name


def test_forked_skills_run_a_known_agent_and_remove_no_tools():
    # A skill's disallowed-tools holds until the user's next message, which a workflow agent never
    # sends (skills doc), so a forked skill limits its tools through its agent's `tools` instead.
    agents = {frontmatter(p.read_text(encoding="utf-8"))["name"] for p in AGENT_FILES}
    for path in SKILL_FILES:
        header = frontmatter(path.read_text(encoding="utf-8"))
        assert "disallowed-tools" not in header, path.parent.name
        if header.get("context") == "fork":
            assert header.get("agent") in agents | BUILT_IN_AGENTS, path.parent.name


def test_local_and_personal_files_are_ignored():
    lines = set((REPO / ".gitignore").read_text(encoding="utf-8").splitlines())
    assert {
        ".claude/settings.local.json",
        ".claude/worktrees/",
        "CLAUDE.local.md",
        "*.trace",
    } <= lines


def test_no_project_mcp_file_carries_a_literal_credential():
    path = REPO / ".mcp.json"
    if not path.exists():
        return
    for server in strict_json(path).get("mcpServers", {}).values():
        for value in [*server.get("env", {}).values(), *server.get("headers", {}).values()]:
            assert re.fullmatch(r"\$\{[A-Z0-9_]+(:-[^}]*)?\}", value), value


def test_no_other_file_is_named_like_claude_md():
    for rel in repo_files():
        if re.fullmatch(r"(?i)claude(\.local)?\.md", rel.rsplit("/", 1)[-1]):
            assert rel == "CLAUDE.md", rel


def guard_ids() -> set[str]:
    """The check IDs guard-edit.py reports: `add("S01", …)` and messages such as `"N01 …"`."""
    script = (CLAUDE_DIR / "hooks" / "guard-edit.py").read_text("utf-8")
    return set(re.findall(r'"([A-Z][0-9]{2})\b', script))


def workflow(name: str) -> str:
    return (REPO / ".github" / "workflows" / name).read_text(encoding="utf-8")


# What each [ENFORCED: …] marker may name, and how to see that the check is there.
MECHANISMS = {
    "swift.yml": lambda: "-warnings-as-errors" in workflow("swift.yml"),
    "swift.yml guards": lambda: (
        "guards:" in workflow("swift.yml") and "MapLibre" in workflow("swift.yml")
    ),
    "pipeline.yml unit job": lambda: "uv run ruff check" in workflow("pipeline.yml"),
    "pipeline/src/maqs/validate.py": lambda: (
        "SIZE_CAP" in (REPO / "pipeline/src/maqs/validate.py").read_text("utf-8")
    ),
    "settings.json deny rules": lambda: bool(PERMISSIONS["deny"]),
    "settings.json ask rules": lambda: any(r.startswith("Edit(") for r in PERMISSIONS["ask"]),
    "settings.json Edit deny rules": lambda: any(
        r.startswith("Edit(") for r in PERMISSIONS["deny"]
    ),
    "settings.json deny and ask rules": lambda: (
        bool(PERMISSIONS["deny"]) and bool(PERMISSIONS["ask"])
    ),
}


@pytest.mark.parametrize("path", INSTRUCTION_FILES, ids=lambda p: p.name)
def test_every_enforced_marker_names_a_check_that_exists(path):
    ids = guard_ids()
    for marker in re.findall(r"\[ENFORCED: ([^\]]+)\]", path.read_text(encoding="utf-8")):
        for part in re.split(r"[;,] *", marker):
            # `guard-edit.py S01, S02`: the IDs after the script name are the guard's check IDs.
            guard = re.fullmatch(r"(?:guard-edit\.py )?((?:[A-Z][0-9]{2} ?)+)", part)
            if guard:
                assert set(guard.group(1).split()) <= ids, part
            else:
                assert part in MECHANISMS and MECHANISMS[part](), (
                    f"{path.name}: [ENFORCED: {marker}]"
                )
