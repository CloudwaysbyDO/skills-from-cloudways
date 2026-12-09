#!/usr/bin/env bash
# seo-ops.sh
# The single deterministic executor for the seo-caretaker Hermes skill.
# Hermes plans and drafts. This script applies, logs and rolls back.
# Two adapters share one interface
#   wordpress  writes through WP CLI, logs before values, restores them on rollback
#   node       writes git commits on a branch in a scratch worktree, pushes, optionally opens a PR
#
# Usage
#   seo-ops.sh detect
#   seo-ops.sh snapshot <plan.json>
#   seo-ops.sh dry-run  <plan.json>
#   seo-ops.sh apply    <plan.json>
#   seo-ops.sh rollback <run_id>
#   seo-ops.sh purge
#
# Common environment
#   SITE_PLATFORM    wordpress (default) or node
#   SEO_OPS_HOME     Run logs. Default ~/.hermes/seo-ops
#   MAX_CHANGES      Hard cap on changes per apply. Default 50
#
# WordPress environment
#   WP_PATH          Required. WordPress root on the target server
#   WP_SSH           Optional. user@host[:port]. Empty means run wp locally
#
# Node environment
#   REPO_PATH        Required. Local clone of the site repository
#   GIT_REMOTE       Default origin
#   GIT_BASE         Default main
#   GIT_PUSH         true (default) or false
#   CREATE_PR        true or false (default). Needs gh CLI logged in
#   EDITABLE_PATHS   Required for file_patch. Colon separated globs, e.g. app/*:src/app/*:public/robots.txt
#   REDIRECTS_FILE   Optional. Repo relative path of the redirects file
#   REDIRECTS_FORMAT json (array of {source,destination,permanent}), vercel, or netlify
#
# Requires jq everywhere. WordPress needs ssh (or local wp). Node needs git, gh is optional.

set -Eeuo pipefail
IFS=$'\n\t'

VERSION="2.0.0"
PLATFORM="${SITE_PLATFORM:-wordpress}"
SEO_OPS_HOME="${SEO_OPS_HOME:-$HOME/.hermes/seo-ops}"
MAX_CHANGES="${MAX_CHANGES:-50}"

WP_SSH="${WP_SSH:-}"
WP_PATH="${WP_PATH:-}"

REPO_PATH="${REPO_PATH:-}"
GIT_REMOTE="${GIT_REMOTE:-origin}"
GIT_BASE="${GIT_BASE:-main}"
GIT_PUSH="${GIT_PUSH:-true}"
CREATE_PR="${CREATE_PR:-false}"
EDITABLE_PATHS="${EDITABLE_PATHS:-}"
REDIRECTS_FILE="${REDIRECTS_FILE:-}"
REDIRECTS_FORMAT="${REDIRECTS_FORMAT:-json}"

WORKTREES=()
LOCK_DIR=""

# =====================================================================
# shared helpers
# =====================================================================

die()  { printf 'ERROR %s\n' "$*" >&2; exit 1; }
info() { printf '%s\n' "$*" >&2; }
now()  { date -u +%Y-%m-%dT%H:%M:%SZ; }
need() { command -v "$1" >/dev/null 2>&1 || die "missing dependency: $1"; }

valid_run_id() { [[ "$1" =~ ^[A-Za-z0-9._-]{1,80}$ ]]; }
valid_int()    { [[ "$1" =~ ^[0-9]+$ ]]; }
valid_path()   { [[ "$1" =~ ^/[A-Za-z0-9/_.~%+=-]*$ ]]; }
run_dir()      { printf '%s/runs/%s' "$SEO_OPS_HOME" "$1"; }

cleanup() {
  local w
  for w in "${WORKTREES[@]:-}"; do
    [[ -n "$w" && -d "$w" ]] && git -C "$REPO_PATH" worktree remove --force "$w" >/dev/null 2>&1 || true
  done
  [[ -n "$LOCK_DIR" ]] && rmdir "$LOCK_DIR" 2>/dev/null || true
}
trap cleanup EXIT

acquire_lock() {
  mkdir -p "$SEO_OPS_HOME"
  mkdir "$SEO_OPS_HOME/.lock" 2>/dev/null || die "another seo-ops run holds $SEO_OPS_HOME/.lock"
  LOCK_DIR="$SEO_OPS_HOME/.lock"
}

load_plan() {
  local plan="$1"
  [[ -f "$plan" ]] || die "plan not found: $plan"
  jq -e . "$plan" >/dev/null 2>&1 || die "plan is not valid JSON"
  RUN_ID="$(jq -r '.run_id // empty' "$plan")"
  valid_run_id "$RUN_ID" || die "plan.run_id missing or invalid"
  jq -e '.changes | type == "array"' "$plan" >/dev/null || die "plan.changes must be an array"

  local allowed
  if [[ "$PLATFORM" == node ]]; then allowed='["file_patch","redirect"]'
  else allowed='["meta_title","meta_description","image_alt","replace_link","redirect"]'; fi

  local bad
  bad="$(jq -r --argjson allowed "$allowed" --arg platform "${PLATFORM/#wp/wordpress}" '
    .changes | to_entries[] | .value as $c | .key as $i |
    if   ($c.id|type) != "string" then "\($i): id missing"
    elif ($c.tier|IN("auto","approval")) | not then "\($i): tier must be auto or approval"
    elif ($allowed | index($c.type)) == null then "\($i): type \($c.type) not supported on \($platform)"
    elif $c.type == "meta_title" or $c.type == "meta_description" then
         if ($c.post_id|type) != "number" or ($c.value|type) != "string" then "\($i): needs post_id and value" else empty end
    elif $c.type == "image_alt" then
         if ($c.attachment_id|type) != "number" or ($c.value|type) != "string" then "\($i): needs attachment_id and value" else empty end
    elif $c.type == "replace_link" then
         if ($c.post_id|type) != "number" or ($c.from|type) != "string" or ($c.to|type) != "string" or ($c.from == "") then "\($i): needs post_id, from, to" else empty end
    elif $c.type == "file_patch" then
         if ($c.patch|type) != "string" or ($c.patch|test("^(diff --git|--- )"; "m") | not) then "\($i): patch must be a unified diff" else empty end
    elif $c.type == "redirect" then
         if ($c.source|type) != "string" or ($c.target|type) != "string" then "\($i): needs source and target"
         elif ($c.source|test("^/[A-Za-z0-9/_.~%+=:-]*$")) | not then "\($i): unsafe redirect source"
         elif ($c.target|test("[,\"\\s]")) then "\($i): redirect target has comma, quote or whitespace"
         elif (($c.code // 301)|IN(301,302,307,308)) | not then "\($i): bad redirect code"
         else empty end
    else empty end
  ' "$plan")"
  [[ -z "$bad" ]] || die "invalid plan entries"$'\n'"$bad"

  local dup
  dup="$(jq -r '[.changes[].id] | group_by(.) | map(select(length>1)[0]) | .[]' "$plan")"
  [[ -z "$dup" ]] || die "duplicate change ids: $dup"
  [[ "$dup$(jq -r '[.changes[].id | select(test("^[A-Za-z0-9._-]+$") | not)] | .[]' "$plan")" == "" ]] \
    || die "change ids must match ^[A-Za-z0-9._-]+$"
}

eligible() {
  jq -c '.changes[] | select(.tier == "auto" or (.tier == "approval" and .approved == true))' "$1"
}

check_cap() {
  local count; count="$(eligible "$1" | wc -l | tr -d ' ')"
  (( count > 0 )) || die "no eligible changes"
  (( count <= MAX_CHANGES )) || die "$count changes exceeds MAX_CHANGES $MAX_CHANGES"
}

# =====================================================================
# WordPress adapter
# =====================================================================

wpc() {
  [[ -n "$WP_PATH" ]] || die "WP_PATH is not set"
  if [[ -n "$WP_SSH" ]]; then
    local host="$WP_SSH" port="" remote
    if [[ "$host" == *:* ]]; then port="${host##*:}"; host="${host%:*}"; fi
    remote="cd $(printf '%q' "$WP_PATH") && wp --no-color $(printf '%q ' "$@")"
    if [[ -n "$port" ]]; then ssh -o BatchMode=yes -p "$port" "$host" "$remote"
    else ssh -o BatchMode=yes "$host" "$remote"; fi
  else
    wp --no-color --path="$WP_PATH" "$@"
  fi
}

# stdin goes to a temp file on the target, its path is appended as the last arg
wpc_file() {
  [[ -n "$WP_PATH" ]] || die "WP_PATH is not set"
  if [[ -n "$WP_SSH" ]]; then
    local host="$WP_SSH" port="" remote
    if [[ "$host" == *:* ]]; then port="${host##*:}"; host="${host%:*}"; fi
    remote="f=\$(mktemp) && cat > \"\$f\" && cd $(printf '%q' "$WP_PATH") && wp --no-color $(printf '%q ' "$@") \"\$f\"; rc=\$?; rm -f \"\$f\"; exit \$rc"
    if [[ -n "$port" ]]; then ssh -o BatchMode=yes -p "$port" "$host" "$remote"
    else ssh -o BatchMode=yes "$host" "$remote"; fi
  else
    local f rc=0; f="$(mktemp)"; cat > "$f"
    wp --no-color --path="$WP_PATH" "$@" "$f" || rc=$?
    rm -f "$f"; return "$rc"
  fi
}

wp_plugin_active() { wpc plugin is-active "$1" >/dev/null 2>&1; }

wp_seo_plugin() {
  if   wp_plugin_active wordpress-seo;    then echo yoast
  elif wp_plugin_active seo-by-rank-math; then echo rankmath
  else echo none; fi
}

wp_meta_key() {
  case "$1:$2" in
    yoast:title)          echo _yoast_wpseo_title ;;
    yoast:description)    echo _yoast_wpseo_metadesc ;;
    rankmath:title)       echo rank_math_title ;;
    rankmath:description) echo rank_math_description ;;
    *) return 1 ;;
  esac
}

wp_current_value() {
  local c="$1" plugin="$2" type id key
  type="$(jq -r .type <<<"$c")"
  case "$type" in
    meta_title|meta_description)
      id="$(jq -r .post_id <<<"$c")"; valid_int "$id" || die "bad post_id"
      key="$(wp_meta_key "$plugin" "${type#meta_}")" || { echo ""; return 0; }
      wpc post meta get "$id" "$key" 2>/dev/null || true ;;
    image_alt)
      id="$(jq -r .attachment_id <<<"$c")"; valid_int "$id" || die "bad attachment_id"
      wpc post meta get "$id" _wp_attachment_image_alt 2>/dev/null || true ;;
    replace_link)
      id="$(jq -r .post_id <<<"$c")"; valid_int "$id" || die "bad post_id"
      wpc post get "$id" --field=post_content ;;
    redirect)
      local src prefix
      src="$(jq -r .source <<<"$c")"; valid_path "$src" || die "unsafe redirect source: $src"
      prefix="$(wpc db prefix)"
      wpc db query "SELECT action_data FROM ${prefix}redirection_items WHERE url='${src}' LIMIT 1" --skip-column-names 2>/dev/null || true ;;
  esac
}

wp_write_meta() {
  if [[ -z "$3" ]]; then wpc post meta delete "$1" "$2" >/dev/null 2>&1 || true
  else printf '%s' "$3" | wpc post meta update "$1" "$2" >/dev/null; fi
}

wp_blocked_reason() {
  local type="$1" plugin="$2"
  if [[ "$type" == meta_* && "$plugin" == none ]]; then echo "no SEO plugin"
  elif [[ "$type" == redirect ]] && ! wp_plugin_active redirection; then echo "Redirection plugin inactive"
  fi
}

wp_apply_one() {
  local c="$1" plugin="$2" type id value
  type="$(jq -r .type <<<"$c")"
  case "$type" in
    meta_title|meta_description)
      id="$(jq -r .post_id <<<"$c")"; value="$(jq -r .value <<<"$c")"
      wp_write_meta "$id" "$(wp_meta_key "$plugin" "${type#meta_}")" "$value" ;;
    image_alt)
      id="$(jq -r .attachment_id <<<"$c")"; value="$(jq -r .value <<<"$c")"
      wp_write_meta "$id" _wp_attachment_image_alt "$value" ;;
    replace_link)
      local before from to
      id="$(jq -r .post_id <<<"$c")"; from="$(jq -r .from <<<"$c")"; to="$(jq -r .to <<<"$c")"
      before="$(wpc post get "$id" --field=post_content)"
      [[ "$before" == *"$from"* ]] || { info "skip $id: link not found"; return 3; }
      printf '%s' "${before//"$from"/"$to"}" | wpc post update "$id" - >/dev/null ;;
    redirect)
      local src tgt code
      src="$(jq -r .source <<<"$c")"; tgt="$(jq -r .target <<<"$c")"; code="$(jq -r '.code // 301' <<<"$c")"
      valid_path "$src" || return 1
      printf 'source,target,regex,code\n%s,%s,0,%s\n' "$src" "$tgt" "$code" \
        | wpc_file redirection import --format=csv >/dev/null ;;
  esac
}

wp_verify_one() {
  local c="$1" plugin="$2" type got
  type="$(jq -r .type <<<"$c")"
  got="$(wp_current_value "$c" "$plugin")"
  case "$type" in
    meta_title|meta_description|image_alt) [[ "$got" == "$(jq -r .value <<<"$c")" ]] ;;
    replace_link) [[ "$got" != *"$(jq -r .from <<<"$c")"* ]] ;;
    redirect)     [[ -n "$got" ]] ;;
  esac
}

wp_detect() {
  local wpv woo red brz
  wpv="$(wpc core version 2>/dev/null || echo unknown)"
  woo=false; wp_plugin_active woocommerce && woo=true
  red=false; wp_plugin_active redirection && red=true
  brz=false; wp_plugin_active breeze && brz=true
  jq -n --arg ver "$VERSION" --arg wp "$wpv" --arg seo "$(wp_seo_plugin)" \
    --argjson woo "$woo" --argjson red "$red" --argjson brz "$brz" \
    '{seo_ops: $ver, platform: "wordpress", wordpress: $wp, seo_plugin: $seo, redirection: $red, woocommerce: $woo, breeze: $brz}'
}

wp_snapshot() {
  local plan="$1" dir plugin
  dir="$(run_dir "$RUN_ID")"; plugin="$(wp_seo_plugin)"
  mkdir -p "$dir"; cp "$plan" "$dir/plan.json"; : > "$dir/snapshot.jsonl"
  while IFS= read -r c; do
    jq -cn --argjson c "$c" --arg before "$(wp_current_value "$c" "$plugin")" --arg ts "$(now)" \
      '{id: $c.id, type: $c.type, change: $c, before: $before, ts: $ts}' >> "$dir/snapshot.jsonl"
  done < <(eligible "$plan")
  info "snapshot saved: $dir/snapshot.jsonl ($(wc -l < "$dir/snapshot.jsonl") entries)"
}

wp_dry_run() {
  local plan="$1" plugin n=0 skipped
  plugin="$(wp_seo_plugin)"
  skipped="$(jq '[.changes[] | select(.tier == "approval" and .approved != true)] | length' "$plan")"
  printf 'run_id   %s\nplatform wordpress\nplugin   %s\ncap      %s\n\n' "$RUN_ID" "$plugin" "$MAX_CHANGES"
  while IFS= read -r c; do
    n=$((n+1))
    local type id reason before after
    type="$(jq -r .type <<<"$c")"; id="$(jq -r .id <<<"$c")"
    reason="$(wp_blocked_reason "$type" "$plugin")"
    if [[ -n "$reason" ]]; then printf '[%s] %s  BLOCKED %s\n' "$id" "$type" "$reason"; continue; fi
    before="$(wp_current_value "$c" "$plugin" | head -c 160 || true)"
    case "$type" in
      replace_link) after="$(jq -r '"replace \(.from) with \(.to)"' <<<"$c")" ;;
      redirect)     after="$(jq -r '"\(.source) to \(.target) (\(.code // 301))"' <<<"$c")" ;;
      *)            after="$(jq -r .value <<<"$c")" ;;
    esac
    printf '[%s] %s\n  before  %s\n  after   %s\n' "$id" "$type" "${before:-<empty>}" "$after"
  done < <(eligible "$plan")
  printf '\n%d eligible, %d awaiting approval\n' "$n" "$skipped"
  (( n <= MAX_CHANGES )) || printf 'WARNING %d exceeds MAX_CHANGES %d, apply will refuse\n' "$n" "$MAX_CHANGES"
}

wp_apply() {
  local plan="$1" dir plugin ok=0 fail=0 skip=0
  dir="$(run_dir "$RUN_ID")"; plugin="$(wp_seo_plugin)"
  wp_snapshot "$plan"
  : > "$dir/changes.jsonl"
  while IFS= read -r snap; do
    local c id type status rc=0
    c="$(jq -c .change <<<"$snap")"; id="$(jq -r .id <<<"$snap")"; type="$(jq -r .type <<<"$snap")"
    if [[ -n "$(wp_blocked_reason "$type" "$plugin")" ]]; then status=blocked
    else
      wp_apply_one "$c" "$plugin" || rc=$?
      if   (( rc == 3 )); then status=skipped
      elif (( rc != 0 )); then status=failed
      elif wp_verify_one "$c" "$plugin"; then status=applied
      else status=unverified; fi
    fi
    case "$status" in applied) ok=$((ok+1));; skipped|blocked) skip=$((skip+1));; *) fail=$((fail+1));; esac
    jq -c --arg s "$status" --arg ts "$(now)" '. + {status: $s, applied_at: $ts}' <<<"$snap" >> "$dir/changes.jsonl"
    info "[$id] $type $status"
  done < "$dir/snapshot.jsonl"
  jq -n --arg run "$RUN_ID" --argjson ok "$ok" --argjson fail "$fail" --argjson skip "$skip" --arg ts "$(now)" \
    '{run_id: $run, platform: "wordpress", applied: $ok, failed: $fail, skipped: $skip, finished_at: $ts}' | tee "$dir/summary.json"
  (( fail == 0 )) || exit 2
}

wp_rollback() {
  local run="$1" dir plugin restored=0 failed=0
  dir="$(run_dir "$run")"; plugin="$(wp_seo_plugin)"
  while IFS= read -r e; do
    local c type before id rc=0
    c="$(jq -c .change <<<"$e")"; type="$(jq -r .type <<<"$e")"; before="$(jq -r .before <<<"$e")"
    case "$type" in
      meta_title|meta_description)
        id="$(jq -r .post_id <<<"$c")"
        wp_write_meta "$id" "$(wp_meta_key "$plugin" "${type#meta_}")" "$before" || rc=$? ;;
      image_alt)
        id="$(jq -r .attachment_id <<<"$c")"
        wp_write_meta "$id" _wp_attachment_image_alt "$before" || rc=$? ;;
      replace_link)
        id="$(jq -r .post_id <<<"$c")"
        printf '%s' "$before" | wpc post update "$id" - >/dev/null || rc=$? ;;
      redirect)
        local src prefix
        src="$(jq -r .source <<<"$c")"; valid_path "$src" || die "unsafe source in log"
        if [[ -z "$before" ]]; then
          prefix="$(wpc db prefix)"
          wpc db query "DELETE FROM ${prefix}redirection_items WHERE url='${src}'" >/dev/null || rc=$?
        fi ;;
    esac
    if (( rc == 0 )); then restored=$((restored+1)); info "[$(jq -r .id <<<"$e")] restored"
    else failed=$((failed+1)); info "[$(jq -r .id <<<"$e")] restore FAILED"; fi
  done < <(jq -c -s 'map(select(.status == "applied" or .status == "unverified")) | reverse[]' "$dir/changes.jsonl")
  jq -n --arg run "$run" --argjson r "$restored" --argjson f "$failed" --arg ts "$(now)" \
    '{run_id: $run, platform: "wordpress", restored: $r, failed: $f, rolled_back_at: $ts}' | tee "$dir/rolled_back.json"
  (( failed == 0 )) || exit 2
}

wp_purge() {
  wpc cache flush >/dev/null 2>&1 && info "object cache flushed" || info "object cache flush skipped"
  if wp_plugin_active breeze; then
    wpc breeze purge --cache=all >/dev/null 2>&1 && info "breeze purged" || info "breeze purge failed"
  fi
  info "Varnish purge is handled by Hermes through Cloudways MCP"
}

# =====================================================================
# Node adapter
# =====================================================================

g() { git -C "$REPO_PATH" "$@"; }

node_require_repo() {
  [[ -n "$REPO_PATH" ]] || die "REPO_PATH is not set"
  g rev-parse --is-inside-work-tree >/dev/null 2>&1 || die "REPO_PATH is not a git repository"
  if [[ -n "$REDIRECTS_FILE" ]]; then
    [[ "$REDIRECTS_FILE" != /* && "$REDIRECTS_FILE" != *..* ]] || die "REDIRECTS_FILE must be repo relative"
    [[ "$REDIRECTS_FORMAT" =~ ^(json|vercel|netlify)$ ]] || die "REDIRECTS_FORMAT must be json, vercel or netlify"
  fi
}

# Files the agent may never touch, regardless of EDITABLE_PATHS
node_denied() {
  case "$1" in
    .git/*|*/.git/*|.env|.env.*|*/.env|*/.env.*|.github/*|.gitlab-ci.yml|.circleci/*) return 0 ;;
    package.json|*/package.json|package-lock.json|*/package-lock.json|yarn.lock|*/yarn.lock) return 0 ;;
    pnpm-lock.yaml|*/pnpm-lock.yaml|bun.lockb|*/bun.lockb|.npmrc|*/.npmrc) return 0 ;;
    node_modules/*|*/node_modules/*|Dockerfile|*/Dockerfile|*.sh|*.php|*.py) return 0 ;;
  esac
  return 1
}

node_path_allowed() {
  local p="$1" gl
  node_denied "$p" && return 1
  local -a globs
  IFS=: read -ra globs <<<"$EDITABLE_PATHS"
  for gl in "${globs[@]}"; do
    # shellcheck disable=SC2053
    [[ -n "$gl" && "$p" == $gl ]] && return 0
  done
  return 1
}

# Prints offending paths for a patch, empty means allowed
node_patch_violations() {
  local wt="$1" pf="$2" a d p
  grep -qE '^(new file mode|old mode|new mode) 1007' "$pf" && echo "(executable mode)"
  grep -qE '^(rename|copy) (from|to) ' "$pf" && echo "(rename or copy)"
  grep -qE '^GIT binary patch' "$pf" && echo "(binary patch)"
  while IFS=$'\t' read -r a d p; do
    [[ -n "$p" ]] || continue
    node_path_allowed "$p" || echo "$p"
  done < <(git -C "$wt" apply --numstat "$pf" 2>/dev/null || echo $'0\t0\t(unparseable patch)')
}

node_new_worktree() {
  # $1 name, $2 start point, $3 optional new branch. Sets NEW_WT. Call directly, not in $( )
  local wt="$SEO_OPS_HOME/worktrees/$1"
  mkdir -p "$SEO_OPS_HOME/worktrees"
  rm -rf "$wt"; g worktree prune
  if [[ -n "${3:-}" ]]; then g worktree add --quiet -b "$3" "$wt" "$2" >/dev/null
  else g worktree add --quiet --detach "$wt" "$2" >/dev/null; fi
  WORKTREES+=("$wt")
  NEW_WT="$wt"
}

node_fetch_base() {
  g fetch --quiet "$GIT_REMOTE" "$GIT_BASE" || die "cannot fetch $GIT_REMOTE/$GIT_BASE"
  g rev-parse "$GIT_REMOTE/$GIT_BASE"
}

# Adds a redirect to the redirects file inside worktree $1. Returns 3 if it already exists.
node_add_redirect() {
  local wt="$1" c="$2" src tgt code perm f
  [[ -n "$REDIRECTS_FILE" ]] || { info "REDIRECTS_FILE not set"; return 4; }
  node_denied "$REDIRECTS_FILE" && return 4
  src="$(jq -r .source <<<"$c")"; tgt="$(jq -r .target <<<"$c")"; code="$(jq -r '.code // 301' <<<"$c")"
  [[ "$code" == 301 || "$code" == 308 ]] && perm=true || perm=false
  f="$wt/$REDIRECTS_FILE"; mkdir -p "$(dirname "$f")"
  case "$REDIRECTS_FORMAT" in
    json)
      [[ -s "$f" ]] || echo '[]' > "$f"
      jq -e --arg s "$src" 'any(.[]; .source == $s)' "$f" >/dev/null && return 3
      jq --arg s "$src" --arg t "$tgt" --argjson p "$perm" '. + [{source: $s, destination: $t, permanent: $p}]' "$f" > "$f.tmp" || return 5
      mv "$f.tmp" "$f" || return 5 ;;
    vercel)
      [[ -s "$f" ]] || echo '{}' > "$f"
      jq -e --arg s "$src" 'any((.redirects // [])[]; .source == $s)' "$f" >/dev/null && return 3
      jq --arg s "$src" --arg t "$tgt" --argjson p "$perm" '.redirects = ((.redirects // []) + [{source: $s, destination: $t, permanent: $p}])' "$f" > "$f.tmp" || return 5
      mv "$f.tmp" "$f" || return 5 ;;
    netlify)
      touch "$f"
      awk -v s="$src" '$1 == s {found = 1} END {exit !found}' "$f" && return 3
      printf '%s %s %s\n' "$src" "$tgt" "$code" >> "$f" || return 5 ;;
  esac
}

# Applies one change inside worktree $1 and commits it.
# Returns 0 applied, 3 skipped, 4 blocked, other failed. Prints reason on stdout for 3 and 4.
node_apply_one() {
  local wt="$1" c="$2" dir="$3" id type rc=0 msg
  id="$(jq -r .id <<<"$c")"; type="$(jq -r .type <<<"$c")"
  msg="seo($RUN_ID): $id $(jq -r '.reason // .type' <<<"$c")"
  case "$type" in
    file_patch)
      local pf="$dir/$id.patch" bad
      jq -r .patch <<<"$c" > "$pf"
      bad="$(node_patch_violations "$wt" "$pf")"
      [[ -z "$bad" ]] || { echo "outside EDITABLE_PATHS or denied: $(tr '\n' ' ' <<<"$bad")"; return 4; }
      git -C "$wt" apply --check "$pf" 2>/dev/null || { echo "patch does not apply"; return 5; }
      git -C "$wt" apply "$pf" || { echo "patch failed"; return 5; } ;;
    redirect)
      node_add_redirect "$wt" "$c" || rc=$?
      (( rc == 3 )) && { echo "redirect source already present"; return 3; }
      (( rc == 4 )) && { echo "no usable REDIRECTS_FILE"; return 4; }
      (( rc == 0 )) || return "$rc" ;;
  esac
  git -C "$wt" add -A || return 5
  git -C "$wt" diff --cached --quiet && { echo "no change"; return 3; }
  git -C "$wt" -c user.name="${GIT_AUTHOR_NAME:-Hermes SEO Caretaker}" -c user.email="${GIT_AUTHOR_EMAIL:-seo-caretaker@localhost}" \
    commit --quiet -m "$msg"
}

node_detect() {
  node_require_repo
  local pkg="$REPO_PATH/package.json" fw="unknown" router="" clean=false gh_ok=false redir=false
  if [[ -f "$pkg" ]]; then
    fw="$(jq -r '((.dependencies // {}) + (.devDependencies // {})) | keys as $k |
      if   ($k|index("next"))            then "next"
      elif ($k|index("nuxt"))            then "nuxt"
      elif ($k|index("astro"))           then "astro"
      elif ($k|index("@sveltejs/kit"))   then "sveltekit"
      elif ($k|any(startswith("@remix-run/"))) then "remix"
      elif ($k|index("gatsby"))          then "gatsby"
      elif ($k|index("express"))         then "express"
      else "unknown" end' "$pkg")"
  fi
  if [[ "$fw" == next ]]; then
    { [[ -d "$REPO_PATH/app" || -d "$REPO_PATH/src/app" ]] && router=app; } || true
    { [[ -z "$router" && ( -d "$REPO_PATH/pages" || -d "$REPO_PATH/src/pages" ) ]] && router=pages; } || true
  fi
  [[ -z "$(g status --porcelain)" ]] && clean=true
  [[ -n "$REDIRECTS_FILE" && -f "$REPO_PATH/$REDIRECTS_FILE" ]] && redir=true
  command -v gh >/dev/null 2>&1 && (cd "$REPO_PATH" && gh auth status >/dev/null 2>&1) && gh_ok=true
  jq -n --arg ver "$VERSION" --arg fw "$fw" --arg router "$router" \
    --arg branch "$(g rev-parse --abbrev-ref HEAD)" --arg base "$GIT_REMOTE/$GIT_BASE" \
    --argjson clean "$clean" --argjson gh "$gh_ok" --argjson redir "$redir" \
    --arg rfile "$REDIRECTS_FILE" --arg rfmt "$REDIRECTS_FORMAT" --arg editable "$EDITABLE_PATHS" \
    '{seo_ops: $ver, platform: "node", framework: $fw, router: $router, checkout_branch: $branch, base: $base,
      checkout_clean: $clean, gh_ready: $gh, redirects_file: $rfile, redirects_format: $rfmt,
      redirects_file_exists: $redir, editable_paths: ($editable | split(":"))}'
}

node_snapshot() {
  local plan="$1" dir base
  node_require_repo
  dir="$(run_dir "$RUN_ID")"; mkdir -p "$dir"; cp "$plan" "$dir/plan.json"
  base="$(node_fetch_base)"
  jq -n --arg run "$RUN_ID" --arg base "$base" --arg ts "$(now)" '{run_id: $run, base_sha: $base, ts: $ts}' > "$dir/snapshot.json"
  info "snapshot saved: base $base"
}

node_dry_run() {
  local plan="$1" base wt dir n=0 skipped
  node_require_repo
  base="$(node_fetch_base)"
  dir="$(mktemp -d)"
  node_new_worktree "dry-$RUN_ID" "$base"; wt="$NEW_WT"
  skipped="$(jq '[.changes[] | select(.tier == "approval" and .approved != true)] | length' "$plan")"
  printf 'run_id   %s\nplatform node\nbase     %s (%s)\ncap      %s\n\n' "$RUN_ID" "$GIT_REMOTE/$GIT_BASE" "${base:0:10}" "$MAX_CHANGES"
  while IFS= read -r c; do
    n=$((n+1))
    local id type rc=0 out
    id="$(jq -r .id <<<"$c")"; type="$(jq -r .type <<<"$c")"
    out="$(node_apply_one "$wt" "$c" "$dir")" || rc=$?
    case "$rc" in
      0) printf '[%s] %s  OK\n' "$id" "$type"
         git -C "$wt" show --stat --format= HEAD | sed 's/^/  /' ;;
      3) printf '[%s] %s  SKIP %s\n' "$id" "$type" "$out" ;;
      4) printf '[%s] %s  BLOCKED %s\n' "$id" "$type" "$out" ;;
      *) printf '[%s] %s  FAIL %s\n' "$id" "$type" "${out:-error}" ;;
    esac
  done < <(eligible "$plan")
  rm -rf "$dir"
  printf '\n%d eligible, %d awaiting approval\n' "$n" "$skipped"
  (( n <= MAX_CHANGES )) || printf 'WARNING %d exceeds MAX_CHANGES %d, apply will refuse\n' "$n" "$MAX_CHANGES"
}

node_apply() {
  local plan="$1" dir base wt branch ok=0 fail=0 skip=0 pushed=false pr=""
  node_require_repo
  dir="$(run_dir "$RUN_ID")"; branch="seo/$RUN_ID"
  g show-ref --quiet "refs/heads/$branch" && die "branch $branch already exists"
  node_snapshot "$plan"
  base="$(jq -r .base_sha "$dir/snapshot.json")"
  node_new_worktree "$RUN_ID" "$base" "$branch"; wt="$NEW_WT"
  : > "$dir/changes.jsonl"

  while IFS= read -r c; do
    local id type rc=0 out status before after
    id="$(jq -r .id <<<"$c")"; type="$(jq -r .type <<<"$c")"
    before="$(git -C "$wt" rev-parse HEAD)"
    out="$(node_apply_one "$wt" "$c" "$dir")" || rc=$?
    after="$(git -C "$wt" rev-parse HEAD)"
    case "$rc" in
      0) status=applied; ok=$((ok+1)) ;;
      3) status=skipped; skip=$((skip+1)) ;;
      4) status=blocked; skip=$((skip+1)) ;;
      *) status=failed;  fail=$((fail+1)); git -C "$wt" reset --quiet --hard "$before"; after="$before" ;;
    esac
    jq -cn --argjson c "$c" --arg s "$status" --arg note "$out" --arg b "$before" --arg a "$after" --arg ts "$(now)" \
      '{id: $c.id, type: $c.type, change: $c, status: $s, note: $note, before: $b, commit: $a, applied_at: $ts}' >> "$dir/changes.jsonl"
    info "[$id] $type $status${out:+ ($out)}"
  done < <(eligible "$plan")

  if (( ok > 0 )); then
    if [[ "$GIT_PUSH" == true ]]; then
      g push --quiet -u "$GIT_REMOTE" "$branch" && pushed=true || { info "push failed"; fail=$((fail+1)); }
    fi
    if [[ "$pushed" == true && "$CREATE_PR" == true ]] && command -v gh >/dev/null 2>&1; then
      local body
      body="$(printf 'Automated SEO fixes from Hermes run %s.\n\n' "$RUN_ID"; \
              jq -r 'select(.status == "applied") | "* \(.id) \(.type): \(.change.reason // "")"' "$dir/changes.jsonl"; \
              printf '\nUndo with: seo-ops.sh rollback %s\n' "$RUN_ID")"
      pr="$(cd "$REPO_PATH" && gh pr create --base "$GIT_BASE" --head "$branch" --title "SEO fixes ($RUN_ID)" --body "$body" 2>/dev/null)" \
        || info "PR creation failed, branch is pushed"
    fi
  else
    g worktree remove --force "$wt" >/dev/null 2>&1 || true
    g branch -D "$branch" >/dev/null 2>&1 || true
    branch=""
  fi

  jq -n --arg run "$RUN_ID" --arg base "$base" --arg branch "$branch" --argjson pushed "$pushed" --arg pr "$pr" \
    --argjson ok "$ok" --argjson fail "$fail" --argjson skip "$skip" --arg ts "$(now)" \
    '{run_id: $run, platform: "node", base_sha: $base, branch: $branch, pushed: $pushed, pr_url: $pr,
      applied: $ok, failed: $fail, skipped: $skip, finished_at: $ts,
      note: "Changes reach the live site only after the branch is merged and deployed."}' | tee "$dir/summary.json"
  (( fail == 0 )) || exit 2
}

node_rollback() {
  local run="$1" dir base last branch pr rb wt cur state="nothing_to_revert" rpr=""
  node_require_repo
  dir="$(run_dir "$run")"
  base="$(jq -r .base_sha "$dir/summary.json")"; branch="$(jq -r '.branch // ""' "$dir/summary.json")"
  pr="$(jq -r '.pr_url // ""' "$dir/summary.json")"
  last="$(jq -r -s 'map(select(.status == "applied")) | last | .commit // empty' "$dir/changes.jsonl")"
  [[ -n "$last" ]] || die "run $run has no applied changes"
  cur="$(node_fetch_base)"

  # Undo patch is the run's total diff reversed. It works whether the branch was merged, squashed or rebased.
  local undo="$dir/undo.patch" fwd="$dir/forward.patch"
  g diff --binary "$last" "$base" > "$undo"
  g diff --binary "$base" "$last" > "$fwd"

  node_new_worktree "probe-$run" "$cur"; wt="$NEW_WT"
  if git -C "$wt" apply --check "$undo" 2>/dev/null; then
    state="live_in_base"
  elif git -C "$wt" apply --check "$fwd" 2>/dev/null; then
    state="not_in_base"
  else
    state="conflict"
  fi
  g worktree remove --force "$wt" >/dev/null 2>&1 || true

  case "$state" in
    live_in_base)
      rb="seo/revert-$run"
      g show-ref --quiet "refs/heads/$rb" && die "branch $rb already exists"
      node_new_worktree "revert-$run" "$cur" "$rb"; wt="$NEW_WT"
      git -C "$wt" apply "$undo" || die "undo patch failed"; git -C "$wt" add -A
      git -C "$wt" -c user.name="${GIT_AUTHOR_NAME:-Hermes SEO Caretaker}" -c user.email="${GIT_AUTHOR_EMAIL:-seo-caretaker@localhost}" \
        commit --quiet -m "seo($run): revert"
      if [[ "$GIT_PUSH" == true ]]; then
        g push --quiet -u "$GIT_REMOTE" "$rb" || die "push of $rb failed"
        if [[ "$CREATE_PR" == true ]] && command -v gh >/dev/null 2>&1; then
          rpr="$(cd "$REPO_PATH" && gh pr create --base "$GIT_BASE" --head "$rb" --title "Revert SEO fixes ($run)" \
                 --body "Reverts every change from Hermes SEO run $run." 2>/dev/null)" || info "revert PR creation failed"
        fi
      fi
      info "revert branch $rb created. Merge and deploy it to undo the live change." ;;
    not_in_base)
      if [[ -n "$pr" ]] && command -v gh >/dev/null 2>&1; then
        (cd "$REPO_PATH" && gh pr close "$pr" --comment "Rolled back by Hermes SEO Caretaker" >/dev/null 2>&1) || true
      fi
      info "changes were never merged. Closing PR and deleting branch." ;;
    conflict)
      info "base has moved and neither the change nor its undo applies cleanly. Manual revert needed using $undo" ;;
  esac

  if [[ -n "$branch" && "$state" != conflict ]]; then
    g push --quiet "$GIT_REMOTE" --delete "$branch" >/dev/null 2>&1 || true
    g branch -D "$branch" >/dev/null 2>&1 || true
  fi

  jq -n --arg run "$run" --arg state "$state" --arg rb "${rb:-}" --arg rpr "$rpr" --arg ts "$(now)" \
    '{run_id: $run, platform: "node", state: $state, revert_branch: $rb, revert_pr: $rpr, rolled_back_at: $ts}' \
    | tee "$dir/rolled_back.json"
  [[ "$state" != conflict ]] || exit 2
}

node_purge() {
  info "Node sites have no server side cache to purge from here. Hermes purges the CDN after deploy if the site YAML configures one."
}

# =====================================================================
# dispatch
# =====================================================================

cmd_apply_common() {
  load_plan "$1"; acquire_lock
  [[ ! -f "$(run_dir "$RUN_ID")/changes.jsonl" ]] || die "run $RUN_ID already applied, use a new run_id"
  check_cap "$1"
  "${PLATFORM}_apply" "$1"
}

cmd_rollback_common() {
  valid_run_id "$1" || die "invalid run_id"
  acquire_lock
  local dir; dir="$(run_dir "$1")"
  [[ -f "$dir/changes.jsonl" ]] || die "no change log for $1"
  [[ ! -f "$dir/rolled_back.json" ]] || die "run $1 already rolled back"
  "${PLATFORM}_rollback" "$1"
}

main() {
  need jq
  case "$PLATFORM" in
    wordpress) if [[ -n "$WP_SSH" ]]; then need ssh; else need wp; fi ;;
    node)      need git; PLATFORM=node ;;
    *)         die "SITE_PLATFORM must be wordpress or node" ;;
  esac
  [[ "$PLATFORM" == wordpress ]] && PLATFORM=wp
  local sub="${1:-}"; shift || true
  case "$sub" in
    detect)   "${PLATFORM}_detect" ;;
    snapshot) [[ $# -eq 1 ]] || die "usage: snapshot <plan.json>"; load_plan "$1"; "${PLATFORM}_snapshot" "$1" ;;
    dry-run)  [[ $# -eq 1 ]] || die "usage: dry-run <plan.json>";  load_plan "$1"; "${PLATFORM}_dry_run" "$1" ;;
    apply)    [[ $# -eq 1 ]] || die "usage: apply <plan.json>";    cmd_apply_common "$1" ;;
    rollback) [[ $# -eq 1 ]] || die "usage: rollback <run_id>";    cmd_rollback_common "$1" ;;
    purge)    "${PLATFORM}_purge" ;;
    version)  echo "$VERSION" ;;
    *) sed -n '2,36p' "$0" >&2; exit 64 ;;
  esac
}

main "$@"
