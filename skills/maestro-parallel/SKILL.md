---
name: maestro-parallel
description: Run the current project's Maestro flows in parallel on several slim iOS simulators, with a live grid of their screens in the browser (headless, no Simulator windows). Use when the user asks to run Maestro flows in parallel, on several simulators, faster, or to watch them run side by side.
---

# Run Maestro flows in parallel

`scripts/parallel.sh` (next to this file) does the whole run: build, find the project's simulators (creating missing
ones only with `--create-sims`), split the flows, run one `maestro test` per simulator, serve the live grid, print a
summary. The simulators are kept at the end, never deleted.

## 1. Work out the arguments

Run it from the project root. Read the project's `CLAUDE.md` first: it may name the scheme, the flows folder, a
reference simulator, launch arguments or environment the flows need.

- **Flows**: default is every top-level `*.yaml` in `.maestro/` (else `maestro/`), `config.yaml` excluded. Pass
  files or folders to run a subset, or when the project keeps flows elsewhere.
- **Build**: the script finds the `.xcworkspace` (else `.xcodeproj`) and the scheme named like it. If it stops with
  "Several schemes", pass `--scheme`; ask the user only if the project gives no hint. `--app <path.app>` skips the
  build when the user already has a simulator build.
- **Simulators**: every iOS project has up to 4 persistent simulators named `Maestro-<project>-<1..4>`, where
  `<project>` is the `<name>.xcodeproj` name. Inside a git worktree they are `Maestro-<worktree>-<project>-<1..4>`,
  `<worktree>` being the worktree's folder name, so each worktree has its own set. `--sims <n>` (or `-n`), from 1 to 4, default 2. Use the number the user
  asks for; outside 1–4 the script refuses, so tell them the range rather than clamping. Fewer flows than simulators
  uses one per flow. If some are missing the script exits with code 2 and lists them: ask the user, then rerun with
  `--create-sims`, which creates only the missing ones on the newest downloaded iOS runtime with the newest iPhone Pro
  (or `--like <name>` to copy another simulator's device type and runtime) and slims them once.
- **Env**: `-e KEY=VALUE` (repeatable) is passed to `maestro test`.

## 2. Check before starting

- First thing, the script shuts down every booted `Maestro-*` simulator (any project or worktree) except those a running
  `maestro test --device <udid>` uses, and prints what it shut down and what it left. Always on; non-`Maestro-` sims are untouched.
- The Simulator app needs no action from you or the user: don't ask them to quit it, and don't quit it yourself. The
  script quits it when no simulator is booted (the run stays headless). When other simulators are booted it hides
  the Simulator windows (quitting would shut them down) and the grid is the only UI; say so in one line.
  Pass `--quit-simulator` only when the user says those booted simulators can be shut down.
- `simslim` is optional but halves memory per simulator (`brew install mobai-app/tap/simslim`). Always run it as `simslim on <udid> --except photos --preserve-boot-state` (Mango rule): a fully slimmed sim breaks `addMedia` (PHPhotosErrorDomain 3301/133).
- Simulators are named `Maestro-<project>-<i>` (or with the worktree name). A guard that only allows `Claude-*` simulators (for example
  `~/.claude/scripts/sim-guard.py`) refuses these names until it allows `Maestro-<project>-<i>`. The script
  boots the ones that are shut down, and shuts those it booted down again at the end.

## 3. Run it

Run with the Bash tool in the background (`run_in_background: true`): a full run takes minutes. Pass `--no-open`
only if the user doesn't want their browser opened. Pass `--silent` when the user wants no grid, browser or localhost
port (or this is a background agent run that only needs the result): the log then prints `Logs: <run>` instead of a
grid URL, so there is no grid to report; read the summary and `<run>/<i>/maestro.log` instead. Once the log prints `Grid: http://localhost:<port>`, tell the
user the grid is open in their browser (the script opens it). The grid's **Console** button opens a log panel: Maestro's output or the app's
simulator log (`<run>/<i>/maestro.log`, `<run>/<i>/sim.log`), per simulator; clicking a tile's name selects it. Don't poll; wait for the completion notice.

```bash
"<this skill's folder>/scripts/parallel.sh" --sims 2 [--create-sims] [--scheme <s>] [--like <sim>] [flows…] > "<scratch>/maestro-parallel.log" 2>&1
```

## 4. Report

Read the end of the log: the summary is `N passed, M failed, T flows on C simulators in Xm Ys`, then one
`FAIL <flow> — <reason>` line per failure. Logs and each flow's Maestro output are under the `logs:` folder the
log names (`<run>/<i>/out/<timestamp>/<flow>/`). The script exits non-zero when any flow failed.

A flow that fails only in parallel (passes when run alone) is load or timing, not the app: say so when a rerun on
one simulator shows it. Maestro can rewrite tracked files on a failed screenshot assertion (for example
`*_diff.png` next to a reference image): check `git status` and tell the user; don't revert their files unasked.
- `-e KEY=VALUE` reaches the flows and the app launch (exported as `SIMCTL_CHILD_KEY`). `--fast` sources the project's `.maestro/lib/launch_env.sh` and runs `mango_export_launch_env --fast`, so Mango flows that start with `search/_fast_start.yaml` run here too, no `run.sh --fast` needed.
