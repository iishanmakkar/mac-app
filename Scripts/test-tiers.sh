#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/checks
xcrun swiftc -D CAPTURE_QA -whole-module-optimization -swift-version 5 \
  -target "$(uname -m)-apple-macosx14.0" -sdk "$(xcrun --show-sdk-path)" \
  Sources/MacGauge/*.swift Tests/Tiers/Runner.swift -o .build/checks/tiers
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
osacompile -s -o "$work/Pacekiln Quit Test.app" -e 'on idle' -e 'return 120' -e 'end idle'
.build/checks/tiers "$work/Pacekiln Quit Test.app"
