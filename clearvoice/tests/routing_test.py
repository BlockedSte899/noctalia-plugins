"""Regression tests for a system-default ClearVoice mic with native PipeWire links."""
import sys
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from audio import BUS, MIC, OUT, Router, physical


def device(name, api="", priority=0):
    return SimpleNamespace(name=name, state="idle", proplist={
        "device.api": api, "priority.session": str(priority),
    })


class RoutingTest(unittest.TestCase):
    def setUp(self):
        self.mic = device(MIC)
        self.sources = [self.mic, device("easyeffects_source"), device("alsa_input.internal", "alsa", 2009),
                        device("bluez_input.headset", "bluez5", 2010), device("aux.monitor", "alsa", 3000)]

    def test_native_consumer_and_virtual_default(self):
        pulse = Mock()
        pulse.source_list.return_value = self.sources
        pulse.sink_list.return_value = [device(BUS), device(OUT)]
        pulse.server_info.return_value.default_source_name = MIC
        pulse.source_output_list.return_value = []
        pulse.sink_input_list.return_value = []
        router = Router(pulse)
        cfg = dict(input=False, output=False, source="", block=20, algorithm="fast",
                   device="cpu", quality="fp32")
        with patch("audio.Stream") as stream:
            stream.return_value.stats = {}
            router.update(cfg)
            stream.assert_not_called()
            self.mic.state = "running"
            router.update(cfg)
            self.assertEqual(stream.call_args.args[2:4], ("alsa_input.internal", BUS))
            self.mic.state = "idle"
            router.update(cfg)
            stream.return_value.close.assert_called_once()

    def test_explicit_device_is_respected_even_when_disconnected(self):
        sources = {d.name: d for d in self.sources}
        self.assertEqual(physical("bluez_input.headset", MIC, sources), "bluez_input.headset")
        with self.assertRaises(ValueError):
            physical("missing", MIC, sources)
        with self.assertRaises(ValueError):
            physical("", MIC, {MIC: self.mic, "easyeffects_source": self.sources[1]})


if __name__ == "__main__":
    unittest.main()
