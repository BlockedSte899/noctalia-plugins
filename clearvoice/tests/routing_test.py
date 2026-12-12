"""Regression tests for a system-default ClearVoice mic with native PipeWire links."""
import sys
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from audio import BUS, MIC, OUT, Router, device_list, physical, resolve_device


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

    def test_priority_filters_and_fallback(self):
        sources = {d.name: d for d in self.sources}
        self.assertEqual([d["name"] for d in device_list(sources)],
                         ["alsa_input.internal", "bluez_input.headset"])
        order = [{"id": "absent"}, {"id": "bluez_input.headset"}]
        self.assertEqual(physical("", "alsa_input.internal", sources, order), "bluez_input.headset")
        del sources["bluez_input.headset"]
        self.assertEqual(physical("", "easyeffects_source", sources, order), "alsa_input.internal")
        with self.assertRaises(ValueError):
            physical("", MIC, sources, order, fallback=False)
        self.assertEqual(physical("", MIC, sources, [], fallback=False), "alsa_input.internal")

    def test_live_reconnect_only_restarts_changed_output(self):
        pulse = Mock()
        self.mic.state = "running"
        pulse.source_list.return_value = self.sources
        pulse.server_info.return_value = SimpleNamespace(default_source_name=MIC, default_sink_name=OUT)
        speaker = device("alsa_output.internal", "alsa")
        virtual = device(OUT)
        virtual.index = 10
        sinks = [device(BUS), virtual, speaker]
        pulse.sink_list.return_value = sinks
        pulse.sink_input_list.return_value = [SimpleNamespace(sink=10, corked=False)]
        router = Router(pulse)
        cfg = dict(input=False, output=False, block=20, device="cpu", algorithm="fast",
                   quality="fp32", prioritize=True, preferences={
                       "input": [{"id": "alsa_input.internal"}],
                       "output": [{"id": "bluez:AA:BB"}, {"id": speaker.name}],
                   })
        with patch("audio.Stream", side_effect=lambda key, *args: Mock(key=key, stats={}, error=None)) as stream:
            self.assertEqual(router.update(cfg)["selected"]["output"], speaker.name)
            mic_stream = router.streams["input"]
            for suffix in (1, 2):
                headset = device(f"bluez_output.headset.{suffix}", "bluez5")
                headset.proplist["device.string"] = "AA:BB"
                sinks.append(headset)
                self.assertEqual(router.update(cfg)["selected"]["output"], "bluez:AA:BB")
                self.assertEqual(stream.call_args.args[3], headset.name)
                sinks.remove(headset)
                self.assertEqual(router.update(cfg)["selected"]["output"], speaker.name)
            self.assertIs(router.streams["input"], mic_stream)
            mic_stream.close.assert_not_called()

    def test_primary_and_backup_are_independent(self):
        cfg = {"routes": {"input": ["builtin", "usb"], "output": ["bluetooth", "builtin"]},
               "fallback": False}
        usb = device("alsa_input.usb-headset", "alsa", 5000)
        sources = {d.name: d for d in self.sources + [usb]}
        self.assertEqual(resolve_device(cfg, "input", usb.name, sources), "alsa_input.internal")
        del sources["alsa_input.internal"]
        self.assertEqual(resolve_device(cfg, "input", MIC, sources), usb.name)
        del sources[usb.name]
        with self.assertRaises(ValueError):
            resolve_device(cfg, "input", MIC, sources)
        sinks = {d.name: d for d in [device("alsa_output.internal", "alsa"),
                                     device("alsa_output.hdmi-stereo", "alsa", 5000)]}
        self.assertEqual(resolve_device(cfg, "output", OUT, sinks), "alsa_output.internal")
        sinks["headset"] = device("headset", "bluez5")
        self.assertEqual(resolve_device(cfg, "output", OUT, sinks), "headset")
        cfg["routes"]["output"] = ["auto", "bluetooth"]
        self.assertEqual(resolve_device(cfg, "output", "alsa_output.internal", sinks), "alsa_output.internal")

    def test_named_list_overrides_stale_manual_setting(self):
        cfg = {"routes": {"input": ["named", "usb"]}, "source": "missing",
               "preferences": {"input": [{"id": "bluez_input.headset"}]}}
        sources = {d.name: d for d in self.sources}
        self.assertEqual(resolve_device(cfg, "input", MIC, sources), "bluez_input.headset")
        cfg["routes"]["input"][0] = "manual"
        with self.assertRaises(ValueError):
            resolve_device(cfg, "input", MIC, sources)


if __name__ == "__main__":
    unittest.main()
