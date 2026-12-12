"""Run with the managed interpreter: gpu_test.py MODEL_DIR BACKEND [GPU_INDEX]."""

import sys
import time
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from gpu import Accelerated


def check(directory, device, index):
    cfg = dict(device=device, gpu=index, models=str(directory), threads=1,
               algorithm="fast", block=20, quality="fp32")
    model = Accelerated(cfg, directory.parent)
    try:
        silence = np.zeros(320, dtype=np.float32)
        while not model.ready:
            model.process(silence)
            assert not model.error, model.error
            time.sleep(0.02)
        t = np.arange(16000) / 16000
        tone = np.sin(2 * np.pi * 180 * t) + 0.4 * np.sin(2 * np.pi * 360 * t)
        blocks = (0.2 * tone).astype(np.float32).reshape(-1, 320)
        result = np.concatenate([model.process(block) for block in blocks])
        assert not model.error, model.error
        assert np.isfinite(result).all() and np.any(result)
        print(f"{device}:{index} processed {len(result)} samples")
    finally:
        model.close()


if __name__ == "__main__":
    check(Path(sys.argv[1]).resolve(), sys.argv[2], int(sys.argv[3]) if len(sys.argv) > 3 else 0)
