"""Check the download choices without hitting a store or opening a wallet."""

import json
import re
import unittest
from html import unescape
from html.parser import HTMLParser
from pathlib import Path
from urllib.parse import urlsplit


SITE = Path(__file__).resolve().parents[1] / "website"
COMMAND = "/institutions/"


class Page(HTMLParser):
    def __init__(self, path):
        super().__init__()
        self.ids = set()
        self.links = []
        self.source = path.read_text(encoding="utf-8")
        self.feed(self.source)
        self.body = self.source.split("<body>", 1)[1]

    def handle_starttag(self, tag, attrs):
        attrs = dict(attrs)
        if "id" in attrs:
            self.ids.add(attrs["id"])
        for key in ("href", "src", "poster"):
            if key in attrs:
                self.links.append(attrs[key])


class PlatformTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.pages = {
            "/" + path.relative_to(SITE).as_posix().removesuffix("index.html"): Page(path)
            for path in SITE.rglob("*.html")
        }

    def test_homepage_names_both_editions_before_the_first_screenshot(self):
        hero = self.pages["/"].body.split("<main", 1)[1].split("<img", 1)[0]
        copy = unescape(re.sub("<[^>]*>", " ", hero))
        self.assertRegex(copy, r"Desktop app\s+for macOS 14")
        self.assertRegex(copy, r"Command line\s+for Windows, Linux (and|&) macOS")
        self.assertIn('href="/institutions/"', hero)
        self.assertRegex(hero, r'href="https://dist\.zecbooks\.app/updates/[^"]+\.zip">Download for Mac</a>')

    def test_download_surfaces_do_not_strand_command_line_users(self):
        for route, page in self.pages.items():
            if route == COMMAND:
                continue
            with self.subTest(route=route):
                self.assertIn(COMMAND, page.links)
                self.assertIn("Windows", page.body)
                self.assertIn("Linux", page.body)
                self.assertNotIn("Ready for Mac?", page.body)
                for menu in re.findall(r'<div class="nav-(?:links|menu-panel)">(.*?)</div>', page.body, re.S):
                    self.assertIn('href="/institutions/"', menu)
        reader = self.pages["/guides/open-proof-pack-reader/"]
        self.assertIn(COMMAND + "#open", reader.links)
        self.assertNotIn("passphrase and ZecBooks for Mac", reader.source)

    def test_command_instructions_and_metadata(self):
        command = self.pages[COMMAND]
        self.assertIn("cargo install --locked --path rust/zecbooks-cli\nzecbooks --help", command.body)
        self.assertIn("zecbooks open --pack year.sanebooks --passphrase-file pass.txt", command.body)
        self.assertIn("Sign in to GitHub", command.body)
        self.assertIn("downloads expire", command.body)
        for route in ["/", COMMAND]:
            raw = re.findall(r'<script type="application/ld\+json">(.*?)</script>', self.pages[route].source, re.S)
            app, = [obj for obj in map(json.loads, raw) if obj.get("@type") == "SoftwareApplication"]
            if route == COMMAND:
                self.assertEqual(set(app["operatingSystem"]), {"Windows", "Linux", "macOS"})
                self.assertNotIn("downloadUrl", app)
            else:
                self.assertEqual(app["operatingSystem"], "macOS 14 or later")

    def test_internal_links_and_legacy_screenshot_urls(self):
        for route, page in self.pages.items():
            for link in page.links:
                url = urlsplit(link)
                if url.scheme or url.netloc:
                    continue
                target = url.path or route
                with self.subTest(route=route, target=link):
                    if target in self.pages:
                        if url.fragment:
                            self.assertIn(url.fragment, self.pages[target].ids)
                    else:
                        self.assertTrue((SITE / target.lstrip("/")).is_file())
        redirects = (SITE / "_redirects").read_text().splitlines()
        for name in ("ledger", "pack", "share", "reader", "welcome"):
            source = "/images/shot-" + name
            self.assertIn(f"{source}.png {source}.webp 200", redirects)
            self.assertTrue((SITE / "images" / f"shot-{name}.webp").is_file())


if __name__ == "__main__":
    unittest.main()
