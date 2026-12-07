#!/bin/bash
# Toggle KDE Plasma on-screen display (volume/brightness/etc. popups).
# Usage: OSD-toggle.sh [on|off]     (no argument = toggle)

set -e

# When launched from a global hotkey, stdout may be closed: ignore write errors
say() { echo "$@" 2>/dev/null || true; }

# Pick Plasma 6 or 5 config tools
if command -v kwriteconfig6 >/dev/null; then
	KREAD=kreadconfig6; KWRITE=kwriteconfig6
elif command -v kwriteconfig5 >/dev/null; then
	KREAD=kreadconfig5; KWRITE=kwriteconfig5
else
	echo "Error: kwriteconfig5/6 not found (is this KDE Plasma?)" >&2
	exit 1
fi

cur=$($KREAD --file plasmarc --group OSD --key Enabled --default true)

case "$1" in
	on)  want=true ;;
	off) want=false ;;
	"")  [ "$cur" = true ] && want=false || want=true ;;
	*)   echo "Usage: $0 [on|off]" >&2; exit 1 ;;
esac

state() { [ "$1" = true ] && echo on || echo off; }

# Audible hint: volume-change sound twice = on, once = off
SOUND=/usr/share/sounds/freedesktop/stereo/audio-volume-change.oga
beep() {
	local n=1 i
	[ "$1" = true ] && n=2
	for ((i = 0; i < n; i++)); do
		if command -v paplay >/dev/null; then
			paplay "$SOUND" 2>/dev/null || true
		elif command -v pw-play >/dev/null; then
			pw-play "$SOUND" 2>/dev/null || true
		fi
	done
}

if [ "$cur" = "$want" ]; then
	say "OSD is already $(state $cur)"
	beep $cur
	exit 0
fi

$KWRITE --file plasmarc --group OSD --key Enabled $want
say "OSD turned $(state $want)"
beep $want

# No plasmashell restart needed: it watches plasmarc (inotify) and re-reads it on change
