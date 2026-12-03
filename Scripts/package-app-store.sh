#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
: "${PACEKILN_APP_IDENTITY:?Set the Apple Distribution signing identity}"
: "${PACEKILN_INSTALLER_IDENTITY:?Set the Mac Installer Distribution identity}"
: "${PACEKILN_PROFILE:?Set the path to the Mac App Store provisioning profile}"
: "${PACEKILN_BUNDLE_ID:?Set the App Store Connect bundle identifier}"
: "${PACEKILN_BUILD_NUMBER:?Set a unique App Store build number}"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
security cms -D -i "$PACEKILN_PROFILE" > "$work/profile.plist"
team="$(/usr/libexec/PlistBuddy -c 'Print :TeamIdentifier:0' "$work/profile.plist")"
profile_app="$(/usr/libexec/PlistBuddy -c 'Print :Entitlements:com.apple.application-identifier' "$work/profile.plist")"
[[ "$profile_app" == "$team.$PACEKILN_BUNDLE_ID" ]] || { echo "The profile does not match the bundle identifier." >&2; exit 1; }
[[ "$PACEKILN_BUILD_NUMBER" =~ ^[1-9][0-9]*$ ]] || { echo "Build number must be a positive integer." >&2; exit 1; }
security find-identity -v -p codesigning | grep -F -- "$PACEKILN_APP_IDENTITY" >/dev/null
Scripts/build-app.sh
Scripts/check.sh
Scripts/stress.sh

app="$work/Pacekiln.app"
ditto 'dist/Pacekiln.app' "$app"
cp "$PACEKILN_PROFILE" "$app/Contents/embedded.provisionprofile"
/usr/libexec/PlistBuddy -c "Set CFBundleIdentifier $PACEKILN_BUNDLE_ID" "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Add PacekilnAppStore bool true' "$app/Contents/Info.plist"
rm -f "$app/Contents/Resources/PacekilnLicense.pub"
/usr/libexec/PlistBuddy -c "Set CFBundleVersion $PACEKILN_BUILD_NUMBER" "$app/Contents/Info.plist"

entitlements="$work/entitlements.plist"
cat > "$entitlements" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>com.apple.security.app-sandbox</key><true/>
<key>com.apple.security.files.user-selected.read-write</key><true/>
<key>com.apple.application-identifier</key><string>$profile_app</string>
<key>com.apple.developer.team-identifier</key><string>$team</string>
</dict></plist>
PLIST
codesign --force --sign "$PACEKILN_APP_IDENTITY" --entitlements "$entitlements" "$app"
codesign --verify --strict --deep "$app"
productbuild --component "$app" /Applications --sign "$PACEKILN_INSTALLER_IDENTITY" "$work/Pacekiln.pkg"
pkgutil --check-signature "$work/Pacekiln.pkg"
mv "$work/Pacekiln.pkg" "dist/Pacekiln-$PACEKILN_BUILD_NUMBER.pkg"
