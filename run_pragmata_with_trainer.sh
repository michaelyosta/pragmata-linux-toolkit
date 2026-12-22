#!/usr/bin/env bash
# Launches both the native Linux GTK4 Trainer and PRAGMATA via Proton + REFramework.
set -euo pipefail

GAME_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [[ ! -f "$GAME_DIR/dinput8.dll" ]]; then
    echo "[pragmata-linux] REFramework (dinput8.dll) not found — running ./setup.sh first..."
    "$GAME_DIR/setup.sh"
fi

# Launch native GTK4/Libadwaita trainer window if PyGObject + GTK4 + Adw are installed
if ! pgrep -f "pragmata_trainer_gtk\.py" >/dev/null 2>&1; then
    if python3 -c 'import gi; gi.require_version("Gtk","4.0"); gi.require_version("Adw","1"); from gi.repository import Gtk, Adw' 2>/dev/null; then
        nohup python3 "$GAME_DIR/pragmata_trainer_gtk.py" >/dev/null 2>&1 &
    else
        echo "[pragmata-linux] Note: GTK4/Libadwaita not installed; using in-game ImGui menu (press Insert)."
    fi
fi

# Launch PRAGMATA if not already running
if ! pgrep -f "PRAGMATA\.exe" >/dev/null 2>&1; then
    exec "$GAME_DIR/run_pragmata.sh" "$@"
fi
