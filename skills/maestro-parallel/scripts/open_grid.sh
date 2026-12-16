#!/bin/bash
# Open the grid URL ($1) in a new, isolated Google Chrome window (throwaway profile) on the Mac's built-in display.
# Falls back to the default browser if Chrome is missing. Prints nothing on success.
url="$1"
[ -d "/Applications/Google Chrome.app" ] || { open "$url"; exit 0; }
profile="$(mktemp -d "${TMPDIR:-/tmp}/maestro-grid-chrome.XXXXXX")"
# Built-in screen frame (top-left-origin global coordinates, as Chrome expects): "x,y,w,h"
geom="$(osascript -l JavaScript -e '
ObjC.import("AppKit");
var s=$.NSScreen.screens, main=s.objectAtIndex(0).frame, r="";
for (var i=0;i<s.count;i++){var sc=s.objectAtIndex(i);
  var n=ObjC.unwrap(sc.localizedName);
  if (/built-in|color lcd/i.test(n)){var f=sc.frame;
    r=[f.origin.x, main.size.height-(f.origin.y+f.size.height), f.size.width, f.size.height].map(Math.round).join(",");break;}}
r' 2>/dev/null)"
args=(--user-data-dir="$profile" --no-first-run --no-default-browser-check --new-window)
if [ -n "$geom" ]; then
  IFS=, read -r x y w h <<<"$geom"
  args+=(--window-position="$x,$y" --window-size="$w,$h")
fi
open -na "Google Chrome" --args "${args[@]}" "$url"
