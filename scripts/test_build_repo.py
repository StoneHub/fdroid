"""Offline index-v2 checks using the same fdroidserver as build-repo.yml."""

import unittest
from contextlib import chdir
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch

from fdroidserver import common, index, metadata, update

from build_repo import write_app_metadata


class StoreListingTest(unittest.TestCase):
    def render(self, files):
        spec = {
            "id": "org.example.app",
            "name": "Fallback",
            "summary": "Fallback summary",
            "license": "MIT",
            "public_source": False,
        }
        with TemporaryDirectory() as tmp, chdir(tmp), patch.object(update, "config", common.default_config):
            root = Path("metadata")
            root.mkdir()
            for name, text in files.items():
                path = root / spec["id"] / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(text)
            write_app_metadata(spec, [3, 2, 1], root)
            app = metadata.parse_metadata(root / "org.example.app.yml")
            app["CurrentVersionCode"] = 3
            update.insert_localized_app_metadata({app.id: app})
            apk = {"apkName": "test.apk", "size": 1, "hashType": "sha256", "hash": "0" * 64}
            versions = [index.convert_version(dict(apk, versionCode=i), app, "repo") for i in (1, 2, 3)]
            return index.package_metadata(app, "repo"), versions

    def test_fastlane_text_and_notes_by_version(self):
        listing, versions = self.render({
            "en-US/title.txt": "Store name\n",
            "en-US/short_description.txt": "Store summary\n",
            "en-US/changelogs/1.txt": "First",
            "en-US/changelogs/3.txt": "Third",
            "fr-FR/changelogs/3.txt": "Troisième",
        })
        self.assertEqual(listing["name"], {"en-US": "Store name"})
        self.assertEqual(listing["summary"], {"en-US": "Store summary"})
        self.assertEqual(versions[0]["whatsNew"], {"en-US": "First"})
        self.assertNotIn("whatsNew", versions[1])
        self.assertEqual(versions[2]["whatsNew"], {"en-US": "Third", "fr-FR": "Troisième"})

    def test_missing_or_blank_fields_keep_fallbacks_and_translations(self):
        listing, _ = self.render({"en-US/title.txt": "\n", "fr-FR/short_description.txt": "Résumé"})
        self.assertEqual(listing["name"], {"en-US": "Fallback"})
        self.assertEqual(listing["summary"], {"en-US": "Fallback summary", "fr-FR": "Résumé"})
        self.assertNotIn("sourceCode", listing)

    def test_partial_listing_uses_fallback_for_missing_field_only(self):
        listing, _ = self.render({"en-US/summary.txt": "Existing summary"})
        self.assertEqual(listing["name"], {"en-US": "Fallback"})
        self.assertEqual(listing["summary"], {"en-US": "Existing summary"})
