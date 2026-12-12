#!/bin/sh
set -eu
config=${1:?missing audio config}
root=$(dirname "$config")
cd "$(dirname "$0")"
. ./storage.sh
# Keep the lock through installation and exec, until audio.py releases its devices.
exec 9<"$root"
flock -n 9
[ -f "$config" ] || exit 0
if [ -n "${2:-}" ]; then
    exec "$2" -B audio.py "$config"
fi
export CLEARVOICE_DATA="$root"
if [ -f /etc/NIXOS ]; then
    python="$root/runtime/bin/python"
else
    python="$root/venv/bin/python"
fi

models_ready() {
    for name in $model_names; do
        [ "$name" = dpdfnet_baseline.onnx ] || [ -s "$root/models/$name" ] || return 1
    done
}

ready() {
    [ -x "$python" ] && models_ready || return 1
    "$python" -B -c 'import pulsectl, fast_dpdfnet, numpy, onnxruntime'
}

if ready 2>/dev/null; then
    exec "$python" -B audio.py "$config"
fi

prepare() {
    export PIP_NO_CACHE_DIR=1
    # Reuse only generated models from the previous layout. Virtual environments
    # and Nix GC roots must be created at their final paths.
    old="$HOME/.local/share/clearvoice"
    if [ -f "$old/install.log" ] && [ ! -L "$old" ] && [ ! -L "$old/models" ] && [ ! -e "$root/models" ]; then
        mkdir "$root/models"
        for name in $model_names; do
            if [ -f "$old/models/$name" ] && [ ! -L "$old/models/$name" ]; then
                cp "$old/models/$name" "$root/models/"
            fi
        done
    fi
    if [ -f /etc/NIXOS ]; then
        nix-build runtime.nix --out-link "$root/runtime"
        set -- --target "$root/packages" --upgrade
    else
        python3 -m venv "$root/venv"
        set --
    fi

    "$python" -m pip install "$@" pulsectl numpy onnxruntime \
        'https://codeload.github.com/suyash-singh101/fast-dpdfnet/tar.gz/87b4d587038bf1c64cc5473da5c1af39cd970329'

    if models_ready; then
        ready
        return
    fi

    # PyTorch and ONNX are only needed to convert the checkpoint.
    build=$(mktemp -d)
    trap 'rm -rf "$build"' EXIT
    "$python" -m pip install --target "$build" --index-url https://download.pytorch.org/whl/cpu torch
    "$python" -m pip install --target "$build" onnx
    PYTHONPATH="$build" "$python" -B prepare.py --models "$root/models"
    ready
}

echo '{"preparing":true}'
trap 'echo "{\"failed\":true}"' EXIT
(prepare) >"$root/install.log" 2>&1
trap - EXIT
[ -f "$config" ] || exit 0
echo '{"prepared":true}'
exec "$python" -B audio.py "$config"
