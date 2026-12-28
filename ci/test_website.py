"""Check the self-contained Pages site before it can ship."""

import json
from html.parser import HTMLParser
from pathlib import Path
import re
import unittest
from urllib.parse import urlsplit
from xml.etree import ElementTree

ROOT = Path(__file__).resolve().parents[1] / "website"


class Page(HTMLParser):
    def __init__(self, path):
        super().__init__()
        self.ids = []
        self.links = []
        self.path = path
        self.source = path.read_text(encoding="utf-8")
        self.feed(self.source)
        self.close()

    def handle_starttag(self, tag, attrs):
        values = dict(attrs)
        if "id" in values:
            self.ids.append(values["id"])
        for attr in ("href", "src"):
            if attr in values:
                self.links.append(values[attr])


class WebsiteTest(unittest.TestCase):
    def test_internal_links_and_metadata(self):
        pages = {path: Page(path) for path in ROOT.rglob("*.html")}
        sitemap = ElementTree.parse(ROOT / "sitemap.xml")
        urls = {node.text for node in sitemap.findall(".//{*}loc")}
        for path, page in pages.items():
            with self.subTest(page=path):
                self.assertEqual(len(page.ids), len(set(page.ids)))
                self.assertIn("https://bridgey.ai/" + str(path.relative_to(ROOT))[:-len("index.html")], urls)
                for data in re.findall(r'<script type="application/ld\+json">(.*?)</script>', page.source, re.S):
                    json.loads(data)
            for link in page.links:
                url = urlsplit(link)
                if url.scheme or url.netloc:
                    continue
                with self.subTest(page=path, link=link):
                    target = (path.parent / url.path).resolve() if url.path else path
                    self.assertTrue(target.is_file(), target)
                    if url.fragment:
                        self.assertIn(url.fragment, pages[target].ids)
        ElementTree.parse(ROOT / "assets/bay.svg")

    def test_screenshot_pairs(self):
        home = Page(ROOT / "index.html")
        names = re.findall(r'data-shot="([a-z0-9-]+)"', home.source)
        self.assertEqual(len(names), 6)
        self.assertEqual(len(set(names)), len(names))
        self.assertEqual(set(re.findall(r'data-mode="(.*?)"', home.source)), {"light", "dark"})
        for name in names:
            for mode in ("light", "dark"):
                path = f"assets/screens/{name}-{mode}.png"
                with self.subTest(path=path):
                    if mode == "dark":
                        self.assertIn(path, home.links)
                    header = (ROOT / path).read_bytes()[:24]
                    self.assertEqual(header[:8], bytes.fromhex("89504e470d0a1a0a"))
                    self.assertEqual(int.from_bytes(header[16:20], "big"), 1080)
                    self.assertEqual(int.from_bytes(header[20:24], "big"), 2340)

    def test_home_locales_cover_static_text_and_all_demos(self):
        import html

        home = Page(ROOT / "index.html")
        home_js = (ROOT / "home.js").read_text(encoding="utf-8")
        translations = (ROOT / "locales.js").read_text(encoding="utf-8")
        catalogs = json.loads(translations.split("const bridgeyLocales = ", 1)[1].strip().removesuffix(";"))
        options = set(re.findall(r'<option [^>]+value="([^"]+)"', home.source))
        self.assertEqual(options, {"en", "ru", "es", "de", "fr", "pt-BR", "hi"})
        self.assertEqual(set(catalogs), options - {"en"})
        required = {html.unescape(label) for label in re.findall(r' data-i18n(?!-)[^>]*>([^<]+)<', home.source)}
        required.update(re.findall(r'aria-label="([^"]+)" data-i18n-label', home.source))
        required.update(re.findall(r'\bt\("([^"]+)"\)', home_js))
        self.assertGreater(len(required), 110)
        for locale, dictionary in catalogs.items():
            with self.subTest(locale=locale):
                self.assertEqual(required, set(dictionary))
                self.assertTrue(all(value.strip() for value in dictionary.values()))
                self.assertTrue(dictionary["Demo · "].endswith(" "))

    def test_stable_downloads_match_metadata(self):
        home = Page(ROOT / "index.html")
        data = re.search(r'<script type="application/ld\+json">(.*?)</script>', home.source, re.S)
        version = json.loads(data[1])["@graph"][0]["softwareVersion"]
        self.assertRegex(version, r"^\d+\.\d+\.\d+$")
        for name in ("Bridgey-Android.apk", "Bridgey-macOS.dmg"):
            self.assertIn(f"https://github.com/singeol/bridgey/releases/download/v{version}/{name}", home.links)


if __name__ == "__main__":
    unittest.main()
