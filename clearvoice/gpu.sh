#!/bin/sh
# Each GPU backend has its own Python import path. Never install over the CPU runtime.
set -eu
root=$1
python=$2
device=$3
case "$device" in
    cuda|openvino) ;;
    *) exit 1 ;;
esac
dir="$root/gpu/$device"
mkdir -p "$dir"
exec 8<"$dir"
flock 8

if [ ! -f "$dir/ready-v1" ]; then
    echo "Preparing $device" >&2
    rm -rf -- "$dir/packages"
    set -- "$python" -B -m pip install --no-cache-dir --no-deps --only-binary=:all: \
        --target "$dir/packages" --disable-pip-version-check --progress-bar off
    if [ "$device" = cuda ]; then
        "$@" onnxruntime-gpu==1.23.2 coloredlogs humanfriendly sympy mpmath \
            nvidia-cuda-nvrtc-cu12 nvidia-cuda-runtime-cu12 nvidia-cufft-cu12 \
            nvidia-curand-cu12 nvidia-cudnn-cu12==9.10.2.21 nvidia-cublas-cu12 </dev/null >&2
    else
        if [ -f /etc/NIXOS ]; then
            nix-build '<nixpkgs>' -A intel-compute-runtime -A ocl-icd --out-link "$dir/intel" </dev/null >&2
        fi
        "$@" onnxruntime-openvino==1.24.1 sympy mpmath </dev/null >&2
    fi
    touch "$dir/ready-v1"
fi
exec 8<&-

packages="$dir/packages"
export PYTHONPATH="$packages${PYTHONPATH:+:$PYTHONPATH}"
if [ -d "$dir/intel" ]; then
    export OCL_ICD_VENDORS="$dir/intel/etc/OpenCL/vendors"
    export LD_LIBRARY_PATH="$dir/intel-2/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
fi
if [ -d /run/opengl-driver/lib ]; then
    export LD_LIBRARY_PATH="/run/opengl-driver/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
fi
for lib in "$packages"/nvidia/*/lib "$packages"/onnxruntime/capi; do
    if [ -d "$lib" ]; then export LD_LIBRARY_PATH="$lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"; fi
done
exec "$python" -B "$(dirname "$0")/gpu.py"
