#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."

swift build -c release --product Deslopify
bin=$(swift build -c release --show-bin-path)
app=dist/Deslopify.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/Deslopify" "$app/Contents/MacOS/Deslopify"
cp -R "$bin/deslopify_DeslopCore.bundle" "$app/Contents/Resources/"
cp NOTICE.md EcoGPT-LICENSE.txt Humanizer-LICENSE.txt "$app/Contents/Resources/"
iconset=$(mktemp -d)/AppIcon.iconset
"$app/Contents/MacOS/Deslopify" --write-iconset "$iconset"
iconutil -c icns "$iconset" -o "$app/Contents/Resources/AppIcon.icns"
rm -rf "${iconset:h}"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>com.jcllobet.deslopify</string>
  <key>CFBundleName</key><string>Deslopify</string>
  <key>CFBundleExecutable</key><string>Deslopify</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHumanReadableCopyright</key><string>Phrase data: Slop Sans by Context.dev. Scorer: powered by EcoGPT.</string>
</dict></plist>
PLIST

if [[ "${DESLOPIFY_RELEASE:-0}" == "1" ]]; then
  identity=${DESLOPIFY_SIGN_IDENTITY:-$(security find-identity -p codesigning -v | awk -F'"' '/Developer ID Application/ {print $2; exit}')}
else
  identity=${DESLOPIFY_SIGN_IDENTITY:-$(security find-identity -p codesigning -v | awk -F'"' '/Apple Development/ {print $2; exit}')}
fi
codesign --force --deep --options runtime --timestamp --sign "${identity:--}" "$app"
codesign --verify --strict "$app"
echo "Built $app (signed with ${identity:-ad-hoc})"

if [[ "${DESLOPIFY_RELEASE:-0}" == "1" ]]; then
  dmg=dist/Deslopify.dmg
  rm -f "$dmg"
  stage=$(mktemp -d)
  cp -R "$app" "$stage/"
  ln -s /Applications "$stage/Applications"
  hdiutil create -volname "Deslopify" -srcfolder "$stage" -ov -format UDZO "$dmg" >/dev/null
  rm -rf "$stage"
  echo "Packaged $dmg"
fi
