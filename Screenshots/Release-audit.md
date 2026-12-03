# Pacekiln release audit

Test host was an Apple M1 Mac running macOS build 26B131. The universal executable contains arm64 and x86_64. Only arm64 was executed in this audit.

| Feature | Evidence | Open production check |
|---|---|---|
| Overview | App launched and recorded live telemetry. | Representative Apple silicon and Intel machines. |
| Battery & Updates | Session math, comparison eligibility, and streaming report parity passed. Stress test processed 20,000 samples. | Real measurements on both sides of an OS upgrade. |
| Memory Advisor | Live memory pressure and swap rendered. | Representative seven-day workloads. |
| Used Mac Inspection | Display test and checked state rendered in prior capture. | Full manual checklist and export through the save dialog. |
| Disk Growth | Two scans of 10,000 real files returned exact growth and deletion deltas. | Permissions, removable volumes, and very large trees through the UI. |
| Performance History | Forty live samples passed CPU range checks. Lightweight sampling skipped process enumeration. | Long-duration profiling and chart interaction. |
| Overnight Drain | Sleep segmentation passed the regression test. | Physical overnight sleep and wake on several Macs. |
| Charger Comparison | Unplugged status rendered in prior capture. | Physical charger swaps and checking readings against hardware. |
| Drive Disconnects | The running release candidate persisted every event from three disk-image mount and unmount cycles. | Physical USB and Thunderbolt disconnects. |
| Battery Health | Capacity estimate and cycle count read on the M1. | Model-by-model comparison with macOS health reporting. |
| Battery Benchmark | Prior run completed a full 60-second unplugged test with measured draw. | Interruption, model coverage, and repeated comparisons. |
| Battery Saver | Tests selected 300 or 60 seconds correctly for threshold, AC, disabled, and unknown cases. | Controlled long-run battery impact and physical power transitions. |
| Memory Saver | Manual trim and the opt-in warning handler called the allocator and measured process footprint. A 400-sample test discarded 220 in-memory entries and reloaded all 400. A disposable application accepted a normal quit and exited. A stale PID selection was rejected. | Natural critical-pressure events and unsaved-document prompts across third-party apps. |
| App energy ranking | Tested energy units, helper grouping, reused PIDs, counter resets, unavailable counters and long gaps. | Unplugged ranking against a controlled workload across hardware generations. |
| Battery wear history | Checked daily capacity medians, cycle-count changes and exclusion of an overnight data gap from thermal exposure. | Multi-week comparisons with macOS health estimates on aging batteries. |
| Launch at Login | Registration code calls Apple's service and exposes its status. | Actual sign-out/sign-in test on a distribution-signed build. |
| Local history | Four concurrent writers inserted 20,000 rows, and a reopened connection read all rows in order. | Long-running soak and upgrades on a second machine. |

## Distribution and billing

The direct ZIP uses an ad-hoc signature. Gatekeeper rejected the local assessment. Clean-machine installation remains unverified. Direct Pro licenses verify offline and support expiration and re-entry after reinstalls. Live checkout, payment reconciliation, automatic renewals, and delivery of new codes require a configured sales channel. The owner confirmed that no checkout exists yet.

## Reproducing the audit

Run `Scripts/check.sh` for measurement regressions and signature checks, `Scripts/stress.sh` for filesystem and database workloads, `Scripts/test-tiers.sh` for feature access and memory actions, and `Scripts/test-views.sh` for screen rendering. The screenshot harness uses real telemetry and a temporary signing key. It leaves customer preferences and production licenses alone.


## Free and Pro

All 14 screens were rendered in each edition. OCR checked that the Pro prompt appeared on the nine restricted Free screens and disappeared after signed activation. The captured PNGs live in `Screenshots/Tier-audit/Free` and `Screenshots/Tier-audit/Pro`. The window capture omits the macOS sidebar material. Tier tests also invoked locked operations directly, restored access from isolated preferences, exercised expiry while the app stayed open, and tested a missing verification key.
