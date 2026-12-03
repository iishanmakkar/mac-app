# Mac Gauge feature verification

The screenshots show the app’s SwiftUI views rendered on an M1 Mac using local telemetry. The capture method omits the sidebar material. The screenshots document the states exercised on this machine.

| Screen | Verified | Remaining |
|---|---|---|
| Overview | Live battery and memory metrics rendered. | Cross-model layout and data checks. |
| Battery & Updates | Rendered the baseline state. Automated tests verified matching sessions, measured rates, and boundaries. | A real comparison across two macOS builds. |
| Memory Advisor | Rendered live RAM, swap, and pressure. | A representative week of workload history. |
| Used Mac Inspection | Rendered device details, the blue display test, and a checked item. | Manual peripheral checks and the save dialog. |
| Disk Growth | Rendered the empty state. Automated tests verified real folder growth and exclusion of symbolic links. | Folder picker and comparison flow through the UI. |
| Performance History | Rendered a chart using real samples. | Chart selection and long-history interaction. |
| Overnight Drain | Rendered battery samples. Automated comparison tests verified that a session boundary excludes sleep. | Physical overnight sleep and wake. |
| Charger Comparison | Rendered the unplugged state and connection guidance. | A physical charger swap and comparison. |
| Drive Disconnects | The running app recorded mount and unmount events for a temporary disk image. | A physical drive and USB hub disconnect. |
| Battery Health | Rendered estimated capacity and the live cycle count. | Comparison across supported hardware. |
| Battery Benchmark | A full unplugged 60-second run recorded actual battery draw and work completed. | Interrupting a run with a charger connection or sleep. |
