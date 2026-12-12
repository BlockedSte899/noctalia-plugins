"""Isolate vendor runtimes from each other and from the running CPU audio graph."""

import json
import os
from pathlib import Path
import select
import signal
import socket
import struct
import subprocess
import sys
import time

import numpy as np


class Accelerated:
    rate = 16000

    def __init__(self, cfg, root):
        from engines import DPDF

        self.cpu = DPDF(dict(cfg, device="cpu"))
        self.ready = False
        self.error = None
        self.cpu_seconds = 0.0
        self.worker = None
        self.sock, child = socket.socketpair(socket.AF_UNIX, socket.SOCK_SEQPACKET)
        self.sock.settimeout(1)
        self.started = time.monotonic()
        self.log = root / f"{cfg['device']}.log"
        try:
            with child, self.log.open("a") as log:
                script = Path(__file__).with_name("gpu.sh")
                self.worker = subprocess.Popen(
                    ["sh", str(script), str(root), sys.executable, cfg["device"]],
                    stdin=child, stdout=log, stderr=log, start_new_session=True,
                )
                self.sock.sendall(json.dumps(cfg).encode())
        except OSError as exc:
            self.fail(exc)

    def stop(self):
        self.sock.close()
        if self.worker and self.worker.poll() is None:
            try:
                os.killpg(self.worker.pid, signal.SIGTERM)
                self.worker.wait(timeout=1)
            except subprocess.TimeoutExpired:
                os.killpg(self.worker.pid, signal.SIGKILL)
                self.worker.wait()
            except ProcessLookupError:
                self.worker.wait()
        self.worker = None

    def fail(self, error):
        self.error = f"{error} ({self.log})"
        self.stop()

    def process(self, samples):
        if self.worker:
            try:
                if not self.ready:
                    if time.monotonic() - self.started > 3600:
                        raise TimeoutError("GPU setup timed out")
                    if not select.select([self.sock], [], [], 0)[0]:
                        if self.worker.poll() is not None:
                            raise RuntimeError("GPU setup failed")
                        return self.cpu.process(samples)
                    reply = self.sock.recv(1024)
                    if reply != b"ready":
                        raise RuntimeError(reply.decode(errors="replace").partition("\n")[0][:160]
                                           or "GPU setup failed")
                    self.ready = True
                self.sock.sendall(samples.tobytes())
                raw = self.sock.recv(samples.nbytes + 9)
                if len(raw) != samples.nbytes + 8:
                    raise RuntimeError("GPU inference failed")
                self.cpu_seconds = struct.unpack_from("<d", raw)[0]
                return np.frombuffer(raw, dtype="<f4", offset=8)
            except (OSError, RuntimeError) as exc:
                self.fail(exc)
        return self.cpu.process(samples)

    def close(self):
        self.stop()
        self.cpu.close()


def main():
    from engines import DPDF

    with socket.socket(fileno=0) as sock:
        cfg = json.loads(sock.recv(65536))
        try:
            model = DPDF(cfg)
            size = cfg["block"] * 16
            for _ in range(3):
                model.process(np.zeros(size, dtype=np.float32))
            print(model.session.get_providers(), "GPU", cfg["gpu"], flush=True)
        except Exception as error:
            sock.sendall(str(error).encode()[:1024])
            raise
        sock.sendall(b"ready")
        start = time.process_time()
        while raw := sock.recv(size * 4):
            result = model.process(np.frombuffer(raw, dtype="<f4"))
            if not np.isfinite(result).all():
                raise RuntimeError("Non-finite GPU output")
            cpu = struct.pack("<d", time.process_time() - start)
            sock.sendall(cpu + np.asarray(result, dtype="<f4").tobytes())


if __name__ == "__main__":
    main()
