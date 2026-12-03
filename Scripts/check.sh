#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/checks
xcrun swiftc -swift-version 5 Sources/MacGauge/History.swift Sources/MacGauge/Telemetry.swift Sources/MacGauge/AppEnergy.swift \
  Tests/main.swift -o .build/checks/accuracy
.build/checks/accuracy
xcrun swiftc -swift-version 5 Sources/MacGauge/DirectLicense.swift Tests/License/main.swift -o .build/checks/license
.build/checks/license

if [[ -d 'dist/Pacekiln.app' ]]; then
  codesign --verify --deep --strict 'dist/Pacekiln.app'
  arches="$(xcrun lipo -archs 'dist/Pacekiln.app/Contents/MacOS/MacGauge')"
  [[ " $arches " == *" arm64 "* && " $arches " == *" x86_64 "* ]]
fi
