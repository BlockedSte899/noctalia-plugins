#!/bin/sh
set -eu
state=${1:?missing plugin data directory}
root="${HOME:?}/.local/share/clearvoice"

# Never follow redirected storage or remove user-selected paths.
[ ! -L "$state" ] || exit 1
if [ ! -e "$state/audio.json" ] && [ ! -e "$state/audio.lock" ] && [ ! -e "$root/install.log" ]; then
    rmdir "$state" 2>/dev/null || :
    exit 0
fi
rm -f -- "$state/audio.json"
exec 9<"$state"
flock -n 9 || exit 75
[ ! -L "$root" ] || exit 1

rm -f -- "$state/audio.lock" "$root/install.log" "$root/runtime"
rm -rf -- "$root/packages" "$root/venv"
models="$root/models"
if [ -d "$models" ] && [ ! -L "$models" ]; then
    for suffix in '' _t1_fp32 _t1_qint8 _bt_fp32; do
        rm -f -- "$models/dpdfnet_baseline$suffix.onnx"
    done
    for n in 1 2 3 4 5 6 7 8 9 10; do
        rm -f -- "$models/dpdfnet_baseline_bt_t${n}_qint8.onnx"
    done
    rmdir "$models" 2>/dev/null || :
fi
rmdir "$root" "$state" 2>/dev/null || :
echo removed
