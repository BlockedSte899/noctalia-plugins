"""Prepare models outside the installed plugin. No downloads during calls."""

import argparse
import hashlib
from pathlib import Path
from urllib.request import urlopen

from fast_dpdfnet import export_batched_baseline, optimize_t1_onnx

URL = ("https://github.com/k2-fsa/sherpa-onnx/releases/download/"
       "speech-enhancement-models/dpdfnet_baseline.onnx")
SHA256 = "debaf0e8893479fca91b8b4c1eae8db195aa8980ccc9012f5809fde2b738151a"


def prepare(root, blocks):
    root.mkdir(parents=True, exist_ok=True)
    source = root / "dpdfnet_baseline.onnx"
    if source.exists():
        weights = source.read_bytes()
    else:
        with urlopen(URL, timeout=90) as response:
            weights = response.read()
    if hashlib.sha256(weights).hexdigest() != SHA256:
        raise ValueError("Unexpected DPDFNet baseline checksum")
    source.write_bytes(weights)
    for quality in ("fp32", "qint8"):
        optimize_t1_onnx(source, root / f"dpdfnet_baseline_t1_{quality}.onnx",
                         quantize_qint8=quality == "qint8")
    export_batched_baseline(source, root / "dpdfnet_baseline_bt_fp32.onnx", pad8_simd=True)
    for ms in blocks:
        frames = ms // 10
        export_batched_baseline(source, root / f"dpdfnet_baseline_bt_t{frames}_qint8.onnx",
                                pad8_simd=True, fixed_t_qint8=frames)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--models", type=Path, default=Path.home() / ".local/share/clearvoice/models")
    parser.add_argument("--blocks", type=int, nargs="+", choices=range(10, 101, 10),
                        default=range(10, 101, 10))
    args = parser.parse_args()
    prepare(args.models, args.blocks)
