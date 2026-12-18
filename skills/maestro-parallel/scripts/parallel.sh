#!/usr/bin/env bash
# Run the current project's Maestro flows in parallel on N persistent iOS simulators, with a live grid in the browser.
# Simulators are named Maestro-<project>-<1..4> (<project> = the .xcodeproj name), or Maestro-<worktree>-<project>-<1..4>
# inside a git worktree. Missing ones are created only with
# --create-sims (ask the user first); they are never deleted at the end.
# Usage: parallel.sh [-n|--sims 1–4, default 2] [--app <path.app> | --workspace <w> | --project <p>] [--scheme <s>] [--configuration Debug]
#                    [--like <simulator name>] [--create-sims] [-e KEY=VALUE]... [--fast] [--port 8765] [--no-open] [--silent] [--quit-simulator]
#                    [flow.yaml|dir ...]
# --silent: no grid server, no browser, no Enter prompt; prints 'Logs: <run>' and the summary (implies --no-open, ignores --port).
# -e KEY=VALUE reaches both the flows (maestro -e) and the app launch (exported as SIMCTL_CHILD_KEY).
# --fast sources <flows folder>/lib/launch_env.sh and runs mango_export_launch_env --fast (Mango's fast-start env).
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
cd "$root"

count=2
create_sims=0
app=""
workspace=""
project=""
scheme=""
configuration="Debug"
like=""
port=""
open_grid=1
silent=0
quit_simulator=0
envs=()
fast=0
targets=()
while [ $# -gt 0 ]; do
  case "$1" in
    -n|--sims) count="${2:-}"; shift $(( $# > 1 ? 2 : 1 )) ;;
    --sims=*) count="${1#*=}"; shift ;;
    --app) app="$2"; shift 2 ;;
    --workspace) workspace="$2"; shift 2 ;;
    --project) project="$2"; shift 2 ;;
    --scheme) scheme="$2"; shift 2 ;;
    --configuration) configuration="$2"; shift 2 ;;
    --like) like="$2"; shift 2 ;;
    -e)
      case "$2" in [A-Za-z_]*=*) ;; *) echo "-e needs KEY=VALUE (got '$2')" >&2; exit 1 ;; esac
      envs+=(-e "$2"); export "SIMCTL_CHILD_${2%%=*}=${2#*=}"; shift 2 ;;
    --fast) fast=1; shift ;;
    --port) port="$2"; shift 2 ;;
    --create-sims) create_sims=1; shift ;;
    --no-open) open_grid=0; shift ;;
    --silent) silent=1; open_grid=0; shift ;;
    --quit-simulator) quit_simulator=1; shift ;;
    -h|--help) sed -n '2,11p' "$0"; exit 0 ;;
    *) targets+=("$1"); shift ;;
  esac
done
case "$count" in ''|*[!0-9]*) echo "--sims must be a whole number from 1 to 4 (got '$count')" >&2; exit 1 ;; esac
[ "$count" -ge 1 ] && [ "$count" -le 4 ] || { echo "--sims must be from 1 to 4 (got $count)" >&2; exit 1; }

for tool in xcrun maestro python3; do
  command -v "$tool" >/dev/null || { echo "missing: $tool" >&2; exit 1; }
done
command -v simslim >/dev/null || echo "simslim not found: simulators run stock (about 2x the memory). brew install mobai-app/tap/simslim" >&2

# Start clean: shut down every booted Maestro-* simulator (any project or worktree) except one a running
# `maestro test --device <udid>` uses. Leftovers keep the Simulator app from being quit (so runs fall into the
# hide-windows path) and eat memory; a busy one belongs to another run and must stay. Shutdown only, never delete.
shut=(); skipped=()
while IFS=$'\t' read -r udid name; do
  [ -n "$udid" ] || continue
  if pgrep -f "maestro test --device $udid" >/dev/null; then skipped+=("$name")
  else xcrun simctl shutdown "$udid" >/dev/null 2>&1 & shut+=("$name"); fi
done < <(xcrun simctl list devices -j | python3 -I -c '
import json, sys
for devs in json.load(sys.stdin)["devices"].values():
    for d in devs:
        if d.get("state") == "Booted" and d["name"].startswith("Maestro-"):
            print(d["udid"] + "\t" + d["name"])
')
wait
[ ${#shut[@]} -gt 0 ] && echo "Shut down idle Maestro simulators: $(printf '%s\n' "${shut[@]}" | paste -sd, -)"
[ ${#skipped[@]} -gt 0 ] && echo "Left booted (in use by another run): $(printf '%s\n' "${skipped[@]}" | paste -sd, -)"

# The Simulator app opens a window per booted device, and quitting it shuts every booted device down.
# Quit it only when nothing is booted (or --quit-simulator); otherwise run with its windows showing.
if pgrep -x Simulator >/dev/null; then
  booted="$(xcrun simctl list devices | grep "(Booted)" | sed -E 's/^ +//; s/ \([0-9A-F-]{36}\) \(Booted\) *$//' || true)"
  if [ -z "$booted" ] || [ "$quit_simulator" -eq 1 ]; then
    [ -n "$booted" ] && echo "Quitting the Simulator app (--quit-simulator) shuts down: $(echo "$booted" | paste -sd, -)"
    echo "Quitting the Simulator app so the run stays headless…"
    osascript -e 'quit app "Simulator"' >/dev/null 2>&1 || true
    for _ in $(seq 1 15); do pgrep -x Simulator >/dev/null || break; sleep 1; done
    pgrep -x Simulator >/dev/null && { killall Simulator 2>/dev/null || true; sleep 2; }
    pgrep -x Simulator >/dev/null && { echo "The Simulator app won't quit; close it and run again." >&2; exit 1; }
  else
    # Keep the simulators booted but hide the Simulator windows: the grid is the run's only UI.
    osascript -e 'tell application "System Events" to set visible of process "Simulator" to false' >/dev/null 2>&1 \
      || echo "Could not hide the Simulator windows (grant Terminal accessibility access, or hide them by hand)." >&2
    echo "Simulator windows hidden; booted simulators ($(echo "$booted" | paste -sd, -)) stay booted. The grid shows the run." >&2
  fi
fi
if [ "$fast" -eq 1 ]; then
  launch_env=""
  for d in .maestro maestro; do [ -f "$d/lib/launch_env.sh" ] && { launch_env="$d/lib/launch_env.sh"; break; }; done
  [ -n "$launch_env" ] || { echo "--fast: no .maestro/lib/launch_env.sh or maestro/lib/launch_env.sh here." >&2; exit 1; }
  # shellcheck disable=SC1090
  . "$launch_env"
  mango_export_launch_env --fast
fi
# Flows: the given files and folders, else .maestro/ or maestro/; top-level yaml only, config.yaml excluded.
[ ${#targets[@]} -eq 0 ] && for d in .maestro maestro; do [ -d "$d" ] && { targets=("$d"); break; }; done
[ ${#targets[@]} -gt 0 ] || { echo "No flows: pass flow files or a folder (no .maestro/ or maestro/ here)." >&2; exit 1; }
flows=()
for t in "${targets[@]}"; do
  if [ -d "$t" ]; then
    for f in "$t"/*.yaml "$t"/*.yml; do
      [ -f "$f" ] && [ "$(basename "$f")" != "config.yaml" ] && [ "$(basename "$f")" != "config.yml" ] && flows+=("$f")
    done
  elif [ -f "$t" ]; then
    flows+=("$t")
  else
    echo "not found: $t" >&2; exit 1
  fi
done
[ ${#flows[@]} -gt 0 ] || { echo "No flow files found in: ${targets[*]}" >&2; exit 1; }
[ "$count" -gt ${#flows[@]} ] && count=${#flows[@]}

# Project name = the .xcodeproj name (--project, else the .xcodeproj here, else the workspace, else the folder).
proj_file="$project"
[ -z "$proj_file" ] && proj_file="$(ls -d *.xcodeproj 2>/dev/null | head -1 || true)"
[ -z "$proj_file" ] && proj_file="$workspace"
if [ -n "$proj_file" ]; then name="$(basename "${proj_file%/}")"; name="${name%.*}"; else name="$(basename "$root")"; fi
base="${TMPDIR:-/tmp}/maestro-parallel/$name"
run="$base/runs/$(date +%Y%m%d-%H%M%S)"
mkdir -p "$run"

# Persistent simulators Maestro-<project>-<i>: reuse the ones that exist; missing ones need --create-sims.
# In a git worktree the name carries the worktree folder: Maestro-<worktree>-<project>-<i>.
prefix="Maestro-$name"
if [ "$(git rev-parse --git-dir 2>/dev/null)" != "$(git rev-parse --git-common-dir 2>/dev/null)" ]; then
  prefix="Maestro-$(basename "$root")-$name"
fi
sim_name() { echo "$prefix-$1"; }
sim_udid() {
  xcrun simctl list devices -j | python3 -I -c '
import json, sys
for devs in json.load(sys.stdin)["devices"].values():
    for d in devs:
        if d["name"] == sys.argv[1]: print(d["udid"]); sys.exit()' "$(sim_name "$1")"
}
missing=()
for i in $(seq 1 "$count"); do [ -n "$(sim_udid "$i")" ] || missing+=("$(sim_name "$i")"); done
if [ ${#missing[@]} -gt 0 ] && [ "$create_sims" -eq 0 ]; then
  echo "Missing simulators: ${missing[*]}. Ask the user, then rerun with --create-sims to create them." >&2
  exit 2
fi

if [ -z "$app" ]; then
  if [ -z "$workspace" ] && [ -z "$project" ]; then
    workspace="$(ls -d *.xcworkspace 2>/dev/null | head -1 || true)"
    [ -z "$workspace" ] && project="$(ls -d *.xcodeproj 2>/dev/null | head -1 || true)"
    [ -n "$workspace$project" ] || { echo "No .xcworkspace or .xcodeproj here: pass --app, --workspace or --project." >&2; exit 1; }
  fi
  container=(); [ -n "$workspace" ] && container=(-workspace "$workspace") || container=(-project "$project")
  if [ -z "$scheme" ]; then
    scheme="$(xcodebuild "${container[@]}" -list -json 2>/dev/null | python3 -I -c '
import json, sys
d = json.load(sys.stdin)
info = d.get("workspace") or d.get("project") or {}
schemes = [s for s in info.get("schemes", []) if "test" not in s.lower()]
name = info.get("name", "")
pick = [s for s in schemes if s == name] or (schemes if len(schemes) == 1 else [])
print(pick[0] if pick else "")')"
    [ -n "$scheme" ] || { echo "Several schemes: pass --scheme. $(xcodebuild "${container[@]}" -list 2>/dev/null | sed -n '/Schemes:/,$p' | tr -s ' \n' ' ')" >&2; exit 1; }
  fi
  # Outside the repo: Xcode's script sandbox can deny build phases (e.g. Crashlytics) on derived data inside it.
  echo "Building $scheme ($configuration) for the simulator…"
  xcodebuild "${container[@]}" -scheme "$scheme" -configuration "$configuration" \
    -destination 'generic/platform=iOS Simulator' -derivedDataPath "$base/dd" -quiet build
  app="$(ls -d "$base/dd/Build/Products/$configuration-iphonesimulator/"*.app 2>/dev/null | grep -viE 'tests?(-Runner)?\.app$' | head -1 || true)"
fi
[ -d "$app" ] || { echo "app not found: $app" >&2; exit 1; }

# Device type and runtime: like --like, else the newest iOS runtime with an iPhone Pro (or any iPhone).
read -r devtype runtime < <(xcrun simctl list -j | python3 -I -c '
import json, sys
like = sys.argv[1]
d = json.load(sys.stdin)
for rt, devs in d["devices"].items():
    for dev in devs:
        if like and dev["name"] == like:
            print(dev["deviceTypeIdentifier"], rt); sys.exit()
rts = [r for r in d["runtimes"] if r.get("platform") == "iOS" and r.get("isAvailable")]
if not rts:
    sys.exit("no available iOS runtime")
rt = max(rts, key=lambda r: [int(x) for x in r["version"].split(".")])
types = [t["identifier"] for t in rt.get("supportedDeviceTypes", []) if t.get("productFamily") == "iPhone"]
import re
def gen(t):
    m = re.search(r"iPhone-(\d+)", t)
    return int(m.group(1)) if m else 0
pro = [t for t in types if t.endswith("-Pro")]
print(max(pro or types, key=gen), rt["identifier"])' "$like")

udids=()
pids=()
logpids=()
booted_by_us=()
server=""

# Acts only on a simulator that still has the Maestro-<project>-<i> name it was resolved by.
ours() { [ "$(sim_udid "$(($1 + 1))")" = "${udids[$1]}" ]; }

# Stops the run and shuts down the simulators this run booted. The simulators themselves are kept.
cleanup() {
  trap - EXIT INT TERM
  for p in "${pids[@]:-}" "${logpids[@]:-}"; do [ -n "$p" ] && kill "$p" 2>/dev/null || true; done
  if [ ${#udids[@]} -gt 0 ]; then
    for u in "${udids[@]}"; do pkill -f "maestro test --device $u" 2>/dev/null || true; done
    for u in "${booted_by_us[@]:-}"; do [ -n "$u" ] && xcrun simctl shutdown "$u" 2>/dev/null || true; done
    echo "Kept the simulators: $(for i in $(seq 1 "$count"); do sim_name "$i"; done | paste -sd, -)."
  fi
  [ -n "$server" ] && kill "$server" 2>/dev/null || true
}
trap cleanup EXIT
trap 'cleanup; exit 130' INT TERM

created=()
for i in $(seq 1 "$count"); do
  udid="$(sim_udid "$i")"
  if [ -z "$udid" ]; then
    [ ${#created[@]} -eq 0 ] && echo "Creating missing simulators (${devtype##*.}, ${runtime##*.})…"
    udid="$(xcrun simctl create "$(sim_name "$i")" "$devtype" "$runtime")"
    created+=("$udid")
  fi
  udids+=("$udid")
done
if command -v simslim >/dev/null && [ ${#created[@]} -gt 0 ]; then
  for u in "${created[@]}"; do simslim on "$u" --except photos --preserve-boot-state >/dev/null & done
  wait
fi
for i in "${!udids[@]}"; do
  if ! xcrun simctl list devices | grep "${udids[$i]}" | grep -q "(Booted)"; then
    xcrun simctl boot "${udids[$i]}"
    booted_by_us+=("${udids[$i]}")
  fi
done
for i in "${!udids[@]}"; do
  xcrun simctl bootstatus "${udids[$i]}" >/dev/null
  xcrun simctl install "${udids[$i]}" "$app"
done

branch="$(git -C "$root" rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
SIM_PREFIX="$prefix" BRANCH="$branch" python3 -I - "$run" "$count" "$name" "${udids[@]}" -- "${flows[@]}" <<'PY'
import json, os, sys
run, count, project = sys.argv[1], int(sys.argv[2]), sys.argv[3]
sep = sys.argv.index("--")
udids, flows = sys.argv[4:sep], sys.argv[sep + 1:]
sims = []
for i, udid in enumerate(udids):
    mine = flows[i::count]
    os.makedirs(f"{run}/{i + 1}", exist_ok=True)
    with open(f"{run}/{i + 1}/flows.txt", "w") as f:
        f.write("\n".join(mine) + "\n")
    sims.append({"index": i + 1, "name": os.environ["SIM_PREFIX"] + f"-{i + 1}", "udid": udid,
                 "flows": [os.path.splitext(os.path.basename(p))[0] for p in mine]})
json.dump({"project": project, "branch": os.environ.get("BRANCH", ""), "sims": sims, "total": len(flows)}, open(f"{run}/sims.json", "w"))
PY

if [ "$silent" -eq 0 ]; then
  if [ -z "$port" ]; then
    port=8765
    while lsof -iTCP:"$port" -sTCP:LISTEN >/dev/null 2>&1; do port=$((port + 1)); done
  fi
  python3 -I "$here/grid.py" --run "$run" --port "$port" >"$run/server.log" 2>&1 &
  server=$!
  sleep 1
  [ "$open_grid" -eq 1 ] && "$here/open_grid.sh" "http://localhost:$port" || true
  echo "Grid: http://localhost:$port  ·  logs: $run"
else
  echo "Logs: $run"
fi

# Simulator logs for the grid's console: one `log stream` per simulator, limited to the app's own process
# (an unfiltered simulator log is thousands of system lines a minute). Written to <run>/<i>/sim.log.
exe="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$app/Info.plist" 2>/dev/null || true)"
for i in "${!udids[@]}"; do
  sim_log="$run/$((i + 1))/sim.log"
  if [ -n "$exe" ]; then
    xcrun simctl spawn "${udids[$i]}" log stream --style compact --level debug --predicate "process == \"$exe\"" > "$sim_log" 2>&1 &
  else
    echo "no CFBundleExecutable in $app/Info.plist: simulator log not captured" > "$sim_log"
    continue
  fi
  logpids+=($!)
done

# One maestro run per simulator: Maestro starts once, and grid.py reads each flow's output folder as it goes.
date +%s > "$run/started"
for i in "${!udids[@]}"; do
  dir="$run/$((i + 1))"
  flow_args=()
  while IFS= read -r f; do [ -n "$f" ] && flow_args+=("$f"); done < "$dir/flows.txt"
  ( set +e
    ours "$i" && maestro test --device "${udids[$i]}" --test-output-dir "$dir/out" ${envs[@]+"${envs[@]}"} "${flow_args[@]}" > "$dir/maestro.log" 2>&1
    echo $? > "$dir/exit"
    touch "$dir/done" ) &
  pids+=($!)
done
wait "${pids[@]}" || true
pids=()
date +%s > "$run/finished"

python3 -I "$here/grid.py" --run "$run" --summary | tee "$run/summary.txt"

if [ "$silent" -eq 0 ] && [ -t 0 ]; then
  read -r -p "Press Enter to stop the grid (the simulators are kept)… " _ || true
fi
head -1 "$run/summary.txt" | grep -q " 0 failed"
