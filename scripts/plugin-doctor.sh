#!/usr/bin/env bash
# plugin-doctor.sh — report what is broken across the ck marketplace plugins.
#
# Every check here exists because the defect it catches actually shipped. Run it
# before any release; `update-skill` Phase 3.0 runs it automatically.
#
# Usage:
#   scripts/plugin-doctor.sh                 # check every plugin
#   scripts/plugin-doctor.sh ck-code         # check one plugin
#   scripts/plugin-doctor.sh --quiet         # print only WARN/ERROR lines
#
# Exit status: 0 clean or warnings only, 1 if any ERROR was found.

set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

QUIET=0
PLUGINS=()
for a in "$@"; do
  case "$a" in
    --quiet|-q) QUIET=1 ;;
    -*) echo "plugin-doctor: unknown flag $a" >&2; exit 2 ;;
    *) PLUGINS+=("$a") ;;
  esac
done
[ ${#PLUGINS[@]} -eq 0 ] && PLUGINS=(ck-code ck-code-lite ck-tools ck-oneshot ck-unity)

# Almost every check below shells out to python3; without it they would read empty
# output as a pass. A release gate must fail loudly, never silently degrade.
command -v python3 >/dev/null 2>&1 || {
  echo "plugin-doctor: python3 is required — install it and re-run." >&2
  exit 1
}

ERRORS=0
WARNS=0

# ---- output helpers ----------------------------------------------------------
# row LABEL DETAIL STATUS — aligned "  label   detail ..... STATUS" line.
row() {
  local label="$1" detail="$2" status="$3" line
  case "$status" in
    ERROR) ERRORS=$((ERRORS+1)) ;;
    WARN)  WARNS=$((WARNS+1)) ;;
    OK)    [ "$QUIET" -eq 1 ] && return 0 ;;
  esac
  line=$(printf '  %-13s %s ' "$label" "$detail")
  printf '%s' "$line"
  local n=$(( 62 - ${#line} )); [ "$n" -lt 3 ] && n=3
  printf '%*s' "$n" '' | tr ' ' '.'
  printf ' %s\n' "$status"
}
detail_of() { printf '%s' "$1"; }

# ---- checks ------------------------------------------------------------------

# Frontmatter must parse as YAML. The failure that motivated this check: a `": "`
# inside an unquoted description silently voids the ENTIRE frontmatter, so the
# skill registers with no name and no description and simply does not exist.
check_frontmatter() {
  local plugin="$1" files
  files=$(ls "$plugin"/skills/*/SKILL.md "$plugin"/agents/*.md 2>/dev/null)
  [ -z "$files" ] && { row frontmatter "no skills or agents" OK; return; }

  local out
  if command -v ruby >/dev/null 2>&1; then
    local rc_file; rc_file=$(mktemp)
    out=$(printf '%s\n' "$files" | tr '\n' '\0' | { xargs -0 ruby -ryaml -e '
      ARGV.each do |f|
        fm = File.read(f, encoding: "UTF-8")[/\A---\n(.*?)\n---\n/m, 1]
        (puts "#{f}: no frontmatter fence"; next) if fm.nil?
        begin
          d = YAML.safe_load(fm)
          puts "#{f}: frontmatter is not a mapping" unless d.is_a?(Hash)
          puts "#{f}: missing name" if d.is_a?(Hash) && d["name"].to_s.empty?
          puts "#{f}: missing description" if d.is_a?(Hash) && d["description"].to_s.strip.empty?
        rescue => e
          puts "#{f}: #{e.message.lines.first.strip}"
        end
      end' 2>&1; echo $? >"$rc_file"; })
    # A ruby crash (or xargs failing to run it) must not read as a clean pass.
    if [ "$(cat "$rc_file")" != "0" ]; then
      out=$(printf '%s\n%s\n' "$out" "ruby exited non-zero while checking frontmatter" | sed '/^$/d')
    fi
    rm -f "$rc_file"
  else
    # No ruby: fall back to the one rule that actually breaks in practice.
    out=$(printf '%s\n' "$files" | while IFS= read -r f; do
      awk -v F="$f" '
        NR==1 && $0!="---" { print F": no frontmatter fence"; exit }
        NR==1 { next }
        $0=="---" { exit }
        /^[A-Za-z][A-Za-z0-9_-]*:[ \t]/ {
          v=$0; sub(/^[^:]*:[ \t]*/,"",v)
          if (v !~ /^["'"'"'\[{|>]/ && v ~ /:[ \t]/)
            print F": unquoted value contains \": \" — YAML will reject the block"
        }' "$f"
    done)
  fi

  local nskills nagents
  nskills=$(ls -d "$plugin"/skills/*/ 2>/dev/null | wc -l | tr -d ' ')
  nagents=$(ls "$plugin"/agents/*.md 2>/dev/null | wc -l | tr -d ' ')
  if [ -n "$out" ]; then
    row frontmatter "$(printf '%s\n' "$out" | awk 'END{print NR}') unparseable" ERROR
    printf '%s\n' "$out" | sed 's/^/                  ✗ /'
  else
    row frontmatter "$nskills skills, $nagents agents" OK
  fi
}

# Descriptions are always in context for every session — long ones are a standing tax.
# Measured in characters over the FULL scalar: a description continued across several
# lines is the case most likely to be overlong, so a first-line-only count would miss
# exactly what this check is for.
check_descriptions() {
  local plugin="$1" worst
  worst=$(PLUGIN="$plugin" python3 - <<'PY'
import os, glob, re
rows = []
P = os.environ['PLUGIN']
for f in sorted(glob.glob(f"{P}/skills/*/SKILL.md")) + sorted(glob.glob(f"{P}/agents/*.md")):
    t = open(f).read()
    m = re.match(r'---\n(.*?)\n---\n', t, re.S)
    if not m:
        continue
    fm = m.group(1)
    d = re.search(r'^description:[ \t]*(.*(?:\n(?![A-Za-z][\w-]*:).*)*)', fm, re.M)
    if d:
        name = os.path.basename(os.path.dirname(f)) if f.endswith('SKILL.md') else 'agent ' + os.path.basename(f)[:-3]
        rows.append((len(' '.join(d.group(1).split())), name))
if rows:
    n, name = max(rows)
    print(f"{n}\t{name}")
PY
)
  [ -z "$worst" ] && { row descriptions "none found" WARN; return; }
  local n name
  n=${worst%%$'\t'*}; name=${worst##*$'\t'}
  if [ "$n" -gt 300 ]; then row descriptions "$name $n/300" ERROR
  else row descriptions "longest $n/300 ($name)" OK; fi
}

# A relative link that resolves to nothing is a reference the model cannot follow.
# LINK_SKIP holds files whose relative links are TEMPLATE content — written verbatim
# into a generated project, where they resolve against that project's tree, not this
# repo's. Paths are plugin-relative. Placeholder targets (`<URL>`, `{{slug}}`, `…`)
# are filtered everywhere, so only genuinely-template *paths* need listing here.
LINK_SKIP='skills/design/references/architecture-templates.md
skills/design/references/maintenance-playbook.md
skills/team/references/expert-templates.md
skills/team/references/guide-templates.md
skills/team/references/examples.md
skills/dependency-upgrade/references/templates.md
skills/release-prep/references/templates.md'
check_links() {
  local plugin="$1"
  local res
  res=$(PLUGIN="$plugin" SKIP="$LINK_SKIP" python3 - <<'PY'
import os, re, glob
plugin = os.environ['PLUGIN']
skip = {s.strip() for s in os.environ['SKIP'].split('\n') if s.strip()}
bad, total, skipped = [], 0, 0
for f in glob.glob(f'{plugin}/**/*.md', recursive=True):
    rel = os.path.relpath(f, plugin)
    if rel in skip:
        skipped += 1
        continue
    d, t = os.path.dirname(f), open(f).read()
    for m in re.finditer(r'\[[^\]]*\]\(([^)\s]+)\)', t):
        tgt = m.group(1)
        if tgt.startswith(('http://', 'https://', 'mailto:', '#')):
            continue
        # Placeholder targets are illustrative, not navigable.
        if re.search(r'[<>{}]|\.\.\.|…|\$\{', tgt):
            continue
        path = tgt.split('#')[0]
        if not path:
            continue
        total += 1
        if not os.path.exists(os.path.normpath(os.path.join(d, path))):
            bad.append(f"{f}:{t[:m.start()].count(chr(10))+1} -> {tgt}")
print(f"{total}\t{len(bad)}\t{skipped}")
print('\n'.join(bad))
PY
)
  local head rest total nbad nskip
  head=$(printf '%s' "$res" | head -1); rest=$(printf '%s' "$res" | tail -n +2)
  total=$(printf '%s' "$head" | cut -f1); nbad=$(printf '%s' "$head" | cut -f2)
  nskip=$(printf '%s' "$head" | cut -f3)
  local note=""; [ "${nskip:-0}" -gt 0 ] && note=", $nskip template file(s) skipped"
  if [ "${nbad:-0}" -gt 0 ]; then
    row links "$nbad broken of $total$note" ERROR
    printf '%s\n' "$rest" | sed 's/^/                  ✗ /'
  else
    row links "$total refs$note" OK
  fi
}

# The folder name IS the command name; a frontmatter `name:` that disagrees is invisible.
check_names() {
  local plugin="$1" bad=""
  for f in "$plugin"/skills/*/SKILL.md; do
    [ -f "$f" ] || continue
    local dir fmname
    dir=$(basename "$(dirname "$f")")
    fmname=$(awk 'NR==1&&$0!="---"{exit} NR==1{next} $0=="---"{exit} /^name:/{sub(/^name:[ \t]*/,"");gsub(/["'"'"']/,"");print;exit}' "$f")
    [ "$dir" = "$fmname" ] || bad="$bad$f: folder '$dir' != name '$fmname'"$'\n'
  done
  if [ -n "$bad" ]; then
    row names "mismatched" ERROR
    printf '%s' "$bad" | sed 's/^/                  ✗ /'
  else
    row names "folder == frontmatter name" OK
  fi
}

check_shell() {
  local plugin="$1" n=0 bad=""
  # bin/ wrappers have no .sh extension — include anything there with a sh shebang.
  for f in "$plugin"/scripts/*.sh "$plugin"/bin/*; do
    [ -f "$f" ] || continue
    case "$f" in
      */bin/*) head -1 "$f" 2>/dev/null | grep -q '^#!.*sh' || continue ;;
    esac
    n=$((n+1))
    bash -n "$f" 2>/dev/null || bad="$bad$f"$'\n'
  done
  [ "$n" -eq 0 ] && { row shell "no scripts" OK; return; }
  if [ -n "$bad" ]; then row shell "syntax errors" ERROR
    printf '%s' "$bad" | sed 's/^/                  ✗ /'
  else row shell "$n scripts" OK; fi
}

check_json() {
  local plugin="$1" n=0 bad=""
  for f in "$plugin"/.claude-plugin/*.json "$plugin"/hooks/hooks.json "$plugin"/settings.json; do
    [ -f "$f" ] || continue
    n=$((n+1))
    python3 -c "import json,sys; json.load(open(sys.argv[1]))" "$f" 2>/dev/null \
      || bad="$bad$f"$'\n'
  done
  if [ -n "$bad" ]; then row json "invalid" ERROR
    printf '%s' "$bad" | sed 's/^/                  ✗ /'
  else row json "$n files" OK; fi
}

# ck-code only: session-start.sh hard-codes the layout major that version-gate.md
# defines. When they drift, every correctly-stamped project is nagged to migrate.
check_layout_const() {
  local plugin="$1"
  [ -f "$plugin/scripts/session-start.sh" ] || return 0
  [ -f "$plugin/references/version-gate.md" ] || return 0
  local hook gate doctor
  hook=$(awk -F= '/^LAYOUT=/{print $2; exit}' "$plugin/scripts/session-start.sh")
  gate=$(awk '/^LAYOUT[ \t]*=/{print $NF; exit}' "$plugin/references/version-gate.md")
  # ck-doctor.sh derives its expectation from version-gate.md at runtime, but its
  # offline fallback is a third copy of the constant — keep it in lockstep too.
  doctor=$gate
  [ -f "$plugin/scripts/ck-doctor.sh" ] && \
    doctor=$(awk -F'"' '/^FALLBACK_LAYOUT=/{print $2; exit}' "$plugin/scripts/ck-doctor.sh")
  if [ -n "$hook" ] && [ "$hook" = "$gate" ] && [ "$doctor" = "$gate" ]; then
    row "layout const" "hook=$hook gate=$gate doctor=$doctor" OK
  else
    row "layout const" "hook=${hook:-?} gate=${gate:-?} doctor=${doctor:-?}" ERROR
  fi
}

# A load-time command (!`…`) holding a command substitution: Claude Code cannot check quoted
# "$(…)" before running it and refuses, so the skill never loads (ck-code#4, 20 skills). Put
# the logic in a bin/ script and inject one plain call.
check_injections() {
  local plugin="$1" bad
  bad=$(grep -nE '(^|[[:space:]])!`[^`]*\$\(' "$plugin"/skills/*/SKILL.md 2>/dev/null | cut -d: -f1,2)
  if [ -n "$bad" ]; then
    row "injections" "\$(…) in a load-time command — the skill will not load" ERROR
    printf '%s\n' "$bad" | sed 's/^/                  ✗ /'
  else row "injections" "load-time commands are plain calls" OK; fi
}

# A marketplace ref that lags the plugin's own version serves users an old release.
check_marketplace_ref() {
  local plugin="$1" version ref
  version=$(python3 -c "import json;print(json.load(open('$plugin/.claude-plugin/plugin.json'))['version'])" 2>/dev/null)
  ref=$(python3 - "$plugin" <<'PY'
import json, sys
name = sys.argv[1]
try:
    d = json.load(open('ck-code/.claude-plugin/marketplace.json'))
except Exception:
    print('?'); raise SystemExit
for p in d['plugins']:
    if p['name'] == name:
        s = p['source']
        print('local' if isinstance(s, str) else s.get('ref', '?'))
        raise SystemExit
print('absent')
PY
)
  case "$ref" in
    local)  row "marketplace" "v$version, local source" OK ;;
    absent) row "marketplace" "not listed in marketplace.json" WARN ;;
    "v$version") row "marketplace" "ref $ref == v$version" OK ;;
    *)      row "marketplace" "ref $ref != plugin v$version" ERROR ;;
  esac
}

# The official manifest validator. Catches a misspelled or foreign plugin.json field
# that this script has no table for, and that Claude Code would silently ignore at
# load time. --strict promotes those warnings to errors, which is the point of running
# it in a release gate. Skipped (not failed) when the CLI is unavailable.
check_manifest() {
  local plugin="$1" out
  command -v claude >/dev/null 2>&1 || { row "manifest" "claude CLI not on PATH — skipped" WARN; return 0; }
  if out=$(claude plugin validate "./$plugin" --strict 2>&1); then
    row "manifest" "validate --strict clean" OK
    return 0
  fi
  # Claude Code ≥ 2.1.33x warns that the claude.ai catalog refuses a bin/ folder. Every ck plugin
  # ships its scripts in bin/ (Claude Code loads it and puts it on PATH), and none is published to
  # that catalog, so that one warning alone is a WARN. Any other strict warning still blocks.
  local warns bins
  warns=$(printf '%s\n' "$out" | sed '/^Plugin directory checks/,$d' | sed -n 's/^⚠ Found \([0-9]*\) warning.*/\1/p' | awk '{s+=$1} END{print s+0}')
  bins=$(printf '%s\n' "$out" | sed '/^Plugin directory checks/,$d' | grep -c "bin: claude.ai refuses a plugin with files in its bin/ folder")
  if [ "$warns" -gt 0 ] && [ "$warns" = "$bins" ] && ! printf '%s\n' "$out" | grep -q "✘ Found"; then
    row "manifest" "strict clean but for the claude.ai bin/ note (Claude Code loads bin/)" WARN
  else
    row "manifest" "$(printf '%s' "$out" | tr '\n' ' ' | cut -c1-100)" ERROR
  fi
}

# A mod's tool.call or tool.run hook, even one that only passes the call on, turns off that
# tool's move to the background and its live output. ck-code shipped one on every tool, so it
# did that in every project. Guard Bash at tool.check; count tools from turn.step's toolUses.
check_mod_hooks() {
  local plugin="$1" hooks bad
  grep -q '"modules"' "$plugin/hooks/hooks.json" 2>/dev/null || return 0
  command -v claude >/dev/null 2>&1 || return 0
  hooks=$(claude plugin validate "./$plugin" 2>&1 | sed -n 's/.*register\.tsx hooks: //p')
  [ -n "$hooks" ] || { row "mod hooks" "validate listed no hooks" WARN; return 0; }
  bad=$(printf '%s\n' "$hooks" | sed 's/, /\n/g' | grep -E '^tool\.(call|run)($|\{tool=Bash\})')
  if [ -n "$bad" ]; then
    row "mod hooks" "$(printf '%s' "$bad" | tr '\n' ' ')blocks backgrounding" ERROR
  else
    row "mod hooks" "no tool.call hook on Bash or on every tool" OK
  fi
}

# A plugin with a mod (a `modules` key in hooks/hooks.json) ships its tests beside it:
# `claude plugin test` runs every *.test.ts[x] against the engine itself, offline. A mod
# whose hooks fail there fails in every session, so a red run blocks the release.
check_mod_tests() {
  local plugin="$1" out
  grep -q '"modules"' "$plugin/hooks/hooks.json" 2>/dev/null || return 0
  command -v claude >/dev/null 2>&1 || { row "mod tests" "claude CLI not on PATH — skipped" WARN; return 0; }
  if out=$(cd "$plugin" && claude plugin test . 2>&1); then
    row "mod tests" "$(printf '%s' "$out" | grep -E '^ *[0-9]+ pass' | tr -s ' ' | sed 's/^ //')" OK
  else
    row "mod tests" "$(printf '%s' "$out" | grep -E '^[(]fail[)]|^ *[0-9]+ fail' | head -2 | tr '\n' ' ' | cut -c1-100)" ERROR
  fi
}

# Executables in bin/ are added to the Bash tool's PATH. A non-executable file there is
# invisible at runtime with no error, and every skill that calls it as a bare command fails.
check_bin() {
  local plugin="$1" f n=0 bad=0
  [ -d "$plugin/bin" ] || return 0
  for f in "$plugin"/bin/*; do
    [ -e "$f" ] || continue
    n=$((n+1))
    [ -x "$f" ] || { bad=$((bad+1)); row "bin" "$(basename "$f") is not executable (chmod +x)" ERROR; }
  done
  [ "$bad" -eq 0 ] && [ "$n" -gt 0 ] && row "bin" "$n executable(s) on PATH" OK
  return 0
}

# A hook command the loader cannot exec fails silently at run time. Every script a plugin's
# hooks/hooks.json runs through ${CLAUDE_PLUGIN_ROOT} must carry the executable bit (-x, as
# check_bin does). Interpreter-prefixed commands (bash x.sh) only need to exist.
check_hook_scripts() {
  local plugin="$1" cfg="$1/hooks/hooks.json" cmds c rel f n=0 bad=0 first
  [ -f "$cfg" ] || return 0
  cmds=$(python3 - "$cfg" <<'PY'
import json, sys
def walk(o):
    if isinstance(o, dict):
        if isinstance(o.get("command"), str):
            print(o["command"])
        for v in o.values():
            walk(v)
    elif isinstance(o, list):
        for v in o:
            walk(v)
walk(json.load(open(sys.argv[1])))
PY
) || { row hooks "hooks.json is not valid JSON" ERROR; return 0; }
  while IFS= read -r c; do
    [ -z "$c" ] && continue
    case "$c" in *CLAUDE_PLUGIN_ROOT*) ;; *) continue ;; esac
    rel=$(printf '%s' "$c" | sed -n 's/.*CLAUDE_PLUGIN_ROOT}*"*\(\/[^" ]*\).*/\1/p')
    [ -z "$rel" ] && continue
    f="$plugin$rel"
    n=$((n+1))
    first=$(printf '%s' "$c" | awk '{print $1}')
    if [ ! -e "$f" ]; then
      bad=$((bad+1)); row "hooks" "$rel referenced from hooks.json does not exist" ERROR
    elif [ ! -x "$f" ] && case "$first" in *CLAUDE_PLUGIN_ROOT*) true ;; *) false ;; esac; then
      bad=$((bad+1)); row "hooks" "$rel is run directly by hooks.json but is not executable (chmod +x)" ERROR
    fi
  done <<EOF
$cmds
EOF
  [ "$bad" -eq 0 ] && [ "$n" -gt 0 ] && row "hooks" "$n hook script(s) present and executable" OK
  return 0
}

# The cross-skill invocation contract (ck-code/references/skill-invocation.md).
# Every check here exists because the defect it catches actually shipped:
#   targets   — a hand-off naming a skill that does not exist is a dead end.
#   reachable — `disable-model-invocation` removes a skill from the Skill tool's
#               registry, so a documented hand-off to it silently never fires.
#               This shipped: `team` was an invocation target AND carried the
#               flag, so build's team gate could never actually run it.
#   allowed   — a write skill without `Skill` in allowed-tools costs the user a
#               second permission prompt on every hand-off.
#   readonly  — a read-only skill runs inside an Explore fork with no Write/Edit,
#               so a Skill() call from one fails at the callee's first file write.
# `allowed`/`readonly` are scoped to ck-code: it is the plugin that adopted the
# contract, and ck-tools / ck-code-lite must not be failed by a rule they never took on.
CONTRACT_PLUGIN='ck-code'
check_shared_copies() {
  # files each plugin ships its own copy of — the two must stay byte-identical
  local plugin="$1" mine other
  case "$plugin" in
    ck-code)      mine="ck-code/scripts/ck-replicate.mjs"; other="ck-code-lite/bin/ck-lite-replicate" ;;
    ck-code-lite) mine="ck-code-lite/bin/ck-lite-replicate"; other="ck-code/scripts/ck-replicate.mjs" ;;
    *) return 0 ;;
  esac
  [ -f "$mine" ] && [ -f "$other" ] || return 0
  if cmp -s "$mine" "$other"; then row "shared copy" "replicate engine identical" OK
  else row "shared copy" "replicate engine differs from the other plugin's" ERROR; fi
  # the CPU-slot block inside the two QA scripts: one machine-wide queue, one protocol
  local qa_code="ck-code/scripts/ck-qa.sh" qa_lite="ck-code-lite/bin/ck-lite-qa" slots='/^# >>> ck-cpu-slots/,/^# <<< ck-cpu-slots/p'
  [ -f "$qa_code" ] && [ -f "$qa_lite" ] || return 0
  if [ -n "$(sed -n "$slots" "$qa_code")" ] && [ "$(sed -n "$slots" "$qa_code")" = "$(sed -n "$slots" "$qa_lite")" ]; then
    row "shared copy" "ck-cpu-slots block identical in both QA scripts" OK
  else row "shared copy" "ck-cpu-slots block differs between ck-qa.sh and ck-lite-qa" ERROR; fi
  # the disk-hygiene block: same log pruning and the same Docker ownership rules in both
  local hyg='/^# >>> ck-qa-hygiene/,/^# <<< ck-qa-hygiene/p'
  if [ -n "$(sed -n "$hyg" "$qa_code")" ] && [ "$(sed -n "$hyg" "$qa_code")" = "$(sed -n "$hyg" "$qa_lite")" ]; then
    row "shared copy" "ck-qa-hygiene block identical in both QA scripts" OK
  else row "shared copy" "ck-qa-hygiene block differs between ck-qa.sh and ck-lite-qa" ERROR; fi
  # the wait-loop reaper: the same "only this session, only a QA wait loop" rules in both
  local reap='/^# >>> ck-qa-reap/,/^# <<< ck-qa-reap/p'
  if [ -n "$(sed -n "$reap" "$qa_code")" ] && [ "$(sed -n "$reap" "$qa_code")" = "$(sed -n "$reap" "$qa_lite")" ]; then
    row "shared copy" "ck-qa-reap block identical in both QA scripts" OK
  else row "shared copy" "ck-qa-reap block differs between ck-qa.sh and ck-lite-qa" ERROR; fi
  local lane='/^# >>> ck-qa-lane/,/^# <<< ck-qa-lane/p'
  if [ -n "$(sed -n "$lane" "$qa_code")" ] && [ "$(sed -n "$lane" "$qa_code")" = "$(sed -n "$lane" "$qa_lite")" ]; then
    row "shared copy" "ck-qa-lane block identical in both QA scripts" OK
  else row "shared copy" "ck-qa-lane block differs between ck-qa.sh and ck-lite-qa" ERROR; fi
  # the agent-worktree lock and sweep rules: ck-worktree.sh and ck-lite
  local wt='/^# >>> ck-wt/,/^# <<< ck-wt/p' wt_code="ck-code/scripts/ck-worktree.sh" wt_lite="ck-code-lite/bin/ck-lite"
  if [ -n "$(sed -n "$wt" "$wt_code")" ] && [ "$(sed -n "$wt" "$wt_code")" = "$(sed -n "$wt" "$wt_lite")" ]; then
    row "shared copy" "ck-wt block identical in ck-worktree.sh and ck-lite" OK
  else row "shared copy" "ck-wt block differs between ck-worktree.sh and ck-lite" ERROR; fi
}

# The bug reporter ships in all three plugins and must stay byte-identical: one scrub, one
# detector, one filing path. It derives the plugin from the plugin.json above it.
# Weight. A SKILL.md or agent file is read on every call, so its size is paid in tokens on
# every run. A file that grew more than 10 % (and more than 512 bytes) since the plugin's last
# tag gets a WARN, so growth is a decision, never a drift. It never asks to cut content that
# earns its place; a new file has no baseline and is not compared.
check_weight() {
  local plugin="$1" tag out line
  tag=$(git -C "$plugin" describe --tags --abbrev=0 2>/dev/null) || { row "weight" "no tag to compare with" OK; return 0; }
  out=$(PLUGIN="$plugin" TAG="$tag" python3 -I - <<'PY'
import os, glob, subprocess
p, tag = os.environ['PLUGIN'], os.environ['TAG']
old_t = new_t = 0
for f in sorted(glob.glob(f'{p}/skills/*/SKILL.md') + glob.glob(f'{p}/agents/*.md')):
    rel = os.path.relpath(f, p)
    r = subprocess.run(['git', '-C', p, 'show', f'{tag}:./{rel}'], capture_output=True)
    if r.returncode:
        continue
    old, new = len(r.stdout), os.path.getsize(f)
    old_t += old; new_t += new
    if new - old > 512 and new > old * 1.10:
        print(f'W\t{rel} {old / 1024:.1f} -> {new / 1024:.1f} KB (+{(new - old) * 100 // old} %)')
print(f'T\t{old_t / 1024:.0f} -> {new_t / 1024:.0f} KB since {tag}')
PY
)
  while IFS=$'\t' read -r kind line; do
    case "$kind" in
      W) row "weight" "$line" WARN ;;
      T) row "weight" "skills + agents $line" OK ;;
    esac
  done <<<"$out"
}

check_shared_reporter() {
  local plugin="$1" mine f
  case "$plugin" in
    ck-code) mine="ck-code/scripts/ck-report.sh" ;;
    ck-code-lite) mine="ck-code-lite/bin/ck-lite-report" ;;
    ck-tools) mine="ck-tools/bin/ck-tools-report" ;;
    ck-oneshot) mine="ck-oneshot/bin/ck-shot-report" ;;
    ck-unity) mine="ck-unity/bin/ck-unity-report" ;;
    *) return 0 ;;
  esac
  [ -f "$mine" ] || { row "shared copy" "bug reporter $mine missing" ERROR; return 0; }
  for f in ck-code/scripts/ck-report.sh ck-code-lite/bin/ck-lite-report ck-tools/bin/ck-tools-report ck-oneshot/bin/ck-shot-report ck-unity/bin/ck-unity-report; do
    [ -f "$f" ] || continue
    cmp -s "$mine" "$f" || { row "shared copy" "bug reporter differs from $f" ERROR; return 0; }
  done
  row "shared copy" "bug reporter identical in every plugin" OK
}

# The sub-session script (land, check, guide, hook) is one file in the three builders.
check_shared_sub() {
  local plugin="$1" f
  case "$plugin" in ck-code|ck-code-lite|ck-oneshot) ;; *) return 0 ;; esac
  for f in ck-code-lite/bin/ck-lite-sub ck-oneshot/bin/ck-shot-sub; do
    [ ! -d "${f%%/*}" ] || cmp -s ck-code/scripts/ck-sub.sh "$f" || { row "shared copy" "sub-session script differs: ck-code/scripts/ck-sub.sh and $f" ERROR; return 0; }
  done
  row "shared copy" "sub-session script identical in the three builders" OK
}

# Mod files kept word for word across plugins: the update-check row in all three, the look
# (theme + flat glyphs) and the permission notes (ask.ts) in ck-code and ck-code-lite, the
# compaction rule (compact.ts) in those two and ck-oneshot. A fix landed in one copy only is a drift.
check_shared_mods() {
  local plugin="$1" f p mine
  for f in update.tsx theme.ts look.tsx compact.ts ask.ts; do
    mine="$plugin/hooks/mod/$f"
    [ -f "$mine" ] || continue
    for p in ck-code ck-code-lite ck-tools ck-oneshot ck-unity; do
      [ "$p" != "$plugin" ] && [ -f "$p/hooks/mod/$f" ] || continue
      cmp -s "$mine" "$p/hooks/mod/$f" || { row "shared copy" "mod $f differs from $p's" ERROR; continue 2; }
    done
    row "shared copy" "mod $f identical in every plugin that ships it" OK
  done
}

# ck-oneshot vendors ck-code-lite's plan writer (its plans are lite plans from the first minute)
# and the cost guard: a fix landed in one copy only would split the format or the spending rule.
check_shared_plan() {
  local plugin="$1" lite="ck-code-lite/bin/ck-lite" shot="ck-oneshot/bin/ck-shot-plan" g
  case "$plugin" in ck-code-lite|ck-oneshot) ;; *) return 0 ;; esac
  [ -f "$lite" ] && [ -f "$shot" ] || return 0
  if cmp -s "$lite" "$shot"; then row "shared copy" "plan writer identical (ck-lite = ck-shot-plan)" OK
  else row "shared copy" "ck-oneshot/bin/ck-shot-plan differs from ck-code-lite/bin/ck-lite — copy it over" ERROR; fi
  g='/^\/\/ ---- the cost guard/,$p'
  if [ -n "$(sed -n "$g" ck-code-lite/hooks/mod/logic.ts)" ] && \
     [ "$(sed -n "$g" ck-code-lite/hooks/mod/logic.ts)" = "$(sed -n "$g" ck-oneshot/hooks/mod/logic.ts)" ]; then
    row "shared copy" "cost guard identical in ck-code-lite and ck-oneshot" OK
  else row "shared copy" "cost guard in ck-oneshot/hooks/mod/logic.ts differs from ck-code-lite's" ERROR; fi
  # one-shot builders port Claude Design cards under lite's five fidelity rules, word for word
  # (they live in builder-contract-design.md since ck-oneshot 2.0: read only by a UI unit of a design run)
  g='/^1\. \*\*The card is the spec/,/told that path looks odd\./p'
  local bc="ck-oneshot/skills/shot/references/builder-contract-design.md"
  [ -f "$bc" ] || bc="ck-oneshot/skills/shot/references/builder-contract.md"
  if [ -n "$(sed -n "$g" ck-code-lite/references/design-system.md)" ] && \
     [ "$(sed -n "$g" ck-code-lite/references/design-system.md)" = "$(sed -n "$g" "$bc")" ]; then
    row "shared copy" "fidelity rules identical in ck-code-lite and ck-oneshot" OK
  else row "shared copy" "fidelity rules in ck-oneshot ${bc##*/} differ from ck-code-lite design-system.md" ERROR; fi
}

# ck-tools design-brief writes the same Claude Design brief as ck-code-lite's design BRIEF mode:
# its template block (§ 8 above all) is what the builders extract, so the two must not drift.
check_shared_brief() {
  local plugin="$1" lite="ck-code-lite/skills/design/references/design-brief.md"
  local tools="ck-tools/skills/design-brief/references/brief-template.md" b='/^```markdown$/,/^```$/p'
  case "$plugin" in ck-code-lite|ck-tools) ;; *) return 0 ;; esac
  [ -f "$lite" ] && [ -f "$tools" ] || return 0
  if [ -n "$(sed -n "$b" "$lite")" ] && [ "$(sed -n "$b" "$lite")" = "$(sed -n "$b" "$tools")" ]; then
    row "shared copy" "design brief template identical in ck-code-lite and ck-tools" OK
  else row "shared copy" "design brief template in ck-tools design-brief differs from ck-code-lite's" ERROR; fi
}

check_skill_interop() {
  local plugin="$1" res
  res=$(PLUGIN="$plugin" CONTRACT="$CONTRACT_PLUGIN" python3 - <<'PY'
import os, re, glob

plugin  = os.environ['PLUGIN']
scoped  = plugin == os.environ['CONTRACT']
root    = os.path.dirname(os.path.abspath(plugin)) or '.'

def frontmatter(path):
    t = open(path).read()
    m = re.match(r'---\n(.*?)\n---\n', t, re.S)
    return (m.group(1) if m else ''), t

skills = {}          # name -> (frontmatter, body)
for f in sorted(glob.glob(f'{plugin}/skills/*/SKILL.md')):
    skills[os.path.basename(os.path.dirname(f))] = frontmatter(f)

# Every Skill({ skill: <quote><plugin>:<name><quote> }) call in this plugin's markdown.
# The quote char is matched with `.` on purpose — a literal quote class here would
# desync bash 3.2's $( ) scanner, which counts quotes even inside a quoted heredoc.
CALL = re.compile(r'Skill\(\{\s*skill\s*:\s*.([\w-]+):([\w-]+).')
targets = set()
for f in glob.glob(f'{plugin}/**/*.md', recursive=True):
    for m in CALL.finditer(open(f).read()):
        targets.add((m.group(1), m.group(2), f))

# Prose hand-offs: invoke the `name` skill via the `Skill` tool. An unqualified name means
# this plugin. Same two checks as above (target exists, target is model-invocable).
PROSE = re.compile(r'[Ii]nvoke\s+(?:the\s+)?(?:existing\s+)?`(?:([\w-]+):)?([\w-]+)`\s+skill\s+via\s+the\s+`Skill`\s+tool')
for f in glob.glob(f'{plugin}/**/*.md', recursive=True):
    for m in PROSE.finditer(open(f).read()):
        targets.add((m.group(1) or os.path.basename(os.path.abspath(plugin)), m.group(2), f))

bad_target, bad_reach, bad_allowed, bad_readonly = [], [], [], []

for tplugin, tname, where in sorted(targets):
    tpath = os.path.join(root, tplugin, 'skills', tname, 'SKILL.md')
    if not os.path.exists(tpath):
        bad_target.append(f'{where} -> {tplugin}:{tname} (no such skill)')
        continue
    tfm, _ = frontmatter(tpath)
    if re.search(r'^disable-model-invocation:\s*true\s*$', tfm, re.M):
        bad_reach.append(f'{tplugin}:{tname} is an invocation target but sets '
                         f'disable-model-invocation (referenced from {where})')

if scoped:
    for name, (fm, body) in sorted(skills.items()):
        dis = re.search(r'^disallowed-tools:.*$', fm, re.M)
        readonly = bool(dis) and 'Write' in dis.group(0)
        al = re.search(r'^allowed-tools:[ \t]*(.*)$', fm, re.M)
        allowed = al.group(1) if al else ''
        has_skill = re.search(r'(^|[\s,])Skill([\s,]|$)', allowed) is not None
        if readonly:
            if CALL.search(body):
                bad_readonly.append(f'{name} is read-only but calls Skill()')
            if has_skill:
                bad_readonly.append(f'{name} is read-only but lists Skill in allowed-tools')
        else:
            if not has_skill:
                bad_allowed.append(f'{name} is a write skill without Skill in allowed-tools')

# Only emit labels that were actually evaluated. Reporting "clean" for a rule a
# plugin was never checked against reads as a pass it never earned.
checks = [('targets', bad_target), ('reachable', bad_reach)]
if scoped:
    checks += [('allowed', bad_allowed), ('readonly', bad_readonly)]
for label, rows in checks:
    print(f'#{label}\t{len(rows)}')
    for r in rows:
        print(r)
PY
)
  local label n block
  for label in targets reachable allowed readonly; do
    n=$(printf '%s\n' "$res" | awk -F'\t' -v L="#$label" '$1==L{print $2}')
    [ -z "$n" ] && continue
    if [ "$n" -gt 0 ]; then
      row "interop" "$label — $n violation(s)" ERROR
      block=$(printf '%s\n' "$res" | awk -v L="#$label" '
        $0 ~ "^"L"\t" {f=1; next} /^#/ {f=0} f')
      printf '%s\n' "$block" | sed 's/^/                  ✗ /'
    else
      row "interop" "$label clean" OK
    fi
  done
}

# ---- run ---------------------------------------------------------------------
echo
for plugin in "${PLUGINS[@]}"; do
  if [ ! -d "$plugin" ]; then
    printf '%-18s %s\n' "$plugin" "MISSING — no such directory"
    ERRORS=$((ERRORS+1)); continue
  fi
  ver=$(python3 -c "import json;print(json.load(open('$plugin/.claude-plugin/plugin.json'))['version'])" 2>/dev/null || echo '?')
  printf '%-18s %s\n' "$plugin" "$ver"
  check_frontmatter    "$plugin"
  check_descriptions   "$plugin"
  check_names          "$plugin"
  check_links          "$plugin"
  check_shell          "$plugin"
  check_json           "$plugin"
  check_layout_const   "$plugin"
  check_injections     "$plugin"
  check_marketplace_ref "$plugin"
  check_bin            "$plugin"
  check_hook_scripts   "$plugin"
  check_manifest       "$plugin"
  check_mod_hooks      "$plugin"
  check_mod_tests      "$plugin"
  check_skill_interop  "$plugin"
  check_shared_copies  "$plugin"
  check_shared_reporter "$plugin"
  check_shared_sub "$plugin"
  check_shared_mods    "$plugin"
  check_shared_plan    "$plugin"
  check_shared_brief   "$plugin"
  check_weight         "$plugin"
  echo
done

if [ "$ERRORS" -gt 0 ]; then
  echo "$WARNS warning(s), $ERRORS error(s) — fix the errors before releasing."
  exit 1
fi
echo "$WARNS warning(s), 0 errors."
exit 0
