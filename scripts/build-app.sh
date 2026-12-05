#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."
configuration="${1:-release}"
if [[ "$configuration" != "release" && "$configuration" != "debug" ]]; then
  print -u2 'Usage: ./scripts/build-app.sh [release|debug]'
  exit 2
fi
swift build -c "$configuration"
bin_path="$(swift build -c "$configuration" --show-bin-path)"
app_path="$PWD/build/Cove.app"
mkdir -p "$app_path/Contents/MacOS" "$app_path/Contents/Resources"
rm -f "$app_path/Contents/MacOS/Cove" "$app_path/Contents/MacOS/cove-files"
rm -rf "$app_path/Contents/Resources/Cove_Cove.bundle"
cp "$bin_path/Cove" "$app_path/Contents/MacOS/Cove"
cp "$bin_path/cove-files" "$app_path/Contents/MacOS/cove-files"
ditto "$bin_path/Cove_Cove.bundle" "$app_path/Contents/Resources/Cove_Cove.bundle"
cp THIRD_PARTY_LICENSES.md "$app_path/Contents/Resources/THIRD_PARTY_LICENSES.md"
cp Resources/AppIcon.icns "$app_path/Contents/Resources/AppIcon.icns"
cp scripts/cove "$app_path/Contents/Resources/cove"
chmod +x "$app_path/Contents/Resources/cove"
cat > "$app_path/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Cove</string>
<key>CFBundleDisplayName</key><string>Cove</string>
<key>CFBundleExecutable</key><string>Cove</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleIconName</key><string>AppIcon</string>
<key>CFBundleIdentifier</key><string>dev.kyohei.cove</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>NSHighResolutionCapable</key><true/>
<key>CFBundleDocumentTypes</key><array>
<dict>
<key>CFBundleTypeName</key><string>Folders</string>
<key>CFBundleTypeRole</key><string>Viewer</string>
<key>LSHandlerRank</key><string>Alternate</string>
<key>LSItemContentTypes</key><array><string>public.folder</string><string>public.directory</string></array>
</dict>
<dict>
<key>CFBundleTypeName</key><string>All Items</string>
<key>CFBundleTypeRole</key><string>Viewer</string>
<key>LSHandlerRank</key><string>None</string>
<key>LSItemContentTypes</key><array><string>public.item</string></array>
</dict>
</array>
<key>CFBundleDevelopmentRegion</key><string>ja</string>
<key>CFBundleLocalizations</key><array><string>ja</string><string>en</string></array>
<key>NSHumanReadableCopyright</key><string>Copyright (c) 2026 Kyohei Horikawa</string>
</dict></plist>
PLIST
sign_identity="${COVE_CODESIGN_IDENTITY:-}"
if [[ -z "$sign_identity" ]]; then
  sign_identity="$(security find-identity -v -p codesigning 2>/dev/null | awk '/"Apple Development:/ { print $2; exit }')"
fi
if [[ -z "$sign_identity" ]]; then
  sign_identity="-"
fi
codesign --force --sign "$sign_identity" "$app_path/Contents/MacOS/cove-files"
codesign --force --sign "$sign_identity" "$app_path"
print "Built: $app_path (signed: $sign_identity)"
