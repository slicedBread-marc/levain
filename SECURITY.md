# Security policy

Levain's scripts and skills run unattended, with wide permissions, in every project that installs
them. A fault that lets a project's files, an issue's text or a worker's output make Levain do
something its documentation does not describe is a security fault, and it is reported privately.

## Reporting a vulnerability

Use GitHub's private vulnerability reporting: on this repository, open the **Security** tab and
press **Report a vulnerability**. Only the maintainer sees the report. Do not open a public issue
or pull request for it, and do not describe it anywhere public until a fixed version is out.

Say which version you ran (the `VERSION` file in your copy, or `.claude/workflow-version` in a
project), which script or skill is involved, what an attacker controls, and what they gain. A
reproduction helps more than anything else.

## Supported versions

Only the latest version gets fixes. Upgrade first ([`install/upgrade.md`](install/upgrade.md)),
and report it if the fault is still there.

## What to leave out of a report

A private report is still read by a person and kept. Leave out, as you would from a public issue:

- your projects' and your clients' names, and your paths, including your home directory and your
  login name
- secrets, tokens, keys and URLs that carry them
- logs, registry rows or `WORKFLOW-ISSUES.md` entries pasted whole. Rewrite them, because they
  hold all of the above

`./check-denylist.sh --outbound --text <file>`, run in your copy of the library, checks a draft.
