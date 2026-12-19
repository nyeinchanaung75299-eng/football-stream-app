import contextlib
import io
import json
import os
from pathlib import Path
import runpy
import sys
import tempfile
import unittest
from unittest.mock import patch


SCRIPT = Path(__file__).with_name("sync_public_feed.py")
ENV = {"SUPABASE_URL": "https://feed.invalid", "SUPABASE_PUBLISHABLE_KEY": "fixture"}


def response(value):
    return io.BytesIO(json.dumps(value).encode())


class PublicFeedDiagnosticsTests(unittest.TestCase):
    def test_rejects_private_fields_without_replacing_previous_snapshot(self):
        with tempfile.TemporaryDirectory() as directory:
            out = Path(directory) / "matches.json"
            out.write_text("[]")
            replies = [
                response([{"id": "football"}]),
                response([]),
                response({"ok": True, "lines": [{
                    "match_id": "football",
                    "stream_url": "https://stream.invalid/test.mpd",
                    "key_data": "fixture-value",
                }]}),
                response([]),
            ]
            with patch.dict(os.environ, ENV), patch.object(sys, "argv", [str(SCRIPT), str(out)]), patch(
                "urllib.request.urlopen", side_effect=replies
            ), contextlib.redirect_stderr(io.StringIO()):
                with self.assertRaisesRegex(SystemExit, "contains private fields"):
                    runpy.run_path(str(SCRIPT), run_name="__main__")
            self.assertEqual(out.read_text(), "[]")

    def test_backup_timeout_names_stage_and_preserves_previous_snapshot(self):
        with tempfile.TemporaryDirectory() as directory:
            out = Path(directory) / "matches.json"
            out.write_text('[{"id":"previous"}]')
            log = io.StringIO()
            with patch.dict(os.environ, ENV), patch.object(sys, "argv", [str(SCRIPT), str(out)]), patch(
                "urllib.request.urlopen",
                side_effect=[response([]), response([]), TimeoutError("fixture-detail-not-for-logs")],
            ) as fetch, contextlib.redirect_stderr(log):
                with self.assertRaisesRegex(SystemExit, r"public-feed-lines timed out") as error:
                    runpy.run_path(str(SCRIPT), run_name="__main__")
            self.assertEqual(fetch.call_count, 3)
            self.assertIn("stream counts completed", log.getvalue())
            self.assertNotIn("fixture-detail-not-for-logs", str(error.exception))
            self.assertEqual(out.read_text(), '[{"id":"previous"}]')

    def test_success_keeps_feed_shape_and_four_requests(self):
        with tempfile.TemporaryDirectory() as directory:
            out = Path(directory) / "matches.json"
            line = {"match_id": "football", "stream_url": "https://stream.invalid/test.m3u8"}
            replies = [
                response([{"id": "football", "kickoff_at": "2026-12-18T15:00:00Z"}]),
                response([{"match_id": "football", "stream_count": 2}]),
                response({"ok": True, "lines": [line]}),
                response([{"id": "combat"}]),
            ]
            with patch.dict(os.environ, ENV), patch.object(sys, "argv", [str(SCRIPT), str(out)]), patch(
                "urllib.request.urlopen", side_effect=replies
            ) as fetch, contextlib.redirect_stderr(io.StringIO()), contextlib.redirect_stdout(io.StringIO()):
                runpy.run_path(str(SCRIPT), run_name="__main__")
            result = json.loads(out.read_text())
            self.assertEqual(fetch.call_count, 4)
            self.assertEqual(result[0]["stream_count"], 2)
            self.assertEqual(result[0]["public_stream_count"], 1)
            self.assertEqual(result[0]["stream_links"], [line])
            self.assertEqual(result[1], {"id": "combat"})


if __name__ == "__main__":
    unittest.main()
