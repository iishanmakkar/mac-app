#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# -eq 2 ]]; then
  arm_binary="$1"
  intel_binary="$2"
else
  sdk="$(xcrun --show-sdk-path)"
  mkdir -p .build/bundle
  for arch in arm64 x86_64; do
    xcrun swiftc -O -swift-version 5 -target "$arch-apple-macosx14.0" -sdk "$sdk" \
      -module-name MacGauge Sources/MacGauge/*.swift -o ".build/bundle/MacGauge-$arch"
  done
  arm_binary=.build/bundle/MacGauge-arm64
  intel_binary=.build/bundle/MacGauge-x86_64
fi
app="dist/Pacekiln.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Resources/MacGauge.icns "$app/Contents/Resources/"
rm -f "$app/Contents/Resources/PacekilnLicense.pub"
if [[ -n "${PACEKILN_LICENSE_PUBLIC_KEY:-}" ]]; then
  [[ "$(wc -c < "$PACEKILN_LICENSE_PUBLIC_KEY")" -eq 32 ]] || { echo "Expected a 32-byte public key." >&2; exit 1; }
  install -m 644 "$PACEKILN_LICENSE_PUBLIC_KEY" "$app/Contents/Resources/PacekilnLicense.pub"
fi
xcrun lipo -create "$arm_binary" "$intel_binary" -output "$app/Contents/MacOS/MacGauge"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>MacGauge</string>
<key>CFBundleIdentifier</key><string>local.macgauge.app</string>
<key>CFBundleIconFile</key><string>MacGauge.icns</string>
<key>CFBundleName</key><string>Pacekiln</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSPrincipalClass</key><string>NSApplication</string>
</dict></plist>
PLIST
codesign --force --sign - "$app"
