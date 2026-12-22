"""Regression tests for static-host Flutter cache stamping."""
import tempfile
import unittest
from pathlib import Path

from stamp_flutter_web_cache import stamp_flutter_web


class StampFlutterWebTests(unittest.TestCase):
    def test_stamps_index_404_and_dart2js_entrypoint(self):
        with tempfile.TemporaryDirectory() as directory:
            base = Path(directory)
            (base / "index.html").write_text(
                '<link rel="preload" href="main.dart.js" as="script">'
                '<script src="flutter_bootstrap.js" async></script>',
                encoding="utf-8",
            )
            (base / "flutter_bootstrap.js").write_text(
                """_flutter.buildConfig={"builds":[{"mainJsPath":"main.dart.js"}]};""",
                encoding="utf-8",
            )
            (base / "main.dart.js").write_text("bundle-v1", encoding="utf-8")
            stamp_flutter_web(base, "abc123-5")
            self.assertRegex(
                (base / "index.html").read_text(),
                r'flutter_bootstrap\.js\?v=abc123-5-[0-9a-f]{8}',
            )
            self.assertIn(
                'flutter_bootstrap.js?v=abc123-5-',
                (base / "index.html").read_text(),
            )
            self.assertIn(
                'main.dart.js?v=abc123-5-',
                (base / "flutter_bootstrap.js").read_text(),
            )
            self.assertIn(
                'href="main.dart.js?v=abc123-5-',
                (base / "index.html").read_text(),
            )
            # Root 404 carries the admin deep-link shim (W-47).
            self.assertIn("/admin/", (base / "404.html").read_text())
            self.assertNotIn("location.replace", (base / "index.html").read_text())

    def test_unsupported_flutter_output_fails_before_modifying(self):
        with tempfile.TemporaryDirectory() as directory:
            base = Path(directory)
            original = '<script src="flutter_bootstrap.js"></script>'
            (base / "index.html").write_text(original, encoding="utf-8")
            (base / "flutter_bootstrap.js").write_text(
                "_flutter.loader.load();", encoding="utf-8"
            )
            with self.assertRaisesRegex(RuntimeError, "no main.dart.js"):
                stamp_flutter_web(base, "test-7")
            self.assertEqual((base / "index.html").read_text(), original)


    def test_stamps_font_manifest_and_pwa_icons_and_minifies(self):
        with tempfile.TemporaryDirectory() as directory:
            base = Path(directory)
            (base / "index.html").write_text(
                "<!-- shell comment -->\n"
                '<script src="flutter_bootstrap.js" async></script>\n'
                "<script>const x = 1;  // keep  spacing</script>"
                "<style>/* dead */ .a .b { padding: calc(7px + 2px);"
                ' font-family: "Noto Sans Myanmar", sans-serif; }</style>',
                encoding="utf-8",
            )
            (base / "flutter_bootstrap.js").write_text(
                '_flutter.buildConfig={"builds":[{"mainJsPath":"main.dart.js"}]};',
                encoding="utf-8",
            )
            (base / "main.dart.js").write_text("bundle-v1", encoding="utf-8")
            (base / "assets").mkdir()
            (base / "assets/FontManifest.json").write_text(
                '[{"family":"Noto","fonts":[{"asset":"assets/fonts/Noto.ttf"}]}]',
                encoding="utf-8",
            )
            (base / "manifest.json").write_text(
                '{"icons":[{"src":"icons/nca_icon.png"}]}', encoding="utf-8"
            )
            stamp_flutter_web(base, "abc123-5")
            self.assertRegex(
                (base / "assets/FontManifest.json").read_text(),
                r"assets/fonts/Noto\.ttf\?v=abc123-5-",
            )
            self.assertRegex(
                (base / "manifest.json").read_text(),
                r"icons/nca_icon\.png\?v=abc123-5-",
            )
            html = (base / "index.html").read_text()
            self.assertNotIn("shell comment", html)
            self.assertIn("const x = 1;  // keep  spacing", html)
            # W3-7: CSS comments/whitespace minified, calc() and quoted
            # font names preserved.
            self.assertNotIn("dead", html)
            self.assertIn(
                '.a .b{padding:calc(7px + 2px);'
                'font-family:"Noto Sans Myanmar",sans-serif}',
                html,
            )


    def test_renames_canvaskit_and_stamps_player_js(self):
        with tempfile.TemporaryDirectory() as directory:
            base = Path(directory)
            (base / "index.html").write_text(
                '<link rel="preload" href="player.css" as="style">'
                '<script src="player.js" defer></script>'
                '<script src="flutter_bootstrap.js" async></script>',
                encoding="utf-8",
            )
            (base / "player.css").write_text(
                "/* dead */ .a .b { padding: calc(7px + 2px); }",
                encoding="utf-8",
            )
            (base / "flutter_bootstrap.js").write_text(
                '_flutter.buildConfig={"builds":[{"mainJsPath":"main.dart.js"}]};',
                encoding="utf-8",
            )
            (base / "main.dart.js").write_text("bundle-v1", encoding="utf-8")
            (base / "canvaskit").mkdir()
            (base / "canvaskit/canvaskit.wasm").write_bytes(b"wasm")
            stamp_flutter_web(base, "abc123-5")
            self.assertRegex(
                (base / "index.html").read_text(),
                r'player\.js\?v=abc123-5-[0-9a-f]{8}',
            )
            # W3-7: player.css stamped like player.js and minified.
            self.assertRegex(
                (base / "index.html").read_text(),
                r'player\.css\?v=abc123-5-[0-9a-f]{8}',
            )
            css = (base / "player.css").read_text()
            self.assertNotIn("dead", css)
            self.assertIn(".a .b{padding:calc(7px + 2px)}", css)
            renamed = list(base.glob("canvaskit-abc123-5-*"))
            self.assertEqual(len(renamed), 1)
            self.assertTrue((renamed[0] / "canvaskit.wasm").is_file())
            self.assertFalse((base / "canvaskit").exists())


    def test_minifies_js_and_preserves_css_strings(self):
        # W-7 JS minify + W2-30 CSS quoted-string preservation.
        with tempfile.TemporaryDirectory() as directory:
            base = Path(directory)
            (base / "index.html").write_text(
                '<script src="flutter_bootstrap.js" async></script>',
                encoding="utf-8",
            )
            (base / "flutter_bootstrap.js").write_text(
                '_flutter.buildConfig={"builds":[{"mainJsPath":"main.dart.js"}]};',
                encoding="utf-8",
            )
            (base / "main.dart.js").write_text("bundle-v1", encoding="utf-8")
            (base / "player.js").write_text(
                "// full-line comment\n"
                "  const url = 'https://example.com/a'; // trailing kept\n"
                "\n"
                "  const re = /\\/\\/not-a-comment/;\n",
                encoding="utf-8",
            )
            (base / "player.css").write_text(
                '.a{content:"/* keep  me */";'
                'font-family:"Noto Sans Myanmar",sans-serif} /* gone */',
                encoding="utf-8",
            )
            stamp_flutter_web(base, "abc123-5")
            js = (base / "player.js").read_text()
            self.assertNotIn("full-line comment", js)
            self.assertIn("const url = 'https://example.com/a';", js)
            self.assertIn(r"/\/\/not-a-comment/", js)
            css = (base / "player.css").read_text()
            self.assertIn('"/* keep  me */"', css)
            self.assertIn('"Noto Sans Myanmar"', css)
            self.assertNotIn("gone", css)


if __name__ == "__main__":
    unittest.main()
