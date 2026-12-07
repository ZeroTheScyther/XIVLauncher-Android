#!/system/bin/sh
# Runs inside the app process, after xla.XServerHost is already listening.
# Env contract mirrors GameNative's BionicProgramLauncherComponent so the bionic rootfs,
# the vendored X server and FEXCore all line up.
HOME=${HOME:-/data/user/0/uk.aetherworks.xivlauncher/files}
LOG="$HOME/wine-test.log"
: > "$LOG"

WINE="$HOME/wine"
ROOT="$HOME/rootfs"
NATIVE_LIB_DIR="${NATIVE_LIB_DIR:-}"

# Launcher settings screen + in-game menu (xla.XlaSettings writes this file, XLA_* only).
# Sourced here, before anything derived from it, so every tuning export below can take its value
# with ${XLA_...:-default}: the defaults in this script stay the tuned profile for this phone, and
# the settings screen is what moves them for a different device.
[ -f "$HOME/xla-settings.sh" ] && . "$HOME/xla-settings.sh"

# Device facts for the driver tuning below, read before the rootfs paths are exported so the system
# getprop runs with the system's own environment.
GPU_MODEL=
IFS= read -r GPU_MODEL < /sys/class/kgsl/kgsl-3d0/gpu_model 2>/dev/null
MAKER="$(/system/bin/getprop ro.product.manufacturer 2>/dev/null)"

export HOME
export USER=xuser
# libX11 here is the Termux-patched build: it looks for the X socket under $TMPDIR,
# not /tmp, which is what lets DISPLAY=:0 reach the in-app X server.
export TMPDIR="$ROOT/tmp"
# Userspace ntsync keeps its state in a shared file under $TMPDIR. A wineserver killed while holding that
# file's lock (the app force-closed, or Android killing it) leaves the lock taken, since bionic does not
# recover robust mutexes, and the next wineserver waits on it forever: no game window, nothing logged.
# With no server running nothing can be using the file, so start from a fresh one.
if ! pidof wineserver >/dev/null 2>&1; then
    rm -f "$TMPDIR"/ntsync_userspace*.shm
fi
export DISPLAY=:0
export PATH="$WINE/bin:$ROOT/usr/bin:/system/bin"
export LD_LIBRARY_PATH="$ROOT/usr/lib:/system/lib64:$WINE/lib"
export ANDROID_SYSVSHM_SERVER="$ROOT/tmp/.sysvshm/SM0"
export LD_PRELOAD="$ROOT/usr/lib/libandroid-sysvshm.so"
# Controller: GameNative's evshim turns files/gamepad_shm/gamepad.mem (written by the app's
# xla.GamepadBridge) into an SDL virtual Xbox 360 pad, which winebus exposes to the game as XInput.
# The preload is applied ONLY to the wine invocation below: evshim prints to stdout from its
# constructor, so preloading it for this whole script poisons every $(...) substitution
# (it broke ADRENOTOOLS_DRIVER_NAME and the log header).
EVSHIM_PRELOAD=
if [ -n "$NATIVE_LIB_DIR" ] && [ -f "$NATIVE_LIB_DIR/libevshim.so" ]; then
    EVSHIM_PRELOAD="$NATIVE_LIB_DIR/libevshim.so"
    export EVSHIM_WINE=1
    export EVSHIM_BASE_PATH="$HOME"
    export EVSHIM_MAX_PLAYERS=1
    export EVSHIM_DEBUG=0
fi
export PREFIX="$ROOT/usr"
export XDG_DATA_DIRS="$ROOT/usr/share"
export XDG_CONFIG_DIRS="$ROOT/usr/etc/xdg"
export REDIRECT_EXEC__PROC_SELF_EXE="$WINE/bin/wine"

# Audio: winepulse -> the app's PulseAudio daemon (xla.PulseAudioServer, AAudio sink) on PULSE_SERVER,
# GameNative's default route. PULSE_LATENCY_MSEC matches GameNative's FFXIV container.
# Fallback if PulseAudio is unreachable: winealsa -> bionic libasound -> android_aserver plugin -> the
# app's ALSA server -> AudioTrack. libasound has Winlator's config dir compiled in, so the config and
# plugin locations are given explicitly. (On this Wine build winealsa's open fails with -95.)
export PULSE_SERVER="$ROOT/tmp/.sound/PS0"
export PULSE_LATENCY_MSEC=144
export ANDROID_ALSA_SERVER="$ROOT/tmp/.sound/AS0"
export ALSA_CONFIG_PATH="$ROOT/usr/share/alsa/alsa.conf:$ROOT/usr/etc/alsa/conf.d/android_aserver.conf"
export ALSA_PLUGIN_DIR="$ROOT/usr/lib/alsa-lib"

export WINEPREFIX="$HOME/prefix/.wine"
export WINEDLLPATH="$WINE/lib/wine"
export HODLL=libwow64fex.dll
export WINE_NO_DUPLICATE_EXPLORER=1
# GameNative's nsiproxy: use its Android interface enumeration (getifaddrs). Without it the stock path wedges
# if_list_lock on the second enumeration, and every later nsiproxy request - including the game's data centre
# ping - hangs behind it. Dalamud's HTTP proxy auto-detect triggers that second call: "Connecting to the data
# center" forever. GameNative's launcher sets this too.
export WINE_NEW_NDIS=1
export WINE_DISABLE_FULLSCREEN_HACK=1
# Settings: Wine log = Off / Errors / Full. -all is silent and the normal case; the other two are
# for a device that will not start the game at all.
export WINEDEBUG="${XLA_WINE_LOG:--all}"
# Developer override, no UI: files/xla-winedebug holds a WINEDEBUG channel list for one investigation
# (e.g. +rawinput,+dinput,+cursor). Delete the file to go back to the setting above.
[ -f "$HOME/xla-winedebug" ] && export WINEDEBUG="$(cat "$HOME/xla-winedebug")"
export WINEESYNC="${XLA_ESYNC:-1}"

# Guest-side Vulkan: Mesa's wrapper ICD, which uses adrenotools to load the Turnip driver
# instead of the stock Adreno blob. The ICD manifest needs an ABSOLUTE library_path, and every
# copy that ships in a package hardcodes some app's data dir (GameNative's, and the bundle's own
# vkextra copy the pre-rename package id), so it is written here from the real install path on
# every launch. That keeps the runtime bundle independent of the package id and the Android user.
# Settings: the graphics driver. Empty XLA_DRIVER_DIR means the one shipped in the rootfs; a driver
# imported in the launcher lives in its own directory under files/drivers and is used as-is. Both
# layouts are an AdrenoTools package: meta.json, one vulkan.*.so, a driver-name file naming it,
# and a writable temp/ scratch dir.
DRIVER_DIR="$ROOT/usr/lib/turnip"
if [ -n "${XLA_DRIVER_DIR:-}" ] && [ -f "$XLA_DRIVER_DIR/driver-name" ]; then
    DRIVER_DIR="$XLA_DRIVER_DIR"
fi
export ADRENOTOOLS_DRIVER_PATH="$DRIVER_DIR/"
# The .so name comes from the installed package's meta.json (the bundled driver and the launcher's
# driver import both record it in driver-name).
if [ -f "$DRIVER_DIR/driver-name" ]; then
    # Shell builtin, no subprocess: nothing preloaded can leak into the value.
    IFS= read -r ADRENOTOOLS_DRIVER_NAME < "$DRIVER_DIR/driver-name" || [ -n "$ADRENOTOOLS_DRIVER_NAME" ]
    export ADRENOTOOLS_DRIVER_NAME
else
    export ADRENOTOOLS_DRIVER_NAME="vulkan.ad08XX.so"
fi
export ADRENOTOOLS_HOOKS_PATH="$ROOT/usr/lib"

# Vulkan API version the wrapper advertises, matched to the driver. A 1.4 driver gets 1.4 so newer
# DXVK/vkd3d can use it; a 1.3 driver stays on 1.3 so nothing calls functions it lacks.
# Priority: XLA_VK_API (xla-env.sh) > <driver>/vk-api file > meta.json driverVersion > known bundled > 1.3.
VK_API=1.3.289
case "$DRIVER_DIR" in
    */turnip-mrpurple) VK_API=1.4.359 ;;
esac
# AdrenoTools packages usually say "driverVersion": "Vulkan 1.4.367" in meta.json, imported ones included.
if [ -f "$DRIVER_DIR/meta.json" ]; then
    while IFS= read -r line; do
        case "$line" in
            *'"driverVersion"'*'Vulkan '[0-9]*)
                v=${line#*Vulkan }; v=${v%%[!0-9.]*}
                case "$v" in 1.[0-9]*.[0-9]*) VK_API=$v ;; esac ;;
        esac
    done < "$DRIVER_DIR/meta.json"
fi
[ -f "$DRIVER_DIR/vk-api" ] && IFS= read -r VK_API < "$DRIVER_DIR/vk-api"
[ -n "${XLA_VK_API:-}" ] && VK_API="$XLA_VK_API"
ICD="$ROOT/usr/share/vulkan/icd.d/xla_icd.aarch64.json"
printf '{\n    "ICD": {\n        "api_version": "%s",\n        "library_path": "%s"\n    },\n    "file_format_version": "1.0.0"\n}\n' \
    "$VK_API" "$ROOT/usr/lib/libvulkan_wrapper.so" > "$ICD"
export VK_ICD_FILENAMES="$ICD"

# Turnip: skip the conformance-only paths, and keep Mesa quiet in a release build.
export TU_DEBUG=noconform
export MESA_DEBUG=silent
export MESA_NO_ERROR=1
# Adreno 740: TPL1_DBG_ECO_CNTL1.TP_UBWC_FLAG_HINT is one register shared by every driver on the GPU,
# and Turnip has to set it the way the system driver does, or UBWC images come out as tiled garbage
# once Android's own UI renders (notification shade, nav bar, keyboard). Mesa leaves it off for the
# 740; Samsung's firmware turns it on whatever blob version it reports.
case "$GPU_MODEL" in
    Adreno740*) [ "$MAKER" = samsung ] && export FD_DEV_FEATURES=enable_tp_ubwc_flag_hint=1 ;;
esac
# Settings: present mode. mailbox is lowest-latency and the default; fifo is the safe choice on a
# driver whose mailbox path stutters or tears.
export MESA_VK_WSI_PRESENT_MODE="${XLA_PRESENT_MODE:-mailbox}"

# DXVK 2.4.1-gplasync + vkd3d 2.14.1 are copied into the prefix, so Wine must prefer the
# native DLLs over its own builtins.
export WINEDLLOVERRIDES="d3d8,d3d9,d3d10,d3d10_1,d3d10core,d3d11,d3d12,d3d12core,dxgi=n"
export VKD3D_SHADER_MODEL=6_0

# Wrapper ICD settings, matched to what GameNative derives for the user's (clean-rendering) FFXIV
# container: graphicsDriver=Wrapper, bcnEmulation=auto, resourceType=auto, presentMode=mailbox.
# See XServerScreen.kt's Wrapper branch. BCn compute emulation is excluded on Adreno there.
export WRAPPER_VK_VERSION="$VK_API"        # follows the driver, see VK_API above
export WRAPPER_EXTENSION_BLACKLIST=
export WRAPPER_RESOURCE_TYPE=auto
export WRAPPER_DISABLE_PRESENT_WAIT=0
export WRAPPER_MAX_IMAGE_COUNT=0
# Settings: 3 = auto (skipped on Adreno), 1 = always transcode BCn textures, 0 = never. A GPU with
# no native BC support needs this on; one with it loses performance for nothing.
export WRAPPER_EMULATE_BCN="${XLA_EMULATE_BCN:-3}"
export WRAPPER_USE_BCN_CACHE=0
export WRAPPER_BCN_GPU=0                   # CPU transcoder
export WRAPPER_ASTC_BLOCK=8x8
export vblank_mode=0

# DXVK settings from the same container's dxwrapperConfig: framerate=30, asyncCache=1.
# Settings: frame cap (0 = uncapped) and async pipeline compilation. Async hides shader-compile
# stutter but can briefly draw untextured geometry, so it is a switch rather than a given.
export DXVK_FRAME_RATE="${XLA_FPS_CAP:-30}"
export DXVK_ASYNC="${XLA_DXVK_ASYNC:-1}"
export DXVK_GPLASYNCCACHE="${XLA_DXVK_ASYNC:-1}"

# Settings: frame generation. lsfg-vk is an implicit Vulkan layer on the game's swapchain; it builds its
# shaders from the player's own Lossless.dll, which the launcher downloads into files/lsfg. The loader is
# stock Khronos, where VK_LAYER_PATH covers explicit layers only, so the manifest goes in a directory of
# its own named by VK_ADD_IMPLICIT_LAYER_PATH. Off means that variable is never set and the loader never
# sees the layer. The manifest and conf.toml are rewritten every launch from the real install paths,
# like the ICD manifest above.
LSFG_DLL="$HOME/lsfg/Lossless.dll"
LSFG_LIB="$NATIVE_LIB_DIR/liblsfg-vk-layer.so"
if [ "${XLA_LSFG:-0}" = "1" ] && [ -f "$LSFG_DLL" ] && [ -f "$LSFG_LIB" ]; then
    mkdir -p "$HOME/lsfg/layer" "$HOME/.config/lsfg-vk"
    printf '{\n  "file_format_version": "1.0.0",\n  "layer": {\n    "name": "VK_LAYER_LS_frame_generation",\n    "type": "GLOBAL",\n    "api_version": "1.4.313",\n    "library_path": "%s",\n    "implementation_version": "1",\n    "description": "Lossless Scaling frame generation layer",\n    "functions": {\n      "vkGetInstanceProcAddr": "layer_vkGetInstanceProcAddr",\n      "vkGetDeviceProcAddr": "layer_vkGetDeviceProcAddr"\n    },\n    "disable_environment": {\n      "DISABLE_LSFG": "1"\n    }\n  }\n}\n' \
        "$LSFG_LIB" > "$HOME/lsfg/layer/lsfg.json"
    export VK_ADD_IMPLICIT_LAYER_PATH="$HOME/lsfg/layer"
    # The layer matches a [[game]] entry by process name, and under Wine /proc/self/exe is the Wine
    # loader, so every Vulkan process here reports this fixed name instead.
    export LSFG_PROCESS=xla-lsfg
    export LSFG_CONFIG="$HOME/.config/lsfg-vk/conf.toml"
    # The layer takes over the present mode from MESA_VK_WSI_PRESENT_MODE (it unsets that).
    # Frame generation is 2x and the frame cap is the on-screen rate, so DXVK caps the game's real frames at
    # half of it (60 on screen = 30 rendered). The layer's own limiter stays off (fps_limit 0): it snaps a late
    # frame to the next fixed slot and drops generated frames whenever the game cannot hold the cap.
    # Written whole and renamed: the layer rereads the file when its mtime changes.
    export DXVK_FRAME_RATE=$(( (DXVK_FRAME_RATE + 1) / 2 ))
    PERF=false; [ "${XLA_LSFG_PERFORMANCE:-1}" = "1" ] && PERF=true
    printf 'version = 1\n\n[global]\ndll = "%s"\nno_fp16 = false\n\n[[game]]\nexe = "xla-lsfg"\nmultiplier = 2\nflow_scale = %s\nperformance_mode = %s\nhdr_mode = false\nfps_limit = 0\nexperimental_present_mode = "%s"\n' \
        "$LSFG_DLL" "${XLA_LSFG_FLOW_SCALE:-0.80}" "$PERF" "$MESA_VK_WSI_PRESENT_MODE" \
        > "$LSFG_CONFIG.tmp" && mv -f "$LSFG_CONFIG.tmp" "$LSFG_CONFIG"
else
    XLA_LSFG=0
fi

# Turnip's shader/pipeline disk cache. Mesa leaves it off unless asked (GameNative's FFXIV container sets the same
# variables). Without it every launch recompiled every pipeline: ~5 CPU cores of dxvk-shader threads for minutes,
# CPU throttled to half, battery +2C/min. With a warm cache the title screen needs ~1.4 cores in total.
# Settings: off only to rule the cache out when a device renders wrongly or refuses to start.
if [ "${XLA_SHADER_CACHE:-1}" = "1" ]; then
    export MESA_SHADER_CACHE_DISABLE=false
else
    export MESA_SHADER_CACHE_DISABLE=true
fi
# One cache per driver, 2 GB each. Mesa keys entries by the driver build, so a shared directory held every driver
# ever used: switching drivers started cold anyway, and the other drivers' entries filled the cap (FFXIV alone
# filled 512 MB) so the active driver's pipelines were evicted and recompiled as stutter. The default bundled driver
# uses "bundled"; imported ones sit under "drivers/" so a name can't clash with a bundled one. GraphicsDrivers.Remove
# deletes an imported driver's cache with it.
export MESA_SHADER_CACHE_MAX_SIZE=2G
case "$DRIVER_DIR" in
    "$ROOT/usr/lib/turnip") SHADER_CACHE_ID=bundled ;;
    "$ROOT"/*) SHADER_CACHE_ID="${DRIVER_DIR##*/}" ;;
    *) SHADER_CACHE_ID="drivers/${DRIVER_DIR##*/}" ;;
esac
export MESA_SHADER_CACHE_DIR="$HOME/.cache/mesa/$SHADER_CACHE_ID"
mkdir -p "$MESA_SHADER_CACHE_DIR"  # Mesa only creates the last path component itself
# The old shared cache (before per-driver caches): mixed drivers, rebuilt per driver on first use.
[ -d "$HOME/.cache/mesa_shader_cache" ] && rm -rf "$HOME/.cache/mesa_shader_cache"

# FEXCore presets, same variables as GameNative's FEXCorePresetManager. Its FFXIV container runs
# INTERMEDIATE; FEX's own defaults are closer to COMPATIBILITY, which costs CPU (and heat).
XLA_FEX_PRESET="${XLA_FEX_PRESET:-INTERMEDIATE}"
case "$XLA_FEX_PRESET" in
    PERFORMANCE)   set -- 0 0 0 0 1 ;;
    COMPATIBILITY) set -- 1 1 1 1 0 ;;
    *)             XLA_FEX_PRESET=INTERMEDIATE; set -- 1 0 0 1 1 ;;
esac
export FEX_TSOENABLED=$1 FEX_VECTORTSOENABLED=$2 FEX_MEMCPYSETTSOENABLED=$3
export FEX_HALFBARRIERTSOENABLED=$4 FEX_X87REDUCEDPRECISION=$5
export FEX_MULTIBLOCK="${XLA_FEX_MULTIBLOCK:-1}"
# Keep translated code on disk between launches. Settings > Code cache. Anonymous code (.NET's JIT
# output) is left out: it lands at new addresses every run, never hits, and grew the cache ~115 MB a launch.
export FEX_DISKCACHE="${XLA_FEX_DISKCACHE:-1}"
export FEX_DISKCACHEANONCACHING=0

GAME="${XLA_GAME_DIR:-/storage/emulated/0/Emulation/windows/import/FFXIV}"
TARGET="winecfg /?"

# Written by the launcher immediately before this script runs: TARGET only. Every tuning variable
# lives above, so a setting can never be silently overridden by a stale wine-cmd (it used to be).
[ -f "$HOME/wine-cmd" ] && . "$HOME/wine-cmd"

# Local experiment overrides (absent in normal use). Sourced last so they win.
XLA_OVERRIDES=
if [ -f "$HOME/xla-env.sh" ]; then
    . "$HOME/xla-env.sh"
    while IFS= read -r line; do XLA_OVERRIDES="$XLA_OVERRIDES$line; "; done < "$HOME/xla-env.sh"
fi

# Prefixes each line with local wall-clock time (HH:MM:SS.mmm), so the log lines up with dalamud.log.
# Fork-free on purpose: mksh's EPOCHREALTIME plus arithmetic, one date call up front for the zone offset.
# A date per line would make this reader slow, and a full pipe blocks whichever game thread is writing.
stamp() {
    if [ -z "$EPOCHREALTIME" ]; then
        cat
        return
    fi
    set -- $(date '+%H %M %S %s')
    local off=$(( ${1#0} * 3600 + ${2#0} * 60 + ${3#0} - $4 % 86400 ))
    local t d h m s ms line
    while IFS= read -r line || [ -n "$line" ]; do
        t=$EPOCHREALTIME
        d=$(( ((${t%.*} + off) % 86400 + 86400) % 86400 ))
        h=$((d / 3600)); m=$((d / 60 % 60)); s=$((d % 60))
        [ $h -lt 10 ] && h=0$h; [ $m -lt 10 ] && m=0$m; [ $s -lt 10 ] && s=0$s
        ms=${t#*.}; ms=${ms%???}
        print -r -- "$h:$m:$s.$ms $line"
    done
}

# Process snapshots for a game that never shows a frame: Wine logs nothing while a process sits blocked, so
# this records whether the game is alive, and per thread where it waits and how much CPU it burns.
# Comparing TIME between snapshots tells blocked from spinning. Stops once wineserver is gone.
snapshots() {
    local wait pid
    for wait in 15 30 45; do
        sleep $wait
        pidof wineserver >/dev/null 2>&1 || return
        echo "--- processes ---"
        ps -A -o PID,PPID,S,TIME,RSS,ARGS
        # By process name: the arguments of start.exe, explorer and winhandler all contain the game's path.
        for pid in $(ps -A -o PID,CMD | while read -r pid name; do [ "$name" = ffxiv_dx11.exe ] && echo $pid; done); do
            echo "--- threads of $pid ---"
            ps -T -p $pid -o TID,S,TIME,WCHAN,CMD
        done
    done
}

NOW="$(date)"
XSOCK="$(ls -la "$TMPDIR/.X11-unix/" 2>&1)"
{ snapshots 2>&1 | stamp >>"$LOG"; } </dev/null >/dev/null 2>&1 &
WINE_PRELOAD="$LD_PRELOAD${EVSHIM_PRELOAD:+:$EVSHIM_PRELOAD}"
{
  echo "=== $NOW ==="
  # print -r: mksh's echo expands backslash escapes, which mangles Windows paths (A:\game -> A:<FF>ame).
  print -r -- "TARGET=$TARGET WINEDEBUG=$WINEDEBUG DISPLAY=$DISPLAY TMPDIR=$TMPDIR"
  echo "ADRENOTOOLS_DRIVER_PATH=$ADRENOTOOLS_DRIVER_PATH ADRENOTOOLS_DRIVER_NAME=$ADRENOTOOLS_DRIVER_NAME"
  echo "gpu=$GPU_MODEL maker=$MAKER FD_DEV_FEATURES=${FD_DEV_FEATURES:-default}"
  echo "FEX preset=$XLA_FEX_PRESET multiblock=$FEX_MULTIBLOCK DXVK_FRAME_RATE=$DXVK_FRAME_RATE async=$DXVK_ASYNC"
  echo "vk_api=$VK_API driver=$DRIVER_DIR"
  echo "present=$MESA_VK_WSI_PRESENT_MODE bcn=$WRAPPER_EMULATE_BCN shaderCacheDisable=$MESA_SHADER_CACHE_DISABLE esync=$WINEESYNC"
  echo "game=$GAME dalamud=${XLA_DALAMUD:-0} lsfg=${XLA_LSFG:-0}${LSFG_CONFIG:+ x2 flow=${XLA_LSFG_FLOW_SCALE:-0.80}}"
  echo "overrides: ${XLA_OVERRIDES:-none}"
  echo "xsock: $XSOCK"
  # DXVK import. stock-backup holds the prefix's own DXVK/vkd3d DLLs from before the first import,
  # so it exists exactly while an imported build is applied: switching back to stock restores it
  # and deletes it, and the next import snapshots the (possibly updated) stock files again.
  DXVK_DIR="$HOME/dxvk-import"
  DXVK_BAK="$DXVK_DIR/stock-backup"
  DXVK_DLLS="d3d8.dll d3d9.dll d3d10.dll d3d10_1.dll d3d10core.dll d3d11.dll d3d12.dll d3d12core.dll dxgi.dll"
  DXVK_SEL=stock
  [ -f "$DXVK_DIR/selected.txt" ] && IFS= read -r DXVK_SEL < "$DXVK_DIR/selected.txt"
  case "$DXVK_SEL" in ""|.|..|*/*) DXVK_SEL=stock ;; esac
  [ "$DXVK_SEL" != stock ] && [ ! -d "$DXVK_DIR/$DXVK_SEL" ] && DXVK_SEL=stock
  if [ "$DXVK_SEL" = stock ]; then
      if [ -d "$DXVK_BAK" ]; then
          for d in x32 x64; do
              [ "$d" = x32 ] && dest="$WINEPREFIX/drive_c/windows/syswow64" || dest="$WINEPREFIX/drive_c/windows/system32"
              for f in $DXVK_DLLS; do
                  if [ -f "$DXVK_BAK/$d/$f" ]; then cp -f "$DXVK_BAK/$d/$f" "$dest/$f"
                  elif [ -f "$DXVK_BAK/$d/$f.absent" ]; then rm -f "$dest/$f"
                  fi
              done
          done
          rm -rf "$DXVK_BAK"
          echo "dxvk-import: stock (restored)"
      else
          echo "dxvk-import: stock"
      fi
  else
      if [ ! -d "$DXVK_BAK" ]; then
          for d in x32 x64; do
              [ "$d" = x32 ] && dest="$WINEPREFIX/drive_c/windows/syswow64" || dest="$WINEPREFIX/drive_c/windows/system32"
              mkdir -p "$DXVK_BAK/$d"
              for f in $DXVK_DLLS; do
                  if [ -f "$dest/$f" ]; then cp -f "$dest/$f" "$DXVK_BAK/$d/$f"
                  else : > "$DXVK_BAK/$d/$f.absent"
                  fi
              done
          done
      fi
      for d in x32 x64; do
          [ "$d" = x32 ] && dest="$WINEPREFIX/drive_c/windows/syswow64" || dest="$WINEPREFIX/drive_c/windows/system32"
          for f in $DXVK_DLLS; do
              [ -f "$DXVK_DIR/$DXVK_SEL/$d/$f" ] && cp -f "$DXVK_DIR/$DXVK_SEL/$d/$f" "$dest/$f"
          done
      done
      echo "dxvk-import: $DXVK_SEL"
  fi
  # FEXCore import: the same scheme for FEX's two Windows DLLs in system32. Proton's unix loaders for
  # them (wine/lib/wine/aarch64-unix) stay the runtime's own.
  FEX_DIR="$HOME/fex-import"
  FEX_BAK="$FEX_DIR/stock-backup"
  FEX_DLLS="libarm64ecfex.dll libwow64fex.dll"
  FEX_SYS="$WINEPREFIX/drive_c/windows/system32"
  FEX_SEL=stock
  [ -f "$FEX_DIR/selected.txt" ] && IFS= read -r FEX_SEL < "$FEX_DIR/selected.txt"
  case "$FEX_SEL" in ""|.|..|*/*) FEX_SEL=stock ;; esac
  [ "$FEX_SEL" != stock ] && [ ! -d "$FEX_DIR/$FEX_SEL" ] && FEX_SEL=stock
  if [ "$FEX_SEL" = stock ]; then
      if [ -d "$FEX_BAK" ]; then
          for f in $FEX_DLLS; do
              [ -f "$FEX_BAK/$f" ] && cp -f "$FEX_BAK/$f" "$FEX_SYS/$f"
          done
          rm -rf "$FEX_BAK"
          echo "fex-import: stock (restored)"
      else
          echo "fex-import: stock"
      fi
  else
      if [ ! -d "$FEX_BAK" ]; then
          mkdir -p "$FEX_BAK"
          for f in $FEX_DLLS; do
              [ -f "$FEX_SYS/$f" ] && cp -f "$FEX_SYS/$f" "$FEX_BAK/$f"
          done
      fi
      for f in $FEX_DLLS; do
          [ -f "$FEX_DIR/$FEX_SEL/$f" ] && cp -f "$FEX_DIR/$FEX_SEL/$f" "$FEX_SYS/$f"
      done
      echo "fex-import: $FEX_SEL"
  fi
  echo "--- run ---"
  eval "LD_PRELOAD=\"\$WINE_PRELOAD\" \"\$WINE/bin/wine\" $TARGET"
  echo "--- exit=$? ---"
} 2>&1 | stamp >>"$LOG"

echo "log: $(wc -l < "$LOG") lines"
tail -4 "$LOG"
