# Changelog

What changed in Levain for the people who use it, newest first. Each version's entry is written
in the commit that makes it. Versions before the first one listed here are described only by their
commits.

## Unreleased

## 16.49.1 — 2026-12-14

- `sweep-issues.sh --note` commits a hold you write by hand as "held by the operator". Only a blind
  sweep's own notes (`--by sweep`) say "left by a blind sweep", so history no longer credits a
  sweep with issues it never looked at (the coordinator's LVI-091).

## 16.49.0 — 2026-12-14

- Levain keeps a changelog. Every commit that bumps `VERSION` now carries an entry here, and the
  `pre-commit` hook refuses one without it (`LV_CHANGELOG=skip` for docs or tests only), so you can
  see what an upgrade brings without reading commits (the coordinator's LVI-089).
