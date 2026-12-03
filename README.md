# Pacekiln

A native, on-device diagnostics app for macOS 14 or later. Pacekiln uses Apple system frameworks, SQLite bundled with macOS, and local system telemetry. Diagnostic history is stored in Application Support.

## Build and verify

Run `Scripts/build-app.sh` to build and locally sign a Universal app. Run `Scripts/check.sh` to check measurement logic, storage, and the bundle architectures. The direct ZIP uses a local ad-hoc signature. Gatekeeper’s normal trusted installation path requires Developer ID and notarization. See DIRECT-RELEASE.md for offline licensing and packaging.

## Compatibility checks

On each supported macOS version and hardware class, verify live readings against Activity Monitor and System Information. Test a real sleep/wake cycle, USB and volume removal, reconnection, a benchmark on battery, plugging in during a benchmark, both charger readings, and the inspection export. On a desktop Mac, verify the battery tools show unavailable values. The before/after report depends on comparable observations on two builds and cannot establish that the update caused a change.

Treat hardware telemetry as optional. IOKit registry keys for battery capacity and adapter attributes can differ across Mac models and macOS releases. Capacity derived from these keys is an estimate and can differ from macOS Battery Health. Keep old databases available when checking a new version so saved measurements can be verified across upgrades.

## Resource use

Free keeps at most 180 samples in the dashboard. Pro loads up to seven days when opening advanced diagnostics. The battery comparison streams up to 90 days from SQLite on a utility queue. Memory Saver can evict inactive history and ask the system allocator to release unused pages. An optional dispatch source triggers trimming on warning or critical memory pressure. Recent process details are sampled only while Performance History is active. Battery Saver reduces scheduled monitoring from once per minute to once every five minutes below the selected charge threshold. The SSD scan and CPU benchmark run on request.


## Editions

Free includes Overview, Battery Health, Battery Saver, Memory Saver, and launch at login. Pro adds Battery & Updates, Memory Advisor, Used Mac Inspection, Disk Growth, Performance History, Overnight Drain, Charger Comparison, Drive Disconnects, Battery Benchmark, and report exports.

Memory Saver shows Pacekiln’s measured physical footprint before and after trimming. The allocator reports its own release count separately. A normal quit request lets each selected application present its save prompts. Memory pressure, compressed memory, and other apps’ working sets are managed by macOS.

## App energy and battery wear

Battery Saver can measure ten seconds of app processor energy on demand. The optional on-battery recorder takes two process-counter readings using the existing monitoring schedule. Each result ranks the five largest observed increases in joules. It groups readable, surviving processes by their outer app bundle and rejects reused PIDs, counter resets and long gaps. The display identifies plugged-in measurements and reports how many processes matched. A Mac without usable task-energy counters shows their availability. Screens, separate services, short-lived processes and GPU work can contribute additional drain. [Apple kernel energy accounting](https://github.com/apple-oss-distributions/xnu/blob/main/doc/observability/recount.md)

Battery Health reads 30 days of local history on request. It shows the median estimated capacity for the earliest and latest measured days, reported cycle counts, observed time plugged in at high charge, and the fraction of observed time under serious or critical system thermal pressure. Thermal history starts with versions that record it. Sampling gaps and sleep are excluded from the duration totals. An individual app’s energy use cannot establish what caused permanent capacity loss. [Apple battery health guidance](https://support.apple.com/en-us/102589)
