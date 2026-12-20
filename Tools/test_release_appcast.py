"""Exercise the release feeds offline with real Sparkle tools and disposable fixtures."""

import base64
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import patch
import xml.etree.ElementTree as ET

import release_appcast as feed

SPARKLE = Path(__file__).resolve().parents[1] / ".build/artifacts/sparkle/Sparkle"
EMPTY_FEED = (
    '<?xml version="1.0" encoding="utf-8"?>'
    '<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" version="2.0">'
    '<channel><title>Seven</title></channel></rss>'
)


class ReleaseFeedTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        key = self.root / "fixture"
        key.write_bytes(base64.b64encode(os.urandom(32)))
        self.tools = SPARKLE / "bin"
        self.signer = [self.tools / "sign_update", "--ed-key-file", key]
        self.sparkle_source = next((SPARKLE / "Sparkle.xcframework").glob("macos-*/Sparkle.framework"))
        self.xml = self.root / "appcast.xml"
        self.output = self.root / "new.xml"
        self.xml.write_text(EMPTY_FEED)
        self.archive = self.make_archive("2.0", "20", arch="universal")

    def make_archive(self, version, build, arch="universal", mode=0o755, feed_url=None, archive_arch_name=None):
        folder = self.root / ("v" + version)
        stage = self.root / f"stage-{version}-{build}-{arch}-{archive_arch_name or arch}"
        if stage.exists():
            shutil.rmtree(stage)
        app = stage / "Seven.app"
        mac = app / "Contents/MacOS"
        mac.mkdir(parents=True)
        resolved_feed = feed_url or f"https://example.test{feed.feed_suffix(arch)}"
        info = dict(
            CFBundleIdentifier="com.crissun.seven",
            CFBundleExecutable="Seven",
            CFBundlePackageType="APPL",
            CFBundleVersion=build,
            CFBundleShortVersionString=version,
            SUFeedURL=resolved_feed,
        )
        (app / "Contents/Info.plist").write_bytes(plistlib.dumps(info))

        autoupdate = self.sparkle_source / "Versions/Current/Autoupdate"
        binary = mac / "Seven"
        framework = app / "Contents/Frameworks/Sparkle.framework"
        if arch == "universal":
            shutil.copyfile(autoupdate, binary)
            shutil.copytree(self.sparkle_source, framework, symlinks=True)
        else:
            feed.run("/usr/bin/xcrun", "lipo", "-thin", arch, autoupdate, "-output", binary)
            feed.run("/usr/bin/ditto", "--arch", arch, self.sparkle_source, framework)
        binary.chmod(0o755)
        (framework / "Sparkle").chmod(mode)
        feed.run("/usr/bin/codesign", "--force", "--deep", "--sign", "-", app)
        folder.mkdir(parents=True, exist_ok=True)
        zip_path = folder / feed.archive_name(version, archive_arch_name or arch)
        feed.run("/usr/bin/ditto", "-c", "-k", "--keepParent", app, zip_path)
        shutil.rmtree(stage)
        return zip_path

    def add_source(self, xml_path, version, build, arch="universal", mode=0o755):
        path = self.make_archive(version, build, arch=arch, mode=mode)
        tree = ET.parse(xml_path)
        item = ET.SubElement(tree.find("channel"), "item")
        ET.SubElement(item, feed.S + "version").text = build
        ET.SubElement(item, feed.S + "shortVersionString").text = version
        attrs = feed.enclosure(path, feed.sign(self.signer, path))
        attrs["url"] = f"{feed.RELEASES}/download/v{version}/{path.name}"
        ET.SubElement(item, "enclosure", attrs)
        tree.write(xml_path)
        return path

    def generate(self, xml_path=None, output_path=None, archive=None, version="2.0", build="20",
                 arch="universal", reference_feeds=(), forbid_populated_feeds=()):
        xml_path = xml_path or self.xml
        output_path = output_path or self.output
        archive = archive or self.archive
        feed.generate(
            xml_path, output_path, self.root, archive, version, build, "14.0",
            self.tools, self.signer, arch=arch,
            reference_feeds=reference_feeds,
            forbid_populated_feeds=forbid_populated_feeds,
        )
        return ET.parse(output_path).findall("channel/item")

    def test_delta_uses_build_number_and_keeps_full_update(self):
        self.add_source(self.xml, "1.2", "12")
        self.add_source(self.xml, "1.3", "13", mode=0o700)
        newest, *old = self.generate()
        self.assertEqual(len(old), 2)
        self.assertEqual(newest.findtext(feed.S + "version"), "20")
        deltas = newest.findall(feed.S + "deltas/enclosure")
        self.assertEqual([d.get(feed.S + "deltaFrom") for d in deltas], ["12"])
        for entry, name in [(newest.find("enclosure"), "Seven-2.0.zip"),
                            (deltas[0], "Seven-2.0-from-12.delta")]:
            self.assertEqual(entry.get("url"), f"{feed.RELEASES}/download/v2.0/{name}")
            path = self.archive.parent / name
            self.assertEqual(entry.get("length"), str(path.stat().st_size))
            feed.verify(self.signer, path, entry.get(feed.S + "edSignature"))

    def test_missing_archive_leaves_full_update_only(self):
        self.add_source(self.xml, "1.2", "12").unlink()
        item = self.generate()[0]
        self.assertIsNotNone(item.find("enclosure"))
        self.assertIsNone(item.find(feed.S + "deltas"))

    def test_corrupt_base_cannot_be_used_for_a_signed_patch(self):
        path = self.add_source(self.xml, "1.2", "12")
        with path.open("r+b") as archive:
            archive.write(b"bad")
        with self.assertRaises(subprocess.CalledProcessError) as result:
            self.generate()
        self.assertIn("--verify", result.exception.cmd)
        self.assertFalse(self.output.exists())
        self.assertFalse(list(self.archive.parent.glob("*.delta")))

    def test_oversized_patch_is_not_published(self):
        self.add_source(self.xml, "1.2", "12")
        run = feed.run

        def oversized(*args):
            if args[:2] == (self.tools / "BinaryDelta", "create"):
                args[-1].write_bytes(bytes(self.archive.stat().st_size))
                return ""
            return run(*args)

        with patch.object(feed, "run", side_effect=oversized):
            item = self.generate()[0]
        self.assertIsNotNone(item.find("enclosure"))
        self.assertIsNone(item.find(feed.S + "deltas"))
        self.assertFalse(list(self.archive.parent.glob("*.delta")))

    def test_reused_build_is_rejected(self):
        self.add_source(self.xml, "1.8", "20")
        with self.assertRaises(ValueError):
            self.generate()
        self.assertFalse(self.output.exists())

    def test_split_arch_feeds_generate_same_arch_deltas_and_isolate_architectures(self):
        self.add_source(self.xml, "1.9", "19", arch="universal")
        for arch in ("arm64", "x86_64"):
            arch_feed = self.root / f"appcast-{arch}.xml"
            arch_feed.write_text(EMPTY_FEED)
            first_zip = self.make_archive("2.1", "21", arch=arch)
            first_out = self.root / f"out-{arch}-1.xml"
            items = self.generate(
                xml_path=arch_feed, output_path=first_out, archive=first_zip,
                version="2.1", build="21", arch=arch, reference_feeds=(self.xml,),
            )
            self.assertEqual(len(items), 1)
            self.assertEqual(items[0].find("enclosure").get("url"),
                             f"{feed.RELEASES}/download/v2.1/Seven-2.1-{arch}.zip")
            self.assertIsNone(items[0].find(feed.S + "deltas"))

            second_zip = self.make_archive("2.2", "22", arch=arch)
            second_out = self.root / f"out-{arch}-2.xml"
            items = self.generate(
                xml_path=first_out, output_path=second_out, archive=second_zip,
                version="2.2", build="22", arch=arch, reference_feeds=(self.xml,),
            )
            self.assertEqual(len(items), 2)
            newest = items[0]
            deltas = newest.findall(feed.S + "deltas/enclosure")
            self.assertEqual([d.get(feed.S + "deltaFrom") for d in deltas], ["21"])
            delta_name = f"Seven-2.2-{arch}-from-21.delta"
            self.assertEqual(deltas[0].get("url"), f"{feed.RELEASES}/download/v2.2/{delta_name}")
            delta_path = second_zip.parent / delta_name
            feed.verify(self.signer, delta_path, deltas[0].get(feed.S + "edSignature"))

    def test_split_release_must_exceed_legacy_universal_build(self):
        self.add_source(self.xml, "2.0", "20", arch="universal")
        arm_feed = self.root / "appcast-arm64.xml"
        arm_feed.write_text(EMPTY_FEED)
        arm_zip = self.make_archive("2.0.1", "20", arch="arm64")
        with self.assertRaises(ValueError):
            self.generate(
                xml_path=arm_feed, output_path=self.root / "out-arm64.xml", archive=arm_zip,
                version="2.0.1", build="20", arch="arm64", reference_feeds=(self.xml,),
            )

    def test_split_release_requires_transition_build_in_legacy_feed(self):
        self.add_source(self.xml, "0.20.6", "86", arch="universal")
        arm_feed = self.root / "appcast-arm64.xml"
        arm_feed.write_text(EMPTY_FEED)
        with self.assertRaises(ValueError):
            feed.validate_release_version(
                arm_feed, "0.21.0", "87", "arm64",
                reference_feeds=(self.xml,), min_reference_build=87,
            )
        self.add_source(self.xml, "0.21.0", "87", arch="universal")
        feed.validate_release_version(
            arm_feed, "0.21.1", "88", "arm64",
            reference_feeds=(self.xml,), min_reference_build=87,
        )

    def test_transition_release_rejected_after_split_feed_is_populated(self):
        arm_feed = self.root / "appcast-arm64.xml"
        arm_feed.write_text(EMPTY_FEED)
        self.add_source(arm_feed, "2.1", "21", arch="arm64")
        universal_zip = self.make_archive("2.2", "22", arch="universal")
        with self.assertRaises(ValueError):
            self.generate(
                xml_path=self.xml, output_path=self.output, archive=universal_zip,
                version="2.2", build="22", arch="universal",
                forbid_populated_feeds=(arm_feed,),
            )

    def test_mismatched_binary_arch_or_feed_url_is_rejected(self):
        arm_feed = self.root / "appcast-arm64.xml"
        arm_feed.write_text(EMPTY_FEED)

        wrong_binary = self.make_archive(
            "2.1", "21", arch="x86_64",
            feed_url="https://example.test/appcast-arm64.xml",
            archive_arch_name="arm64",
        )
        with self.assertRaises(ValueError):
            self.generate(
                xml_path=arm_feed, output_path=self.root / "out-wrong-bin.xml", archive=wrong_binary,
                version="2.1", build="21", arch="arm64",
            )

        wrong_feed = self.make_archive(
            "2.2", "22", arch="arm64",
            feed_url="https://example.test/appcast.xml",
        )
        with self.assertRaises(ValueError):
            self.generate(
                xml_path=arm_feed, output_path=self.root / "out-wrong-feed.xml", archive=wrong_feed,
                version="2.2", build="22", arch="arm64",
            )

    def test_mismatched_historical_enclosure_name_is_skipped_for_delta(self):
        arm_feed = self.root / "appcast-arm64.xml"
        arm_feed.write_text(EMPTY_FEED)
        self.add_source(arm_feed, "1.9", "19", arch="universal")
        arm_zip = self.make_archive("2.1", "21", arch="arm64")
        items = self.generate(
            xml_path=arm_feed, output_path=self.root / "out-skip.xml", archive=arm_zip,
            version="2.1", build="21", arch="arm64",
        )
        self.assertIsNone(items[0].find(feed.S + "deltas"))


if __name__ == "__main__":
    unittest.main()
