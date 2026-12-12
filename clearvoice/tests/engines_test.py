"""Run against exported models: python tests/engines_test.py MODEL_DIRECTORY."""
import sys
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from engines import create


def run(algorithm, quality, block):
    model = create(dict(algorithm=algorithm, quality=quality, block=block,
                        device="cpu", threads=1, models=sys.argv[1]))
    rng = np.random.default_rng(55)
    samples = rng.normal(0, 0.1, model.rate).astype(np.float32)
    size = block * model.rate // 1000
    try:
        result = np.concatenate([model.process(samples[i:i+size])
                                 for i in range(0, len(samples) - size + 1, size)])
        assert result.shape == (len(samples) // size * size,)
        assert np.isfinite(result).all() and result.any()
        assert not np.array_equal(result, samples[:len(result)])
        return result
    finally:
        model.close()


if __name__ == "__main__":
    reference = run("dpdf", "fp32", 20)
    run("dpdf", "qint8", 20)
    for ms in range(10, 101, 10):
        result = run("fast", "fp32", ms)
        np.testing.assert_allclose(result, reference[:len(result)], atol=1e-5)
        run("fast", "qint8", ms)
    run("rnnoise", "fp32", 20)
