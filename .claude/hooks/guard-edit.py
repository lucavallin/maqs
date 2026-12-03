#!/usr/bin/env python3
"""PreToolUse guard for Edit and Write: blocks what an edit newly introduces against maqs policy.

Claude Code runs this before every Edit or Write (.claude/settings.json) and sends the tool call as
JSON on stdin. The guard simulates the edit, counts each check's matches before and after, and acts
only on an increase, so code that already exists never blocks an edit. A block exits 2 with the
reasons on stderr; a warning exits 0 with `additionalContext` for Claude. A generated file is
refused whatever the edit. The guard never asks for permission, never returns an allow decision and
never rewrites the tool input: it only adds checks. Edits made through Bash, and human edits, are not seen here; `--scan` covers them in CI.

`guard-edit.py --scan [ROOT]` reports block-level matches in the files under ROOT (default: the
repository) and exits 1 if there are any. swift.yml's guards job runs it, and so does
pipeline/tests/test_claude_hooks.py (in pipeline.yml and claude-config.yml), so the checks below also
hold for code that no hook saw. S09 and P03 compare before and after, so a scan cannot apply them.

Standard library only, Python 3.9 compatible (macOS ships /usr/bin/python3 3.9).
"""

from __future__ import annotations

import json
import os
import re
import sys

BLOCK, WARN = "block", "warn"
# The repository root, from this file's place in it (<root>/.claude/hooks/guard-edit.py).
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.realpath(__file__))))

SWIFT_ROOTS = ("Sources/", "Tests/", "Examples/")
TODO_ROOTS = ("Sources/", "Tests/", "Examples/", "pipeline/", "scripts/", ".github/", "config/")
TODO_SUFFIXES = (".swift", ".py", ".sh", ".yml", ".yaml", ".toml")
SCAN_PRUNE = {".git", ".build", ".venv", "node_modules", "__pycache__", ".pytest_cache",
              ".ruff_cache", "dist", ".cache", "DerivedData", ".swiftpm", "_audit",
              "Fixtures", "MapAssets", "xcuserdata"}

# The module graph of docs/architecture.md: which Maqs modules each library target may import.
ALLOWED_IMPORTS = {
    "MaqsCore": set(),
    "MaqsData": set(),
    "MaqsPMTiles": set(),
    "MaqsTerrain": {"MaqsPMTiles"},
    "MaqsUI": {"MaqsCore", "MaqsPMTiles"},
}
# System libraries a library target never imports. They need no Package.swift entry, so only this
# check keeps them out: MaqsCore has no SQLite (CLAUDE.md, Stack and structure).
DENIED_IMPORTS = {"MaqsCore": {"SQLite3"}}

# These three patterns are written in the subset Python's re and GNU grep -E share, and swift.yml's
# guards job uses the same strings; test_claude_hooks.py checks that the two copies stay equal.
MAPLIBRE_IMPORT_ERE = (r"^\s*(@\w+\s+)*((public|package|internal|fileprivate|private)\s+)?"
                       r"import\s+(\w+\s+)?MapLibre\b")
MAPLIBRE_DENIED_IN_UI_ERE = (r"^Sources/MaqsUI/((Style|Content|Gateway|Attribution|Public)/"
                             r"|Map/(MaqsMap(\+[^/]*)?|MapInputs|Connectivity\+Monitor)\.swift$|[^/]+\.swift$)")
MV_ERE = (r"\b(ObservableObject|StateObject|ObservedObject|EnvironmentObject)\b|@Published\b"
          r"|\.environmentObject\(|\b[A-Za-z]*(ViewModel|VM)\b")

MAPLIBRE_IMPORT = re.compile(MAPLIBRE_IMPORT_ERE, re.M)
MAPLIBRE_DENIED_IN_UI = re.compile(MAPLIBRE_DENIED_IN_UI_ERE)
MV = re.compile(MV_ERE)
IMPORT_PREFIX = r"^\s*(?:@\w+\s+)*(?:(?:public|package|internal|fileprivate|private)\s+)?import\s+(?:\w+\s+)?"
MAQS_IMPORT = re.compile(IMPORT_PREFIX + r"(Maqs[A-Za-z]+)\b", re.M)
XCTEST_IMPORT = re.compile(IMPORT_PREFIX + r"XCTest\b", re.M)

SECRET_PATTERNS = [
    r"\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{36}\b",
    r"\bgithub_pat_[A-Za-z0-9_]{60,}",
    r"\bAKIA[0-9A-Z]{16}\b",
    r"-----BEGIN [A-Z ]*PRIVATE KEY-----",
    r"\bxox[abprs]-[A-Za-z0-9-]{10,}",
    r"\bsk-ant-[A-Za-z0-9_-]{20,}",
    r"\bAIza[0-9A-Za-z_-]{35}\b",
]
SECRET = re.compile("|".join(SECRET_PATTERNS))
SIDE_EFFECT = re.compile(r"gh workflow run|gh release (?:create|upload|delete|edit)|git push|git tag")

# Generated files, anchored at the repository root wherever a session runs.
GENERATED = re.compile(
    r"^(?:Package\.resolved|pipeline/uv\.lock"
    r"|Examples/MaqsDemo/MaqsDemo\.xcodeproj/project\.xcworkspace/xcshareddata/swiftpm/Package\.resolved"
    r"|Sources/MaqsCore/Resources/sources\.json|Sources/MaqsUI/MapAssets/(?:glyphs|sprite|styles)/.*"
    r"|Tests/MaqsTestSupport/Fixtures/.*|dist/.*|\.cache/.*)$")
GENERATED_MESSAGE = "N01 a generated file; regenerate it with its command or script (CLAUDE.md, Generated files)"


def swift_code(text: str) -> str:
    """Swift text without comment lines and trailing `//` comments (URLs keep their `//`)."""
    kept = []
    for line in text.splitlines():
        stripped = line.lstrip()
        if stripped.startswith(("//", "/*", "*")):
            continue
        kept.append(re.sub(r"\s//.*$", "", line))
    return "\n".join(kept)


def python_code(text: str) -> str:
    return "\n".join(line for line in text.splitlines() if not line.lstrip().startswith("#"))


def swift_lines(text: str) -> int:
    """Non-comment, non-blank lines (`grep -vcE '^\\s*(//|$)'`)."""
    return sum(1 for line in text.splitlines() if not re.match(r"^\s*(//|$)", line))


def count(pattern: str, text: str, flags: int = re.M) -> int:
    return len(re.findall(pattern, text, flags))


def markdown_prose(text: str) -> str:
    text = re.sub(r"```.*?```", "", text, flags=re.S)
    text = re.sub(r"<!--.*?-->", "", text, flags=re.S)
    return re.sub(r"`[^`\n]*`", "", text)


def requirement_names(toml: str) -> set:
    """Package names in pyproject's dependency arrays (no tomllib on Python 3.9)."""
    names = set()
    section = ""
    for match in re.finditer(r"^\[([^\]]+)\]\s*$|^([A-Za-z0-9_.-]+)\s*=\s*\[(.*?)\]", toml, re.M | re.S):
        if match.group(1):
            section = match.group(1).strip()
            continue
        key, body = match.group(2), match.group(3)
        wanted = (section == "project" and key == "dependencies") or section in (
            "dependency-groups", "project.optional-dependencies") or (
            section == "build-system" and key == "requires")
        if not wanted:
            continue
        for item in re.findall(r"[\"']([^\"']+)[\"']", body):
            name = re.match(r"[A-Za-z0-9][A-Za-z0-9._-]*", item.strip())
            if name:
                names.add(name.group(0).lower().replace("_", "-"))
    return names


def checks(rel: str, text: str, new_file: bool = False) -> list:
    """(id, level, value, message) for every check that applies to `rel`; values are compared
    before and after the edit. Structural checks count 0 for empty text, so only a new or changed
    file can fail them; `new_file` adds the file-name check for a file the edit creates."""
    out = []

    def add(cid, level, value, message):
        out.append((cid, level, value, message))

    add("G01", BLOCK, len(SECRET.findall(text)),
        "a token-shaped secret; secrets never go in the repository (CLAUDE.md, hard rule 1)")

    if rel.endswith(".swift") and rel.startswith(SWIFT_ROOTS):
        code = swift_code(text)
        src = rel.startswith("Sources/")
        # The demo's unit tests are tests: they reach the app's code through @testable import.
        demo_tests = rel.startswith("Examples/MaqsDemo/MaqsDemoTests/")
        client = src or (rel.startswith("Examples/") and not demo_tests)
        tests = rel.startswith("Tests/") or demo_tests
        add("S01", BLOCK, len(MV.findall(text)),
            "a ViewModel or Combine-era observation; this repository is MV: views over @Observable models "
            "read through @State, @Environment, @Bindable or a plain property (CLAUDE.md, MV architecture)")
        add("S02", BLOCK, 1 if new_file and re.search(r"(?:ViewModel|VM)\.swift$", rel) else 0,
            "a file named like a ViewModel (CLAUDE.md, MV architecture)")
        if not rel.startswith(("Sources/MaqsUI/", "Tests/MaqsUITests/")):
            add("S03", BLOCK, len(MAPLIBRE_IMPORT.findall(text)),
                "MapLibre is imported only by MaqsUI and MaqsUITests (CLAUDE.md, ADR 0017)")
        if MAPLIBRE_DENIED_IN_UI.search(rel):
            add("S04", BLOCK, len(MAPLIBRE_IMPORT.findall(text)),
                "inside MaqsUI only the Map/ view layer imports MapLibre (ADR 0017)")
        if rel.startswith("Sources/MaqsUI/"):
            add("S05", BLOCK, count(r"^\s*public\b.*\bMLN[A-Z]", code),
                "no public declaration names a MapLibre type (ADR 0017)")
        if rel.startswith("Sources/MaqsPMTiles/"):
            add("S19", BLOCK, count(r"^\s*(?:@\w+\s+)*(?:public|open)\s", code),
                "MaqsPMTiles has no product: what MaqsTerrain and MaqsUI share is `package`, never public "
                "or open (ADR 0017, .claude/rules/pmtiles-terrain.md)")
        module = rel.split("/")[1] if src and rel.count("/") >= 2 else ""
        if module in ALLOWED_IMPORTS:
            allowed = ALLOWED_IMPORTS[module] | {module}
            denied = sorted(DENIED_IMPORTS.get(module, ()))
            add("S06", BLOCK, sum(1 for name in MAQS_IMPORT.findall(text) if name not in allowed)
                + sum(count(IMPORT_PREFIX + re.escape(name) + r"\b", text) for name in denied),
                f"{module} may import only {sorted(ALLOWED_IMPORTS[module]) or 'no Maqs module'}"
                + (f" and never {', '.join(denied)}" if denied else "")
                + "; a new edge needs docs/architecture.md, Package.swift and an ADR, then ALLOWED_IMPORTS here")
        if client:
            add("S07", BLOCK, count(r"\btry!", code), "no try! outside tests (CLAUDE.md conventions)")
            add("S10", BLOCK, count(r"api\.github\.com", code),
                "clients never call the GitHub REST API (60 requests/hour); use releases/latest/download/")
            add("S11", BLOCK, count(r"\"https?://[^\"]*\b(?:versatiles\.org|maplibre\.org|mapterhorn\.com"
                                    r"|geofabrik\.de|openstreetmap\.org)", code),
                "no provider URL in Swift; it belongs in config/sources.json (CLAUDE.md)")
            add("S17", BLOCK, count(r"@testable\s+import", code),
                "@testable import only in tests (Tests/ and the demo's MaqsDemoTests/)")
        if src:
            add("S12", BLOCK, count(r"\bURLSession\.shared\b", code),
                "every URLSession sets the identifying User-Agent; never URLSession.shared (provider etiquette)")
            add("W02", WARN, count(r"\bTask\.detached\b", code),
                "Task.detached needs a written reason; leave an actor through @concurrent or another actor")
            add("W03", WARN, count(r"\bfatalError\(", code), "no fatalError on a recoverable path")
            add("W09", WARN, count(r"\.path\(\)", code),
                "URL.path() percent-encodes; use path(percentEncoded: false) for FileManager and POSIX")
            add("W16", WARN, count(r"no-cache", code),
                "never send a no-cache header to a provider (provider etiquette); reading one is fine")
        add("S13", BLOCK, count(r"\binvalidateAmbientCache\b", code),
            "never call invalidateAmbientCache: revalidated tiles do not draw offline")
        add("S15", BLOCK, count(r"MLNMapView\(\s*frame:\s*[^,()]*\)", code),
            "MLNMapView(frame:) loads MapLibre's demo style from demotiles.maplibre.org; use (frame:styleJSON:)")
        add("S16", BLOCK, len(XCTEST_IMPORT.findall(code)), "Swift Testing only; XCTest needs an ADR (CLAUDE.md, Tests)")
        n = swift_lines(text)
        add("S18", BLOCK, max(0, n - 1000), "a Swift file over 1,000 non-comment lines; split it by concern (.claude/rules/swift.md)")
        add("W11", WARN, 1 if n > 400 else 0, "the file is over 400 non-comment lines; split by concern or "
            "give a one-line reason in the commit body (.claude/rules/swift.md)")
        if client:
            add("W01", WARN, count(r"@unchecked\s+Sendable", code),
                "@unchecked Sendable needs a written justification next to it (CLAUDE.md conventions)")
            logs = [line for line in code.splitlines() if re.search(r"\b(?:logger|log|Logger)\b", line)]
            add("W08", WARN, sum(1 for line in logs for inner in re.findall(r"\\\(([^)]*)\)", line)
                                 if re.search(r"\b(?:latitude|longitude|coordinate\w*|location|position)\b", inner)
                                 and "privacy: .private" not in inner),
                "a position-like value in a log line needs privacy: .private (CLAUDE.md conventions)")
        if tests:
            add("W04", WARN, count(r"\bTask\.sleep\b|\busleep\(|\bThread\.sleep\b", code),
                "no sleeps in tests; hold work with a StubGate and wait on observable state (.claude/rules/swift-tests.md)")
            add("W05", WARN, count(r"\}\s*throws:\s*\{", code),
                "deprecated #expect {} throws: {}; use #expect(throws:) and inspect the error")
            add("W06", WARN, count(r"guard\s+#available", code), "use @available on the test, not guard #available")
        add("W07", WARN, sum(1 for line in text.splitlines() if re.search(r"//\s*MARK", line)
                             and not re.match(r"^\s*// MARK: (?:- )?[A-Z]", line)),
            "MARK style is `// MARK: Title` or `// MARK: - Title` (.claude/rules/swift.md)")
        add("W10", WARN, count(r"Logger\(\s*subsystem:\s*\"(?!com\.lucavallin\.maqs\")", code),
            "Logger subsystem is com.lucavallin.maqs (CLAUDE.md conventions)")

    if rel == "Package.swift":
        add("S08", BLOCK, count(r"treatAllWarnings|treatWarning\b|unsafeFlags|swiftLanguageMode\(\s*\.v5"
                                r"|swiftLanguageModes:\s*\[[^\]]*\.v5|defaultIsolation|-suppress-warnings"
                                r"|-no-warnings-as-errors|disable-dynamic-actor-isolation|\bexact:|\bbranch:"
                                r"|\brevision:", text),
            "Package.swift sets no warning, language-mode, isolation or unsafe flag and no exact/branch/"
            "revision requirement (ADR 0018)")
        add("S09", BLOCK, count(r"\.package\(", text) + count(r"name:\s*\"MapLibre\"", text),
            "a new package dependency or MapLibre link needs an ADR and the owner's approval (CLAUDE.md, Scope)")

    if rel.startswith(TODO_ROOTS) and rel.endswith(TODO_SUFFIXES) or rel == "Package.swift":
        add("T01", BLOCK, sum(1 for line in text.splitlines() if re.search(r"\b(?:TODO|FIXME)\b", line)
                              and not re.search(r"/issues/[0-9]+", line)),
            "a TODO or FIXME ends with the URL of a GitHub issue (CLAUDE.md, Conventions)")

    if rel.endswith(".py") and rel.startswith(("pipeline/", "scripts/")):
        code = python_code(text)
        add("P01", BLOCK, count(r"\bshell\s*=\s*True\b", code), "never shell=True (CLAUDE.md Python conventions)")
        if rel.startswith("pipeline/src/maqs/"):
            if rel != "pipeline/src/maqs/tools.py":
                add("P02", BLOCK, count(r"^\s*(?:import\s+subprocess|from\s+subprocess\s+import)|\bsubprocess\.", code),
                    "external commands go through tools.py's one helper (CLAUDE.md Python conventions)")
            add("W12", WARN, count(r"(?:^|[^\w.])print\(", code), "pipeline output goes through logging or click.echo")
            add("W14", WARN, count(r"datetime\.(?:utcnow|now)\(\s*\)", code),
                "take the time as a parameter (now=, built_at=), timezone-aware UTC")
            if rel != "pipeline/src/maqs/cache.py":
                add("W15", WARN, count(r"\burllib\.request\b|\burlopen\(|\bhttp\.client\b|^\s*import\s+socket\b"
                                       r"|\brequests\b|\bhttpx\b", code),
                    "a new network entry point: extend the network guard in pipeline/tests/conftest.py")
        if rel.startswith("pipeline/tests/"):
            add("W13", WARN, count(r"\btime\.sleep\(", code), "no sleeps in tests")

    if rel == "pipeline/pyproject.toml":
        add("P03", BLOCK, len(requirement_names(text)),
            "a new Python requirement needs an ADR and the owner's approval (CLAUDE.md, Scope; hard rule 6)")

    if rel == "CLAUDE.md":
        add("I01", BLOCK, max(0, len(text.splitlines()) - 200),
            "CLAUDE.md stays at 200 lines; move module detail to .claude/rules/ or a skill")
    if re.match(r"^\.claude/rules/[^/]+\.md$", rel):
        add("I02", BLOCK, (0 if not text or re.match(r"^---\s*\npaths:", text) else 1) + max(0, len(text) - 39999),
            "a rule file starts with `paths:` frontmatter and stays under 40,000 characters")
    if rel == "CLAUDE.md" or re.match(r"^\.claude/rules/[^/]+\.md$", rel):
        add("I04", BLOCK, count(r"(?:^|\s)@[A-Za-z0-9_./~-]+", markdown_prose(text)),
            "a bare @token is an import; put it in a code span")
    if re.match(r"^\.claude/skills/[^/]+/SKILL\.md$", rel):
        front = re.match(r"^---\s*\n(.*?)\n---", text, re.S)
        header = front.group(1) if front else ""
        value = (0 if not text or re.search(r"^description:\s*\S", header, re.M) else 1) + max(0, len(text.splitlines()) - 499)
        if text and SIDE_EFFECT.search(text) and not re.search(r"^disable-model-invocation:\s*true\s*$", header, re.M):
            value += 1
        add("I03", BLOCK, value, "a skill has a description, stays under 500 lines, and sets "
            "disable-model-invocation: true when it publishes, pushes or tags")
    return out


def compare(rel: str, before: str, after: str, size_checks: bool = True, new_file: bool = False) -> tuple:
    old = {cid: value for cid, _, value, _ in checks(rel, before)}
    blocks, warns = [], []
    for cid, level, value, message in checks(rel, after, new_file):
        if not size_checks and cid in ("S18", "W11", "I01", "I02", "I03"):
            continue
        if cid == "P03":
            added = sorted(requirement_names(after) - requirement_names(before))
            if added:
                blocks.append(f"{cid} {message}: {', '.join(added)}")
            continue
        if value > old.get(cid, 0):
            (blocks if level == BLOCK else warns).append(f"{cid} {message}")
    return blocks, warns


def read(path: str) -> str:
    try:
        with open(path, encoding="utf-8", errors="replace") as handle:
            return handle.read()
    except OSError:
        return ""


def hook() -> int:
    try:
        event = json.load(sys.stdin)
        tool, data = event["tool_name"], event.get("tool_input") or {}
    except (ValueError, KeyError, TypeError) as error:
        print(f"guard-edit: could not read the hook input ({error}); blocking to stay safe", file=sys.stderr)
        return 2
    if tool not in ("Edit", "Write") or not isinstance(data.get("file_path"), str):
        return 0
    path = os.path.realpath(data["file_path"])
    shown = os.path.relpath(path, ROOT).replace(os.sep, "/")
    if shown.startswith("../") or shown == "..":
        return 0
    # A git worktree under .claude/worktrees/<name>/ is another checkout of this repository: check its
    # files by their path inside it, or the rules below, which match from the root, would see none.
    worktree = re.match(r"\.claude/worktrees/[^/]+/(.+)$", shown)
    rel = worktree.group(1) if worktree else shown
    if GENERATED.search(rel):
        print(f"guard-edit: BLOCKED {shown}: {GENERATED_MESSAGE}", file=sys.stderr)
        return 2
    new_file = not os.path.exists(path)
    before = read(path)
    size_checks = True
    if tool == "Write":
        after = data.get("content") if isinstance(data.get("content"), str) else ""
    else:
        old = data.get("old_string") if isinstance(data.get("old_string"), str) else ""
        new = data.get("new_string") if isinstance(data.get("new_string"), str) else ""
        if old and old in before:
            after = before.replace(old, new) if data.get("replace_all") else before.replace(old, new, 1)
        else:  # the edit will fail or was normalised: compare the snippets alone
            before, after, size_checks = old, new, False
    blocks, warns = compare(rel, before, after, size_checks, new_file and tool == "Write")
    if blocks:
        for line in blocks:
            print(f"guard-edit: BLOCKED {shown}: {line}", file=sys.stderr)
        print("guard-edit: only what this edit newly introduces is checked. Fix the edit; if the policy "
              "is wrong, change .claude/hooks/guard-edit.py in a reviewed change.", file=sys.stderr)
        return 2
    output = {"hookEventName": "PreToolUse"}
    if warns:
        output["additionalContext"] = f"guard-edit warnings for {shown}: " + "; ".join(warns)
    if len(output) > 1:
        print(json.dumps({"hookSpecificOutput": output}))
    return 0


def scan(root: str) -> int:
    root = os.path.realpath(root)
    found = 0
    for directory, subdirs, files in os.walk(root):
        subdirs[:] = sorted(d for d in subdirs if d not in SCAN_PRUNE)
        for name in sorted(files):
            path = os.path.join(directory, name)
            rel = os.path.relpath(path, root).replace(os.sep, "/")
            if not os.path.isfile(path):
                continue
            with open(path, "rb") as handle:
                if b"\0" in handle.read(8192):
                    continue
            for line in compare(rel, "", read(path), new_file=True)[0]:
                if line.startswith(("P03", "S09")):
                    continue
                print(f"{rel}: {line}")
                found += 1
    return 1 if found else 0


if __name__ == "__main__":
    if len(sys.argv) >= 2 and sys.argv[1] == "--scan":
        sys.exit(scan(sys.argv[2] if len(sys.argv) > 2 else ROOT))
    sys.exit(hook())
