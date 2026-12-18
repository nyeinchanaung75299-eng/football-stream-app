#!/usr/bin/env python3
"""Backend-23: schema.sql must never expose raw stream lines/keys."""
import pathlib
import re
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
SCHEMA = (ROOT / "supabase/schema.sql").read_text()


class SchemaHygieneTest(unittest.TestCase):
    def test_no_public_policy_on_stream_links(self):
        self.assertNotRegex(
            SCHEMA,
            r'create policy[^;]*on public\.stream_links[^;]*to anon',
        )
        self.assertIn("revoke all on public.stream_links from public, anon", SCHEMA)

    def test_bootstrap_warning_present(self):
        self.assertIn("BOOTSTRAP SUBSET", SCHEMA)

    def test_no_public_policy_on_channel_lines(self):
        self.assertNotRegex(
            SCHEMA,
            r'create policy[^;]*on public\.channel_lines[^;]*to anon',
        )


if __name__ == "__main__":
    unittest.main()
