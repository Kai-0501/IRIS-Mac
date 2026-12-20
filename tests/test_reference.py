from dataclasses import replace
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from iris.core import Control, Gate, Scene, decode, exact, map_point
from iris.model import payload, rank, ROOT
from iris.bench import percentile
from iris.vision import fixture
from tools import weights

UI = Scene((Control("n1", "Grid", "checkbox"), Control("n2", "List", "tab"),
            Control("n3", "Cards", "tab"), Control("n4", "Send")))
RAW = '{"target":"n1"}'


class Reference(unittest.TestCase):
    def setUp(self):
        self.now = 100
        self.g = Gate(clock=lambda: self.now)
        self.t = self.g.start(UI, "click Grid", "act")

    def test_exact(self):
        self.assertEqual(exact(" Click   GRID ", UI), "n1")
        self.assertIsNone(exact("don't click Grid", UI))
        self.assertIsNone(exact("click Grid and List", UI))

    def test_ambiguous(self):
        ui = Scene((Control("n1", "GRID"), Control("n2", "Grid")))
        self.assertEqual(exact("click grid", ui), "")
        self.assertEqual(decode(RAW, ui), "")

    def test_hidden(self):
        ui = Scene(UI.controls + (Control("n5", "private", sensitive=True),
                                   Control("n6", "disabled", enabled=False),
                                   Control("n7", "document", role="text"),
                                   Control("n8", "bad\u202elabel")))
        sent = json.dumps(payload("click Grid", ui))
        for word in ("private", "disabled", "document", "n8"):
            self.assertNotIn(word, sent)
        with self.assertRaises(ValueError):
            decode('{"target":"n5"}', ui)

    def test_bad_inputs(self):
        for raw in ("{}", "[]", '{"target":false}', '{"target":"n5"}', 'null', RAW*2,
                    '{"target":"n1","target":"n1"}', '{"target":"n1","exec":"ok"}', "x"*129):
            with self.subTest(raw=raw), self.assertRaises(ValueError):
                decode(raw, UI)

    def test_duplicate_ids(self):
        with self.assertRaises(ValueError):
            Scene(UI.controls + UI.controls).visible()

    def test_guidance_has_no_effect(self):
        t = self.g.start(UI, "show Grid")
        self.assertEqual(self.g.propose(t, UI, RAW), "highlight n1")
        self.assertEqual(self.g.history, [])
        with self.assertRaises(ValueError):
            self.g.approve(t, UI, "n1")

    def test_one_shot(self):
        self.assertEqual(self.g.propose(self.t, UI, RAW), "review n1")
        self.assertEqual(self.g.approve(self.t, UI, "n1"), "n1")
        with self.assertRaises(ValueError):
            self.g.approve(self.t, UI, "n1")
        self.assertEqual(self.g.history, ["n1"])

    def test_no_external_app(self):
        scene = replace(UI, app="com.apple.TextEdit")
        t = self.g.start(scene, "click Grid", "act")
        self.assertEqual(self.g.propose(t, scene, RAW), "manual")

    def test_manual(self):
        self.assertEqual(self.g.propose(self.t, UI, '{"target":"n4"}'), "manual")
        self.assertFalse(self.g.pending)

    def test_abstain(self):
        self.assertEqual(self.g.propose(self.t, UI, '{"target":""}'), "clarify")

    def test_mismatched_review(self):
        self.g.propose(self.t, UI, RAW)
        for key in ("n2", "n1"):
            with self.assertRaises(ValueError):
                self.g.approve(self.t, UI, key)

    def test_double_offer(self):
        self.g.propose(self.t, UI, RAW)
        with self.assertRaises(ValueError):
            self.g.propose(self.t, UI, RAW)
        self.assertFalse(self.g.pending)

    def test_pause(self):
        self.g.stop()
        with self.assertRaises(ValueError):
            self.g.propose(self.t, UI, RAW)

    def test_steer(self):
        new = self.g.start(UI, "show List")
        with self.assertRaises(ValueError):
            self.g.propose(self.t, UI, RAW)
        self.assertEqual(self.g.propose(new, UI, '{"target":"n2"}'), "highlight n2")

    def test_stale(self):
        for changes in [dict(pid=7), dict(window=2), dict(version=1), dict(locked=True),
                        dict(controls=UI.controls[::-1])]:
            ticket = self.g.start(UI, "click Grid", "act")
            self.g.propose(ticket, UI, RAW)
            with self.assertRaises(ValueError):
                self.g.approve(ticket, replace(UI, **changes), "n1")
        self.assertEqual(self.g.history, [])

    def test_deadline(self):
        self.g.propose(self.t, UI, RAW)
        self.now += 10
        with self.assertRaises(ValueError):
            self.g.approve(self.t, UI, "n1")

    def test_locked(self):
        with self.assertRaises(ValueError):
            self.g.start(replace(UI, locked=True), "show Grid")

    def test_geometry(self):
        self.assertEqual(map_point(500, 500, (0.5, 0, 0.5, 1), (-1200, 80, 800, 600)), (-600, 380))
        for x in (-1, 1000, float("nan"), True):
            with self.assertRaises(ValueError):
                map_point(x, 0, (0, 0, 1, 1), (0, 0, 500, 500))

    def test_synthetic_png(self):
        self.assertTrue(fixture(True).startswith(b"\x89PNG"))
        self.assertNotEqual(fixture(True), fixture(False))

    def test_corpus(self):
        cases = json.loads((ROOT / "eval/cases.json").read_text())
        self.assertEqual(len(cases), 32)
        for goal, labels, expected in cases:
            s = Scene(tuple(Control(f"n{j}", label) for j, label in enumerate(labels, 1)))
            choice = exact(goal, s)
            if choice is not None:
                self.assertEqual(choice, expected)
            self.assertEqual(decode(json.dumps({"target": expected}), s), expected)
        self.assertEqual(percentile([1, 2, 7, 3], .95), 7)

    def test_iris_identifiers(self):
        self.assertEqual(UI.app, "local.iris.lab")
        self.assertEqual(payload("show Grid", UI)["model"], "iris")

    def test_manifest(self):
        for entry in weights.FILES.values():
            self.assertRegex(entry[-1], r"^[a-f0-9]{64}$")

    def test_bad_download(self):
        with tempfile.TemporaryDirectory() as temp, patch.object(weights, "STORE", Path(temp)):
            dst = Path(temp) / weights.FILES["q4"][2]
            dst.write_bytes(b"corrupt")
            with self.assertRaises(SystemExit):
                weights.load("q4", True)
            self.assertEqual(dst.read_bytes(), b"corrupt")

    @patch("iris.model.http.client.HTTPConnection")
    def test_loopback(self, conn):
        reply = conn.return_value.getresponse.return_value
        reply.status = 200
        reply.read.return_value = json.dumps({"choices": [{"finish_reason": "stop",
                                        "message": {"content": RAW}}]}).encode()
        with patch("pathlib.Path.read_text", return_value="a"*64):
            self.assertEqual(rank("Grid please", UI), "n1")
            conn.assert_called_with("127.0.0.1", 18374, timeout=10)
            reply.status = 302
            with self.assertRaises(ValueError):
                rank("Grid please", UI)
