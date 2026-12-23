import json
import pathlib
import tempfile
import unittest
from datetime import datetime, timedelta, timezone

from feed_status import update

NOW = datetime(2026, 12, 21, tzinfo=timezone.utc)


class FeedStatusTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.public = pathlib.Path(self.tmp.name) / "public"
        self.success = pathlib.Path(self.tmp.name) / "success"
        self.public.mkdir(); self.success.mkdir()
        (self.success / "soco.success").write_text(NOW.isoformat())

    def tearDown(self):
        self.tmp.cleanup()

    def test_fresh_heartbeat_not_rewritten(self):
        (self.public / "status.json").write_text(json.dumps(
            {"ok": True, "updated_at": (NOW - timedelta(minutes=5)).isoformat()}))
        (self.public / "source-status.json").write_text(json.dumps({
            "updated_at": (NOW - timedelta(minutes=5)).isoformat(),
            "sources": {"soco": {"last_attempt_ok": True,
                                 "last_successful_update_at": (NOW - timedelta(minutes=5)).isoformat()},
                        **{s: {"last_attempt_ok": False} for s in ("yyzb", "fawa", "cola")}}}))
        self.assertEqual(update(self.public, self.success, NOW), [])

    def test_stale_heartbeat_rewritten(self):
        (self.public / "status.json").write_text(json.dumps(
            {"ok": True, "updated_at": (NOW - timedelta(hours=2)).isoformat()}))
        self.assertIn("status.json", update(self.public, self.success, NOW))


if __name__ == "__main__":
    unittest.main()
