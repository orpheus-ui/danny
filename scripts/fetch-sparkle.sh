#!/bin/bash
# Pin the same archive and SHA-256 as Sparkle's Package.swift. Cache only the
# ZIP. Every build extracts fresh copies from verified bytes, even offline.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=2.11.2
SHA256=0510ce38ba0f7404ea1898c90eb6126990f995fca74e6d0e6145651e5896fa68
URL="https://github.com/sparkle-project/Sparkle/releases/download/$VERSION/Sparkle-for-Swift-Package-Manager.zip"
OUT=build/Sparkle
ARCHIVE="$OUT/Sparkle-$VERSION.zip"
mkdir -p "$OUT"
WORK=$(mktemp -d "$OUT/.extract.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

if [ -f "$ARCHIVE" ]; then
  cp "$ARCHIVE" "$WORK/package.zip"
else
  curl --proto '=https' --retry 3 -fsSL -o "$WORK/package.zip" "$URL"
fi
echo "$SHA256  $WORK/package.zip" | shasum -a 256 -c - >/dev/null || {
  echo "✗ Sparkle $VERSION checksum mismatch. Discard $ARCHIVE and try again." >&2
  exit 1
}

ditto -x -k "$WORK/package.zip" "$WORK"
test -s "$WORK/LICENSE"
test -x "$WORK/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework/Sparkle"
rm -rf "$OUT/Sparkle.xcframework"
mv "$WORK/Sparkle.xcframework" "$OUT/"
mkdir -p "$OUT/bin"
for tool in sign_update generate_keys; do
  test -x "$WORK/bin/$tool"
  mv "$WORK/bin/$tool" "$OUT/bin/$tool"
done
mv "$WORK/LICENSE" "$OUT/Sparkle-LICENSE.txt"
mv "$WORK/package.zip" "$ARCHIVE"
echo "✓ Verified Sparkle $VERSION"
