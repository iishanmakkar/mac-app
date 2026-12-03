#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/checks
xcrun swiftc -O -swift-version 5 Sources/MacGauge/History.swift Sources/MacGauge/Telemetry.swift Sources/MacGauge/AppEnergy.swift \
  Tests/Stress/main.swift -o .build/checks/stress
.build/checks/stress
