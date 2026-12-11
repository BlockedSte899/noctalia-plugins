"""Exercise actual hover/wheel delivery in the disposable Wayland session.

Uses only Python's standard library and wlr-virtual-pointer-unstable-v1.
Refuses to connect outside smoke.sh's private runtime directory.
"""

import json
import os
from pathlib import Path
import socket
import struct
import subprocess
import time


root = Path(os.environ["CALDAV_TASKS_TEST_DIR"])
assert Path(os.environ["XDG_RUNTIME_DIR"]) == root / "run"
assert root.name.startswith("caldav-tasks-smoke.")


def uint(*values):
    return struct.pack("=" + "I" * len(values), *values)


def string(value):
    raw = value.encode() + b"\0"
    return uint(len(raw)) + raw + b"\0" * (-len(raw) % 4)


class Pointer:
    def __init__(self):
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.settimeout(5)
        self.sock.connect(str(root / "run" / os.environ["WAYLAND_DISPLAY"]))
        self.next_id = 2
        self.globals = {}
        self.registry = self.allocate()
        self.send(1, 1, uint(self.registry))  # wl_display.get_registry
        self.roundtrip()
        name = self.globals["zwlr_virtual_pointer_manager_v1"]
        self.manager = self.allocate()
        self.send(self.registry, 0, uint(name) + string("zwlr_virtual_pointer_manager_v1") + uint(1, self.manager))
        self.pointer = self.allocate()
        self.send(self.manager, 0, uint(0, self.pointer))  # optional seat + new pointer
        self.roundtrip()

    def allocate(self):
        value = self.next_id
        self.next_id += 1
        return value

    def send(self, object_id, opcode, payload=b""):
        self.sock.sendall(uint(object_id, ((len(payload) + 8) << 16) | opcode) + payload)

    def receive(self, size):
        result = b""
        while len(result) < size:
            block = self.sock.recv(size - len(result))
            if not block:
                raise RuntimeError("Compositor closed the connection")
            result += block
        return result

    def roundtrip(self):
        callback = self.allocate()
        self.send(1, 0, uint(callback))  # wl_display.sync
        while True:
            object_id, header = struct.unpack("=II", self.receive(8))
            size, opcode = header >> 16, header & 0xFFFF
            payload = self.receive(size - 8)
            if object_id == 1 and opcode == 0:
                raise RuntimeError(f"Wayland protocol error: {payload!r}")
            if object_id == self.registry and opcode == 0:
                name, length = struct.unpack("=II", payload[:8])
                interface = payload[8:8 + length - 1].decode()
                self.globals[interface] = name
            if object_id == callback:
                return

    def now(self):
        return int(time.monotonic() * 1000) & 0xFFFFFFFF

    def move(self, x, y, width, height):
        self.send(self.pointer, 1, uint(self.now(), x, y, width, height))
        self.send(self.pointer, 4)  # frame
        self.roundtrip()

    def wheel(self, steps):
        self.send(self.pointer, 5, uint(0))  # wheel source
        self.send(self.pointer, 7, struct.pack("=IIii", self.now(), 0, steps * 10 * 256, steps))
        self.send(self.pointer, 4)
        self.roundtrip()


def command(*args):
    return subprocess.run(["noctalia", "msg", *args], check=True, capture_output=True, text=True)


def probe():
    token = str(time.monotonic_ns())
    command("plugin", "blockedste899/caldav-tasks:agenda", "all", "probe-state", token)
    deadline = time.monotonic() + 5
    while time.monotonic() < deadline:
        try:
            state = json.loads((root / "ui-state.json").read_text())
            if state.get("token") == token:
                return state
        except (OSError, ValueError):
            pass
        time.sleep(0.02)
    raise AssertionError("Panel did not answer the interaction probe")


def until(predicate):
    deadline = time.monotonic() + 5
    state = {}
    while time.monotonic() < deadline:
        state = probe()
        if predicate(state):
            return state
        time.sleep(0.04)
    raise AssertionError(f"Interaction timed out: {state}")


def capture(name):
    if os.environ.get("CAPTURE") != "1":
        return
    command("screenshot-fullscreen", "--save-to-file", "--no-copy-to-clipboard", "--no-annotate",
            "--directory", str(root), "--filename-pattern", name, "--no-append-mode-suffix")
    deadline = time.monotonic() + 5
    while not (root / (name + ".png")).exists():
        assert time.monotonic() < deadline, "Screenshot timed out"
        time.sleep(0.02)
    command("notification-clear-active")


pointer = Pointer()
mode = os.environ.get("CALDAV_TEST_OUTPUT_MODE", "1280x720").split("@")[0]
width, height = map(int, mode.split("x"))
x = int(os.environ.get("CALDAV_TEST_POINTER_X", "470"))
y = int(os.environ.get("CALDAV_TEST_POINTER_Y", "270"))
pointer.move(x, y, width, height)
state = until(lambda s: s["hovered"].get("key", "").startswith("day:"))
assert state["wheel"].get("maximum", 0) <= 2.01, f"The calendar has a vertically scrollable body: {state}"
original = state["selected"]
original_month = state["month"]
year, month = map(int, original_month.split("-"))
following = year * 12 + month
following_month = f"{following // 12:04d}-{following % 12 + 1:02d}"
assert not state["hovered"].get("ready"), state
time.sleep(0.8)
assert not probe()["hovered"].get("ready"), "Tooltip appeared too early"
capture("hover-early")
until(lambda s: s["hovered"].get("ready") is True)
time.sleep(0.6)  # the host may add its own short popup animation/delay
assert probe()["hovered"].get("ready") is True, "Stationary hover did not retain its delayed tooltip"
capture("hover-late")
pointer.move(20, 20, width, height)
until(lambda s: not s["hovered"].get("key"))
pointer.move(x, y, width, height)
until(lambda s: s["hovered"].get("key", "").startswith("day:"))

pointer.wheel(1)
state = until(lambda s: s["month"] == following_month)
pointer.wheel(-1)
state = until(lambda s: s["month"] == original_month)
assert state["wheel"].get("maximum", 0) <= 2.01, state
if state["selected"] != original:  # e.g. January 31 -> February 28 -> January 28
    command("plugin", "blockedste899/caldav-tasks:agenda", "all", "probe-today")
    until(lambda s: s["selected"] == original)
capture("wheel-restored")
command("plugin", "blockedste899/caldav-tasks:agenda", "all", "probe-editor")
until(lambda s: s["editing"] is True)
pointer.wheel(1)
time.sleep(0.3)
assert probe()["selected"] == original, "Wheel discarded an active draft"
command("plugin", "blockedste899/caldav-tasks:agenda", "all", "probe-editor-cancel")
until(lambda s: s["editing"] is False)
pointer.send(pointer.pointer, 8)  # destroy
pointer.sock.close()
print("Real pointer tests passed: hover, delayed tooltip, month wheel in both directions, draft safety.")
