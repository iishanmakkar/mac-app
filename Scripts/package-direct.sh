#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
: "${PACEKILN_LICENSE_PUBLIC_KEY:?Set the release verification key path}"
app="dist/Pacekiln.app"
work="$(mktemp -d dist/.pack.XXXXXX)"
trap 'rm -rf "$work"' EXIT
archive="Pacekiln-macOS.zip"
ditto -c -k --norsrc --keepParent "$app" "$work/$archive"
ditto -x -k "$work/$archive" "$work/extracted"
bundle="$work/extracted/Pacekiln.app"
codesign --verify --deep --strict "$bundle"
arches="$(xcrun lipo -archs "$bundle/Contents/MacOS/MacGauge")"
[[ " $arches " == *" arm64 "* && " $arches " == *" x86_64 "* ]]
cmp "$PACEKILN_LICENSE_PUBLIC_KEY" "$bundle/Contents/Resources/PacekilnLicense.pub"
python3 - "$bundle" <<'PY'
import pathlib, sys
root = pathlib.Path(sys.argv[1])
expected = {
    'Contents/Info.plist', 'Contents/MacOS/MacGauge',
    'Contents/Resources/MacGauge.icns', 'Contents/Resources/PacekilnLicense.pub',
    'Contents/_CodeSignature/CodeResources'
}
actual = {str(p.relative_to(root)) for p in root.rglob('*') if p.is_file() or p.is_symlink()}
if actual != expected or any(p.is_symlink() for p in root.rglob('*')):
    sys.exit("Unexpected content in direct release bundle.")
if (root/'Contents/Resources/PacekilnLicense.pub').stat().st_size != 32:
    sys.exit("Invalid public key length.")
PY
(cd "$work" && shasum -a 256 "$archive" > "$archive.sha256" && shasum -a 256 -c "$archive.sha256")
mv "$work/$archive" "$work/$archive.sha256" dist/
