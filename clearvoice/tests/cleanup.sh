#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
home=$(mktemp -d)
trap 'rm -rf -- "$home"' EXIT
export HOME="$home"
state="$HOME/custom data/clearvoice"
root=$state
old="$HOME/.local/share/clearvoice"
mkdir -p "$old/packages"
touch "$old/install.log" "$old/user-file"
mkdir -p "$root/models" "$root/packages" "$root/venv" "$HOME/external" "$state"
touch "$state/audio.json" "$state/audio.lock" "$root/install.log" "$HOME/external/python"
touch "$root/models/dpdfnet_baseline_bt_t10_qint8.onnx" "$root/models/user.onnx"
ln -s "$HOME/external" "$root/runtime"
mkdir -p "$root/gpu/cuda/packages" "$root/gpu/openvino"
ln -s "$HOME/external" "$root/gpu/openvino/intel"
touch "$root/cuda.log" "$root/openvino.log"

# Request shutdown first. A running worker must keep its environment until exit.
(
    flock -n 9
    status=0
    sh cleanup.sh "$state" || status=$?
    test "$status" = 75
    test ! -e "$state/audio.json"
    test -d "$root/packages"
) 9<"$state"
sh cleanup.sh "$state"
test ! -e "$state/audio.lock"
test ! -e "$old/packages"
test -f "$old/user-file"
test ! -e "$root/runtime"
test ! -e "$root/packages"
test ! -e "$root/venv"
test ! -e "$root/install.log"
test ! -e "$root/gpu"
test ! -e "$root/cuda.log"
test ! -e "$root/openvino.log"
test ! -e "$root/models/dpdfnet_baseline_bt_t10_qint8.onnx"
test -f "$root/models/user.onnx"
test -f "$HOME/external/python"

# Even a matching filename outside managed storage must survive.
touch "$state/audio.json"
mv "$root/models" "$root/other"
ln -s "$HOME/external" "$root/models"
touch "$HOME/external/dpdfnet_baseline.onnx"
sh cleanup.sh "$state"
test -f "$HOME/external/dpdfnet_baseline.onnx"

empty="$HOME/empty"
mkdir "$empty"
touch "$empty/audio.json"
sh cleanup.sh "$empty"
test ! -e "$empty"
