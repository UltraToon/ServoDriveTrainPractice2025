# Apple Silicon (M1) macOS Script Rules

- Target macOS on Apple Silicon (`arm64`) with `/bin/bash` (Bash 3.2 compatible) and BSD/macOS utilities (`osascript`, `plutil`, `softwareupdate`).
- Trace `set -euo pipefail`, `case` branch labels, subshells, and exit codes before editing.
- Keep Rosetta (`x86_64` Java 8) and ARM64 (`lwjgl-arm64` / native `dylib`) paths cleanly separated and never mix architectures.
- Handle `osascript` cancellations/timeouts and `curl`/API empty outputs without triggering unintended `set -e` exits.
- Run `bash -n <file>` and `shellcheck -s bash <file>` (when available) and fix all errors/warnings before finishing.
- Disregard the majority of other files in the repo in the heiarchies above, it is purely vanity. The only things important is the setup.sh files
