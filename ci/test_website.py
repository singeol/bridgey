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
    def test_benchmark_metrics_and_reproducibility(self):
        page = Page(ROOT / "benchmarks/index.html")
        for metric in ("speed", "time", "traffic"):
            self.assertIn(metric, page.ids)
            self.assertIn(f'for="{metric}"', page.source)
            self.assertEqual(page.source.count(f'class="metric-{metric}"'), 12)
        self.assertIn("loopback.csv", page.links)
        self.assertTrue(any(re.fullmatch(
            r"https://github\.com/singeol/bridgey/blob/[a-f0-9]{40}/docs/benchmarks\.md", link
        ) for link in page.links))

    def test_internal_links_and_metadata(self):
        pages = {path: Page(path) for path in ROOT.rglob("*.html")}
        sitemap = ElementTree.parse(ROOT / "sitemap.xml")
        urls = {node.text for node in sitemap.findall(".//{*}loc")}
        for path, page in pages.items():
            with self.subTest(page=path):
                self.assertEqual(len(page.ids), len(set(page.ids)))
                if path == ROOT / "pair/index.html":
                    self.assertIn('name="robots" content="noindex,nofollow"', page.source)
                else:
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

    def test_stable_downloads_match_metadata(self):
        home = Page(ROOT / "index.html")
        data = re.search(r'<script type="application/ld\+json">(.*?)</script>', home.source, re.S)
        version = json.loads(data[1])["@graph"][0]["softwareVersion"]
        self.assertRegex(version, r"^\d+\.\d+\.\d+$")
        for name in ("Bridgey-Android.apk", "Bridgey-macOS.dmg"):
            self.assertIn(f"https://github.com/singeol/bridgey/releases/download/v{version}/{name}", home.links)


if __name__ == "__main__":
    unittest.main()
