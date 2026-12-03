#!/bin/bash
# Builds "Next Term.app" (universal: Apple Silicon + Intel) and a drag-to-install DMG in dist/.
# Needs only the Xcode Command Line Tools; with Xcode, the app also gets its Spotlight and Shortcuts actions.
#
#   scripts/build-dmg.sh                 ad-hoc signed (runs here; elsewhere needs Open Anyway, see README)
#   SIGN_ID=<SHA-1 of the release identity> scripts/build-dmg.sh
#                                         signed with the self-signed release identity, as CI signs releases
#                                         (docs/signing.md): not notarized, still Open Anyway once
#   SIGN_ID="Developer ID Application: …" NOTARY_PROFILE=<notarytool keychain profile> scripts/build-dmg.sh
#                                         signed, notarized and stapled for distribution
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/swiftpm.sh

VERSION="${VERSION:-0.1.0}"
BUILD="${BUILD:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}"
APP_NAME="Next Term"
BUNDLE_ID="${BUNDLE_ID:-me.mishuk.nextterm}"
SIGN_ID="${SIGN_ID:--}"
DIST="dist"
APP="$DIST/$APP_NAME.app"
DMG="$DIST/NextTerm-$VERSION.dmg"

echo "==> Building arm64 and x86_64"
swift build "${SWIFTPM_FLAGS[@]}" -c release --triple arm64-apple-macosx13.0
swift build "${SWIFTPM_FLAGS[@]}" -c release --triple x86_64-apple-macosx13.0

echo "==> Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
BIN="$APP/Contents/MacOS/NextTerm"
lipo -create .build/arm64-apple-macosx/release/NextTerm .build/x86_64-apple-macosx/release/NextTerm -output "$BIN"
# The symbols crash reports are read with, from the build's debug information, before strip takes them:
# dist/NextTerm.dSYM, for both architectures (CI keeps it beside the DMG, never in it).
rm -rf "$DIST/NextTerm.dSYM"
dsymutil "$BIN" -o "$DIST/NextTerm.dSYM"
# Local symbols out, before signing (the binary shrinks 41.5 -> 27.3 MB); crash reports are symbolicated from the dSYM.
UNSTRIPPED=$(stat -f%z "$BIN")
strip -x "$BIN"
echo "    strip -x: $((UNSTRIPPED / 1024)) KB -> $(($(stat -f%z "$BIN") / 1024)) KB"
# The relaunch harness (SelfTestRestore.swift), its staged-update stand-in and the keep probe (SelfTestKeepProbe.swift) are
# debug-only: a release binary that held them would take its folders and its update from the command line.
for HARNESS in --relaunch-harness SelfTestRestore stageStandIn keep-probe SelfTestKeepProbe; do
  if LC_ALL=C grep -qaF -- "$HARNESS" "$BIN"; then echo "error: the release binary holds the relaunch harness ($HARNESS)" >&2; exit 1; fi
done
# The dSYM is this binary's only while their UUIDs match (strip and the signature leave the UUID alone).
[[ "$(dwarfdump --uuid "$BIN" | awk '{print $2}')" == "$(dwarfdump --uuid "$DIST/NextTerm.dSYM" | awk '{print $2}')" ]] \
  || { echo "error: dist/NextTerm.dSYM is not the app binary's" >&2; exit 1; }
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# SwiftTerm's optional Metal shaders; it looks for them in Contents/Resources.
cp -R .build/arm64-apple-macosx/release/SwiftTerm_SwiftTerm.bundle "$APP/Contents/Resources/"
# The editor's grammars (licence-checked; see scripts/update-highlighting.py). shiki-swift's own bundle,
# which includes GPL grammars, is deliberately not copied.
cp -R Resources/Highlighting "$APP/Contents/Resources/Highlighting"
# File icons: Material Icon Theme (MIT), packed by scripts/update-icons.py.
cp -R Resources/Icons "$APP/Contents/Resources/Icons"
# The symbols-only Nerd Font (MIT and the icon sets' own licences, in THIRD_PARTY_NOTICES.md): the terminal's fallback
# for prompt icons its font lacks. Never installed; the terminal opens it the first time it makes its font (Theme.swift).
cp -R Resources/Fonts "$APP/Contents/Resources/Fonts"
# nxtrm, the command line tool (on PATH in Next Term's tabs; Shell > Install Command Line Tool for others).
mkdir -p "$APP/Contents/Resources/bin"
cp scripts/nxtrm "$APP/Contents/Resources/bin/nxtrm"
chmod 755 "$APP/Contents/Resources/bin/nxtrm"
# License notices travel with the app (Next Term › Acknowledgements shows them); About Next Term only points there.
cp LICENSE THIRD_PARTY_NOTICES.md "$APP/Contents/Resources/"
{
  echo '<html><body style="font: 11px -apple-system; color: #888; text-align: center">'
  echo "<p>Free software under the MIT License.<br>Next Term › Acknowledgements lists the open-source software it includes.</p>"
  echo "</body></html>"
} > "$APP/Contents/Resources/Credits.html"
# Spotlight and Shortcuts actions: Metadata.appintents, made with Xcode's tool when it is there (scripts/app-intents.sh).
scripts/app-intents.sh "$APP/Contents/Resources"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundleDisplayName</key><string>$APP_NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>NextTerm</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSupportsAutomaticTermination</key><false/>
  <key>NSSupportsSuddenTermination</key><false/>
  <key>NSHumanReadableCopyright</key><string>© $(date +%Y) Mishuk Adhikari</string>
  <!-- What macOS shows when Next Term, or a program running in one of its tabs, first touches one of these. macOS asks
       in Next Term's name for both, so each says both: true whoever asked. Next Term itself only goes there when you
       do (it never scans these places on its own), and every key a tab's program could need is here, so no prompt
       shows without a reason. -->
  <key>NSDesktopFolderUsageDescription</key><string>Next Term, or a command running in it, wants to access your Desktop folder.</string>
  <key>NSDocumentsFolderUsageDescription</key><string>Next Term, or a command running in it, wants to access your Documents folder.</string>
  <key>NSDownloadsFolderUsageDescription</key><string>Next Term, or a command running in it, wants to access your Downloads folder.</string>
  <key>NSRemovableVolumesUsageDescription</key><string>Next Term, or a command running in it, wants to access files on a removable volume.</string>
  <key>NSNetworkVolumesUsageDescription</key><string>Next Term, or a command running in it, wants to access files on a network volume.</string>
  <key>NSFileProviderDomainUsageDescription</key><string>Next Term, or a command running in it, wants to access files in your cloud storage.</string>
  <key>NSAppDataUsageDescription</key><string>Next Term, or a command running in it, wants to access data from other apps.</string>
  <key>NSMicrophoneUsageDescription</key><string>Next Term, or a command running in it, wants to use the microphone.</string>
  <key>NSCameraUsageDescription</key><string>Next Term, or a command running in it, wants to use the camera.</string>
  <key>NSSpeechRecognitionUsageDescription</key><string>Next Term, or a command running in it, wants to use speech recognition.</string>
  <key>NSContactsUsageDescription</key><string>Next Term, or a command running in it, wants to access your contacts.</string>
  <key>NSCalendarsUsageDescription</key><string>Next Term, or a command running in it, wants to access your calendars.</string>
  <key>NSCalendarsFullAccessUsageDescription</key><string>Next Term, or a command running in it, wants to access your calendars.</string>
  <key>NSCalendarsWriteOnlyAccessUsageDescription</key><string>Next Term, or a command running in it, wants to add events to your calendars.</string>
  <key>NSRemindersUsageDescription</key><string>Next Term, or a command running in it, wants to access your reminders.</string>
  <key>NSRemindersFullAccessUsageDescription</key><string>Next Term, or a command running in it, wants to access your reminders.</string>
  <key>NSPhotoLibraryUsageDescription</key><string>Next Term, or a command running in it, wants to access your photos.</string>
  <key>NSPhotoLibraryAddUsageDescription</key><string>Next Term, or a command running in it, wants to add to your photos.</string>
  <key>NSAppleMusicUsageDescription</key><string>Next Term, or a command running in it, wants to access your music and media library.</string>
  <key>NSLocationUsageDescription</key><string>Next Term, or a command running in it, wants to use your location.</string>
  <key>NSLocationWhenInUseUsageDescription</key><string>Next Term, or a command running in it, wants to use your location.</string>
  <key>NSLocalNetworkUsageDescription</key><string>Next Term, or a command running in it, wants to connect to devices on your local network.</string>
  <key>NSBluetoothAlwaysUsageDescription</key><string>Next Term, or a command running in it, wants to use Bluetooth.</string>
  <key>NSSystemAdministrationUsageDescription</key><string>Next Term, or a command running in it, wants to change system settings.</string>
  <!-- Folders can be dropped on the Dock icon (or opened with "Open With") to open them as projects. -->
  <key>CFBundleURLTypes</key>
  <array>
    <dict>
      <key>CFBundleURLName</key><string>Next Term link</string>
      <key>CFBundleURLSchemes</key><array><string>nextterm</string></array>
    </dict>
  </array>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key><string>Folder</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key><array><string>public.folder</string></array>
    </dict>
    <dict>
      <key>CFBundleTypeName</key><string>Text and source code</string>
      <key>CFBundleTypeRole</key><string>Editor</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key><array><string>public.text</string><string>public.source-code</string><string>public.script</string><string>public.json</string><string>public.yaml</string></array>
    </dict>
  </array>
  <key>NSAppleEventsUsageDescription</key><string>Next Term, or a command running in it, wants to control another app.</string>
</dict>
</plist>
PLIST
plutil -lint "$APP/Contents/Info.plist" >/dev/null

echo "==> Signing ($([[ "$SIGN_ID" == "-" ]] && echo ad-hoc || echo "$SIGN_ID"))"
# One signature seals the whole bundle, the resource bundle included (it has no code of its own).
ENTITLEMENTS=scripts/NextTerm.entitlements
if [[ "$SIGN_ID" == "-" ]]; then
  codesign --force --sign - --options runtime --entitlements "$ENTITLEMENTS" "$APP"
else
  codesign --force --sign "$SIGN_ID" --options runtime --timestamp --entitlements "$ENTITLEMENTS" "$APP"
fi
codesign --verify --strict --verbose=1 "$APP"
# macOS keys a privacy answer, and the updater the next update, to the designated requirement. A certificate's names
# the certificate (a Developer ID's, its team), the same for every build it signs; an ad-hoc one names this build's
# hash. The self-signed release identity has no team (docs/signing.md).
TEAM=""
if [[ "$SIGN_ID" != "-" ]]; then
  TEAM="$(codesign -dv "$APP" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
  [[ "$TEAM" == "not set" ]] && TEAM=""
  DESIGNATED="$(codesign -d -r- "$APP" 2>/dev/null | sed -nE 's/^(# )?designated => //p')"
  echo "    designated requirement: $DESIGNATED"
  [[ "$DESIGNATED" == *"certificate "* ]] || { echo "error: the designated requirement names no certificate" >&2; exit 1; }
fi
# It still runs, stripped and signed: the command line tool's --version, in each architecture this Mac can run.
for ARCH in $(lipo -archs "$BIN"); do
  arch "-$ARCH" /usr/bin/true 2>/dev/null || continue
  SAYS="$(arch "-$ARCH" "$BIN" --cli --version)"
  [[ "$SAYS" == "Next Term $VERSION" ]] || { echo "error: the $ARCH binary says \"$SAYS\", not \"Next Term $VERSION\"" >&2; exit 1; }
  echo "    $ARCH: $SAYS"
done

echo "==> Creating $DMG"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
hdiutil create -volname "$APP_NAME" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null
# Only a team's identity signs the disk image. Gatekeeper checks a signed disk image as it opens, and it can't pass one
# signed with a self-signed certificate; unsigned, the image opens as before and only the app asks for Open Anyway.
# The checksum signed with the release key (scripts/sign-release.sh) is what vouches for the image.
[[ -n "$TEAM" ]] && codesign --force --sign "$SIGN_ID" --timestamp "$DMG"
hdiutil verify "$DMG" >/dev/null
# Notarize and staple before the checksum: stapling changes the DMG's bytes. Apple notarizes only a team's signature.
if [[ -n "${NOTARY_PROFILE:-}" && -n "$TEAM" ]]; then
  echo "==> Notarizing"
  xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG"
elif [[ -n "${NOTARY_PROFILE:-}" && "$SIGN_ID" != "-" ]]; then
  echo "    not notarized: the identity has no team"
fi
(cd "$DIST" && shasum -a 256 "$(basename "$DMG")" > "$(basename "$DMG").sha256")

echo "==> Done"
ls -lh "$DMG"
cat "$DMG.sha256"
lipo -info "$APP/Contents/MacOS/NextTerm"
