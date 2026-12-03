#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/checks
xcrun swiftc -D CAPTURE_QA -whole-module-optimization -swift-version 5 \
  -target "$(uname -m)-apple-macosx14.0" -sdk "$(xcrun --show-sdk-path)" \
  Sources/MacGauge/*.swift Tests/Views/Runner.swift -o .build/checks/views
.build/checks/views
