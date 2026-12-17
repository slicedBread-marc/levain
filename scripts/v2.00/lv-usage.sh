#!/usr/bin/env bash
# lv-usage.sh <session-uuid> <worker-cwd> [--id ID] [--role ROLE] [--model MODEL] [--print]
#
# What one unattended worker cost (a client's LVI-081). lv-spawn.sh starts
# every worker with `claude -p --session-id <uuid>` and calls this after it
# exits. It sums the message usage in the CLI's own transcript
#
#   ~/.claude/projects/<encoded-cwd>/<uuid>.jsonl
#   ~/.claude/projects/<encoded-cwd>/<uuid>/**/*.jsonl   (subagents)
#
# per model — input, output, cache-write and cache-read tokens — prices it and
# writes one event per model:
#
#   usage <ID> <role> <model> in=N out=N cw=N cr=N usd=X.XX
#
# A transcript that is missing or unreadable writes
#
#   usage <ID> <role> <model> unknown
#
# and exits 0: costing a worker never fails it. Interactive sessions are not
# counted — only workers lv-spawn.sh started.
#
# The CLI writes one transcript line per streamed content block, each carrying
# the message's whole usage, so lines are counted once per message id — and
# once ever: ids already counted are kept in .claude/orchestrator/usage/
# <uuid>.seen, so a session resumed after parking on a suite (LVI-073) is
# charged only for what it added.
# Cache writes to the 1-hour cache are priced at twice the input price (the
# published multiplier); the 5-minute ones at the table's cache-write price.
#
# PRICES — USD per million tokens: input, output, cache write (5m), cache read.
# The defaults below are Anthropic's published pricing page as read on
# 2026-12-17. `orchestrator.prices.<model>: "<in> <out> <cw> <cr>"` in
# levain.yml overrides a row; <model> is the transcript's model id
# (claude-opus-5-5) or its family alias (opus). Every dollar figure is an
# estimate and is labelled `est.` wherever it is shown.
#
#   --print   also print the per-model lines on stdout
#
# LV_CLAUDE_PROJECTS overrides the transcript root (tests).
# Exit 0 always, except 2 on bad usage.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lv-orch-lib.sh
source "$SELF_DIR/lv-orch-lib.sh"

uuid="${1:-}"; cwd="${2:-}"
case "$uuid" in -h|--help) wf_usage; exit 0 ;; esac
[ -n "$uuid" ] && [ -n "$cwd" ] || { echo "Usage: $0 <session-uuid> <worker-cwd> [--id ID] [--role ROLE] [--model MODEL] [--print]" >&2; exit 2; }
shift 2
id="—"; role="—"; model="—"; print=false
while [ $# -gt 0 ]; do
  case "$1" in
    --id)    id="${2:?}"; shift 2 ;;
    --role)  role="${2:?}"; shift 2 ;;
    --model) model="${2:?}"; shift 2 ;;
    --print) print=true; shift ;;
    *) wf_bad_option "$1" ;;
  esac
done

projects="${LV_CLAUDE_PROJECTS:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects}"
# The CLI's directory name for a cwd: every character outside [A-Za-z0-9-] is a dash.
enc=$(printf '%s' "$cwd" | sed 's/[^A-Za-z0-9-]/-/g')
dir="$projects/$enc"
main="$dir/$uuid.jsonl"

# Price overrides, one "<key> <in> <out> <cw> <cr>" line each.
overrides=""
for k in opus sonnet haiku fable mythos; do
  v=$(wf_cfg "orchestrator.prices.$k" "")
  [ -n "$v" ] && overrides+="$k $v"$'\n'
done
# Full model ids from the transcript, if levain.yml names any.
if [ -f "$main" ]; then
  for m in $(grep -rhoE '"model":"claude-[a-z0-9-]+"' "$main" "$dir/$uuid" 2>/dev/null | sort -u | cut -d'"' -f4); do
    v=$(wf_cfg "orchestrator.prices.$m" "")
    [ -n "$v" ] && overrides+="$m $v"$'\n'
  done
fi

unknown() {
  wf_event usage "$id" "$role $model unknown"
  $print && echo "usage $id $role $model unknown"
  exit 0
}
[ -r "$main" ] || unknown
command -v python3 >/dev/null 2>&1 || unknown

seenf="$(wf_orch_dir)/usage/$uuid.seen"; mkdir -p "$(dirname "$seenf")"
lines=$(LV_OVERRIDES="$overrides" python3 - "$main" "$dir/$uuid" "$seenf" <<'PY' 2>/dev/null
import json, os, sys, glob

# USD per MTok: input, output, cache write (5m), cache read.
# Anthropic's published pricing page, read 2026-12-17.
TABLE = [
    ("fable-5-2",  (8.0, 40.0, 10.0, 0.20)),
    ("mythos-5-2", (8.0, 40.0, 10.0, 0.20)),
    ("fable-5-1",  (10.0, 50.0, 12.50, 0.25)),
    ("mythos-5-1", (10.0, 50.0, 12.50, 0.25)),
    ("fable-5",    (10.0, 50.0, 12.50, 1.00)),
    ("mythos-5",   (10.0, 50.0, 12.50, 1.00)),
    ("opus-5-5",   (4.0, 20.0, 5.0, 0.20)),
    ("opus-5",     (5.0, 25.0, 6.25, 0.50)),
    ("opus-4-8",   (5.0, 25.0, 6.25, 0.50)),
    ("opus-4-7",   (5.0, 25.0, 6.25, 0.50)),
    ("opus-4-6",   (5.0, 25.0, 6.25, 0.50)),
    ("opus-4-5",   (5.0, 25.0, 6.25, 0.50)),
    ("opus-4",     (15.0, 75.0, 18.75, 1.50)),
    ("sonnet-5-5", (2.0, 10.0, 2.50, 0.10)),
    ("sonnet-5",   (2.0, 10.0, 2.50, 0.20)),
    ("sonnet-4",   (3.0, 15.0, 3.75, 0.30)),
    ("haiku-5-5",  (0.10, 0.50, 0.125, 0.01)),
    ("haiku-4-5",  (1.0, 5.0, 1.25, 0.10)),
    # Family aliases: the newest of each, as `--model opus` resolves today.
    ("fable",      (8.0, 40.0, 10.0, 0.20)),
    ("mythos",     (8.0, 40.0, 10.0, 0.20)),
    ("opus",       (4.0, 20.0, 5.0, 0.20)),
    ("sonnet",     (2.0, 10.0, 2.50, 0.10)),
    ("haiku",      (0.10, 0.50, 0.125, 0.01)),
]
over = {}
for l in os.environ.get("LV_OVERRIDES", "").splitlines():
    p = l.split()
    if len(p) == 5:
        try: over[p[0]] = tuple(float(x) for x in p[1:])
        except ValueError: pass

def price(m):
    if m in over: return over[m]
    for fam in ("fable", "mythos", "opus", "sonnet", "haiku"):
        if fam in m and fam in over: return over[fam]
    for key, p in TABLE:
        if key in m: return p
    return None

files = [sys.argv[1]] + sorted(glob.glob(os.path.join(sys.argv[2], "**", "*.jsonl"), recursive=True))
seenf = sys.argv[3]
try: before = set(l.strip() for l in open(seenf))
except OSError: before = set()
seen = set(before); tot = {}; new = []
for f in files:
    try: fh = open(f)
    except OSError: continue
    with fh:
        for line in fh:
            try: d = json.loads(line)
            except ValueError: continue
            msg = d.get("message") if isinstance(d, dict) else None
            if not isinstance(msg, dict): continue
            u = msg.get("usage")
            if not isinstance(u, dict): continue
            key = msg.get("id") or d.get("requestId") or d.get("uuid")
            if key in seen: continue
            seen.add(key); new.append(str(key))
            m = msg.get("model") or "?"
            if m == "<synthetic>": continue
            t = tot.setdefault(m, [0, 0, 0, 0, 0])   # in out cw5m cw1h cr
            t[0] += u.get("input_tokens", 0) or 0
            t[1] += u.get("output_tokens", 0) or 0
            cw = u.get("cache_creation_input_tokens", 0) or 0
            cc = u.get("cache_creation") or {}
            h1 = cc.get("ephemeral_1h_input_tokens", 0) or 0
            t[3] += min(h1, cw)
            t[2] += cw - min(h1, cw)
            t[4] += u.get("cache_read_input_tokens", 0) or 0
if new:
    with open(seenf, "a") as fh: fh.write("\n".join(new) + "\n")
for m, t in sorted(tot.items()):
    p = price(m)
    if p is None:
        usd = "?"
    else:
        usd = "%.2f" % ((t[0] * p[0] + t[1] * p[1] + t[2] * p[2] + t[3] * p[0] * 2 + t[4] * p[3]) / 1e6)
    print("%s in=%d out=%d cw=%d cr=%d usd=%s" % (m, t[0], t[1], t[2] + t[3], t[4], usd))
PY
)
[ -n "$lines" ] || unknown
while IFS= read -r l; do
  [ -n "$l" ] || continue
  wf_event usage "$id" "$role $l"
  $print && echo "usage $id $role $l"
done <<< "$lines"
exit 0
