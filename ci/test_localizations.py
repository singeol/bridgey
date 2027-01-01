"""Check the catalogs independently of the phone's and Mac's display languages."""

from pathlib import Path
import json
import re
import unittest
from xml.etree import ElementTree

ROOT = Path(__file__).resolve().parents[1]
ANDROID = ROOT / "android/app/src/main/res"
MAC = ROOT / "macos/Resources"
LANGUAGES = {"en": "", "ru": "-ru", "es": "-es", "de": "-de", "fr": "-fr", "pt-BR": "-pt-rBR", "hi": "-hi"}


def android_strings(path):
    return [(e.attrib["name"], e.text) for e in ElementTree.parse(path).findall("string")]


def mac_strings(path):
    # This project uses one quoted key and value per line. Parse escapes and
    # retain duplicates, which a plist reader would otherwise collapse.
    entries = []
    for line in path.read_text(encoding="utf-8").splitlines():
        if line.strip() and not line.startswith("//"):
            key, value = line.removesuffix(";").split(" = ", 1)
            entries.append((json.loads(key), json.loads(value)))
    return entries


class LanguageTests(unittest.TestCase):
    def test_privacy_labels(self):
        for code, suffix in LANGUAGES.items():
            with self.subTest(language=code):
                phone = dict(android_strings(ANDROID / f"values{suffix}/strings.xml"))
                mac = dict(mac_strings(MAC / f"{code}.lproj/Localizable.strings"))
                self.assertEqual(phone["privacy_policy"], mac["ui.privacy_policy"])

    def compare(self, entries, base):
        self.assertEqual(len(entries), len(dict(entries)), "duplicate key")
        self.assertEqual(set(dict(entries)), set(base))
        for key, value in entries:
            self.assertTrue(value and value.strip(), key)
            def formats(text):
                return sorted(re.findall(r"%(?:[0-9]+\$)?(?:s|d|@|%)", text))
            self.assertEqual(formats(value), formats(base[key]), key)

    def test_android_strings(self):
        declared = ElementTree.parse(ANDROID / "xml/locales_config.xml")
        names = [e.attrib["{http://schemas.android.com/apk/res/android}name"] for e in declared.findall("locale")]
        self.assertCountEqual(names, LANGUAGES.keys())
        base = dict(android_strings(ANDROID / "values/strings.xml"))
        for code, suffix in LANGUAGES.items():
            with self.subTest(language=code):
                self.compare(android_strings(ANDROID / f"values{suffix}/strings.xml"), base)

    def test_mac_strings(self):
        self.assertEqual({p.stem for p in MAC.glob("*.lproj")}, set(LANGUAGES))
        for table in ("Localizable.strings", "InfoPlist.strings"):
            base = dict(mac_strings(MAC / "en.lproj" / table))
            for code in LANGUAGES:
                with self.subTest(table=table, language=code):
                    self.compare(mac_strings(MAC / f"{code}.lproj" / table), base)
        source = "\n".join(p.read_text() for p in (ROOT / "macos/Sources/BridgeyMac").glob("*.swift"))
        used = set(re.findall(r'(?:L10n\.(?:text|format)|\btext)\(\s*"((?:ui|status|welcome|drop|remote|feature)\.[^"]+)"', source))
        self.assertEqual(used, set(dict(mac_strings(MAC / "en.lproj/Localizable.strings"))))


if __name__ == "__main__":
    unittest.main()
