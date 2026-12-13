#!/usr/bin/env bash
# Usage: check-profile.sh [PROJECT_DIR]
#
# Merges hdf/org-profile.yml (organization) and hdf/profile.yml (project) and checks:
#   1. the project is only stricter than the organization (profile/strictness.yml),
#      except where a valid exception is recorded;
#   2. HDF core floors and core values hold;
#   3. no REQUIRED value is left in the effective profile.
# It also warns about keys renamed since HDF v0.8.2, and reads old names that
# are still accepted (aliases, e.g. github.branches as repository.branches).
# Prints the findings. Exit code: 0 when all checks pass, 1 otherwise.
# Needs: jq, yq (mikefarah/yq v4).
set -euo pipefail

PLUGIN_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT="${1:-${CLAUDE_PROJECT_DIR:-$PWD}}"
ORG_FILE="$PROJECT/hdf/org-profile.yml"
PROJ_FILE="$PROJECT/hdf/profile.yml"

for bin in jq yq; do
  command -v "$bin" >/dev/null || { echo "FAIL  missing tool: $bin"; exit 1; }
done
[ -f "$PROJ_FILE" ] || { echo "FAIL  missing $PROJ_FILE (run hdf-bootstrap)"; exit 1; }

org='{}'
if [ -f "$ORG_FILE" ]; then org=$(yq -o=json '.' "$ORG_FILE"); else echo "WARN  no $ORG_FILE: checking the project profile alone"; fi
proj=$(yq -o=json '.' "$PROJ_FILE")
rules=$(yq -o=json '.' "$PLUGIN_ROOT/profile/strictness.yml")

out=$(jq -nr --argjson org0 "$org" --argjson proj0 "$proj" --argjson rules "$rules" '
  def at($o; $path): $o | getpath($path | split("."));
  # Aliases: an old name fills the new one when the new one is not set.
  def unalias:
    reduce ($rules.aliases // [])[] as $a (.;
      if at(.; $a.path) != null and at(.; $a.use) == null
      then setpath($a.use | split("."); at(.; $a.path)) else . end);
  ($org0 | unalias) as $org | ($proj0 | unalias) as $proj
  | [ ($rules.aliases // [])[] as $a
      | select(at($org0; $a.path) != null or at($proj0; $a.path) != null)
      | "WARN  \($a.path) is read as \($a.use); rename it"
    ] as $aliased
  |
  # The old names of a path, for exceptions recorded before an alias.
  def old_names($path):
    [ ($rules.aliases // [])[] as $a
      | select($path == $a.use or ($path | startswith($a.use + ".")))
      | $a.path + ($path | ltrimstr($a.use)) ];
  def excepted($path):
    old_names($path) as $old
    | any(($proj.exceptions // [])[];
        (.path == $path or (.path as $q | $old | index($q) != null)) and (.approved_by // "") != "" and (.approved_on // "") != ""
        and (.reason // "") != "");
  def num: (type == "number");
  def glob_re: "^" + (gsub("\\."; "\\.") | gsub("\\*"; ".*")) + "$";
  def matches_any($patterns): . as $item | any($patterns[]; . as $p | $item | test($p | glob_re));

  # 1. Strictness: one line per violation.
  [ $rules.rules[] as $r
    | at($org; $r.path) as $o | at($proj; $r.path) as $v
    | select($o != null and $v != null and $o != "REQUIRED" and $v != "REQUIRED")
    | (if $r.rule == "min" then (($o|num) and ($v|num) and $v >= $o)
       elif $r.rule == "max" then (($o|num) and ($v|num) and $v <= $o)
       elif $r.rule == "min_each" then all(($o|to_entries[]); ($v[.key] // .value) >= .value)
       elif $r.rule == "order" then (($r.order|index($v)) // -1) >= (($r.order|index($o)) // 99)
       elif $r.rule == "subset" then (($v - $o) | length) == 0
       elif $r.rule == "subset_glob" then all($v[]; matches_any($o))
       elif $r.rule == "superset" then (($o - $v) | length) == 0
       elif $r.rule == "fixed" then $v == $o
       else false end) as $ok
    | select(($ok | not) and (excepted($r.path) | not))
    | "FAIL  \($r.path): project \($v|tojson) is less strict than org \($o|tojson) (rule \($r.rule))"
  ] as $strict

  # 2. Core floors, checked on the effective profile. No exceptions.
  | ($org * $proj) as $eff
  | [ $rules.core_floors[] as $f
      | at($eff; $f.path) as $v
      | select($v != null and ($v|num) and $v < $f.min)
      | "FAIL  \($f.path) = \($v) is below the HDF core floor \($f.min)"
    ] as $floors
  | [ ($rules.core_values // [])[] as $c
      | at($eff; $c.path) as $v
      | select($v != null and $v != "REQUIRED" and $v != $c.value)
      | "FAIL  \($c.path) = \($v|tojson) differs from the HDF core value \($c.value|tojson)"
    ] as $core_values

  # 3. Values still to define.
  | [ $eff | paths(. == "REQUIRED") | map(tostring) | join(".")
      | "FAIL  \(.) is REQUIRED and not set" ] as $unset

  # Exceptions must be complete to count.
  | [ ($proj.exceptions // [])[]
      | select((.approved_by // "") == "" or (.approved_on // "") == "" or (.reason // "") == "")
      | "WARN  exception for \(.path // "?") is incomplete (needs reason, approved_by, approved_on) and is ignored"
    ] as $bad_exc

  # Keys renamed since HDF v0.8.2: their old values are not checked.
  | [ ($rules.renamed // [])[] as $n
      | select(at($org; $n.path) != null or at($proj; $n.path) != null)
      | "WARN  \($n.path) is no longer read; use \($n.use)"
    ] as $renamed

  | ($strict + $floors + $core_values + $unset + $bad_exc + $renamed + $aliased) as $all
  | ($all[]),
    "== Result: \([$all[] | select(startswith("FAIL"))] | length) failures, \([$all[] | select(startswith("WARN"))] | length) warnings"
')
echo "$out"
if grep -q '^FAIL' <<<"$out"; then exit 1; fi
exit 0
