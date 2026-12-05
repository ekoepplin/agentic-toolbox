#!/usr/bin/env bash
# Adapter-manifest drift guard.
#
# Enforces the adapter-manifest contract (see CLAUDE.md): every shipped skill
# appears in the Claude Code harness adapter's manifest
# (.claude-plugin/plugin.json), and nothing listed is missing on disk. Draft
# skills under skills/in-progress/ must NOT appear in the manifest.
#
# It also guards the sandbox kit's pins (sandbox/ralph/): Node, Claude Code,
# pi and uv must match the base image (.devcontainer/Dockerfile), and its pi
# providers must match the ones the dock step seeds.
#
# Portable to macOS's stock bash 3.2 (no mapfile), so it runs on a bare Mac
# as well as in the workbench. Exits non-zero on any mismatch.
set -euo pipefail

cd "$(dirname "$0")/.."

PLUGIN_JSON=".claude-plugin/plugin.json"

fail=0
err() { printf 'DRIFT: %s\n' "$1" >&2; fail=1; }

# Newline-separated name lists; `has <list> <name>` tests membership.
has() { printf '%s\n' "$1" | grep -qxF -- "$2"; }

# Skills registered in plugin.json (basename of each "./skills/<name>" entry).
listed="$(python3 -c '
import json, sys
for s in json.load(open(sys.argv[1])).get("skills", []):
    print(s.rstrip("/").split("/")[-1])
' "$PLUGIN_JSON")" || { echo "check.sh: cannot read $PLUGIN_JSON" >&2; exit 1; }

# Skills shipped on disk: directories under skills/ (excluding the in-progress
# staging area) that carry a SKILL.md.
shipped=""
for d in skills/*/; do
  name="$(basename "$d")"
  [ "$name" != "in-progress" ] && [ -f "$d/SKILL.md" ] && shipped="$shipped$name"$'\n'
done

# Draft skills staged under skills/in-progress/.
drafts=""
for d in skills/in-progress/*/; do
  [ -d "$d" ] && drafts="$drafts$(basename "$d")"$'\n'
done

# 1. Every shipped skill on disk must be registered in plugin.json.
while IFS= read -r s; do
  [ -n "$s" ] || continue
  has "$listed" "$s" \
    || err "skill 'skills/$s' ships on disk but is not listed in $PLUGIN_JSON"
done <<< "$shipped"

# 2. Every plugin.json entry must have a directory on disk.
while IFS= read -r l; do
  [ -n "$l" ] || continue
  [ -d "skills/$l" ] \
    || err "$PLUGIN_JSON lists '$l' but skills/$l does not exist on disk"
done <<< "$listed"

# 3. No skills/in-progress/ draft may be listed in plugin.json.
while IFS= read -r d; do
  [ -n "$d" ] || continue
  ! has "$listed" "$d" \
    || err "draft 'skills/in-progress/$d' must not be listed in $PLUGIN_JSON"
done <<< "$drafts"

# 4. The sandbox kit carries the base image's pinned toolchain.
DOCKERFILE=".devcontainer/Dockerfile"
KIT_YAML="sandbox/ralph/ralph.yaml"
KIT_DOCKERFILE="sandbox/ralph/ralph.dockerfile"
base_arg() { sed -n "s/^ARG $1=//p" "$DOCKERFILE"; }
kit_default() { sed -n "/^  $1:/,/default:/s/^ *default: *\"\(.*\)\"/\1/p" "$KIT_YAML"; }
[ "$(kit_default claude)" = "$(base_arg CLAUDE_CODE_VERSION)" ] \
  || err "$KIT_YAML claude default '$(kit_default claude)' != CLAUDE_CODE_VERSION '$(base_arg CLAUDE_CODE_VERSION)' in $DOCKERFILE"
[ "$(kit_default pi)" = "$(base_arg PI_VERSION)" ] \
  || err "$KIT_YAML pi default '$(kit_default pi)' != PI_VERSION '$(base_arg PI_VERSION)' in $DOCKERFILE"
base_node="$(sed -n 's/^FROM \(node:[^ ]*\).*/\1/p' "$DOCKERFILE" | head -n1)"
kit_node="$(sed -n 's/^FROM \(node:[^ ]*\) AS build$/\1/p' "$KIT_DOCKERFILE")"
[ -n "$base_node" ] && [ "$kit_node" = "$base_node" ] \
  || err "$KIT_DOCKERFILE node image '$kit_node' != '$base_node' in $DOCKERFILE"
base_uv="$(sed -n 's|^COPY --from=ghcr.io/astral-sh/uv:\([^ ]*\) .*|\1|p' "$DOCKERFILE")"
kit_uv="$(sed -n 's|^FROM ghcr.io/astral-sh/uv:\([^ ]*\) AS uv$|\1|p' "$KIT_DOCKERFILE")"
[ -n "$base_uv" ] && [ "$kit_uv" = "$base_uv" ] \
  || err "$KIT_DOCKERFILE uv '$kit_uv' != '$base_uv' in $DOCKERFILE"

# 5. The sandbox's pi providers equal the ones the dock step seeds in a
#    workbench (the provider literals in dock.sh's seed_models).
KIT_MODELS="sandbox/ralph/pi-models.json"
DOCK_SH=".devcontainer/scripts/dock.sh"
python3 - "$DOCK_SH" "$KIT_MODELS" <<'PY' || err "$KIT_MODELS providers differ from seed_models in $DOCK_SH"
import ast, json, sys
src = open(sys.argv[1]).read().split("<<'PY'\n", 1)[1].split("\nPY\n", 1)[0]
fn = next(n for n in ast.walk(ast.parse(src))
          if isinstance(n, ast.FunctionDef) and n.name == "seed_models")
seeded = {ast.literal_eval(n.targets[0].slice): ast.literal_eval(n.value)
          for n in ast.walk(fn)
          if isinstance(n, ast.Assign) and isinstance(n.targets[0], ast.Subscript)
          and getattr(n.targets[0].value, "id", "") == "providers"}
sys.exit(0 if seeded and json.load(open(sys.argv[2]))["providers"] == seeded else 1)
PY

if [ "$fail" -ne 0 ]; then
  echo "check.sh: drift detected." >&2
  exit 1
fi
echo "check.sh: adapter manifest <-> disk in sync; sandbox kit pins and pi providers match the base."
