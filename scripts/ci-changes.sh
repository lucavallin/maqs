#!/usr/bin/env bash
# Prints which of the three gated workflows a push or pull request concerns, one line each, for
# their `changes` jobs: `pipeline=true|false`, `swift=true|false` and `claude=true|false`. Each job
# of pipeline.yml (but the secret scan), swift.yml and claude-config.yml skips itself on `false`.
#
# Usage: ci-changes.sh <base-sha> [<head-sha>]   the files changed between two commits (head: HEAD)
#        ci-changes.sh --files                   the changed paths on stdin, one per line
#
# This replaces the workflows' `paths` filters: a workflow skipped by a path filter leaves its
# checks Pending, which blocks a pull request that requires them, whereas a job skipped by an `if`
# reports Success. Anything this script can't judge (no base, an unreachable base, a failed diff)
# answers `true` three times, so it fails towards running every check.
set -euo pipefail

# Each list is the one the workflow's `paths` filter held, as case patterns, where `*` also
# matches `/` (so `pipeline/*` is the filter's `pipeline/**`). pipeline.yml runs the tests that
# read every workflow, dependabot.yml, the rulesets and this script, so it lists them all; it
# reads DATA_LICENSE.md too, whose credits the release page prints, and
# leaves out what claude-config.yml and swift.yml test on their own, so that those changes never
# start its smoke job, which requests Geofabrik and VersaTiles.
concerns_pipeline() {
  case "$1" in
    pipeline/* | config/* | DATA_LICENSE.md | scripts/ci-changes.sh | .github/dependabot.yml | .github/rulesets/* \
      | .github/workflows/pipeline.yml | .github/workflows/build-maps.yml \
      | .github/workflows/swift.yml | .github/workflows/claude-config.yml) return 0 ;;
    *) return 1 ;;
  esac
}

# The package, its tests and the demo, the scripts that write what the Swift tests or the guards
# read, the sources.json the package bundles a copy of, and its schema, whose hosts a test compares.
concerns_swift() {
  case "$1" in
    Package.swift | Package.resolved | Sources/* | Tests/* | Examples/* \
      | scripts/update-fixtures.sh | scripts/update-terrain-golden.sh \
      | scripts/update-data-golden.sh | scripts/update-map-assets.sh \
      | config/sources.json | config/schemas/sources.schema.json | .github/workflows/swift.yml) return 0 ;;
    *) return 1 ;;
  esac
}

# The Claude Code configuration that test_claude_config.py and test_claude_hooks.py check.
concerns_claude() {
  case "$1" in
    .claude/* | CLAUDE.md | .gitignore | .mcp.json | .github/workflows/claude-config.yml) return 0 ;;
    *) return 1 ;;
  esac
}

run_everything() {
  printf 'pipeline=true\nswift=true\nclaude=true\n'
  exit 0
}

if [ "${1:-}" = "--files" ]; then
  files="$(cat)"
else
  base="${1:-}"
  head="${2:-HEAD}"
  zero="0000000000000000000000000000000000000000"
  # No base: a dispatch, the first push of a branch, or a force-push whose old tip was not fetched.
  if [ -z "$base" ] || [ "$base" = "$zero" ] || ! git cat-file -e "${base}^{commit}" 2>/dev/null; then
    run_everything
  fi
  # --no-renames lists a moved file under its old path as well as its new one, as a filter sees it;
  # core.quotePath=false keeps a non-ASCII path unquoted, so the patterns can match it.
  if ! files="$(git -c core.quotePath=false diff --name-only --no-renames "$base" "$head")"; then
    run_everything
  fi
fi

pipeline=false
swift=false
claude=false
while IFS= read -r path; do
  [ -n "$path" ] || continue
  if concerns_pipeline "$path"; then pipeline=true; fi
  if concerns_swift "$path"; then swift=true; fi
  if concerns_claude "$path"; then claude=true; fi
done <<<"$files"

printf 'pipeline=%s\nswift=%s\nclaude=%s\n' "$pipeline" "$swift" "$claude"
