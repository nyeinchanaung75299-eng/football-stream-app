#!/usr/bin/env python3
"""Q-13 tests for feed_snapshot_tools + publish_viewer_feed."""
import json
import sys
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).parent))
import feed_snapshot_tools as fst

NOW = datetime(2026, 12, 23, 6, 0, tzinfo=timezone.utc)


class ValidateSource(unittest.TestCase):
    def run_validate(self, source, payload):
        tmp = Path(tempfile.mkdtemp())
        (tmp / f"{source}.json.tmp").write_text(json.dumps(payload))
        return tmp, fst.validate_source(source, tmp, now=NOW)

    def test_prunes_stale_keeps_no_timestamp(self):
        stale = (NOW - timedelta(hours=5)).isoformat()
        fresh = (NOW - timedelta(hours=1)).isoformat()
        tmp, data = self.run_validate("fawa", {"ok": True, "matches": [
            {"match_time": stale}, {"match_time": fresh}, {"id": 1}, "junk"]})
        self.assertEqual(len(data["matches"]), 2)
        self.assertTrue((tmp / "fawa.success").exists())

    def test_rejects_unavailable_and_bad_shape(self):
        with self.assertRaises(SystemExit):
            self.run_validate("cola", {"ok": False, "matches": []})
        with self.assertRaises(SystemExit):
            self.run_validate("cola", {"matches": {}})

    def test_soco_stale_acquisition_rejected(self):
        old = (NOW - timedelta(hours=1)).isoformat()
        with self.assertRaises(ValueError):
            self.run_validate("soco", {"matches": [], "generated_at": old})

    def test_soco_fresh_acquisition_kept_outside_catalog(self):
        gen = (NOW - timedelta(minutes=2)).isoformat()
        tmp, data = self.run_validate("soco", {"matches": [], "generated_at": gen})
        self.assertNotIn("generated_at", data)
        self.assertIn(gen[:16], (tmp / "soco.success").read_text())


class RepairMirror(unittest.TestCase):
    def test_invalid_mirror_self_heals_unavailable(self):
        tmp = Path(tempfile.mkdtemp())
        (tmp / "yyzb.json").write_text("not json")
        data = fst.repair_mirror("yyzb", tmp, tmp, now=NOW)
        self.assertEqual(data, {"ok": False, "source": "yyzb", "matches": [],
                                "error": "snapshot_unavailable"})

    def test_valid_mirror_prunes_stale(self):
        tmp = Path(tempfile.mkdtemp())
        stale = (NOW - timedelta(hours=9)).isoformat()
        (tmp / "cola.json").write_text(json.dumps(
            {"ok": True, "matches": [{"match_time": stale}, {"id": 2}]}))
        data = fst.repair_mirror("cola", tmp, tmp, now=NOW)
        self.assertEqual(data["matches"], [{"id": 2}])


class CheckCatalog(unittest.TestCase):
    def test_catalog_assertion(self):
        tmp = Path(tempfile.mkdtemp()) / "c.json"
        tmp.write_text(json.dumps({"ok": True, "channels": [{"epg_source": "x"}]}))
        fst.check_catalog(tmp)
        tmp.write_text(json.dumps({"ok": True, "channels": [{}]}))
        with self.assertRaises(AssertionError):
            fst.check_catalog(tmp)


class PublishViewerFeed(unittest.TestCase):
    def test_already_published_is_noop(self):
        import publish_viewer_feed as pvf
        with mock.patch.object(pvf, "published_apk", return_value=Path("/tmp/old.apk")), \
                mock.patch.object(pvf, "digest_file", return_value="same"):
            self.assertFalse(pvf.publish(
                {"FEED_DIR": "/tmp/feed", "APK": "/tmp/new.apk"}))


if __name__ == "__main__":
    unittest.main()
