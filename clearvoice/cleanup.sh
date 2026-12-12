#!/bin/sh
set -eu
state=${1:?missing plugin data directory}
old="${HOME:?}/.local/share/clearvoice"
. "$(dirname "$0")/storage.sh"

# Never follow redirected storage or remove user-selected paths.
[ ! -L "$state" ] || exit 1
if [ ! -e "$state/audio.json" ] && [ ! -e "$state/audio.lock" ] && [ ! -e "$state/install.log" ] && [ ! -f "$old/install.log" ]; then
    rmdir "$state" 2>/dev/null || :
    exit 0
fi
rm -f -- "$state/audio.json"
exec 9<"$state"
flock -n 9 || exit 75
if [ -f "$old/install.log" ] && [ ! -L "$old" ]; then
    remove_environment "$old"
fi
rm -f -- "$state/audio.lock"
remove_environment "$state"
echo removed
