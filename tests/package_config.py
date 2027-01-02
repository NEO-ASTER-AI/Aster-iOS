#!/usr/bin/env python3
"""Offline iOS metadata and provisioning policy guards. No signing identities required."""
from copy import deepcopy
from datetime import datetime, timedelta
import hashlib
from pathlib import Path
import plistlib
import sys
import unittest

ROOT = Path(__file__).resolve().parents[1]

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
from ios_archive import BUNDLE, export_options, metadata, validate_profile, verify_metadata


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
