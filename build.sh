#!/bin/zsh
# Builds GlassBar.app and installs it to ~/Applications.
# Usage: ./build.sh [--ac]   ·   ./build.sh release  → Intel + Apple Silicon, signed with the local certificate, build/GlassBar.zip (doesn't install)
#        ./build.sh beta [--ac]  → "GlassBar Beta" with its own bundle id, settings and themes, next to the normal app
set -e
cd "${0:A:h}"
VERSION=2.3.1
NAME=GlassBar EXE=GlassBar BUNDLE_ID=com.yukselozge.GlassBar ICON=GlassBar FLAGS=()
if [[ "$1" == "beta" ]]; then
  shift
  VERSION=2.3b1 NAME="GlassBar Beta" EXE=GlassBarBeta BUNDLE_ID=com.yukselozge.GlassBar.beta ICON=GlassBarBeta FLAGS=(-D BETA)
fi
APP="build/$NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

compile() {
  swiftc -O -swift-version 5 -target $1-apple-macos14.0 \
    -framework AppKit -framework SwiftUI -framework CoreAudio -framework AudioToolbox -framework ServiceManagement -framework Accelerate \
    $FLAGS Sources/*.swift -o "$2"
}
if [[ "$1" == "release" ]]; then
  mkdir -p build/arch
  compile arm64 build/arch/arm64
  compile x86_64 build/arch/x86_64
  lipo -create build/arch/arm64 build/arch/x86_64 -output "$APP/Contents/MacOS/$EXE"
  rm -rf build/arch
else
  compile arm64 "$APP/Contents/MacOS/$EXE"
fi

# translations (by system language; English for languages not listed)
cp -R Resources/*.lproj "$APP/Contents/Resources/"
# app icon (source: design/app_icon.swift)
cp Resources/$ICON.icns "$APP/Contents/Resources/"
# built-in theme packages (Terminal, 8-Bit Arcade…)
cp -R Resources/Themes "$APP/Contents/Resources/"
cp -R Resources/Previews "$APP/Contents/Resources/"
cp Resources/SiriOrb.png "$APP/Contents/Resources/"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>com.yukselozge.GlassBar</string>
  <key>CFBundleName</key><string>GlassBar</string>
  <key>CFBundleDisplayName</key><string>GlassBar</string>
  <key>CFBundleExecutable</key><string>GlassBar</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array><string>en</string><string>tr</string></array>
  <key>CFBundleIconFile</key><string>GlassBar</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>VERSION</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>CFBundleDocumentTypes</key><array><dict>
    <key>CFBundleTypeName</key><string>GlassBar Theme</string>
    <key>CFBundleTypeRole</key><string>Viewer</string>
    <key>LSHandlerRank</key><string>Owner</string>
    <key>LSTypeIsPackage</key><true/>
    <key>LSItemContentTypes</key><array><string>com.yukselozge.glasstheme</string></array>
  </dict></array>
  <key>UTExportedTypeDeclarations</key><array><dict>
    <key>UTTypeIdentifier</key><string>com.yukselozge.glasstheme</string>
    <key>UTTypeDescription</key><string>GlassBar Theme</string>
    <key>UTTypeConformsTo</key><array><string>com.apple.package</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>glasstheme</string></array></dict>
  </dict></array>
  <key>NSMicrophoneUsageDescription</key><string>GlassBar uses the microphone level to move the Siri waves on the Touch Bar while Siri is listening. Nothing is recorded.</string>
  <key>NSAudioCaptureUsageDescription</key><string>GlassBar listens to Spotify's audio level so the sound bar moves with the music. Nothing is recorded.</string>
  <key>NSAppleEventsUsageDescription</key><string>GlassBar shows what is playing in Music and Spotify and adds Finder tags.</string>
</dict>
</plist>
PLIST
sed -i '' "s/<string>VERSION<\/string>/<string>$VERSION<\/string>/" "$APP/Contents/Info.plist"
if [[ "$EXE" != GlassBar ]]; then
  # the beta opens .glasstheme files too, but the normal app stays their owner
  sed -i '' -e "s/>com.yukselozge.GlassBar</>$BUNDLE_ID</" -e "s/<string>GlassBar<\/string>/<string>$NAME<\/string>/g" \
    -e "s/<key>CFBundleExecutable<\/key><string>[^<]*</<key>CFBundleExecutable<\/key><string>$EXE</" \
    -e "s/<key>CFBundleIconFile<\/key><string>[^<]*</<key>CFBundleIconFile<\/key><string>$ICON</" \
    -e "s/<string>Owner<\/string>/<string>Alternate<\/string>/" -e "s/UTExportedTypeDeclarations/UTImportedTypeDeclarations/" \
    "$APP/Contents/Info.plist"
fi

# The local signing certificate keeps the app's identity the same from one build to the next, so macOS keeps the
# Accessibility permission across updates. Without it the signature is ad hoc and the permission resets every time.
IDENTITY=$(security find-identity -p codesigning 2>/dev/null | awk '/"TouchBar2 Yerel Imza"/ {print $2; exit}')

if [[ "$1" == "release" ]]; then
  # a release signed ad hoc would make everyone grant Accessibility again
  [[ -n "$IDENTITY" ]] || { echo "No signing certificate, release not built"; exit 1; }
  xattr -cr "$APP"
  codesign --force --sign "$IDENTITY" "$APP"
  codesign --verify --strict "$APP"
  rm -f build/GlassBar.zip
  ditto -c -k --norsrc --noextattr --noqtn --keepParent "$APP" build/GlassBar.zip
  echo "Ready: build/GlassBar.zip ($(lipo -archs "$APP/Contents/MacOS/GlassBar"), version $VERSION)"
  # the folder syncs with iCloud: a leftover app there turns into "GlassBar 2.app" copies that Spotlight lists
  rm -rf "$APP"
  exit 0
fi

mkdir -p ~/Applications
pkill -x "$EXE" 2>/dev/null && sleep 0.5 || true
rm -rf ~/Applications/"$NAME.app"
cp -R "$APP" ~/Applications/
rm -rf "$APP"
# extended attributes from the iCloud folder break the signature; clean the installed copy and sign it
xattr -cr ~/Applications/"$NAME.app"
codesign --force --sign "${IDENTITY:--}" ~/Applications/"$NAME.app"
echo "Installed: ~/Applications/$NAME.app"
[[ "$1" == "--ac" ]] && open ~/Applications/"$NAME.app"
exit 0
