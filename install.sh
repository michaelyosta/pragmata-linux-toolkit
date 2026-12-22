#!/usr/bin/env bash
# Installs PRAGMATA Linux Toolkit into a target PRAGMATA game directory.
set -euo pipefail

SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [[ $# -lt 1 ]]; then
    echo "Usage: ./install.sh <path-to-PRAGMATA-folder> [--no-setup]"
    exit 1
fi

TARGET_DIR="$(readlink -f "$1")"
RUN_SETUP=1
[[ "${2:-}" == "--no-setup" ]] && RUN_SETUP=0

if [[ ! -d "$TARGET_DIR" ]]; then
    echo "ERROR: Target directory does not exist: $TARGET_DIR" >&2
    exit 1
fi
if [[ ! -f "$TARGET_DIR/PRAGMATA.exe" ]]; then
    echo "WARNING: PRAGMATA.exe was not found in $TARGET_DIR (continuing anyway)." >&2
fi

mkdir -p "$TARGET_DIR/reframework/autorun" "$TARGET_DIR/reframework/data"
cp -f "$SRC_DIR/run_pragmata.sh" "$TARGET_DIR/"
cp -f "$SRC_DIR/run_pragmata_with_trainer.sh" "$TARGET_DIR/"
cp -f "$SRC_DIR/setup.sh" "$TARGET_DIR/"
cp -f "$SRC_DIR/pragmata_trainer_gtk.py" "$TARGET_DIR/"
cp -f "$SRC_DIR/reframework/autorun/pragmata_linux_trainer.lua" "$TARGET_DIR/reframework/autorun/"

chmod +x "$TARGET_DIR/run_pragmata.sh" \
         "$TARGET_DIR/run_pragmata_with_trainer.sh" \
         "$TARGET_DIR/setup.sh" \
         "$TARGET_DIR/pragmata_trainer_gtk.py"

echo "[install] Copied toolkit files to: $TARGET_DIR"

if [[ "$RUN_SETUP" -eq 1 ]]; then
    "$TARGET_DIR/setup.sh"
fi
