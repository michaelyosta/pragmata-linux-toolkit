#!/usr/bin/env bash
# First-time portable setup for PRAGMATA Linux Toolkit:
# - Checks Steam/Proton & GTK4/Libadwaita dependencies
# - Downloads latest official praydog/REFramework-nightly dinput8.dll
# - Initializes re2_fw_config.txt (MenuOpen=false) & trainer data files
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GAME_DIR="$SCRIPT_DIR"
FORCE_REF=0
SKIP_REF=0
CHECK_ONLY=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --dir) GAME_DIR="$(readlink -f "$2")"; shift 2 ;;
        --force-reframework) FORCE_REF=1; shift ;;
        --skip-reframework) SKIP_REF=1; shift ;;
        --check-only) CHECK_ONLY=1; shift ;;
        -h|--help)
            cat <<'EOF'
Usage: ./setup.sh [options]
  --dir <path>           Path to PRAGMATA game folder (default: script directory)
  --force-reframework    Force re-download latest REFramework nightly dinput8.dll
  --skip-reframework     Skip downloading REFramework
  --check-only           Only check dependencies without downloading/modifying files
EOF
            exit 0
            ;;
        *) echo "Unknown option: $1" >&2; exit 1 ;;
    esac
done

log()  { printf '\033[1;36m[setup]\033[0m %s\n' "$*"; }
ok()   { printf '\033[1;32m[ OK  ]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[WARN ]\033[0m %s\n' "$*"; }
err()  { printf '\033[1;31m[ERR  ]\033[0m %s\n' "$*"; }

log "Target directory: $GAME_DIR"

if [[ -f "$GAME_DIR/PRAGMATA.exe" ]]; then
    ok "Found PRAGMATA.exe"
else
    warn "PRAGMATA.exe not found in $GAME_DIR"
    warn "Copy toolkit files into your PRAGMATA game folder or run: ./install.sh /path/to/PRAGMATA"
fi

# 1. Check required CLI tools
for tool in curl unzip python3; do
    if command -v "$tool" >/dev/null 2>&1; then
        ok "Found $tool"
    else
        err "Missing required tool: $tool"
    fi
done

# 2. Check GTK4 + Libadwaita for native Linux GUI
if python3 -c 'import gi; gi.require_version("Gtk","4.0"); gi.require_version("Adw","1"); from gi.repository import Gtk, Adw' 2>/dev/null; then
    ok "Python GTK4 + Libadwaita available (native Wayland GUI ready)"
else
    warn "Python GTK4 / Libadwaita not installed. The in-game ImGui menu (Insert) will still work!"
    echo "       To enable the native Linux GTK4 window, install:"
    echo "         Ubuntu/Debian: sudo apt install python3-gi gir1.2-gtk-4.0 gir1.2-adw-1"
    echo "         Fedora:        sudo dnf install python3-gobject gtk4 libadwaita"
    echo "         Arch/SteamOS:  sudo pacman -S python-gobject gtk4 libadwaita"
fi

# 3. Check Steam & Proton via run_pragmata.sh --dry-run (if PRAGMATA.exe exists)
if [[ -f "$GAME_DIR/PRAGMATA.exe" && -x "$GAME_DIR/run_pragmata.sh" ]]; then
    if "$GAME_DIR/run_pragmata.sh" --dry-run; then
        ok "Proton environment check passed"
    else
        warn "Proton not auto-detected yet — install Proton Experimental or GE-Proton in Steam (or export PROTON_PATH)"
    fi
fi

if [[ "$CHECK_ONLY" -eq 1 ]]; then
    exit 0
fi

# 4. Download latest official REFramework nightly dinput8.dll
if [[ "$SKIP_REF" -eq 0 ]]; then
    NEED_DL=0
    if [[ ! -f "$GAME_DIR/dinput8.dll" || "$FORCE_REF" -eq 1 ]]; then
        NEED_DL=1
    else
        ok "dinput8.dll already exists (use --force-reframework to update to latest nightly)"
    fi

    if [[ "$NEED_DL" -eq 1 ]]; then
        log "Fetching latest REFramework nightly from github.com/praydog/REFramework-nightly ..."
        TMP_DIR="$(mktemp -d)"
        trap 'rm -rf "$TMP_DIR"' EXIT

        DL_URL="$(curl -fsSL "https://api.github.com/repos/praydog/REFramework-nightly/releases/latest" | python3 -c '
import sys, json
r = json.load(sys.stdin)
for a in r.get("assets", []):
    if a.get("name") == "REFramework.zip":
        print(a["browser_download_url"])
        break
')"
        if [[ -z "$DL_URL" ]]; then
            err "Could not find REFramework.zip in latest release. Download manually from https://github.com/praydog/REFramework-nightly/releases"
            exit 1
        fi

        log "Downloading $DL_URL ..."
        curl -fL --progress-bar "$DL_URL" -o "$TMP_DIR/REFramework.zip"

        if [[ -f "$GAME_DIR/dinput8.dll" ]]; then
            cp -f "$GAME_DIR/dinput8.dll" "$GAME_DIR/dinput8.dll.bak"
            warn "Backed up previous dinput8.dll to dinput8.dll.bak"
        fi
        rm -rf "$GAME_DIR/_storage_"
        unzip -o -j "$TMP_DIR/REFramework.zip" "dinput8.dll" -d "$GAME_DIR/" >/dev/null

        SIZE="$(stat -c%s "$GAME_DIR/dinput8.dll" 2>/dev/null || echo 0)"
        if [[ "$SIZE" -lt 5000000 ]]; then
            err "Downloaded dinput8.dll looks too small ($SIZE bytes)!"
            exit 1
        fi
        ok "Installed latest REFramework nightly dinput8.dll ($((SIZE / 1024 / 1024)) MB)"
    fi
fi

# 5. Ensure clean re2_fw_config.txt so REFramework doesn't trap input at startup
CFG_FILE="$GAME_DIR/re2_fw_config.txt"
if [[ ! -f "$CFG_FILE" ]]; then
    cat > "$CFG_FILE" <<'EOF'
REFrameworkConfig_MenuKey_V2=45
REFrameworkConfig_MenuOpen=false
REFrameworkConfig_RememberMenuState=false
ScriptRunner_LogToDisk=false
EOF
    ok "Created default re2_fw_config.txt (MenuOpen=false, toggle key = Insert)"
else
    if grep -q '^REFrameworkConfig_MenuOpen=true' "$CFG_FILE"; then
        sed -i 's/^REFrameworkConfig_MenuOpen=true/REFrameworkConfig_MenuOpen=false/' "$CFG_FILE"
        ok "Updated re2_fw_config.txt: REFrameworkConfig_MenuOpen=false"
    fi
fi

# 6. Prepare trainer data directory & initial JSON files
mkdir -p "$GAME_DIR/reframework/autorun" "$GAME_DIR/reframework/data"
[[ -f "$GAME_DIR/reframework/data/pragmata_trainer_cmd.json" ]] || printf '{"seq": 0}\n' > "$GAME_DIR/reframework/data/pragmata_trainer_cmd.json"
[[ -f "$GAME_DIR/reframework/data/pragmata_trainer_config.json" ]] || printf '{}\n' > "$GAME_DIR/reframework/data/pragmata_trainer_config.json"
ok "Trainer data directory initialized"

echo ""
ok "Setup complete! Launch with:"
echo "  ./run_pragmata_with_trainer.sh   (Game + Native Linux GTK4 Trainer)"
echo "  ./run_pragmata.sh                (Game only, in-game trainer via Insert)"
