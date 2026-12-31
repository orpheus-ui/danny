#!/usr/bin/env python3
"""Sign a verified main release ZIP locally, or verify its signed appcast offline.

Run scripts/sign-update.py sign|verify PATH/TO/Danny-X.Y.Z.zip EXPECTED_BUILD.
Use the reviewed main checkout and the build number from the release workflow.
Keep its SHA256SUMS.txt beside the ZIP. A matching checksum alone cannot prove
where an archive came from. Only sign reads the Sparkle key from Keychain.
"""

import argparse
import hashlib
import os
import plistlib
import re
import shutil
import stat
import subprocess
import tempfile
import xml.etree.ElementTree as XML
import zipfile
from pathlib import Path, PurePosixPath

ROOT = Path(__file__).resolve().parents[1]
BUNDLE = "app.danny.desktop"
SIGNATURE = rb"[A-Za-z0-9+/]{86}=="


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def setting(name):
    values = re.findall(rf'^ *{name}: "([^"\n]+)"$', (ROOT / "project.yml").read_text(), re.M)
    require(len(values) == 1, f"Expected one {name} in project.yml")
    return values[0]


def check_archive(archive, work, version, build, key):
    # Reject extra payloads and escaping links before letting ditto restore metadata.
    with zipfile.ZipFile(archive) as package:
        for entry in package.infolist():
            name = PurePosixPath(entry.filename)
            app = entry.filename.startswith("Danny.app/")
            metadata = entry.filename.startswith("__MACOSX/") and (entry.is_dir() or name.name.startswith("._"))
            require((app or metadata) and ".." not in name.parts, "Unexpected ZIP layout")
            if stat.S_ISLNK(entry.external_attr >> 16):
                target = PurePosixPath(package.read(entry).decode())
                require(app and not target.is_absolute() and ".." not in target.parts, "Unsafe app link")
    unpacked = work / "unpacked"
    subprocess.run(["/usr/bin/ditto", "-x", "-k", archive, unpacked], check=True)
    app = unpacked / "Danny.app"
    require(list(unpacked.iterdir()) == [app] and not app.is_symlink(), "Expected only Danny.app")
    subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", app], check=True)
    with (app / "Contents/Info.plist").open("rb") as file:
        info = plistlib.load(file)
    expected = {
        "CFBundleIdentifier": BUNDLE, "CFBundleVersion": build, "CFBundleShortVersionString": version,
        "LSMinimumSystemVersion": "26.0", "SUPublicEDKey": key, "SUFeedURL": setting("SUFeedURL"),
        "SURequireSignedFeed": True, "SURequireFeedBundleIdentifier": True,
        "SUVerifyUpdateBeforeExtraction": True, "SUAllowsKeyRotationBeforeExtraction": False,
    }
    for name, value in expected.items():
        require(info.get(name) == value, f"Unexpected {name} in Danny.app")


def appcast(version, build, size, signature):
    url = f"https://github.com/orpheus-ui/danny/releases/download/v{version}/Danny-{version}.zip"
    return f"""<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Danny</title>
    <sparkle:bundleIdentifier>{BUNDLE}</sparkle:bundleIdentifier>
    <item>
      <title>Danny {version}</title>
      <sparkle:version>{build}</sparkle:version>
      <sparkle:shortVersionString>{version}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>26.0</sparkle:minimumSystemVersion>
      <enclosure url="{url}" length="{size}" type="application/octet-stream" sparkle:edSignature="{signature}"/>
    </item>
  </channel>
</rss>
"""


def verify(feed, archive, version, build, key):
    data = feed.read_bytes()
    trailer = re.search(rb"<!-- sparkle-signatures:\nedSignature: (" + SIGNATURE + rb")\nlength: (\d+)\n-->\n?\Z", data)
    require(trailer and int(trailer[2]) == trailer.start(), "Missing or invalid Sparkle signature block")
    content = data[:trailer.start()]
    enclosure = re.search(rb'sparkle:edSignature="(' + SIGNATURE + rb')"', content)
    require(enclosure, "Missing archive signature")
    # Verify the exact signed bytes before parsing XML. Sparkle reserializes the
    # original feed, so compare the complete XML structure after verification.
    with tempfile.NamedTemporaryFile(dir=archive.parent, suffix=".xml") as payload:
        payload.write(content)
        payload.flush()
        result = subprocess.run([
            "/usr/bin/swift", ROOT / "scripts/verify-update.swift", key,
            archive, enclosure[1].decode(), payload.name, trailer[1].decode(),
        ], text=True, stdout=subprocess.PIPE)
        require(result.returncode == 0, result.stdout.strip() or "Could not verify update signatures")
    expected = appcast(version, build, archive.stat().st_size, enclosure[1].decode())
    require(XML.canonicalize(content, strip_text=True) == XML.canonicalize(expected, strip_text=True),
            "Signed feed does not match the expected Danny release")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["sign", "verify"])
    parser.add_argument("archive", type=Path)
    parser.add_argument("build")
    args = parser.parse_args()
    version = setting("MARKETING_VERSION")
    key = setting("SUPublicEDKey")
    require(re.fullmatch(r"(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}", version), "Expected X.Y.Z")
    require(re.fullmatch(r"[1-9][0-9]*", args.build), "Expected a positive build number")
    require(re.fullmatch(r"[A-Za-z0-9+/]{43}=", key), "Invalid SUPublicEDKey")
    source = args.archive.absolute()
    require(source.name == f"Danny-{version}.zip" and source.is_file() and not source.is_symlink(),
            f"Expected Danny-{version}.zip")
    destination = source.with_name("appcast.xml")
    with tempfile.TemporaryDirectory(dir=source.parent) as scratch:
        work = Path(scratch)
        archive = work / source.name
        shutil.copyfile(source, archive)
        digest = hashlib.sha256(archive.read_bytes()).hexdigest()
        sums = source.with_name("SHA256SUMS.txt").read_text().splitlines()
        require(f"{digest}  {source.name}" in sums, "ZIP does not match SHA256SUMS.txt")
        feed = work / "appcast.xml"
        if args.action == "sign":
            check_archive(archive, work, version, args.build, key)
            require(not os.path.lexists(destination), "Refusing to replace appcast.xml")
            subprocess.run([ROOT / "scripts/fetch-sparkle.sh"], check=True)
            signer = [ROOT / "build/Sparkle/bin/sign_update", "--account", BUNDLE + ".sparkle"]
            signature = subprocess.check_output(signer + ["-p", archive]).strip()
            require(re.fullmatch(SIGNATURE, signature), "Unexpected archive signature")
            feed.write_text(appcast(version, args.build, archive.stat().st_size, signature.decode()))
            subprocess.run(signer + [feed], check=True)
        else:
            shutil.copyfile(destination, feed)
        verify(feed, archive, version, args.build, key)
        if args.action == "verify":
            check_archive(archive, work, version, args.build, key)
        require(hashlib.sha256(source.read_bytes()).hexdigest() == digest, "Release ZIP changed during verification")
        if args.action == "sign":
            os.link(feed, destination)
        print(f"Verified signed appcast.xml and {source.name} (build {args.build})")


if __name__ == "__main__":
    main()
