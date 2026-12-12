"""PipeWire-Pulse routing and streaming worker, owned by Noctalia.runStream."""

import fcntl
import json
from pathlib import Path
import signal
import subprocess
import sys
import threading
import time
from contextlib import ExitStack

import numpy as np
import pulsectl

import engines
from gpu import Accelerated


BUS = "clearvoice_bus"
MIC = "clearvoice_microphone"
OUT = "clearvoice_speakers"
MODULES = [
    ("module-null-sink", f"sink_name={BUS} channels=1 channel_map=mono "
     "sink_properties='device.description=\"ClearVoice Bus\" priority.session=1 node.hidden=true'"),
    ("module-remap-source", f"source_name={MIC} master={BUS}.monitor channels=1 channel_map=mono "
     "source_properties='device.description=\"ClearVoice Microphone\" priority.session=1'"),
    ("module-null-sink", f"sink_name={OUT} channels=1 channel_map=mono "
     "sink_properties='device.description=\"ClearVoice Speakers\" priority.session=1'"),
]


def install(pulse, stack):
    # Recover modules left behind by an unclean termination.
    for name, args in reversed(MODULES):
        for module in pulse.module_list():
            if module.name == name and module.argument == args:
                pulse.module_unload(module.index)
    for name, args in MODULES:
        index = pulse.module_load(name, args)
        stack.callback(pulse.module_unload, index)


def stop(proc):
    proc.terminate()
    try:
        proc.wait(timeout=1)
    except subprocess.TimeoutExpired:
        proc.kill()
        proc.wait()


class Stream:
    def __init__(self, key, cfg, source, sink, enabled):
        self.key = key
        self.error = None
        self.stats = {}
        with ExitStack() as startup:
            model = engines.create(cfg) if enabled else None
            self.model = model
            self.last_gpu_cpu = 0.0
            if model:
                startup.callback(model.close)
            self.thread = None
            startup.callback(self.join)
            rate = model.rate if model else 48000
            size = rate * cfg["block"] // 1000
            common = ["pacat", "--raw", "--format=float32le", "--channels=1",
                      f"--rate={rate}", "--latency-msec=20", "--client-name=ClearVoice",
                      "--property=node.dont-reconnect=true"]
            record = subprocess.Popen([*common, "--record", "--device", source],
                                      stdout=subprocess.PIPE)
            startup.callback(stop, record)
            play = subprocess.Popen([*common, "--playback", "--device", sink],
                                    stdin=subprocess.PIPE)
            startup.callback(stop, play)
            self.thread = threading.Thread(target=self.run, daemon=True,
                                           args=(record.stdout, play.stdin, size, model))
            self.thread.start()
            self.stack = startup.pop_all()

    def run(self, reader, writer, size, model):
        try:
            with reader, writer:
                while True:
                    raw = reader.read(size * 4)
                    if len(raw) != size * 4:
                        raise EOFError("Audio capture stopped")
                    samples = np.frombuffer(raw, dtype="<f4")
                    start = time.perf_counter()
                    clean = model.process(samples) if model else samples
                    elapsed = (time.perf_counter() - start) * 1000
                    writer.write(np.asarray(clean, dtype="<f4").tobytes() if model else raw)
                    writer.flush()
                    self.stats = {"ms": elapsed, "before": int(100 * np.max(np.abs(samples))),
                                  "after": int(100 * np.max(np.abs(clean)))}
        except Exception as error:
            self.error = str(error)

    def close(self):
        self.stack.close()

    def join(self):
        if self.thread and self.thread.ident:
            self.thread.join()


def hardware(devices):
    return {d.name: d for d in devices.values()
            if not d.name.startswith("clearvoice_") and not d.name.endswith(".monitor")
            and d.proplist.get("device.api") and d.proplist.get("node.virtual") != "true"
            and d.proplist.get("device.class") not in ("monitor", "filter")}


def device_id(device):
    # PipeWire may renumber Bluetooth nodes when a headset reconnects.
    props = device.proplist
    if props.get("device.api") == "bluez5" and props.get("device.string"):
        return "bluez:" + props["device.string"]
    return device.name


def device_list(devices):
    return [{"id": device_id(d), "label": getattr(d, "description", None) or d.name,
             "name": d.name} for d in hardware(devices).values()]


def device_kind(device):
    props = device.proplist
    if props.get("device.api") == "bluez5" or props.get("device.bus") == "bluetooth":
        return "bluetooth"
    if "hdmi" in device.name.lower() or "hdmi" in getattr(getattr(device, "port_active", None), "name", ""):
        return "hdmi"
    if props.get("device.bus") == "usb" or ".usb-" in device.name:
        return "usb"
    if props.get("device.api") == "alsa":
        return "builtin"
    return "other"


def rank(device):
    # Opening a Bluetooth mic can switch stereo headphones to headset mode.
    return (not device.name.startswith("bluez_input."), int(device.proplist.get("priority.session", 0)))


def physical(requested, default, devices, priorities=None, fallback=True):
    candidates = hardware(devices)
    if priorities is not None:
        for preference in priorities:
            if "kind" in preference:
                matches = [d for d in candidates.values() if device_kind(d) == preference["kind"]]
                if matches:
                    return max(matches, key=lambda d: (d.name == default, rank(d))).name
            else:
                for d in candidates.values():
                    if device_id(d) == preference["id"]:
                        return d.name
        if priorities and not fallback:
            raise ValueError("No preferred audio device connected")
        requested = ""

    requested = requested.strip()
    if requested:
        if requested not in devices or requested.startswith("clearvoice_") or requested.endswith(".monitor"):
            raise ValueError(f"Select a physical audio device: {requested}")
        return requested
    if default in candidates:
        return default

    if not candidates:
        raise ValueError("Select a physical device in ClearVoice settings")

    return max(candidates.values(), key=rank).name


def resolve_device(cfg, channel, default, devices):
    requested = cfg.get("source" if channel == "input" else "sink", "")
    route = cfg.get("routes", {}).get(channel)
    if not route:
        # Existing 0.1.3 configuration during an update.
        route = ["named" if cfg.get("prioritize") else "manual"]
    if route[0] == "manual":
        return physical(requested, default, devices)
    if route[0] == "named":
        order = cfg.get("preferences", {}).get(channel) or []
    elif route[0] == "auto":
        order = []
    else:
        order = [{"kind": kind} for kind in dict.fromkeys(route) if kind != "none"]
    return physical("", default, devices, order, cfg.get("fallback", True))


class Router:
    def __init__(self, pulse):
        self.pulse = pulse
        self.streams = {}

    def close(self):
        for stream in self.streams.values():
            stream.close()
        self.streams.clear()

    def route(self, channel, cfg, used, targets):
        enabled = cfg[channel]
        stream = self.streams.get(channel)
        key = (targets, cfg["block"], enabled)
        if enabled:
            key += tuple(cfg[k] for k in ("algorithm", "quality", "device", "gpu", "threads", "models"))
        if stream and (not used or key != stream.key or stream.error):
            error = stream.error
            self.streams.pop(channel).close()
            if error and used and key == stream.key:
                raise RuntimeError(error)
            stream = None
        if used and not stream:
            stream = self.streams[channel] = Stream(key, cfg, *targets, enabled)
        return stream.stats if stream else {}

    def update(self, cfg):
        p = self.pulse
        sources = {s.name: s for s in p.source_list()}
        sinks = {s.name: s for s in p.sink_list()}
        if MIC not in sources or OUT not in sinks or BUS not in sinks:
            raise RuntimeError("ClearVoice virtual device missing")
        defaults = p.server_info()
        used = {
            # Native PipeWire links are not necessarily PulseAudio source outputs.
            "input": sources[MIC].state == "running",
            "output": any(s.sink == sinks[OUT].index and not s.corked for s in p.sink_input_list()),
        }
        status = {k: cfg[k] for k in ("input", "output", "block")}
        status["devices"] = {"input": device_list(sources), "output": device_list(sinks)}
        status["selected"] = {}
        device = cfg["device"]
        if device != "cpu":
            device += str(cfg["gpu"])
        status["engine"] = ("RNNoise CPU" if cfg["algorithm"] == "rnnoise" else
                            f"{cfg['algorithm']} {cfg['quality']} {device}".upper())
        for channel in used:
            try:
                targets = None
                if used[channel] or cfg.get("routes") or cfg.get("prioritize"):
                    mic = channel == "input"
                    devices = sources if mic else sinks
                    default = defaults.default_source_name if mic else defaults.default_sink_name
                    name = resolve_device(cfg, channel, default, devices)
                    status["selected"][channel] = device_id(devices[name])
                    if used[channel]:
                        targets = (name, BUS) if mic else (OUT + ".monitor", name)
                status[channel + "_stats"] = self.route(channel, cfg, used[channel], targets)
            except Exception as error:
                if channel in self.streams:
                    self.streams.pop(channel).close()
                if used[channel]:
                    status[channel + "_error"] = f"{channel}: {error}"
                    status["error"] = status[channel + "_error"]
        worker_cpu = 0.0
        for stream in self.streams.values():
            model = stream.model
            if isinstance(model, Accelerated):
                current = model.cpu_seconds
                worker_cpu += current - stream.last_gpu_cpu
                stream.last_gpu_cpu = current
                if model.error:
                    status["gpu_error"] = model.error
                elif not model.ready:
                    status["gpu_loading"] = True
        if status.get("gpu_loading") or status.get("gpu_error"):
            status["engine"] = status["engine"].replace(device.upper(), "CPU")
        status["worker_cpu"] = worker_cpu
        status["both_stats"] = {k: max(status.get(c + "_stats", {}).get(k, 0) for c in used)
                                for k in ("ms", "before", "after")}
        return status


def main(path):
    done = threading.Event()
    for sig in (signal.SIGTERM, signal.SIGINT):
        signal.signal(sig, lambda *_: done.set())
    with path.with_suffix(".lock").open("w") as lock, ExitStack() as stack:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        pulse = stack.enter_context(pulsectl.Pulse("ClearVoice"))
        install(pulse, stack)
        router = Router(pulse)
        stack.callback(router.close)
        start, cpu = None, 0
        while not done.is_set():
            try:
                cfg = json.loads(path.read_text())
            except FileNotFoundError:
                # The settings service requests shutdown by removing the config.
                break
            except json.JSONDecodeError:
                done.wait(0.1)
                continue
            for k in ("block", "threads", "gpu"):
                cfg[k] = int(cfg[k])
            status = router.update(cfg)
            now, usage = time.monotonic(), time.process_time()
            worker_cpu = status.pop("worker_cpu")
            status["cpu"] = 100 * (usage - cpu + worker_cpu) / (now - start) if start else 0
            print(json.dumps(status), flush=True)
            start, cpu = now, usage
            done.wait(0.5)


if __name__ == "__main__":
    main(Path(sys.argv[1]))
