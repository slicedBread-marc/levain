#!/usr/bin/env node
// fake-claude.js — a NATIVE stand-in for `claude`, for the Windows legs of the
// public workflow (the coordinator's LVI-090, point 8). The suite's bash stubs
// run as MSYS processes; the real claude on Windows is a native one, so pid
// liveness, `ps` identity and the process-group kill have to be exercised
// against a native process too. It does what tests/orchestrator.sh's bash stub
// does, and writes CRLF, as a Windows program does:
//
//   STUB_MODE   advance (default) | gate | noop | hold | fail
//   STUB_HOLD   seconds `hold` sleeps (default 3)
//   STUB_ARGV_LOG, STUB_ENV_LOG   where argv and the role line are appended
//   STUB_SCRIPT_DIR               the harness scripts it calls to move a plan
//
// Never a real model: it reads no prompt and makes no network call.
"use strict";
const fs = require("fs");
const path = require("path");
const { spawnSync } = require("child_process");

const argv = process.argv.slice(2);
const env = process.env;
const append = (file, line) => { if (file) fs.appendFileSync(file, line + "\r\n"); };
append(env.STUB_ARGV_LOG, argv.join(" "));
append(env.STUB_ENV_LOG, `role=${env.LV_ROLE || ""} artifact=${env.LV_ARTIFACT || ""} unattended=${env.LV_UNATTENDED || ""} pid=${process.pid}`);

const S = env.STUB_SCRIPT_DIR || "";
const m = /^(PLN|BUG|BRF)-[0-9]+/.exec(env.LV_ARTIFACT || "");
const id = m ? m[0] : "";
const run = (script, ...args) => spawnSync("bash", [path.join(S, script), ...args], { stdio: "ignore" });

function planState() {
  const r = spawnSync("bash", [path.join(S, "lv-plan-info.sh"), id], { encoding: "utf8" });
  const line = (r.stdout || "").split(/\r?\n/).find((l) => l.startsWith("PLAN_STATE="));
  return line ? line.replace(/^PLAN_STATE='?/, "").replace(/'$/, "") : "";
}

switch (env.STUB_MODE || "advance") {
  case "advance":
    switch (env.LV_ROLE || "") {
      case "spec": run("lv-registry-update.sh", id, "draft", "ready"); break;
      case "implement": run("lv-registry-update.sh", id, planState(), "verify"); break;
      case "verify": run("lv-registry-update.sh", id, "verify", "testing"); break;
      case "test": run("lv-registry-update.sh", id, "testing", "complete"); break;
    }
    break;
  case "gate": run("lv-gate-open.sh", id, "needs-input", "2 criteria need eyes"); break;
  case "noop": break;
  case "hold": {
    const until = Date.now() + 1000 * Number(env.STUB_HOLD || 3);
    while (Date.now() < until) { Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 200); }
    break;
  }
  case "fail": process.stdout.write("failed\r\n"); process.exit(7);
}
process.stdout.write("done\r\n");
process.exit(0);
