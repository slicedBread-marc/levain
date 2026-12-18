#!/usr/bin/env bash
# lv-error-signatures.sh [--namespace <Ns>] < log-lines
#
# Production log lines in, error signatures out (a client's LVI-083). Nothing
# of the log's own text leaves this script except a type, a stack frame, a
# status and route template, or 80 normalised characters — never a message, a
# token, an email, an id.
#
#   .NET unhandled exceptions and `fail:` entries
#       → the exception type + the first stack frame in the project's
#         namespace (--namespace, default levain.yml namespace_convention;
#         the first frame when none is known). Node `TypeError: …` stacks the
#         same way, the first frame outside node_modules and node:internal
#   HTTP 5xx lines  → the status + the route template (numbers, GUIDs and
#                     long hex segments become {id}; the query string is dropped)
#   other `Error:` / `Exception` lines
#                   → the first 80 characters, with numbers, GUIDs, hex,
#                     emails, timestamps and token-like strings normalised
#
# Output, one line per distinct signature, most frequent first:
#   <sha1>\t<kind>\t<type>\t<frame>\t<count>
# kind: exception | http | generic. sha1 is of "kind|type|frame".
# Exit 0 always (2 on bad usage).

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lv-orch-lib.sh
source "$SELF_DIR/lv-orch-lib.sh"

ns=""
while [ $# -gt 0 ]; do
  case "$1" in
    --namespace) ns="${2:?--namespace requires a value}"; shift 2 ;;
    -h|--help) wf_usage; exit 0 ;;
    *) wf_bad_option "$1" ;;
  esac
done
[ -n "$ns" ] || ns=$(wf_cfg namespace_convention "" 2>/dev/null || true)
ns=$(printf '%s' "$ns" | sed -E 's/[^A-Za-z0-9_.].*$//; s/\.$//')

LV_NS="$ns" lv_strip_cr lv_python -c '
import hashlib, os, re, sys

ns = os.environ.get("LV_NS", "")
EXC = re.compile(r"(?:^|[\s:])((?:[A-Za-z_][A-Za-z0-9_]*\.)*[A-Za-z_][A-Za-z0-9_]*(?:Exception|Error))(?::|\s*$)")
DOTNET_AT = re.compile(r"^\s+at ([A-Za-z_][\w.`<>\[\],]*)\(")
NODE_AT = re.compile(r"^\s+at (?:(\S+) \()?([^()\s]+?)(?::\d+:\d+)?\)?\s*$")
FAIL = re.compile(r"(?:^|\s)fail:\s*([\w.]+)")
METHOD = re.compile(r"\b(GET|POST|PUT|PATCH|DELETE|HEAD|OPTIONS)\s+(/[^\s\"?]*)")
STATUS = re.compile(r"(?:status(?:code)?[=: ]+|\s|\")(5\d\d)(?:\s|\"|$|,)", re.I)
GUID = re.compile(r"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}")

def norm(t):
    t = re.sub(r"\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}:\d{2}(?:[.,]\d+)?(?:Z|[+-]\d{2}:?\d{2})?", "<ts>", t)
    t = GUID.sub("<guid>", t)
    t = re.sub(r"[\w.+-]+@[\w-]+(?:\.[\w-]+)+", "<email>", t)
    t = re.sub(r"(?i)\b(bearer|token|key|secret|password|pwd|apikey|api_key|authorization|cookie)\b([=:\s]+)\S+", r"\1\2<redacted>", t)
    t = re.sub(r"\b(?=[A-Za-z0-9_\-+/=]*\d)(?=[A-Za-z0-9_\-+/=]*[A-Za-z])[A-Za-z0-9_\-+/=]{16,}", "<tok>", t)
    t = re.sub(r"\b0x[0-9a-fA-F]+\b|\b[0-9a-fA-F]{8,}\b", "<hex>", t)
    t = re.sub(r"\d+", "<n>", t)
    return t.strip()[:80]

def route(p):
    segs = []
    for s in p.split("/"):
        if re.fullmatch(r"\d+", s) or GUID.fullmatch(s) or re.fullmatch(r"[0-9a-fA-F]{12,}", s) or re.fullmatch(r"[A-Za-z0-9_\-]{20,}", s):
            s = "{id}"
        segs.append(s)
    return "/".join(segs) or "/"

counts = {}
def add(kind, typ, frame):
    key = (kind, typ, frame)
    counts[key] = counts.get(key, 0) + 1

lines = sys.stdin.read().splitlines()
i = 0; n = len(lines)
while i < n:
    line = lines[i]
    m = FAIL.search(line)
    exc = EXC.search(line)
    if m and not exc:
        # a fail: entry: its exception, if any, follows within a few lines
        j = i + 1
        while j < n and j <= i + 4 and not EXC.search(lines[j]) and not FAIL.search(lines[j]):
            j += 1
        if j < n and j <= i + 4 and EXC.search(lines[j]):
            i = j; continue
        add("exception", "fail:" + m.group(1), "-"); i += 1; continue
    if exc and not METHOD.search(line):
        typ = exc.group(1)
        frames = []; j = i + 1
        while j < n and (DOTNET_AT.match(lines[j]) or lines[j].lstrip().startswith("at ") or lines[j].strip().startswith("---")):
            d = DOTNET_AT.match(lines[j]); nd = NODE_AT.match(lines[j])
            if d: frames.append(("dotnet", d.group(1)))
            elif nd:
                fn, path = nd.group(1), nd.group(2)
                frames.append(("node", (fn + " " if fn else "") + re.sub(r"^.*?/(src|app|lib)/", r"\1/", path)))
            j += 1
        if not frames and typ in ("Error", "Exception"):
            add("generic", "error", norm(line)); i = j; continue
        frame = "-"
        if frames:
            pick = None
            for kind_, f in frames:
                if kind_ == "dotnet" and ns and f.startswith(ns + "."): pick = f; break
                if kind_ == "node" and "node_modules" not in f and "node:" not in f: pick = f; break
            if pick is None and not ns: pick = frames[0][1]
            frame = pick or frames[0][1]
        add("exception", typ, frame)
        i = j; continue
    mm = METHOD.search(line); st = STATUS.search(line)
    if mm and st:
        add("http", st.group(1), mm.group(1) + " " + route(mm.group(2)))
        i += 1; continue
    if re.search(r"Error:|Exception", line):
        add("generic", "error", norm(line))
    i += 1

for (kind, typ, frame), c in sorted(counts.items(), key=lambda kv: -kv[1]):
    sig = hashlib.sha1(("%s|%s|%s" % (kind, typ, frame)).encode()).hexdigest()
    print("%s\t%s\t%s\t%s\t%d" % (sig, kind, typ, frame, c))
'
exit 0
