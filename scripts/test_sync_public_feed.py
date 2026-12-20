import contextlib
import importlib.util
import io
import json
import os
from pathlib import Path
import runpy
import sys
import tempfile
import unittest
import urllib.request
from unittest.mock import patch


SCRIPT = Path(__file__).with_name("sync_public_feed.py")
ENV = {"SUPABASE_URL": "https://fixture.supabase.co", "SUPABASE_PUBLISHABLE_KEY": "fixture"}

spec = importlib.util.spec_from_file_location("sync_public_feed", SCRIPT)
feed = importlib.util.module_from_spec(spec)
spec.loader.exec_module(feed)


def response(value):
    return io.BytesIO(json.dumps(value).encode())


class FakeOpener:
    def __init__(self, replies):
        self.replies = list(replies)
        self.requests = []

    def open(self, request, timeout=None):
        self.requests.append(request)
        reply = self.replies.pop(0)
        if isinstance(reply, BaseException):
            raise reply
        return reply


def run_script(out, replies):
    opener = FakeOpener(replies)
    with patch.dict(os.environ, ENV), patch.object(sys, "argv", [str(SCRIPT), str(out)]), patch(
        "urllib.request.build_opener", return_value=opener
    ), patch("time.sleep", return_value=None), contextlib.redirect_stderr(io.StringIO()):
        runpy.run_path(str(SCRIPT), run_name="__main__")
    return opener


class PublicFeedDiagnosticsTests(unittest.TestCase):
    def test_rejects_private_fields_without_replacing_previous_snapshot(self):
        with tempfile.TemporaryDirectory() as directory:
            out = Path(directory) / "matches.json"
            out.write_text("[]")
            replies = [
                response([{"id": "football"}]),
                response([]),
                response({"ok": True, "count": 1, "truncated": False, "lines": [{
                    "match_id": "football",
                    "stream_url": "https://stream.invalid/test.mpd",
                    "key_data": "fixture-value",
                }]}),
                response([]),
            ]
            with self.assertRaisesRegex(SystemExit, "contains private fields"):
                run_script(out, replies)
            self.assertEqual(out.read_text(), "[]")

    def test_backup_timeout_names_stage_and_preserves_previous_snapshot(self):
        with tempfile.TemporaryDirectory() as directory:
            out = Path(directory) / "matches.json"
            out.write_text('[{"id":"previous"}]')
            replies = [response([]), response([])] + [TimeoutError("fixture-detail")] * 3
            with self.assertRaisesRegex(SystemExit, r"public-feed-lines timed out"):
                run_script(out, replies)
            self.assertEqual(out.read_text(), '[{"id":"previous"}]')

    def test_success_keeps_feed_shape_and_four_requests(self):
        with tempfile.TemporaryDirectory() as directory:
            out = Path(directory) / "matches.json"
            line = {"match_id": "football", "stream_url": "https://stream.invalid/test.m3u8"}
            replies = [
                response([{"id": "football", "kickoff_at": "2026-12-18T15:00:00Z"}]),
                response([{"match_id": "football", "stream_count": 2}]),
                response({"ok": True, "count": 1, "truncated": False, "lines": [line]}),
                response([{"id": "combat"}]),
            ]
            with contextlib.redirect_stdout(io.StringIO()):
                opener = run_script(out, replies)
            result = json.loads(out.read_text())
            self.assertEqual(len(opener.requests), 4)
            self.assertEqual(result[0]["stream_count"], 2)
            self.assertEqual(result[0]["public_stream_count"], 1)
            self.assertEqual(result[0]["stream_links"], [line])
            self.assertEqual(result[1], {"id": "combat"})


class PublicFeedHardeningTests(unittest.TestCase):
    def test_supabase_url_must_be_https_allowlisted_host(self):
        self.assertEqual(
            feed.validate_supabase_url("https://fixture.supabase.co/", {}),
            "https://fixture.supabase.co",
        )
        for bad in (
            "http://fixture.supabase.co",
            "https://fixture.invalid",
            "https://supabase.co.evil.invalid",
            "https://user:pass@fixture.supabase.co",
            "https://fixture.supabase.co:8443",
            "https://fixture.supabase.co/rest/v1",
            "",
        ):
            with self.assertRaises(SystemExit, msg=bad):
                feed.validate_supabase_url(bad, {})
        self.assertEqual(
            feed.validate_supabase_url(
                "https://db.example.org", {"SUPABASE_HOST_ALLOWLIST": "db.example.org"}
            ),
            "https://db.example.org",
        )

    def test_redirect_off_supabase_host_is_refused(self):
        handler = feed.SameHostRedirectHandler()
        request = urllib.request.Request("https://fixture.supabase.co/rest/v1/matches")
        with self.assertRaisesRegex(SystemExit, "refusing redirect"):
            handler.redirect_request(
                request, None, 302, "Found", {}, "https://evil.invalid/steal"
            )
        with self.assertRaisesRegex(SystemExit, "refusing redirect"):
            handler.redirect_request(
                request, None, 302, "Found", {}, "http://fixture.supabase.co/rest/v1/matches"
            )

    def test_truncated_or_mismatched_backup_fails(self):
        line = {"id": "1", "match_id": "m", "stream_url": "https://stream.invalid/a.m3u8"}
        with self.assertRaisesRegex(SystemExit, "truncated"):
            feed.validate_backup_lines(
                {"ok": True, "count": 1, "truncated": True, "lines": [line]})
        with self.assertRaisesRegex(SystemExit, "count does not match"):
            feed.validate_backup_lines(
                {"ok": True, "count": 2, "truncated": False, "lines": [line]})
        with self.assertRaisesRegex(SystemExit, "incomplete line"):
            feed.validate_backup_lines(
                {"ok": True, "count": 1, "truncated": False,
                 "lines": [{"match_id": "m"}]})
        with self.assertRaisesRegex(SystemExit, "duplicate line id"):
            feed.validate_backup_lines(
                {"ok": True, "count": 2, "truncated": False, "lines": [line, line]})
        self.assertEqual(
            feed.validate_backup_lines(
                {"ok": True, "count": 1, "truncated": False, "lines": [line]}),
            [line],
        )


if __name__ == "__main__":
    unittest.main()
