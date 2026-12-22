#!/usr/bin/env bash
# Portable Linux launcher for PRAGMATA via GE-Proton / Steam Proton + REFramework.
# Fixes:
#   1. Standalone steam.exe / lsteamclient assertion crash (uses `proton runinprefix`)
#   2. Missing vkd3d-proton / DXVK DLLs & overrides in runinprefix mode
#      (fixes "AtomicInt64OnDescriptorHeapResourceSupported" on GTX 10xx & others)
#   3. SMPTE TV color bars on all intro/title/in-game video screens:
#      Official Valve Proton strips H.264 decoding from libavcodec.so.58 and replaces
#      H.264 streams with blank.mkv (color bars) outside Steam's transcoded media cache.
#      Automatically prefers GE-Proton (full FFmpeg H.264/HEVC/AAC decoding) and wires
#      fallback Steam/SLR codec libs if only official Proton is installed.
#   4. Multi-GPU mis-selection (automatically picks the highest-VRAM GPU if >1 NVIDIA GPU)
#   5. Non-ASCII / Cyrillic path mojibake in REFramework (maps ASCII drive G: -> game dir)
#   6. Automatic dinput8=n,b override so REFramework & Lua trainer load cleanly
set -euo pipefail

GAME_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DRY_RUN=0
INIT_ONLY=0
EXTRA_ARGS=()

for arg in "$@"; do
    if [[ "$arg" == "--dry-run" ]]; then
        DRY_RUN=1
    elif [[ "$arg" == "--init-prefix-only" ]]; then
        INIT_ONLY=1
    else
        EXTRA_ARGS+=("$arg")
    fi
done

log() { printf '[pragmata-linux] %s\n' "$*"; }
die() { printf '[pragmata-linux] ERROR: %s\n' "$*" >&2; exit 1; }

if [[ ! -f "$GAME_DIR/PRAGMATA.exe" ]]; then
    die "PRAGMATA.exe not found in: $GAME_DIR
Place these files in your PRAGMATA game directory (or run ./install.sh /path/to/PRAGMATA)."
fi

# 1. Detect Steam installation directory
detect_steam_dir() {
    if [[ -n "${STEAM_COMPAT_CLIENT_INSTALL_PATH:-}" && -d "${STEAM_COMPAT_CLIENT_INSTALL_PATH}" ]]; then
        printf '%s\n' "$STEAM_COMPAT_CLIENT_INSTALL_PATH"
        return 0
    fi
    local candidates=(
        "${HOME}/.local/share/Steam"
        "${HOME}/.steam/steam"
        "${HOME}/.steam/root"
        "${HOME}/snap/steam/common/.local/share/Steam"
        "${HOME}/.var/app/com.valvesoftware.Steam/.local/share/Steam"
    )
    for d in "${candidates[@]}"; do
        if [[ -d "$d/steamapps" ]]; then
            readlink -f "$d"
            return 0
        fi
    done
    return 1
}

STEAM_DIR="$(detect_steam_dir || true)"
if [[ -z "$STEAM_DIR" && -z "${PROTON_PATH:-}" ]]; then
    die "Steam installation not found. Install Steam + Proton (Experimental or GE-Proton) or set PROTON_PATH=/path/to/proton"
fi

# Collect all Steam library roots from libraryfolders.vdf
collect_steam_libraries() {
    local root="$1"
    [[ -n "$root" && -d "$root" ]] || return 0
    printf '%s\n' "$root"
    local vdf="$root/steamapps/libraryfolders.vdf"
    if [[ -f "$vdf" ]]; then
        grep -E '"path"' "$vdf" | sed -E 's/.*"path"[[:space:]]+"([^"]+)".*/\1/' | while IFS= read -r lib; do
            [[ -d "$lib" ]] && printf '%s\n' "$lib"
        done
    fi
}

# 2. Detect best available Proton binary
detect_proton() {
    if [[ -n "${PROTON_PATH:-}" ]]; then
        if [[ -x "$PROTON_PATH" ]]; then
            printf '%s\n' "$PROTON_PATH"
            return 0
        elif [[ -x "$PROTON_PATH/proton" ]]; then
            printf '%s\n' "$PROTON_PATH/proton"
            return 0
        fi
        die "PROTON_PATH is set to '$PROTON_PATH', but no executable 'proton' was found there."
    fi

    local libs=()
    if [[ -n "$STEAM_DIR" ]]; then
        mapfile -t libs < <(collect_steam_libraries "$STEAM_DIR" | awk '!seen[$0]++')
    fi

    # Preference 1: Newest GE-Proton in compatibilitytools.d
    # (GE-Proton bundles full FFmpeg with H.264/HEVC/AAC decoders so intro videos and
    #  in-game screens play properly instead of Valve's SMPTE color-bar placeholder)
    local compat_dirs=(
        "${STEAM_DIR}/compatibilitytools.d"
        "${HOME}/.local/share/Steam/compatibilitytools.d"
        "${HOME}/.steam/root/compatibilitytools.d"
        "${HOME}/snap/steam/common/.local/share/Steam/compatibilitytools.d"
        "${HOME}/.var/app/com.valvesoftware.Steam/.local/share/Steam/compatibilitytools.d"
        "/usr/share/steam/compatibilitytools.d"
    )
    local ge_candidates=()
    for cd_dir in "${compat_dirs[@]}"; do
        [[ -d "$cd_dir" ]] || continue
        while IFS= read -r p; do
            [[ -x "$p" ]] && ge_candidates+=("$p")
        done < <(find "$cd_dir" -maxdepth 2 -name "proton" -type f 2>/dev/null)
    done
    if [[ "${#ge_candidates[@]}" -gt 0 ]]; then
        local ge_best=""
        # Prefer GE-Proton builds first, sorted by version
        ge_best="$(printf '%s\n' "${ge_candidates[@]}" | awk '!seen[$0]++' | grep -i 'GE-Proton' | sort -V | tail -n1 || true)"
        [[ -z "$ge_best" ]] && ge_best="$(printf '%s\n' "${ge_candidates[@]}" | awk '!seen[$0]++' | sort -V | tail -n1 || true)"
        if [[ -n "$ge_best" ]]; then
            printf '%s\n' "$ge_best"
            return 0
        fi
    fi

    # Preference 2: Proton - Experimental (best official vkd3d-proton support;
    # note: official Valve Proton strips H.264 decoding outside Steam transcoded cache)
    for lib in "${libs[@]}"; do
        if [[ -x "$lib/steamapps/common/Proton - Experimental/proton" ]]; then
            printf '%s\n' "$lib/steamapps/common/Proton - Experimental/proton"
            return 0
        fi
    done

    # Preference 3: Highest numbered official Proton (11, 10, 9, ...)
    local best_official=""
    for lib in "${libs[@]}"; do
        [[ -d "$lib/steamapps/common" ]] || continue
        while IFS= read -r p; do
            [[ -x "$p" ]] && best_official="$p"
        done < <(find "$lib/steamapps/common" -maxdepth 2 -path "*/Proton*/proton" -type f 2>/dev/null | sort -V)
    done
    if [[ -n "$best_official" ]]; then
        printf '%s\n' "$best_official"
        return 0
    fi

    return 1
}

PROTON="$(detect_proton || true)"
if [[ -z "$PROTON" ]]; then
    die "No Proton installation found. Install 'Proton - Experimental' or 'GE-Proton' in Steam, or set PROTON_PATH=/path/to/proton"
fi
PROTON_DIR="$(cd "$(dirname "$PROTON")" && pwd)"

# 3. Prefix & Steam environment
export STEAM_COMPAT_CLIENT_INSTALL_PATH="${STEAM_DIR:-${HOME}/.local/share/Steam}"
export STEAM_COMPAT_DATA_PATH="${STEAM_COMPAT_DATA_PATH:-${HOME}/.local/share/proton-prefixes/pragmata}"
export SteamAppId="${SteamAppId:-3357650}"
export SteamGameId="${SteamGameId:-3357650}"

# 4. Detect NVIDIA vs AMD/Intel for NVAPI + multi-GPU selection
HAS_NVIDIA=0
if grep -qE '^(nvidia|nouveau|nova) ' /proc/modules 2>/dev/null || command -v nvidia-smi >/dev/null 2>&1; then
    HAS_NVIDIA=1
fi

if [[ -n "${PRAGMATA_GPU:-}" ]]; then
    export VKD3D_FILTER_DEVICE_NAME="$PRAGMATA_GPU"
    export DXVK_FILTER_DEVICE_NAME="$PRAGMATA_GPU"
elif [[ "$HAS_NVIDIA" -eq 1 ]] && command -v nvidia-smi >/dev/null 2>&1; then
    # Auto-pick highest-VRAM discrete NVIDIA GPU when multiple NVIDIA GPUs exist
    mapfile -t nv_gpus < <(nvidia-smi --query-gpu=memory.total,name --format=csv,noheader,nounits 2>/dev/null | sort -t',' -k1 -nr || true)
    if [[ "${#nv_gpus[@]}" -ge 2 ]]; then
        BEST_GPU="$(printf '%s' "${nv_gpus[0]}" | cut -d',' -f2- | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
        if [[ -n "$BEST_GPU" ]]; then
            export VKD3D_FILTER_DEVICE_NAME="$BEST_GPU"
            export DXVK_FILTER_DEVICE_NAME="$BEST_GPU"
        fi
    fi
fi

# 5. DLL overrides + Linux GPU/shader performance tuning
DLL_OVERRIDES="d3d12=n;d3d12core=n;dxgi=n;d3d11=n;d3d10core=n;d3d9=n;dinput8=n,b"
if [[ "$HAS_NVIDIA" -eq 1 ]]; then
    DLL_OVERRIDES="${DLL_OVERRIDES};nvapi64=n;nvofapi64=n;nvapi=n;nvcuda=b"
    export DXVK_ENABLE_NVAPI="${DXVK_ENABLE_NVAPI:-1}"
    # Prevent NVIDIA driver from evicting PRAGMATA's large DX12/Vulkan shader cache
    export __GL_SHADER_DISK_CACHE="${__GL_SHADER_DISK_CACHE:-1}"
    export __GL_SHADER_DISK_CACHE_SKIP_CLEANUP="${__GL_SHADER_DISK_CACHE_SKIP_CLEANUP:-1}"
    export __GL_SHADER_DISK_CACHE_SIZE="${__GL_SHADER_DISK_CACHE_SIZE:-10737418240}"
    export __GL_THREADED_OPTIMIZATIONS="${__GL_THREADED_OPTIMIZATIONS:-1}"
fi
export VKD3D_SHADER_CACHE_PATH="${VKD3D_SHADER_CACHE_PATH:-${STEAM_COMPAT_DATA_PATH}/vkd3d-cache}"
mkdir -p "$VKD3D_SHADER_CACHE_PATH"

if [[ -n "${WINEDLLOVERRIDES:-}" ]]; then
    export WINEDLLOVERRIDES="${DLL_OVERRIDES};${WINEDLLOVERRIDES}"
else
    export WINEDLLOVERRIDES="${DLL_OVERRIDES}"
fi

# 6. Helper: copy DLL if source exists (supports both new x86_64-windows and legacy lib64 layouts)
copy_proton_dll_set() {
    local sub="$1"
    shift
    local dst64="$STEAM_COMPAT_DATA_PATH/pfx/drive_c/windows/system32"
    local dst32="$STEAM_COMPAT_DATA_PATH/pfx/drive_c/windows/syswow64"
    mkdir -p "$dst64" "$dst32"

    local src64="" src32=""
    if [[ -d "$PROTON_DIR/files/lib/wine/$sub/x86_64-windows" ]]; then
        src64="$PROTON_DIR/files/lib/wine/$sub/x86_64-windows"
        src32="$PROTON_DIR/files/lib/wine/$sub/i386-windows"
    elif [[ -d "$PROTON_DIR/files/lib64/wine/$sub" ]]; then
        src64="$PROTON_DIR/files/lib64/wine/$sub"
        src32="$PROTON_DIR/files/lib/wine/$sub"
    elif [[ -d "$PROTON_DIR/files/lib/wine/$sub" ]]; then
        src64="$PROTON_DIR/files/lib/wine/$sub"
    fi

    for dll in "$@"; do
        if [[ -n "$src64" && -f "$src64/$dll" ]]; then
            rm -f "$dst64/$dll"
            cp -f "$src64/$dll" "$dst64/$dll"
        fi
        if [[ -n "$src32" && -f "$src32/$dll" ]]; then
            rm -f "$dst32/$dll"
            cp -f "$src32/$dll" "$dst32/$dll"
        fi
    done
}

# 7. Ensure prefix exists and has Proton's vkd3d-proton, DXVK, and NVAPI DLLs installed
ensure_prefix_ready() {
    local pfx="$STEAM_COMPAT_DATA_PATH/pfx"
    local stamp="$STEAM_COMPAT_DATA_PATH/.toolkit_proton_ver"
    local cur_ver="unknown"
    [[ -f "$PROTON_DIR/version" ]] && cur_ver="$(tr -d '\r\n' < "$PROTON_DIR/version")"
    local wanted_sig="${PROTON_DIR}|${cur_ver}|nv=${HAS_NVIDIA}"

    if [[ ! -d "$pfx/drive_c/windows/system32" || ! -f "$pfx/system.reg" ]]; then
        log "Initializing new Proton prefix at $STEAM_COMPAT_DATA_PATH ..."
        mkdir -p "$STEAM_COMPAT_DATA_PATH"
        "$PROTON" runinprefix wineboot -u >/dev/null 2>&1 || "$PROTON" runinprefix cmd /c exit >/dev/null 2>&1 || true
    fi

    local prev_sig=""
    [[ -f "$stamp" ]] && prev_sig="$(cat "$stamp" 2>/dev/null || true)"

    if [[ "$prev_sig" != "$wanted_sig" || ! -f "$pfx/drive_c/windows/system32/d3d12core.dll" || ! -f "$pfx/drive_c/windows/system32/dxgi.dll" ]]; then
        log "Syncing vkd3d-proton & DXVK DLLs from Proton into prefix..."
        copy_proton_dll_set "vkd3d-proton" d3d12.dll d3d12core.dll
        copy_proton_dll_set "dxvk" dxgi.dll d3d11.dll d3d10core.dll d3d9.dll d3d8.dll
        if [[ "$HAS_NVIDIA" -eq 1 ]]; then
            copy_proton_dll_set "nvapi" nvapi64.dll nvofapi64.dll nvapi.dll
        fi
        # Clear stale GStreamer plugin registry whenever Proton build changes
        rm -rf "$STEAM_COMPAT_DATA_PATH/gstreamer-1.0"
        printf '%s\n' "$wanted_sig" > "$stamp"
    fi

    # Map pure-ASCII drive G: -> GAME_DIR to eliminate REFramework Cyrillic/UTF-8 mojibake
    mkdir -p "$pfx/dosdevices"
    ln -sfn "$GAME_DIR" "$pfx/dosdevices/g:"
}

# 7b. Media codec wiring for official Proton builds (GE-Proton bundles its own full FFmpeg)
HAS_BUNDLED_FFMPEG=0
if [[ -n "$(find "$PROTON_DIR/files/lib" "$PROTON_DIR/files/lib64" -maxdepth 2 -name 'libavcodec.so*' 2>/dev/null | head -n1)" ]]; then
    HAS_BUNDLED_FFMPEG=1
fi

setup_fallback_codec_libs() {
    [[ "$HAS_BUNDLED_FFMPEG" -eq 1 ]] && return 0
    local extra_ld=()
    if [[ -n "$STEAM_DIR" ]]; then
        [[ -d "$STEAM_DIR/ubuntu12_64/video" ]] && extra_ld+=("$STEAM_DIR/ubuntu12_64/video")
        [[ -d "$STEAM_DIR/ubuntu12_32/video" ]] && extra_ld+=("$STEAM_DIR/ubuntu12_32/video")
    fi

    # Symlink isolated libvpx/libtheora from SteamLinuxRuntime (never libc.so.6!)
    # so official Proton's libgstvpx.so / libgsttheora.so load cleanly outside Steam container
    local slr_lib=""
    if [[ -n "$STEAM_DIR" ]]; then
        slr_lib="$(ls -d \
            "$STEAM_DIR/steamapps/common/SteamLinuxRuntime_4"/steamrt4_platform_*/files/lib/x86_64-linux-gnu \
            "$STEAM_DIR/steamapps/common/SteamLinuxRuntime_sniper"/sniper_platform_*/files/lib/x86_64-linux-gnu \
            2>/dev/null | head -n1 || true)"
    fi
    if [[ -n "$slr_lib" && -d "$slr_lib" ]]; then
        local codec_dir="$STEAM_COMPAT_DATA_PATH/codec-libs/x86_64"
        mkdir -p "$codec_dir"
        for soname in libvpx.so.9 libvpx.so.6 libtheoradec.so.1 libtheoraenc.so.1; do
            local match
            match="$(ls "$slr_lib"/${soname}* 2>/dev/null | head -n1 || true)"
            if [[ -n "$match" ]]; then
                ln -sfn "$(readlink -f "$match")" "$codec_dir/$soname"
            fi
        done
        extra_ld+=("$codec_dir")
    fi

    if [[ "${#extra_ld[@]}" -gt 0 ]]; then
        local joined
        joined="$(IFS=:; echo "${extra_ld[*]}")"
        export LD_LIBRARY_PATH="${joined}${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
    fi
}

if [[ "$DRY_RUN" -eq 1 ]]; then
    log "DRY RUN summary:"
    log "  GAME_DIR  = $GAME_DIR"
    log "  STEAM_DIR = ${STEAM_DIR:-<none>}"
    log "  PROTON    = $PROTON"
    log "  FFMPEG    = $([[ "$HAS_BUNDLED_FFMPEG" -eq 1 ]] && echo "bundled (full H.264/HEVC codecs)" || echo "Steam fallback (install GE-Proton via ./setup.sh for H.264 videos)")"
    log "  PREFIX    = $STEAM_COMPAT_DATA_PATH"
    log "  NVIDIA    = $HAS_NVIDIA"
    log "  GPU_FILTER= ${VKD3D_FILTER_DEVICE_NAME:-<auto>}"
    log "  OVERRIDES = $WINEDLLOVERRIDES"
    log "  REFramework dinput8.dll = $([[ -f "$GAME_DIR/dinput8.dll" ]] && echo "present" || echo "MISSING (run ./setup.sh)")"
    exit 0
fi

ensure_prefix_ready
setup_fallback_codec_libs

if [[ "$HAS_BUNDLED_FFMPEG" -eq 0 ]]; then
    log "NOTE: Using official Valve Proton without bundled H.264 codecs — in-game videos/screens may show color bars."
    log "      Run ./setup.sh to install GE-Proton automatically for full video playback."
fi

if [[ "$INIT_ONLY" -eq 1 ]]; then
    log "Prefix ready at: $STEAM_COMPAT_DATA_PATH"
    exit 0
fi

# Ensure trainer JSON files exist so REFramework never logs empty-file JSON errors
if [[ -f "$GAME_DIR/reframework/autorun/pragmata_linux_trainer.lua" ]]; then
    mkdir -p "$GAME_DIR/reframework/data"
    [[ -f "$GAME_DIR/reframework/data/pragmata_trainer_cmd.json" ]] || printf '{"seq": 0}\n' > "$GAME_DIR/reframework/data/pragmata_trainer_cmd.json"
    [[ -f "$GAME_DIR/reframework/data/pragmata_trainer_config.json" ]] || printf '{}\n' > "$GAME_DIR/reframework/data/pragmata_trainer_config.json"
fi

if [[ "${PRAGMATA_DISABLE_WINE_DETECTION:-0}" == "1" ]]; then
    EXTRA_ARGS+=("/WineDetectionEnabled:False")
fi

LAUNCH_PREFIX=()
if [[ "${PRAGMATA_NO_GAMEMODE:-0}" != "1" ]] && command -v gamemoderun >/dev/null 2>&1; then
    LAUNCH_PREFIX=(gamemoderun)
fi

log "Launching PRAGMATA via: $PROTON"
[[ -n "${VKD3D_FILTER_DEVICE_NAME:-}" ]] && log "Selected GPU: $VKD3D_FILTER_DEVICE_NAME"
[[ "${#LAUNCH_PREFIX[@]}" -gt 0 ]] && log "GameMode: enabled (gamemoderun)"

cd "$GAME_DIR"
exec "${LAUNCH_PREFIX[@]}" "$PROTON" runinprefix "G:\\PRAGMATA.exe" "${EXTRA_ARGS[@]}"
