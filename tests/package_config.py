#!/usr/bin/env python3
"""Offline iOS metadata and provisioning policy guards. No signing identities required."""
import argparse
from copy import deepcopy
from datetime import datetime, timedelta
import hashlib
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
from ios_archive import BUNDLE, archive, export_options, metadata, validate_profile, verify_metadata


class PackageConfig(unittest.TestCase):
    def test_ipa_metadata(self):
        version, build = metadata()
        app = dict(CFBundleIdentifier=BUNDLE, CFBundleShortVersionString=version,
                   CFBundleVersion=build, CFBundleSupportedPlatforms=["iPhoneOS"],
                   CFBundleURLTypes=[{"CFBundleURLSchemes": ["aster"]}])
        verify_metadata(app, version, build)
        for field, value in (("CFBundleIdentifier", "other"), ("CFBundleShortVersionString", "1.2.3-test"),
                             ("CFBundleVersion", "incorrect"), ("CFBundleSupportedPlatforms", ["iPhoneSimulator"]),
                             ("CFBundleURLTypes", []), ("CFBundleURLTypes", [{"CFBundleURLSchemes": ["other"]}])):
            with self.assertRaises(ValueError):
                verify_metadata({**app, field: value}, version, build)

    def test_source_info_plist_registers_pair_scheme(self):
        plist_path = ROOT / "Config" / "Info.plist"
        project = (ROOT / "project.yml").read_text()
        self.assertIn(f"INFOPLIST_FILE: {plist_path.relative_to(ROOT)}", project)
        info = plistlib.loads(plist_path.read_bytes())
        schemes = [s for item in info["CFBundleURLTypes"] for s in item["CFBundleURLSchemes"]]
        self.assertIn("aster", schemes)

    def test_archive_stages_and_verifies_info_plist(self):
        version, _default_build = metadata()
        build = "42"

        def fake_run(cmd, cwd=None, **_kwargs):
            if "archive" in cmd and "xcodebuild" in cmd:
                project = Path(cwd)
                self.assertTrue((project / "Config" / "Info.plist").is_file())
                output = Path(cmd[cmd.index("-archivePath") + 1])
                app = output / "Products" / "Applications" / "Aster.app"
                app.mkdir(parents=True)
                (app / "Info.plist").write_bytes(plistlib.dumps(dict(
                    CFBundleIdentifier=BUNDLE, CFBundleShortVersionString=version,
                    CFBundleVersion=build, CFBundleSupportedPlatforms=["iPhoneOS"],
                    CFBundleExecutable="Aster",
                    CFBundleURLTypes=[{"CFBundleURLSchemes": ["aster"]}])))
            return subprocess.CompletedProcess(cmd, 0)

        with tempfile.TemporaryDirectory() as tmp, patch("subprocess.run", side_effect=fake_run):
            archive(argparse.Namespace(build=build, unsigned_check=True, team=None,
                                           certificate_sha256=None),
                    Path(tmp))

    def test_distribution_policy(self):
        team = "ABCD123456"
        now = datetime(2026, 1, 1)
        cert = b"example for profile matching only"
        digest = hashlib.sha256(cert).hexdigest()
        profile = {"Entitlements": {"application-identifier": team + "." + BUNDLE,
                                    "com.apple.developer.team-identifier": team, "get-task-allow": False},
                   "TeamIdentifier": [team], "ApplicationIdentifierPrefix": [team], "Platform": ["iOS"],
                   "CreationDate": now, "ExpirationDate": now + timedelta(days=1), "DeveloperCertificates": [cert]}
        identity = validate_profile(profile, team, digest, now)
        self.assertEqual(len(identity), 40)
        for field, value in (("Platform", ["macOS"]), ("ExpirationDate", now),
                             ("CreationDate", now + timedelta(seconds=1)), ("ProvisionsAllDevices", True),
                             ("ProvisionedDevices", ["device"]), ("TeamIdentifier", ["DIFFERENT"]),
                             ("DeveloperCertificates", [b"wrong"])):
            with self.assertRaises(ValueError):
                validate_profile({**profile, field: value}, team, digest, now)
        for field, value in (("application-identifier", team + ".*"), ("get-task-allow", True),
                             ("com.apple.developer.team-identifier", "OTHER")):
            other = deepcopy(profile)
            other["Entitlements"][field] = value
            with self.assertRaises(ValueError):
                validate_profile(other, team, digest, now)
        options = export_options(team, "dfa470cb-14c5-4443-bdb7-b6b906148e6a", identity)
        self.assertEqual(options["destination"], "export")
        self.assertFalse(options["manageAppVersionAndBuildNumber"])
        self.assertEqual(set(options["provisioningProfiles"]), {BUNDLE})


if __name__ == "__main__":
    unittest.main()
