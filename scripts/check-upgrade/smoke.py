#!/usr/bin/env python3
"""Offline Sparkle replacement and relaunch using only disposable test bundles."""

import base64
import hashlib
import os
import plistlib
import re
import runpy
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import uuid
import xml.etree.ElementTree as XML
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlsplit

ROOT = Path(__file__).resolve().parent
SCRIPTS = ROOT.parent
RELEASE = runpy.run_path(str(SCRIPTS / "sign-update.py"))
FRAMEWORK = Path("SDK/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework")


def prepare(run, env):
    # Extract the cached package again from verified bytes. Never fetch during the test.
    pins = (SCRIPTS / "fetch-sparkle.sh").read_text()
    version = re.search(r"^VERSION=([0-9.]+)$", pins, re.M)[1]
    expected = re.search(r"^SHA256=([0-9a-f]{64})$", pins, re.M)[1]
    cached = SCRIPTS.parent / "build/Sparkle" / f"Sparkle-{version}.zip"
    if not cached.is_file():
        raise SystemExit("Run scripts/fetch-sparkle.sh before this test.")
    archive = run / "package.zip"
    shutil.copyfile(cached, archive)
    if hashlib.sha256(archive.read_bytes()).hexdigest() != expected:
        raise SystemExit("Sparkle package checksum mismatch")
    subprocess.run(["/usr/bin/ditto", "-x", "-k", archive, run / "SDK"], env=env, check=True)
    subprocess.run(["/usr/bin/swiftc", ROOT / "Seed.swift", "-o", run / "seed"], env=env, check=True)
    subprocess.run([
        "/usr/bin/clang", "-fobjc-arc", "-framework", "Cocoa", "-F", run / FRAMEWORK.parent,
        "-framework", "Sparkle", "-Wl,-rpath,@executable_path/../Frameworks", ROOT / "Fixture.m",
        "-o", run / "Fixture",
    ], env=env, check=True)


class Server(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        name = urlsplit(self.path).path
        self.server.events.append(name)
        if name not in self.server.fixtures:
            self.send_error(404)
            return
        data = self.server.fixtures[name]
        self.send_response(200)
        self.send_header("Content-Type", "application/xml" if name.endswith(".xml") else "application/zip")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(data)


def create_app(run, env, folder, identifier, feed, public, version):
    app = folder / "UpgradeProbe.app"
    contents = app / "Contents"
    (contents / "MacOS").mkdir(parents=True)
    shutil.copy2(run / "Fixture", contents / "MacOS" / "UpgradeProbe")
    shutil.copytree(run / FRAMEWORK, contents / "Frameworks" / "Sparkle.framework", symlinks=True)
    automatic = "/automatic/" in feed
    metadata = dict(CFBundleIdentifier=identifier, CFBundleName="UpgradeProbe", CFBundlePackageType="APPL",
                    CFBundleExecutable="UpgradeProbe", CFBundleVersion=str(version),
                    CFBundleShortVersionString=f"0.{version}.0", NSPrincipalClass="NSApplication",
                    LSUIElement=True, NSAppTransportSecurity=dict(NSAllowsLocalNetworking=True),
                    SUFeedURL=feed, SUPublicEDKey=public, SUEnableAutomaticChecks=automatic,
                    SUAutomaticallyUpdate=automatic, SUVerifyUpdateBeforeExtraction=True,
                    SUAllowsKeyRotationBeforeExtraction=False, SURequireSignedFeed=True,
                    SURequireFeedBundleIdentifier=True, SUEnableSystemProfiling=False, SUSendProfileInfo=False)
    (contents / "Info.plist").write_bytes(plistlib.dumps(metadata))
    # Ad hoc only. No signing identity or keychain is used.
    adhoc = ["/usr/bin/codesign", "--force", "--timestamp=none", "--sign", "-"]
    framework = contents / "Frameworks" / "Sparkle.framework"
    for helper in ("Autoupdate", "Updater.app", "XPCServices/Installer.xpc", "XPCServices/Downloader.xpc"):
        subprocess.run(adhoc + ["--preserve-metadata=entitlements", str(framework / "Versions" / "Current" / helper)],
                       env=env, check=True, stderr=subprocess.DEVNULL)
    for target in (framework, app):
        subprocess.run(adhoc + [str(target)], env=env, check=True, stderr=subprocess.DEVNULL)
    subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", str(app)], env=env, check=True)
    return app


def version_of(app):
    path = app / "Contents" / "Info.plist"
    return plistlib.loads(path.read_bytes())["CFBundleVersion"] if path.exists() else None


def scenario(case, run, env, server):
    fixtures, requests, port = server.fixtures, server.events, server.server_port
    folder = run / case
    folder.mkdir()
    secret, public = subprocess.check_output([run / "seed"], env=env).splitlines()
    assert len(base64.b64decode(secret)) == 32 and len(base64.b64decode(public)) == 32

    def sign(*args):
        # Do not expose the seed through a file, env, command line or diagnostics.
        p = subprocess.run([run / "SDK/bin/sign_update", "--ed-key-file", "-", *args], input=secret + b"\n", env=env,
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=8)
        if p.returncode:
            raise RuntimeError("sign_update failed, code " + str(p.returncode))
        return p.stdout.decode().strip()

    identifier = "org.example.TestDannyUpgrade.t" + uuid.uuid4().hex
    base = f"http://127.0.0.1:{port}/{case}/"
    feed = base + "appcast.xml"
    current = create_app(run, env, folder / "current", identifier, feed, public.decode(), 1)
    new = create_app(run, env, folder / "payload", identifier, feed, public.decode(), 2)
    archive = folder / "version2.zip"
    subprocess.run(["/usr/bin/ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", str(new), str(archive)],
                   env=env, check=True)
    # The delivered app must be the only other copy with that bundle identifier.
    shutil.rmtree(new)
    signature = sign("-p", str(archive))
    assert len(base64.b64decode(signature)) == 64
    sign("--verify", str(archive), signature)
    if case == "bad-archive":
        signature = ("A" if signature[0] != "A" else "B") + signature[1:]
    bundle = identifier if case != "wrong-app" else identifier + ".other"
    xml = folder / "appcast.xml"
    # Exercise the release template with only the identity and location changed.
    template = RELEASE["appcast"]("0.2.0", "2", archive.stat().st_size, signature)
    namespace = "http://www.andymatuschak.org/xml-namespaces/sparkle"
    XML.register_namespace("sparkle", namespace)
    tree = XML.fromstring(template)
    tree.find(f"channel/{{{namespace}}}bundleIdentifier").text = bundle
    tree.find("channel/item/enclosure").set("url", base + "version2.zip")
    XML.ElementTree(tree).write(xml, encoding="utf-8", xml_declaration=True)
    if b"https:" in xml.read_bytes() or RELEASE["BUNDLE"].encode() in xml.read_bytes():
        raise RuntimeError("Unexpected release destination in test feed")
    sign(str(xml))
    sign("--verify", str(xml))
    del secret
    if case == "bad-feed":
        changed = xml.read_bytes().replace(b"Danny 0.2.0", b"Other 0.2.0")
        assert changed != xml.read_bytes()
        xml.write_bytes(changed)
    fixtures.clear()
    requests.clear()
    fixtures[f"/{case}/appcast.xml"] = xml.read_bytes()
    fixtures[f"/{case}/version2.zip"] = archive.read_bytes()
    with (folder / "driver.log").open("wb") as logs:
        p = subprocess.run([str(current / "Contents" / "MacOS" / "UpgradeProbe")], cwd=folder,
                           env=env, stdout=logs, stderr=logs, timeout=38)
    log = (folder / "driver.log").read_text(errors="replace")
    marker = current.parent / "relaunched"
    if case in ("valid", "automatic") and p.returncode == 0:
        for _ in range(150):
            if marker.is_file():
                break
            time.sleep(0.1)
    time.sleep(0.35)
    version = version_of(current)
    hit = f"/{case}/version2.zip" in requests
    ok = f"/{case}/appcast.xml" in requests
    if case in ("valid", "automatic"):
        ok &= p.returncode == 0 and version == "2" and hit and marker.is_file()
        ok &= "DEFERRED" in log and "IDLE" in log and "EARLY_REPLACEMENT" not in log
        if case == "automatic":
            ok &= "AUTO_READY" in log and "ACCEPT" not in log
    else:
        ok &= version == "1" and not marker.exists() and p.returncode == 10 and "DEFERRED" not in log
        if case == "bad-archive":
            # didExtractUpdate is also emitted on some rejected archives.
            ok &= hit and "4005" in log and "3002" in log
        elif case == "wrong-app":
            ok &= not hit and "SURequireFeedBundleIdentifier" in log
        else:
            ok &= not hit and "3002" in log
    print(case, "PASS" if ok else "FAIL", "exit", p.returncode, "installed", version,
          "relaunched", marker.exists(), "requests", requests, flush=True)
    return ok


def main(run):
    for name in ["home", "tmp", "cache"]:
        (run / name).mkdir()
    env = dict(PATH="/usr/bin:/bin:/usr/sbin:/sbin", HOME=str(run / "home"),
               CFFIXED_USER_HOME=str(run / "home"), TMPDIR=str(run / "tmp"),
               CLANG_MODULE_CACHE_PATH=str(run / "cache"), NO_PROXY="127.0.0.1")
    prepare(run, env)
    with ThreadingHTTPServer(("127.0.0.1", 0), Server) as server:
        server.fixtures = {}
        server.events = []
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            cases = ["bad-feed", "wrong-app", "bad-archive", "valid", "automatic"]
            return all([scenario(case, run, env, server) for case in cases])
        finally:
            server.shutdown()
            thread.join()


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="sparkle-test-") as scratch:
        sys.exit(0 if main(Path(scratch).resolve()) else 1)
