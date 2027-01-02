#!/usr/bin/env python3
"""Archive Aster for iOS. Export locally only with an explicitly supplied distribution identity."""
import argparse
from datetime import datetime, timezone
import hashlib
import os
from pathlib import Path
import platform
import plistlib
import re
import shutil
import subprocess
import tempfile
import uuid

ROOT = Path(__file__).resolve().parents[1]
IOS = ROOT
BUNDLE = "io.github.neoasterai.aster"


def metadata():
    text = (IOS / "project.yml").read_text()
    values = dict(re.findall(r"^\s+(MARKETING_VERSION|CURRENT_PROJECT_VERSION):\s*([^\s]+)", text, re.M))
    return values["MARKETING_VERSION"], values["CURRENT_PROJECT_VERSION"]


def read_profile(path):
    return plistlib.loads(subprocess.check_output(["security", "cms", "-D", "-i", path]))


def validate_profile(profile, team, digest, today):
    entitlements = profile["Entitlements"]
    if not re.fullmatch(r"[A-Z0-9]{10}", team) or team not in profile["TeamIdentifier"]:
        raise ValueError("Unexpected distribution team")
    identifiers = [prefix + "." + BUNDLE for prefix in profile["ApplicationIdentifierPrefix"]]
    if (entitlements.get("application-identifier") not in identifiers
            or entitlements.get("com.apple.developer.team-identifier") != team
            or entitlements.get("get-task-allow", False) or profile.get("ProvisionsAllDevices")
            or "ProvisionedDevices" in profile or "iOS" not in profile["Platform"]):
        raise ValueError("Expected an App Store provisioning profile for Aster")
    if not profile["CreationDate"] <= today < profile["ExpirationDate"]:
        raise ValueError("Inactive distribution profile")
    for cert in profile["DeveloperCertificates"]:
        if hashlib.sha256(cert).hexdigest() == digest:
            # Xcode uses the certificate's SHA-1 thumbprint as an identity selector.
            return hashlib.sha1(cert, usedforsecurity=False).hexdigest().upper()
    raise ValueError("Selected distribution certificate is not in this profile")


def export_options(team, profile_id, identity):
    return {"method": "app-store-connect", "destination": "export", "teamID": team,
            "signingStyle": "manual", "provisioningProfiles": {BUNDLE: str(uuid.UUID(profile_id)).upper()},
            "signingCertificate": identity, "manageAppVersionAndBuildNumber": False,
            "uploadSymbols": False}


def verify_metadata(info, version, build):
    schemes = [s for item in info.get("CFBundleURLTypes", []) for s in item.get("CFBundleURLSchemes", [])]
    if (info["CFBundleIdentifier"] != BUNDLE or info["CFBundleShortVersionString"] != version
            or str(info["CFBundleVersion"]) != build or info["CFBundleSupportedPlatforms"] != ["iPhoneOS"]
            or "aster" not in schemes):
        raise ValueError("Unexpected device application metadata")


def check_app(app, version, build, team, digest, profile_id):
    info = plistlib.loads((app / "Info.plist").read_bytes())
    verify_metadata(info, version, build)
    subprocess.run(["lipo", app / info["CFBundleExecutable"], "-verify_arch", "arm64"], check=True)
    if not team:
        return
    subprocess.run(["codesign", "--verify", "--strict", "--verbose=2", app], check=True)
    profile = read_profile(app / "embedded.mobileprovision")
    validate_profile(profile, team, digest, datetime.now(timezone.utc).replace(tzinfo=None))
    if uuid.UUID(profile["UUID"]) != uuid.UUID(profile_id):
        raise ValueError("Different provisioning profile in the exported app")
    with tempfile.TemporaryDirectory(dir=app.parent) as folder:
        subprocess.run(["codesign", "--display", "--extract-certificates", app], cwd=folder, check=True)
        leaf = (Path(folder) / "codesign0").read_bytes()
        if hashlib.sha256(leaf).hexdigest() != digest:
            raise ValueError("Unexpected distribution identity")


def archive(args, workspace):
    version, default_build = metadata()
    build = args.build or default_build
    if not re.fullmatch("[1-9][0-9]{0,8}", build):
        raise ValueError("Use a positive build number")
    digest = (args.certificate_sha256 or "").lower().replace(":", "")
    profile_id = None
    identity = None
    if args.unsigned_check:
        settings = ["CODE_SIGNING_ALLOWED=NO", "CODE_SIGNING_REQUIRED=NO"]
    else:
        profile = read_profile(args.profile.resolve(strict=True))
        identity = validate_profile(profile, args.team, digest, datetime.now(timezone.utc).replace(tzinfo=None))
        profile_id = str(uuid.UUID(profile["UUID"])).upper()
        settings = ["CODE_SIGN_STYLE=Manual", "CODE_SIGN_IDENTITY=" + identity,
                    "PROVISIONING_PROFILE_SPECIFIER=" + profile_id, "DEVELOPMENT_TEAM=" + args.team]
    project = workspace / "ios"
    project.mkdir()
    shutil.copy(IOS / "project.yml", project)
    for folder in ("Config", "Sources", "UITests"):
        shutil.copytree(IOS / folder, project / folder, ignore=shutil.ignore_patterns("LocalFixture.plist"))
    subprocess.run(["xcodegen", "generate"], check=True, cwd=project)
    output = workspace / "Aster.xcarchive"
    subprocess.run(["xcodebuild", "-quiet", "archive", "-project", "Aster.xcodeproj", "-scheme", "Aster",
                    "-configuration", "Release", "-destination", "generic/platform=iOS",
                    "-derivedDataPath", workspace / "DerivedData", "-archivePath", output,
                    "CURRENT_PROJECT_VERSION=" + build, *settings], cwd=project, check=True)
    app, = (output / "Products/Applications").glob("*.app")
    check_app(app, version, build, args.team, digest, profile_id)
    if args.unsigned_check:
        print("PASS: unsigned iPhoneOS ARM64 archive, bundle ID, version and build")
        return
    options = workspace / "ExportOptions.plist"
    options.write_bytes(plistlib.dumps(export_options(args.team, profile_id, identity)))
    export = workspace / "Export"
    subprocess.run(["xcodebuild", "-exportArchive", "-archivePath", output, "-exportOptionsPlist", options,
                    "-exportPath", export], cwd=project, check=True)
    ipa, = export.glob("*.ipa")
    unpacked = workspace / "unpacked"
    subprocess.run(["ditto", "-x", "-k", ipa, unpacked], check=True)
    packaged, = (unpacked / "Payload").glob("*.app")
    check_app(packaged, version, build, args.team, digest, profile_id)
    verified = workspace / "verified"
    verified.mkdir()
    output.rename(verified / output.name)
    ipa.rename(verified / "Aster.ipa")
    verified.rename(args.out)
    print("Verified local IPA and symbol archive in", args.out)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--unsigned-check", action="store_true")
    parser.add_argument("--team")
    parser.add_argument("--profile", type=Path, help="Already installed App Store distribution profile")
    parser.add_argument("--certificate-sha256")
    parser.add_argument("--build")
    parser.add_argument("--out", type=Path)
    args = parser.parse_args()
    signing = [args.team, args.profile, args.certificate_sha256, args.out]
    if args.unsigned_check and any(signing):
        parser.error("The unsigned check does not take signing credentials or keep packages")
    if not args.unsigned_check and not all(signing):
        parser.error("Signed export requires team, profile, certificate SHA-256 and a new output directory")
    if platform.system() != "Darwin":
        parser.error("Requires macOS and Xcode")
    if args.out and os.path.lexists(args.out):
        raise FileExistsError(args.out)
    parent = args.out.resolve().parent if args.out else ROOT / "target"
    parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=parent) as work:
        archive(args, Path(work))


if __name__ == "__main__":
    main()
