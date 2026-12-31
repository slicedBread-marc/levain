#!/usr/bin/env bash
# lv-security-scan.sh --diff <base> | --tree | --secrets --staged [-- <path>...]
#                     [--no-reuse]
#
# Dependency audit, secret scan and an optional SAST command, run
# deterministically, with a receipt — the security counterpart of
# lv-suite-run.sh (a client's LVI-071). Before it, the only security check was
# a model asked to "run the project's package audit command if applicable",
# and nothing ran one.
#
# MODES
#   --diff <base>       verify: the feature diff. Secrets in lines added since
#                       <base> (git diff <base>...HEAD); the audit and SAST on
#                       the working tree, each audit finding classed
#                       `introduced` or `pre-existing` (below)
#   --tree              release, deploy, the daily scan on main: the whole
#                       tracked tree at HEAD
#   --secrets --staged  lv-commit.sh and the pre-commit hook (LVI-072): secrets
#                       in the staged added lines only, of the paths after --
#                       when given. No audit, no SAST, no receipt reuse.
#                       LV_SECRET_SCAN=skip bypasses it, logged to events.log
#                       with the user
#   --no-reuse          always run (the daily scan passes it)
#
# CONFIG (levain.yml `security:`, documented in config.example.yml)
#   audit_command   empty = detected: *.sln/*.slnx → dotnet list <sln> package
#                   --vulnerable --include-transitive; package.json → npm audit
#                   --omit=dev --audit-level=<failOn>; both when both
#   secret_scan     auto (gitleaks when installed, else the built-in patterns;
#                   a gitleaks that will not run falls back too) | off
#   sast_command    optional; a non-zero exit is a fail
#   failOn          critical | high (default) | moderate
#   allowlist       .levain/security-allow.txt: `<advisory-or-fingerprint>
#                   <expires YYYY-MM-DD> <reason>`. An entry with no expiry, or
#                   one more than 90 days out, is invalid and suppresses
#                   nothing; an expired entry stops suppressing. A secret's
#                   fingerprint is `<file>:<rule>`
#   release_gate    on (default) | off — whether /lv-release and /lv-deploy
#                   refuse on this scan
#
# OUTPUT — never a secret's value. A secret hit is printed as `file:line rule`
# and nothing else; the matched text is not written to the log either.
#   file:line rule            one per secret hit (stdout, before the receipt)
#   SECSCAN_AUDIT=pass | fail (<n> critical, <n> high) | skipped (<why>)
#   SECSCAN_SECRETS=…  SECSCAN_SAST=…   the same shape
#   SECSCAN_FINDINGS=<file>   one finding per line:
#                             audit<TAB>severity<TAB>package<TAB>advisory<TAB>introduced|pre-existing
#                             secret<TAB>critical<TAB>file:line<TAB>rule<TAB>introduced
#   SECSCAN_MISSING=<tools>   tools a part needed and did not find (lv-tray shows it)
#   SECSCAN_LOG=<file>  SECSCAN_TREE=<sha>
#   SECSCAN_RESULT=pass | fail | refused (<tool> missing) | pass (warning: <tool> missing)
#   SECSCAN_REUSED=<receipt>  on a reuse
#
# A receipt is reused for the same mode, tree sha (and base, for --diff) and
# config hash — the security block, the allowlist and the library version —
# when it is under 24 hours old, because advisories are published daily.
#
# The library never installs a tool. A missing one is named in the receipt.
#
# Exit: 0 pass · 1 fail · 2 usage · 3 refused: --tree on a project that is not
# pre-launch, with a part skipped because its tool is missing (pre-launch: a
# warning, exit 0). gitleaks missing is not a skip: the built-in patterns run.

set -uo pipefail

# shellcheck source=lv-orch-lib.sh
source "$(dirname "$0")/lv-orch-lib.sh"

mode=""; base=""; staged=false; secrets_only=false; no_reuse=false
paths=()
while [ $# -gt 0 ]; do
  case "$1" in
    --diff)     mode=diff; base="${2:?--diff requires a base revision}"; shift 2 ;;
    --tree)     mode=tree; shift ;;
    --secrets)  secrets_only=true; shift ;;
    --staged)   staged=true; shift ;;
    --no-reuse) no_reuse=true; shift ;;
    --)         shift; paths=("$@"); break ;;
    -h|--help)  wf_usage; exit 0 ;;
    *)          wf_bad_option "$1" ;;
  esac
done
if $staged; then
  $secrets_only || { echo "lv-security-scan: --staged is only valid with --secrets" >&2; exit 2; }
  mode=staged
fi
[ -n "$mode" ] || { wf_usage >&2; exit 2; }

top=$(git rev-parse --show-toplevel 2>/dev/null) || { echo "lv-security-scan: not in a git repository" >&2; exit 2; }
cd "$top" || exit 2

# ── Staged bypass (LVI-072) ────────────────────────────────────────────────
if [ "$mode" = staged ] && [ "${LV_SECRET_SCAN:-}" = skip ]; then
  who=$(git config user.name 2>/dev/null || id -un)
  wf_event secret-scan-skip "—" "LV_SECRET_SCAN=skip by $who in $(basename "$top")" 2>/dev/null || true
  echo "lv-security-scan: secret scan skipped (LV_SECRET_SCAN=skip), logged for $who" >&2
  exit 0
fi

fail_on=$(wf_cfg security.failOn high)
case "$fail_on" in critical|high|moderate) ;; *) fail_on=high ;; esac
secret_scan=$(wf_cfg security.secret_scan auto)
audit_cfg=$(wf_cfg security.audit_command "")
sast_cmd=$(wf_cfg security.sast_command "")
allow_rel=$(wf_cfg security.allowlist ".levain/security-allow.txt")
allow_file="$(wf_develop_root)/$allow_rel"
[ -f "$allow_file" ] || allow_file="$top/$allow_rel"
today="${LV_SECSCAN_TODAY:-$(wf_today)}"

sec_dir="$(wf_orch_dir)/security"
mkdir -p "$sec_dir"
work=$(mktemp -d "${TMPDIR:-/tmp}/lv-secscan.XXXXXX")
trap 'rm -rf "$work"' EXIT

tree=$(git rev-parse HEAD 2>/dev/null || echo none)
base_sha=""
[ "$mode" = diff ] && base_sha=$(git rev-parse --verify -q "$base^{commit}" 2>/dev/null || echo "$base")

lib_version=$(cat "$(dirname "$0")/../../VERSION" 2>/dev/null || cat "$top/.claude/workflow-version" 2>/dev/null || echo "?")
cfg_hash=$( { printf '%s\n' "$fail_on" "$secret_scan" "$audit_cfg" "$sast_cmd" "$lib_version"; cat "$allow_file" 2>/dev/null; } \
  | (shasum 2>/dev/null || sha1sum) | cut -c1-12)
key="$mode-${tree:0:12}${base_sha:+-${base_sha:0:12}}-$cfg_hash"
stamp=$(date -u +%Y%m%dT%H%M%SZ)
log="$sec_dir/$mode-$stamp.log"
findings="$sec_dir/$mode-$stamp.findings"
receipt="$sec_dir/$key.receipt"

# ── Reuse ──────────────────────────────────────────────────────────────────
if [ "$mode" != staged ] && ! $no_reuse && [ "${LV_SECSCAN_REUSE:-1}" != 0 ] && [ -f "$receipt" ]; then
  age=$(( $(date +%s) - $(wf_file_mtime "$receipt" 2>/dev/null || echo 0) ))
  if [ "$age" -lt 86400 ]; then
    cat "$receipt"
    echo "SECSCAN_REUSED=$receipt"
    rc=$(sed -n 's/^SECSCAN_EXIT=//p' "$receipt"); exit "${rc:-0}"
  fi
fi

: > "$findings"
: > "$log"
missing=""
add_missing() { case " $missing " in *" $1 "*) ;; *) missing="${missing:+$missing }$1" ;; esac; }

# ── Allowlist ──────────────────────────────────────────────────────────────
# Valid entries only: an expiry that parses, not past, and at most 90 days out.
allowed="$work/allowed"; : > "$allowed"
if [ -f "$allow_file" ]; then
  limit=$(date -j -v+90d -f '%Y-%m-%d' "$today" +%Y-%m-%d 2>/dev/null \
            || date -d "$today +90 days" +%Y-%m-%d 2>/dev/null || echo "9999-12-31")
  while read -r id exp _rest; do
    case "$id" in ''|\#*) continue ;; esac
    if ! printf '%s' "$exp" | grep -E '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' >/dev/null; then
      echo "lv-security-scan: allowlist entry '$id' has no expiry — invalid, ignored" >> "$log"; continue
    fi
    if [ "$exp" \> "$limit" ]; then
      echo "lv-security-scan: allowlist entry '$id' expires $exp, more than 90 days out — invalid, ignored" >> "$log"; continue
    fi
    if [ "$exp" \< "$today" ]; then
      echo "lv-security-scan: allowlist entry '$id' expired $exp — no longer suppresses" >> "$log"; continue
    fi
    printf '%s\n' "$id" >> "$allowed"
  done < "$allow_file"
fi
is_allowed() { [ -n "$1" ] && grep -qxF -- "$1" "$allowed"; }

# ── Secrets ────────────────────────────────────────────────────────────────
# Built-in patterns: rule<TAB>ERE. Matched against a stream the user never
# sees; only file, line and rule leave this script.
PATTERNS=$'private-key\t-----BEGIN ([A-Z0-9]+ )*PRIVATE KEY( BLOCK)?-----
aws-access-key\tAKIA[0-9A-Z]{16}
github-token\t(ghp_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{22,})
stripe-live-key\tsk_live_[A-Za-z0-9]{16,}
resend-key\t(^|[^A-Za-z0-9_])re_[A-Za-z0-9_]{20,}
slack-token\txox[bpa]-[A-Za-z0-9-]{10,}'

# added_lines <git diff args...> → file<TAB>line<TAB>text for each added line.
added_lines() {
  git diff --no-color --no-ext-diff -U0 "$@" 2>/dev/null | awk '
    /^\+\+\+ / { f = substr($0, 5); sub(/^b\//, "", f); next }
    /^@@ / { split($0, a, "+"); split(a[2], b, /[, ]/); ln = b[1] + 0; next }
    /^\+/ { if (f != "" && f != "/dev/null") printf "%s\t%d\t%s\n", f, ln, substr($0, 2); ln++ }
  '
}

builtin_secrets() {   # builtin_secrets <stream file> → file:line<TAB>rule
  local stream="$1" rule re
  while IFS=$'\t' read -r rule re; do
    [ -n "$rule" ] || continue
    LC_ALL=C grep -E -- "$re" "$stream" 2>/dev/null | cut -f1,2 | tr '\t' ':' \
      | while IFS= read -r at; do
          # resend-key: a token with no digit is an identifier, not a key.
          if [ "$rule" = resend-key ]; then
            ln="${at##*:}"; f="${at%:*}"
            awk -F'\t' -v f="$f" -v l="$ln" '$1 == f && $2 == l { print $3 }' "$stream" \
              | grep -Eo 're_[A-Za-z0-9_]{20,}' | grep '[0-9]' >/dev/null || continue
          fi
          printf '%s\t%s\n' "$at" "$rule"
        done
  done <<< "$PATTERNS"
}

tree_stream() {   # every line of the tracked tree at HEAD, file<TAB>line<TAB>text
  git grep -I -n --full-name -e '' HEAD -- . ":(exclude)$allow_rel" 2>/dev/null \
    | sed 's/^HEAD://' | awk '{ i = index($0, ":"); f = substr($0, 1, i - 1); r = substr($0, i + 1);
                               j = index(r, ":"); printf "%s\t%s\t%s\n", f, substr(r, 1, j - 1), substr(r, j + 1) }'
}

gitleaks_secrets() {   # → file:line<TAB>rule, or exit 1 when gitleaks will not run
  local out="$work/gitleaks.json" rc
  case "$mode" in
    tree)   gitleaks detect --no-git --source . --redact --no-banner --exit-code 0 \
              --report-format json --report-path "$out" >>"$log" 2>&1; rc=$? ;;
    diff)   gitleaks detect --source . --log-opts "$base..HEAD" --redact --no-banner --exit-code 0 \
              --report-format json --report-path "$out" >>"$log" 2>&1; rc=$? ;;
    staged) gitleaks protect --staged --redact --no-banner --exit-code 0 \
              --report-format json --report-path "$out" >>"$log" 2>&1; rc=$? ;;
  esac
  [ "$rc" = 0 ] && [ -f "$out" ] || return 1
  lv_strip_cr lv_python - "$out" <<'PY' || return 1
import json, sys
for f in json.load(open(sys.argv[1])) or []:
    print("%s:%s\t%s" % (f.get("File", "?"), f.get("StartLine", "?"), f.get("RuleID", "secret")))
PY
}

secrets_result="skipped (secret_scan: off)"
if [ "$secret_scan" != off ]; then
  hits="$work/hits"; : > "$hits"
  engine=builtin
  if [ "$secret_scan" = auto ] && command -v gitleaks >/dev/null 2>&1; then
    if gitleaks_secrets > "$hits" 2>>"$log"; then engine=gitleaks
    else echo "lv-security-scan: gitleaks did not run cleanly — built-in patterns instead" >> "$log"; : > "$hits"; fi
  fi
  if [ "$engine" = builtin ]; then
    stream="$work/stream"
    case "$mode" in
      tree)   tree_stream > "$stream" ;;
      diff)   added_lines "$base...HEAD" > "$stream" ;;
      staged) added_lines --cached -- ${paths[@]+"${paths[@]}"} > "$stream" ;;
    esac
    # The allowlist file names fingerprints, and is never itself a finding.
    awk -F'\t' -v a="$allow_rel" '$1 != a' "$stream" > "$stream.f" && mv "$stream.f" "$stream"
    builtin_secrets "$stream" | sort -u > "$hits"
  fi
  n=0
  while IFS=$'\t' read -r at rule; do
    [ -n "$at" ] || continue
    is_allowed "${at%:*}:$rule" && { echo "allowlisted: ${at%:*}:$rule" >> "$log"; continue; }
    echo "$at $rule"
    printf 'secret\tcritical\t%s\t%s\tintroduced\n' "$at" "$rule" >> "$findings"
    echo "secret: $at $rule" >> "$log"
    n=$((n + 1))
  done < "$hits"
  if [ "$n" -gt 0 ]; then secrets_result="fail ($n critical, 0 high)"; else secrets_result=pass; fi
  [ "$engine" = gitleaks ] || echo "secret scan: built-in patterns" >> "$log"
fi

if [ "$mode" = staged ]; then
  echo "SECSCAN_SECRETS=$secrets_result"
  case "$secrets_result" in fail*) exit 1 ;; esac
  exit 0
fi

# ── Audit ──────────────────────────────────────────────────────────────────
# parse_audit <output> → severity<TAB>package<TAB>advisory per vulnerable entry,
# for npm audit's text report and dotnet list package --vulnerable.
parse_audit() {
  awk '
    function adv(s,   m) { if (match(s, /GHSA-[a-z0-9]{4}-[a-z0-9]{4}-[a-z0-9]{4}/)) return substr(s, RSTART, RLENGTH)
                           if (match(s, /CVE-[0-9]+-[0-9]+/)) return substr(s, RSTART, RLENGTH); return "" }
    # dotnet:   > Package.Name   1.0.0   1.0.0   High   https://github.com/advisories/GHSA-…
    /^[ \t]*>[ \t]+[^ \t]+[ \t]/ && tolower($0) ~ /(critical|high|moderate|low)/ {
      sev = ""; for (i = 2; i <= NF; i++) { t = tolower($i); if (t ~ /^(critical|high|moderate|low)$/) { sev = t; break } }
      if (sev != "") { printf "%s\t%s\t%s\n", sev, $2, adv($0) }
      next
    }
    # npm text report: a package line, then "Severity: high", then a title with the advisory URL
    /^[@a-z0-9][^ \t]*  / { pkg = $1; next }
    /^Severity: / { sev = tolower($2); pending = 1; next }
    pending && /https?:\/\// { printf "%s\t%s\t%s\n", sev, pkg, adv($0); next }
    pending && /^$/ { pending = 0 }
  ' "$1" | sort -u
}

audit_cmds=()
if [ -n "$audit_cfg" ]; then
  audit_cmds=("$audit_cfg")
else
  sln=$(ls *.slnx *.sln 2>/dev/null | head -1)
  [ -n "$sln" ] && audit_cmds+=("dotnet list $sln package --vulnerable --include-transitive")
  [ -f package.json ] && audit_cmds+=("npm audit --omit=dev --audit-level=$fail_on")
fi

base_findings=""
if [ "$mode" = diff ]; then
  # Pre-existing = found by the newest earlier scan of the base tree, or the
  # diff touches no dependency manifest (a newly published advisory).
  bf=$(ls -t "$sec_dir"/*-"${base_sha:0:12}"-*.receipt "$sec_dir"/tree-"${base_sha:0:12}"-*.receipt 2>/dev/null | head -1)
  [ -n "$bf" ] && base_findings=$(sed -n 's/^SECSCAN_FINDINGS=//p' "$bf")
  dep_touched=$(git diff --name-only "$base...HEAD" 2>/dev/null \
    | grep -cE '(^|/)(package(-lock)?\.json|yarn\.lock|pnpm-lock\.yaml|[^/]*\.(cs|fs|vb)proj|Directory\.Packages\.props|packages\.config|packages\.lock\.json)$' || true)
fi

audit_result=""
if [ ${#audit_cmds[@]} -eq 0 ]; then
  audit_result="skipped (nothing to audit: no *.sln/*.slnx or package.json, and no security.audit_command)"
else
  crit=0; high=0; mod=0; failed_unparsed=""; skipped_why=""; ran=0
  for cmd in "${audit_cmds[@]}"; do
    tool="${cmd%% *}"
    if ! command -v "$tool" >/dev/null 2>&1; then
      skipped_why="${skipped_why:+$skipped_why; }$tool not installed"; add_missing "$tool"; continue
    fi
    ran=$((ran + 1))
    out="$work/audit.out"
    echo "\$ $cmd" >> "$log"
    # A command that fails without printing a word has audited nothing: run it
    # again before calling the gate red. Seven releases of one client were
    # rolled back on such an exit, and each by-hand run passed (its LVI-015).
    for try in 1 2 3; do
      bash -c "$cmd" > "$out" 2>&1; rc=$?
      cat "$out" >> "$log"
      echo "(exit $rc; $tool is $(command -v "$tool"); DOTNET_ROOT=${DOTNET_ROOT:-unset})" >> "$log"
      if [ "$rc" -eq 0 ] || [ -s "$out" ] || [ "$try" = 3 ]; then break; fi
      sleep "${LV_SECSCAN_RETRY_SECS:-5}"
    done
    if grep -q 'ENOLOCK' "$out"; then ran=$((ran - 1)); skipped_why="${skipped_why:+$skipped_why; }no package-lock.json for npm audit"; continue; fi
    parsed="$work/audit.parsed"; parse_audit "$out" > "$parsed"
    while IFS=$'\t' read -r sev pkg advisory; do
      [ -n "$sev" ] || continue
      is_allowed "$advisory" && { echo "allowlisted: $pkg $advisory" >> "$log"; continue; }
      origin=pre-existing
      if [ "$mode" = diff ]; then
        if [ -n "$base_findings" ] && [ -f "$base_findings" ] && grep -qF -- "$advisory" "$base_findings"; then origin=pre-existing
        elif [ "${dep_touched:-0}" -gt 0 ]; then origin=introduced; fi
      fi
      printf 'audit\t%s\t%s\t%s\t%s\n' "$sev" "$pkg" "${advisory:-unknown}" "$origin" >> "$findings"
      case "$sev" in critical) crit=$((crit + 1)) ;; high) high=$((high + 1)) ;; moderate) mod=$((mod + 1)) ;; esac
    done < "$parsed"
    if [ "$rc" -ne 0 ] && [ ! -s "$parsed" ]; then failed_unparsed="${failed_unparsed:+$failed_unparsed; }'$tool' exit $rc"; fi
  done
  counted=$crit
  [ "$fail_on" = critical ] || counted=$((counted + high))
  [ "$fail_on" = moderate ] && counted=$((counted + mod))
  counts="$crit critical, $high high$([ "$fail_on" = moderate ] && echo ", $mod moderate")"
  if [ "$counted" -gt 0 ]; then audit_result="fail ($counts)"
  elif [ -n "$failed_unparsed" ]; then audit_result="fail ($failed_unparsed, no findings parsed — read the log)"
  elif [ "$ran" -eq 0 ]; then
    audit_result="skipped ($skipped_why)"
  else audit_result="pass${skipped_why:+ (partly skipped: $skipped_why)}"
  fi
fi

# ── SAST ───────────────────────────────────────────────────────────────────
if [ -z "$sast_cmd" ]; then
  sast_result="skipped (no security.sast_command)"
else
  tool="${sast_cmd%% *}"
  if ! command -v "$tool" >/dev/null 2>&1; then
    sast_result="skipped ($tool not installed)"; add_missing "$tool"
  else
    echo "\$ $sast_cmd" >> "$log"
    bash -c "$sast_cmd" >> "$log" 2>&1; rc=$?
    if [ "$rc" -eq 0 ]; then sast_result=pass; else sast_result="fail (exit $rc — read the log)"; fi
  fi
fi

# ── Verdict ────────────────────────────────────────────────────────────────
exit_code=0; result=pass
case "$audit_result$secrets_result$sast_result" in *fail*) exit_code=1; result=fail ;; esac
if [ "$exit_code" = 0 ] && [ -n "$missing" ]; then
  if [ "$mode" = tree ] && ! wf_prelaunch; then
    exit_code=3; result="refused ($missing missing — a live project does not release unscanned)"
  else
    result="pass (warning: $missing missing)"
  fi
fi

{
  echo "SECSCAN_AUDIT=$audit_result"
  echo "SECSCAN_SECRETS=$secrets_result"
  echo "SECSCAN_SAST=$sast_result"
  echo "SECSCAN_FINDINGS=$findings"
  echo "SECSCAN_MISSING=$missing"
  echo "SECSCAN_LOG=$log"
  echo "SECSCAN_TREE=$tree"
  echo "SECSCAN_RESULT=$result"
} > "$work/receipt"
cat "$work/receipt"
{ cat "$work/receipt"; echo "SECSCAN_EXIT=$exit_code"; echo "SECSCAN_MODE=$mode"; echo "SECSCAN_AT=$(wf_now)"; } > "$receipt"
cp "$receipt" "$sec_dir/last-$mode.receipt"
# An audit that could not be read says nothing about the tree, so the next scan
# must run instead of reusing it (a client's LVI-016).
case "$audit_result" in *"no findings parsed"*) rm -f "$receipt" ;; esac
exit "$exit_code"
