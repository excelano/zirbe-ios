#!/bin/bash
# The Mac App Store screenshots, as recipes: which screens, in which state, from
# the demo data the Debug build carries. The mac-screenshots workflow builds the
# app and runs this on a hosted runner, since Zirbe needs macOS 26.
#
#     ./packaging/macos/shots.sh --app <Zirbe.app> --outdir <dir>
#
# Author: David M. Anderson
# Built with AI assistance (Claude, Anthropic)

set -euo pipefail

app='' outdir=''
while [ $# -gt 0 ]; do
    case "$1" in
        --app) app=$2; shift 2 ;;
        --outdir) outdir=$2; shift 2 ;;
        *) echo "shots.sh: unknown argument $1" >&2; exit 2 ;;
    esac
done
[ -n "$app" ] && [ -n "$outdir" ] || { echo "shots.sh: --app and --outdir are both required" >&2; exit 2; }

here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
mkdir -p "$outdir"

# The window, in points. On the Retina display it is photographed at 2880x1800,
# one of the sizes App Store Connect takes.
width=1440
height=900
settle=15

clang -fobjc-arc -framework CoreGraphics -framework Foundation -o "$work/display" "$here/display.m"
"$work/display" > "$work/origin" &
display=$!
trap 'pkill -x Zirbe || true; kill $display 2>/dev/null || true; rm -rf "$work"' EXIT
for _ in $(seq 20); do [ -s "$work/origin" ] && break; sleep 1; done
read -r left top < "$work/origin"
left=$((left + 240))
top=$((top + 150))

# The runner keeps UTC, and the demo mail is dated from now, so the app runs in
# the zone where it is mid-afternoon.
ahead=$((15 - 10#$(date -u +%H)))
[ "$ahead" -lt -12 ] && ahead=$((ahead + 24))
zone=$(printf 'Etc/GMT%+d' $((-ahead)))

shot() {
    name=$1
    shift
    if pkill -x Zirbe; then sleep 2; fi
    open -n --env "TZ=$zone" "$app" --args -ApplePersistenceIgnoreState YES -AppleLanguages '(en)' -AppleLocale en_US --demo "$@"
    sleep "$settle"
    osascript -e 'tell application "System Events" to tell process "Zirbe"' \
        -e 'set frontmost to true' \
        -e "set position of window 1 to {$left, $top}" \
        -e "set size of window 1 to {$width, $height}" \
        -e "set position of window 1 to {$left, $top}" \
        -e 'delay 3' \
        -e 'return {position of window 1, size of window 1}' \
        -e 'end tell'
    screencapture -x -R "$left,$top,$width,$height" "$outdir/$name.png"
    sips -g pixelWidth -g pixelHeight "$outdir/$name.png" | tail -2
}

# The desktop shows behind the window's rounded corners, so it takes a colour near
# the window's own.
appearance() {
    osascript -e "tell application \"System Events\" to tell appearance preferences to set dark mode to $1"
    osascript -e "tell application \"System Events\" to set picture of every desktop to \"$2\""
    sleep 2
}

solid="/System/Library/Desktop Pictures/Solid Colors"
ls "$solid"
appearance false "$solid/Silver.png"
shot 01-conversation --demo-open
shot 02-invitation --demo-open "--demo-open-subject=planning call"
shot 03-unknown-senders --demo-unknown --demo-open "--demo-open-subject=verify your login"
shot 04-search --demo-search Leo --demo-open "--demo-open-subject=bike pump"
appearance true "$solid/Black.png"
shot 05-conversation-dark --demo-open
