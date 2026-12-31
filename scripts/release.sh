#!/bin/bash
# Release steps, run in order by .github/workflows/release.yml and `make package`:
#
#   version | build | sign | notarize <path> | package | checksums | notes
#
# Every step works without Apple credentials: signing falls back to ad-hoc and
# notarization is skipped, so forks and local runs still produce a working
# (unsigned) build. docs/releasing.md explains the secrets that turn it on.
#
# Signing:      DEVELOPER_ID      "Developer ID Application: Name (TEAMID)"
# Notarization: NOTARY_KEY_PATH, NOTARY_KEY_ID, NOTARY_ISSUER_ID (App Store Connect API key)
set -euo pipefail
cd "$(dirname "$0")/.."

APP_NAME=Danny
OUT=build/release
DERIVED=build/DerivedData-release
APP="$OUT/$APP_NAME.app"

version() { sed -n 's/^ *MARKETING_VERSION: "\(.*\)"$/\1/p' project.yml | head -1; }
signed() { [ -n "${DEVELOPER_ID:-}" ]; }
notarizing() { [ -n "${NOTARY_KEY_ID:-}" ] && [ -n "${NOTARY_KEY_PATH:-}" ] && [ -n "${NOTARY_ISSUER_ID:-}" ]; }

cmd_version() { version; }

# Verify the app both before signing and after extracting the distributable ZIP.
verify_sparkle() {
  local app="$1" info="$1/Contents/Info.plist" binary archs key value
  local framework="$app/Contents/Frameworks/Sparkle.framework/Versions/Current"
  for binary in "$app/Contents/MacOS/$APP_NAME" "$framework/Sparkle" "$framework/Autoupdate" \
    "$framework/Updater.app/Contents/MacOS/Updater" \
    "$framework/XPCServices/Installer.xpc/Contents/MacOS/Installer" \
    "$framework/XPCServices/Downloader.xpc/Contents/MacOS/Downloader"; do
    [ -x "$binary" ] || { echo "✗ Missing executable: $binary" >&2; exit 1; }
    archs=$(lipo -archs "$binary")
    [[ $archs == *arm64* && $archs == *x86_64* ]] || { echo "✗ Not universal: $binary" >&2; exit 1; }
  done
  otool -L "$app/Contents/MacOS/$APP_NAME" | grep -F '@rpath/Sparkle.framework/' >/dev/null || {
    echo "✗ $APP_NAME does not link to the embedded Sparkle framework" >&2
    exit 1
  }
  cmp build/Sparkle/Sparkle-LICENSE.txt "$app/Contents/Resources/Sparkle-LICENSE.txt"
  for key in SUFeedURL SUPublicEDKey; do
    value=$(plutil -extract "$key" raw -expect string -o - "$info")
    [ -n "$value" ] || { echo "✗ Missing $key" >&2; exit 1; }
  done
  for key in SURequireSignedFeed SURequireFeedBundleIdentifier SUVerifyUpdateBeforeExtraction; do
    value=$(plutil -extract "$key" raw -expect bool -o - "$info")
    [ "$value" = true ] || { echo "✗ Expected $key enabled" >&2; exit 1; }
  done
  for key in SUEnableAutomaticChecks SUAutomaticallyUpdate SUAllowsKeyRotationBeforeExtraction \
    SUEnableSystemProfiling SUSendProfileInfo; do
    value=$(plutil -extract "$key" raw -expect bool -o - "$info")
    [ "$value" = false ] || { echo "✗ Expected $key disabled" >&2; exit 1; }
  done
}

# Universal Release build. The build number is the commit count, so it only grows.
cmd_build() {
  make project
  rm -rf "$OUT" && mkdir -p "$OUT"
  xcodebuild -project Danny.xcodeproj -scheme Danny -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath "$DERIVED" \
    CURRENT_PROJECT_VERSION="$(git rev-list --count HEAD)" \
    CODE_SIGNING_ALLOWED=NO build | { command -v xcbeautify >/dev/null && xcbeautify --quiet || cat; }
  cp -R "$DERIVED/Build/Products/Release/$APP_NAME.app" "$APP"
  verify_sparkle "$APP"
  echo "✓ Built $APP_NAME $(version) ($(lipo -archs "$APP/Contents/MacOS/$APP_NAME"))"
}

# Only Developer ID builds have a team ID for hardened runtime library validation.
cmd_sign() {
  local args=(--force --timestamp=none --sign -)
  if signed; then args=(--force --timestamp --sign "$DEVELOPER_ID"); fi
  local helper framework="$APP/Contents/Frameworks/Sparkle.framework"
  local current="$framework/Versions/Current"
  for helper in "$APP"/Contents/Resources/bin/*; do
    [ -f "$helper" ] && [ -x "$helper" ] || continue
    codesign "${args[@]}" --options runtime --entitlements scripts/helper.entitlements "$helper"
    codesign -dv "$helper" 2>&1 | grep -E 'flags=.*runtime' >/dev/null || {
      echo "✗ Hardened runtime missing from $helper" >&2; exit 1
    }
  done
  if signed; then args+=(--options runtime); fi
  # Sign inside out. Sparkle's helpers retain their own entitlements.
  for helper in "$current/Autoupdate" "$current/Updater.app" \
    "$current/XPCServices/Installer.xpc" "$current/XPCServices/Downloader.xpc"; do
    codesign "${args[@]}" --preserve-metadata=entitlements "$helper"
  done
  codesign "${args[@]}" "$framework"
  codesign "${args[@]}" "$APP"
  codesign --verify --deep --strict "$APP"
  if signed; then echo "✓ Signed with Developer ID"; else echo "⚠ Ad-hoc signed (no DEVELOPER_ID)"; fi
}

# notarize <.app|.dmg> — submits to Apple, waits, staples the ticket.
cmd_notarize() {
  local target="$1"
  if ! notarizing; then
    echo "⚠ No notary credentials — skipping notarization of $(basename "$target")"
    return
  fi
  if ! signed; then # Apple rejects ad-hoc signatures; fail here, not after the upload
    echo "✗ Notarization needs a Developer ID signature — set DEVELOPER_ID too (docs/releasing.md)" >&2
    exit 1
  fi
  local submission="$target"
  if [ "${target##*.}" = "app" ]; then
    submission="$OUT/notarize.zip"
    ditto -c -k --keepParent "$target" "$submission"
  fi
  xcrun notarytool submit "$submission" --key "$NOTARY_KEY_PATH" \
    --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID" --wait
  xcrun stapler staple "$target"
  [ "$submission" = "$target" ] || rm -f "$submission"
  echo "✓ Notarized and stapled $(basename "$target")"
}

# A zip (for Sparkle and Homebrew) and a drag-to-Applications DMG.
cmd_package() {
  local v dmg stage
  v=$(version)
  dmg="$OUT/$APP_NAME-$v.dmg"
  ditto -c -k --sequesterRsrc --keepParent "$APP" "$OUT/$APP_NAME-$v.zip"
  stage="$OUT/dmg"
  rm -rf "$stage" && mkdir -p "$stage"
  ditto -x -k "$OUT/$APP_NAME-$v.zip" "$stage"
  verify_sparkle "$stage/$APP_NAME.app"
  codesign --verify --deep --strict "$stage/$APP_NAME.app"
  ln -s /Applications "$stage/Applications"
  hdiutil create -quiet -volname "$APP_NAME" -srcfolder "$stage" -fs APFS -format ULFO -ov "$dmg"
  rm -rf "$stage"
  if signed; then codesign --force --timestamp --sign "$DEVELOPER_ID" "$dmg"; fi
  echo "✓ Packaged $APP_NAME-$v.dmg and $APP_NAME-$v.zip"
}

cmd_checksums() {
  local v
  v=$(version)
  (cd "$OUT" && shasum -a 256 "$APP_NAME-$v.dmg" "$APP_NAME-$v.zip" > SHA256SUMS.txt && cat SHA256SUMS.txt)
}

# Release notes: commits since the last release, grouped by git-cliff (cliff.toml).
cmd_notes() {
  local v banner="Unsigned build"
  v=$(version)
  if signed; then banner="Unnotarized build"; fi
  {
    if ! notarizing; then
      cat <<EOF
> **$banner.** macOS will block the first launch. Open it once, then go to
> **System Settings → Privacy & Security** and click **Open Anyway**.
> Details: docs/releasing.md#installing-an-unsigned-build

EOF
    fi
    git cliff --unreleased --tag "v$v" --strip all
  } > "$OUT/notes.md"
  echo "✓ Notes in $OUT/notes.md"
}

step="${1:-}"
shift || true
case "$step" in
  version | build | sign | notarize | package | checksums | notes) "cmd_$step" "$@" ;;
  *)
    echo "usage: $0 version|build|sign|notarize <path>|package|checksums|notes" >&2
    exit 64
    ;;
esac
