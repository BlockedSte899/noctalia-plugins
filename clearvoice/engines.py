"""One independent recurrent state per call direction."""

import ctypes as ct
import os
from pathlib import Path

import numpy as np


class RNNoise:
    rate = 48000

    def __init__(self):
        lib = self.lib = ct.CDLL("librnnoise.so.0")
        lib.rnnoise_create.argtypes = [ct.c_void_p]
        lib.rnnoise_create.restype = ct.c_void_p
        lib.rnnoise_destroy.argtypes = [ct.c_void_p]
        lib.rnnoise_destroy.restype = None
        lib.rnnoise_process_frame.argtypes = [ct.c_void_p, ct.c_void_p, ct.c_void_p]
        lib.rnnoise_process_frame.restype = ct.c_float
        if lib.rnnoise_get_frame_size() != 480:
            raise ValueError("RNNoise requires 480-sample frames")
        self.state = lib.rnnoise_create(None)
        if not self.state:
            raise MemoryError("RNNoise")

    def process(self, samples):
        frames = (samples * 32768).reshape(-1, 480)
        for frame in frames:
            self.lib.rnnoise_process_frame(self.state, frame.ctypes.data, frame.ctypes.data)
        return frames.ravel() / 32768

    def close(self):
        self.lib.rnnoise_destroy(self.state)


class DPDF:
    rate = 16000

    def __init__(self, cfg):
        import onnxruntime as ort
        from fast_dpdfnet import FastDPDFNet
        from fast_dpdfnet.dsp import make_vorbis_window

        root = Path(cfg["models"]).expanduser()
        fast = cfg["algorithm"] == "fast"
        variant = "bt" if fast else "t1"
        if fast and cfg["quality"] == "qint8":
            variant += f"_t{cfg['block'] // 10}"
        path = root / f"dpdfnet_baseline_{variant}_{cfg['quality']}.onnx"
        if not path.is_file():
            raise FileNotFoundError(str(path))
        if fast:
            self.net = FastDPDFNet(path, intra_op_threads=cfg["threads"])
            self.session = self.net.sess
            self.state = self.net.create_stream()
        else:
            options = ort.SessionOptions()
            options.intra_op_num_threads = cfg["threads"]
            self.session = ort.InferenceSession(str(path), options, providers=["CPUExecutionProvider"])
            meta = self.session.get_modelmeta().custom_metadata_map
            self.state = np.zeros(int(meta["state_size"]), dtype=np.float32)
            initial = np.fromstring(meta["erb_norm_init"] + "," + meta["spec_norm_init"],
                                    sep=",", dtype=np.float32)
            self.state[:len(initial)] = initial
            self.window = make_vorbis_window(320)
            self.previous = np.zeros(160, dtype=np.float32)
            self.tail = self.previous
        if cfg["device"] != "cpu":
            index = cfg["gpu"]
            provider, args = {
                "cuda": ("CUDAExecutionProvider", {"device_id": index,
                                                   "cudnn_conv_algo_search": "HEURISTIC"}),
                # FP16 can overflow the recurrent state even on INT8 weight models.
                "openvino": ("OpenVINOExecutionProvider",
                             {"device_type": f"GPU.{index}", "precision": "FP32"}),
            }[cfg["device"]]
            if provider not in ort.get_available_providers():
                raise RuntimeError(f"ONNX Runtime: {provider} unavailable")
            self.session.disable_fallback()
            self.session.set_providers([(provider, args), "CPUExecutionProvider"])
            if self.session.get_providers()[0] != provider:
                raise RuntimeError(f"Cannot activate {provider} GPU {index}")

    def process(self, samples):
        if hasattr(self, "net"):
            return self.net.process_chunk(samples, self.state)
        # The single-frame model consumes a 20 ms window with 50% overlap.
        result = np.empty_like(samples)
        for pos in range(0, len(samples), 160):
            frame = samples[pos:pos + 160]
            spectrum = np.fft.rfft(np.concatenate((self.previous, frame)) * self.window)
            self.previous = frame
            tensor = np.stack((spectrum.real, spectrum.imag), axis=-1).astype(np.float32)
            clean, self.state = self.session.run(None, {
                "spec": tensor[None, None], "state_in": self.state,
            })
            signal = np.fft.irfft(clean[0, 0, :, 0] + 1j * clean[0, 0, :, 1]) * self.window
            result[pos:pos + 160] = self.tail + signal[:160]
            self.tail = signal[160:]
        return result

    def close(self):
        self.session = self.net = None


def create(cfg):
    if cfg["algorithm"] == "rnnoise":
        return RNNoise()
    if cfg["device"] in ("cuda", "openvino") and os.getenv("CLEARVOICE_DATA"):
        from gpu import Accelerated
        return Accelerated(cfg, Path(os.environ["CLEARVOICE_DATA"]))
    return DPDF(cfg)
