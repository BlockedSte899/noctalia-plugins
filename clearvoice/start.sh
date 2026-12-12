#!/bin/sh
set -eu
config=$1
cd "$(dirname "$0")"
# Keep the lock through installation and exec, until audio.py releases its devices.
exec 9<"$(dirname "$config")"
flock -n 9
[ -f "$config" ] || exit 0
if [ -n "${2:-}" ]; then
    exec "$2" -B audio.py "$config"
fi
root="$HOME/.local/share/clearvoice"
mkdir -p "$root"

if [ -f /etc/NIXOS ]; then
    python="$root/runtime/bin/python"
else
    python="$root/venv/bin/python"
fi

ready() {
    [ -x "$python" ] || return 1
    for model in t1_fp32 t1_qint8 bt_fp32; do
        [ -s "$root/models/dpdfnet_baseline_$model.onnx" ] || return 1
    done
    for n in 1 2 3 4 5 6 7 8 9 10; do
        [ -s "$root/models/dpdfnet_baseline_bt_t${n}_qint8.onnx" ] || return 1
    done
    "$python" -B -c 'import pulsectl, fast_dpdfnet, numpy, onnxruntime'
}

if ready 2>/dev/null; then
    exec "$python" -B audio.py "$config"
fi

prepare() {
    export PIP_NO_CACHE_DIR=1
    if [ -f /etc/NIXOS ]; then
        nix-build runtime.nix --out-link "$root/runtime"
        set -- --target "$root/packages" --upgrade
    else
        python3 -m venv "$root/venv"
        set --
    fi

    "$python" -m pip install "$@" pulsectl numpy onnxruntime \
        'https://codeload.github.com/suyash-singh101/fast-dpdfnet/tar.gz/87b4d587038bf1c64cc5473da5c1af39cd970329'

    # PyTorch and ONNX are only needed to convert the checkpoint.
    build=$(mktemp -d)
    trap 'rm -rf "$build"' EXIT
    "$python" -m pip install --target "$build" --index-url https://download.pytorch.org/whl/cpu torch
    "$python" -m pip install --target "$build" onnx
    PYTHONPATH="$build" "$python" -B prepare.py
    ready
}

echo '{"preparing":true}'
trap 'echo "{\"failed\":true}"' EXIT
(prepare) >"$root/install.log" 2>&1
trap - EXIT
[ -f "$config" ] || exit 0
echo '{"prepared":true}'
exec "$python" -B audio.py "$config"
