# Lyra timeline

Snapshots of Lyra over time, rendered by the app itself (debug snapshot hook, no screen capture).
Each folder is one date. To add one: build a debug bundle (`./Scripts/bundle_app.sh debug`) and run
`Lyra.app/Contents/MacOS/Lyra` with `LYRA_SNAPSHOT_DIR=<dir> LYRA_WINDOW_SIZE=1600x1000
LYRA_QA_INTERFACE_MODE=advanced|lite LYRA_DEMO=1` and two sample songs in `LYRA_AUTOLOAD_A/B`
(note: autoload plays them; turn the volume down), then rebuild the release app.

| Date | Version | What changed since the last entry |
|---|---|---|
| 2026-11-28 | after v1.1 (main, unreleased) | AI DJ keycap with a connection light, key badges, beat-timed Drop/Echo/Brake A/B, seekable progress bars, contained LED light; before the planned AI DJ merge and clean-console overhaul |
