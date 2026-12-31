#!/usr/bin/env python3
"""Offline regression for the release verifier. No signing tool or Keychain access."""

import runpy
import tempfile
import unittest
from pathlib import Path

RELEASE = runpy.run_path(str(Path(__file__).with_name("sign-update.py")))
# Sparkle 2.11.2 signed the empty ZIP and generated feed with --disable-signing-warning.
# Regenerate all three public values with a disposable key if the feed template changes.
PUBLIC_KEY = "IuBF7cQnhF8vMZYji7CMYc6u/ngC6jUIZ38ntTbcbzE="
ZIP_SIGNATURE = "1CHVN7GsAXEy0n+cKtS8tOsAvO36o7EaXDakGUQUZUEJgDKGhEvCkeKTL5AkbSG0esb5amIGe4PekI9/w70EDg=="
FEED_SIGNATURE = "2xC7oWYChsYmKLeQ2YDyi6UywKJWIbsvX+bjev4vSai4WudCEsATIRH4Dc4E3D5Q8gdRBcLGgiMM0DFtTk2VDg=="


class SignedUpdateTests(unittest.TestCase):
    def test_signed_feed_and_archive(self):
        with tempfile.TemporaryDirectory() as scratch:
            archive = Path(scratch) / "Danny-1.2.3.zip"
            feed = archive.with_name("appcast.xml")
            body = b"PK\x05\x06" + bytes(18)  # Empty ZIP end-of-directory record.
            xml = RELEASE["appcast"]("1.2.3", "123", len(body), ZIP_SIGNATURE).encode()
            trailer = f"<!-- sparkle-signatures:\nedSignature: {FEED_SIGNATURE}\nlength: {len(xml)}\n-->\n"
            signed = xml + trailer.encode()

            def verify(build="123"):
                RELEASE["verify"](feed, archive, "1.2.3", build, PUBLIC_KEY)

            archive.write_bytes(body)
            feed.write_bytes(signed)
            verify()
            with self.assertRaisesRegex(SystemExit, "does not match"):
                verify("124")
            archive.write_bytes(body[:-1] + b"x")
            with self.assertRaisesRegex(SystemExit, "signature for release ZIP"):
                verify()
            archive.write_bytes(body)
            feed.write_bytes(signed.replace(b"1.2.3", b"1.2.4"))
            with self.assertRaisesRegex(SystemExit, "signature for appcast"):
                verify()
            feed.write_bytes(signed + b"<rss/>")
            with self.assertRaisesRegex(SystemExit, "signature block"):
                verify()


if __name__ == "__main__":
    unittest.main()
