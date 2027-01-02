"""Check the self-contained Pages site before it can ship."""

import csv
import hashlib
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
        self.options = set()
        self.links = []
        self.path = path
        self.source = path.read_text(encoding="utf-8")
        self.feed(self.source)
        self.close()

    def handle_starttag(self, tag, attrs):
        values = dict(attrs)
        if tag == "option" and "value" in values:
            self.options.add(values["value"])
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
                if path in (ROOT / "pair/index.html", ROOT / "testing/mac/index.html"):
                    self.assertIn('name="robots" content="noindex,nofollow"', page.source)
                    self.assertNotIn("https://bridgey.ai/" + str(path.parent.relative_to(ROOT)) + "/", urls)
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

    def test_mac_companion_download(self):
        page = Page(ROOT / "testing/mac/index.html")
        downloads = [link for link in page.links if link.endswith(".dmg")]
        home = Page(ROOT / "index.html")
        self.assertIn(downloads[0], home.links)
        self.assertEqual(downloads[0], "https://github.com/singeol/bridgey/releases/download/v0.11.0/Bridgey-macOS.dmg")
        self.assertIn("Bridgey 0.11.0 (build 68)", page.source)
        self.assertIn("shasum -a 256 Bridgey-macOS.dmg", page.source)
        self.assertRegex(page.source, r"Bridgey-macOS\.dmg</code>\s*<samp>[a-f0-9]{64}</samp>")
        self.assertEqual(downloads[1:], ["Bridgey-macOS-48.dmg", "Bridgey-macOS-47.dmg"])
        for link in downloads[1:]:
            with self.subTest(download=link):
                dmg = page.path.parent / link
                self.assertIn(f"shasum -a 256 {dmg.name}", page.source)
                self.assertIn(f"<samp>{hashlib.sha256(dmg.read_bytes()).hexdigest()}</samp>", page.source)

    def test_benchmark_samples_and_release(self):
        page = Page(ROOT / "benchmarks/index.html")
        self.assertIn("loopback.csv", page.links)
        with (page.path.parent / "loopback.csv").open(newline="") as file:
            rows = list(csv.DictReader(file))
        expected = {(build, profile, direction, str(run))
                    for build in ("56", "57", "68")
                    for profile in ("lanFiles", "bluetoothFiles", "relayExtended")
                    for direction in ("android-mac", "mac-android")
                    for run in range(1, 6)}
        self.assertEqual(len(rows), len(expected))
        self.assertEqual({(r["build"], r["profile"], r["direction"], r["run"]) for r in rows}, expected)
        for row in rows:
            self.assertEqual(int(row["payload_bytes"]), 2097152)
            self.assertGreater(int(row["elapsed_ns"]), 0)
            self.assertGreater(int(row["sender_bytes"]), int(row["payload_bytes"]))

    def test_repository_and_site_cross_links(self):
        repo = ROOT.parent
        for path in [repo / "README.md", repo / "CONTRIBUTING.md", *sorted((repo / "docs").glob("*.md"))]:
            source = path.read_text(encoding="utf-8")
            links = re.findall(r'\]\(([^ )]+)\)|<img [^>]*src="([^"]+)"', source)
            for markdown, image in links:
                url = urlsplit(markdown or image)
                with self.subTest(path=path, link=url.geturl()):
                    if url.netloc == "bridgey.ai":
                        target = ROOT / url.path.lstrip("/")
                        if target.is_dir():
                            target /= "index.html"
                        self.assertTrue(target.is_file(), target)
                        if url.fragment:
                            self.assertIn(url.fragment, Page(target).ids)
                    elif not url.scheme and not url.netloc and url.path:
                        self.assertTrue((path.parent / url.path).exists(), url.path)
        for path in ROOT.rglob("*.html"):
            for link in Page(path).links:
                for kind in ("blob", "tree"):
                    prefix = f"https://github.com/singeol/bridgey/{kind}/main/"
                    if link.startswith(prefix):
                        self.assertTrue((repo / urlsplit(link).path.split("/main/", 1)[1]).exists(), link)

    def test_flag_picker_covers_all_translated_pages(self):
        flags = ElementTree.parse(ROOT / "assets/flags.svg")
        codes = [group.get("id") for group in flags.findall("./{*}g")]
        css = (ROOT / "home.css").read_text(encoding="utf-8")
        for index, code in enumerate(codes):
            self.assertIn(f'html[lang="{code}"] .language {{--flag-y:{-16 * index}px}}', css)
        for name in ("index.html", "privacy/index.html", "testing/index.html"):
            page = Page(ROOT / name)
            self.assertIn('class="language"', page.source)
            self.assertEqual(page.options, set(codes))

    def test_hero_and_social_preview(self):
        home = Page(ROOT / "index.html")
        previews = re.findall(r'data-preview="(.*?)"', home.source)
        panels = re.findall(r'data-panel="(.*?)"', home.source)
        self.assertEqual(previews, panels)
        self.assertEqual(len(set(previews)), 3)
        self.assertTrue(set(previews) <= set(re.findall(r'data-shot="(.*?)"', home.source)))
        image = ROOT / "assets/bridgey-preview.png"
        self.assertIn("website/assets/bridgey-preview.png", (ROOT.parent / "README.md").read_text())
        self.assertLess(image.stat().st_size, 1_000_000)
        self.assertEqual(image.read_bytes()[16:24], bytes.fromhex("0000050000000280"))
        for path in ROOT.rglob("index.html"):
            if path.parent.name != "pair":
                self.assertIn('property="og:image" content="https://bridgey.ai/assets/bridgey-preview.png"', Page(path).source)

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
        options = home.options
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

    def test_localized_screens_and_guides(self):
        from urllib.parse import parse_qs

        home = Page(ROOT / "index.html")
        locales = home.options
        names = re.findall(r'data-shot="([a-z0-9-]+)"', home.source)
        self.assertIn("testing/index.html", home.links)
        seen = set()
        for code in locales:
            folder = ROOT / "assets/screens"
            if code != "en":
                folder /= code
            for name in names:
                for mode in ("light", "dark"):
                    data = (folder / f"{name}-{mode}.png").read_bytes()
                    self.assertEqual(data[16:26], bytes.fromhex("00000438000009240802"))
                    self.assertTrue(data not in seen, f'duplicate screenshot {code} {name} {mode}')
                    seen.add(data)

        for section in ("privacy", "testing"):
            page = Page(ROOT / section / "index.html")
            self.assertEqual(page.options, locales)
            blocks = re.findall(r'<section id="([^"]+)" lang="\1".*?>(.*?)</section>', page.source, re.S)
            self.assertEqual({code for code, _ in blocks}, locales)
            for code, block in blocks:
                with self.subTest(section=section, lang=code):
                    self.assertIn("<h1>", block)
                    self.assertIn("mailto:support@bridgey.ai", block)
                    if section == "privacy":
                        for text in ("SECURITY.md", "47", "48", "15", "Google Play", "GitHub", "HTTPS",
                                     "0.11.0", "Accessibility", "MediaProjection", "ML-KEM-768",
                                     "Control-Option-Escape", "500", "30"):
                            self.assertIn(text, block)
                        self.assertIn("security/advisories/new", block)
                    else:
                        self.assertIn(f"privacy/index.html#{code}", block)
                        for text in ("14", "QR", "Bluetooth", "Google"):
                            self.assertIn(text, block)
                        invitation = re.search(r'href="(mailto:[^"]+)"', block)[1]
                        url = urlsplit(invitation.replace("&amp;", "&"))
                        self.assertEqual(url.path, "support@bridgey.ai")
                        fields = parse_qs(url.query)
                        self.assertIn(code, fields["subject"][0])
                        self.assertIn("Bridgey", fields["body"][0])
                        self.assertNotIn("play.google.com/apps/testing", block)

    def test_stable_downloads_match_metadata(self):
        home = Page(ROOT / "index.html")
        data = re.search(r'<script type="application/ld\+json">(.*?)</script>', home.source, re.S)
        version = json.loads(data[1])["@graph"][0]["softwareVersion"]
        self.assertRegex(version, r"^\d+\.\d+\.\d+$")
        for name in ("Bridgey-Android.apk", "Bridgey-macOS.dmg"):
            self.assertIn(f"https://github.com/singeol/bridgey/releases/download/v{version}/{name}", home.links)


if __name__ == "__main__":
    unittest.main()
