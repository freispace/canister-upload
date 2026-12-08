#!/bin/sh
set -eu
cd "$(dirname "$0")"
swift build -c release "$@"
bin_dir=$(swift build -c release --show-bin-path "$@")
output=".build/Canister Upload.app"
staging_dir=$(mktemp -d .build/app-package.XXXXXXXX)
trap 'rm -rf "$staging_dir"' EXIT
trap 'exit 1' HUP INT TERM
app="$staging_dir/Canister Upload.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin_dir/CanisterUpload" "$app/Contents/MacOS/CanisterUpload"
cp Assets/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>CanisterUpload</string>
  <key>CFBundleIconFile</key><string>AppIcon.icns</string>
  <key>CFBundleIdentifier</key><string>com.canisterupload.app</string>
  <key>CFBundleName</key><string>Canister Upload</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>NSHumanReadableCopyright</key><string>Copyright © freispace GmbH</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
# Set CODESIGN_IDENTITY to use a different Keychain identity name or hash.
signing_identity=${CODESIGN_IDENTITY:-Developer ID Application: freispace GmbH (DQNV63A67V)}
if [ "$signing_identity" = "-" ]; then
    printf '%s\n' 'A certificate-backed code-signing identity is required.' >&2
    exit 1
fi
codesign --force --sign "$signing_identity" "$app"
codesign --verify --strict "$app"

rm -rf "$output"
mv "$app" .build/
printf '%s\n' "$output"
