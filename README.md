# maestro-parallel

A Claude Code plugin that runs a project's [Maestro](https://maestro.mobile.dev) flows in parallel on
several slim iOS simulators, with a live grid of their screens in the browser (headless, no Simulator
windows).

## What it does

0. **Starts clean**: shuts down every booted `Maestro-*` simulator (any project or worktree) except ones a running
   `maestro test --device` uses. Always on; other simulators are untouched.
1. **Builds** the app (finds the `.xcworkspace`, else `.xcodeproj`, and the scheme named like it), or
   reuses a `.app` you pass with `--app`.
2. **Finds the simulators** named `Maestro-<project>-<1..4>` (`Maestro-<worktree>-<project>-<1..4>` in a
   git worktree). Missing ones are created only with `--create-sims`, after asking you.
3. **Splits the flows** across the simulators and runs one `maestro test` per simulator.
4. **Serves a live grid** at `http://localhost:<port>` with a Console panel for Maestro's and the app's logs.
5. **Prints a summary**: `N passed, M failed, T flows on C simulators in Xm Ys`, one `FAIL <flow> — <reason>`
   line per failure. The simulators are kept, never deleted.

## Skill

```
/maestro-parallel:maestro-parallel [flows…]
```

Or just ask: "run the Maestro flows in parallel on 3 simulators".

| Option | Meaning | Default |
|---|---|---|
| `-n`, `--sims <n>` | Number of simulators, 1–4 | 2 |
| `--create-sims` | Create missing simulators | off |
| `--like <name>` | Copy another simulator's device type and runtime | newest iPhone Pro |
| `--scheme`, `--workspace`, `--project`, `--configuration` | Build selection | auto, `Debug` |
| `--app <path.app>` | Skip the build | |
| `-e KEY=VALUE` | Env for the flows and the app launch (repeatable) | |
| `--fast` | Source `.maestro/lib/launch_env.sh` and run `mango_export_launch_env --fast` | off |
| `--port <n>` | Grid port | 8765 |
| `--no-open` | Don't open the grid in the browser | |
| `--silent` | No grid server, no browser, no Enter prompt: prints `Logs: <run>`, then the summary; exit code as usual (implies `--no-open`, ignores `--port`) | off |
| `--quit-simulator` | Quit the Simulator app even if other simulators are booted | off |

Flows default to every top-level `*.yaml` in `.maestro/` (else `maestro/`), `config.yaml` excluded.

## Install

From GitHub:

```
/plugin marketplace add vilapuigvila/maestro-parallel
/plugin install maestro-parallel@maestro-parallel
```

Or, to try it locally: `/plugin marketplace add /path/to/maestro-parallel`.

## Requirements

- macOS with Xcode and the iOS Simulator.
- [Maestro](https://maestro.mobile.dev) on `PATH`.
- Optional: [`simslim`](https://github.com/mobai-app/simslim) (`brew install mobai-app/tap/simslim`) halves
  memory per simulator.
- A browser to view the grid.

## License

MIT — see [LICENSE](LICENSE).
