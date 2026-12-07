#!/usr/bin/env bash
# Update this machine's installs of ck-marketplace plugins to the latest released version.
# Usage: scripts/update-local-plugins.sh [plugin ...]   (no argument = every ck plugin installed)
# Covers user scope and every project-scoped install recorded in installed_plugins.json.
# A restart of Claude Code (or /reload-plugins) is needed for running sessions to pick it up.
set -uo pipefail

MARKETPLACE=ck-marketplace
INSTALLED="$HOME/.claude/plugins/installed_plugins.json"
CLAUDE_BIN="$(command -v claude || echo "$HOME/.local/bin/claude")"
[ -x "$CLAUDE_BIN" ] || { echo "claude CLI not found" >&2; exit 1; }
[ -f "$INSTALLED" ] || { echo "no $INSTALLED — nothing installed" >&2; exit 0; }

"$CLAUDE_BIN" plugin marketplace update "$MARKETPLACE" || { echo "marketplace refresh failed" >&2; exit 1; }

# Lines: plugin|scope|projectPath|version
rows="$(python3 - "$INSTALLED" "$MARKETPLACE" "$@" <<'PY'
import json, sys
path, mkt, wanted = sys.argv[1], sys.argv[2], set(sys.argv[3:])
for key, entries in json.load(open(path))["plugins"].items():
    name, _, m = key.partition("@")
    if m != mkt or (wanted and name not in wanted):
        continue
    for e in entries:
        print("|".join([name, e["scope"], e.get("projectPath",""), e.get("version","")]))
PY
)"

[ -n "$rows" ] || { echo "no matching $MARKETPLACE installs"; exit 0; }

fail=0
while IFS='|' read -r name scope proj ver; do
  dir="$HOME"
  if [ "$scope" != user ]; then
    [ -d "$proj" ] || { echo "skip $name ($scope) — $proj no longer exists"; continue; }
    dir="$proj"
  fi
  echo "→ $name [$scope${proj:+ $proj}] from $ver"
  (cd "$dir" && "$CLAUDE_BIN" plugin update "$name@$MARKETPLACE" -s "$scope" -y) || fail=1
done <<< "$rows"

exit $fail
