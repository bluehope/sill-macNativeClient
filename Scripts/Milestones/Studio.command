#!/bin/bash
# Standalone Studio launcher. The Viewer build reads this same port.
set -euo pipefail
cd "$(dirname "$0")"
umask 077
port=7547
if [[ $# == 1 && $1 == --print-port ]]; then printf '%s\n' "$port"; exit 0; fi
args=(--pairing "--remote=$port" "--name=Sill Native $port" --virtual-desktop=device
      --virtual-desktop-only-while-shown --no-device-shortcuts)
# Keep lab and test flags out of the packaged app. The options below are
# the launcher's complete interface. This changes only the child environment.
for name in "${!SILL_@}"; do unset "$name"; done
export SILL_DISCOVERY_PORT=$port SILL_DISCOVERY_BUILD=$port
export SILL_MAC_VIDEO_LAB=1 SILL_MAC_SURFACES=1 SILL_WATCH_WINDOW_SIZE=1
export SILL_FAST_DRAIN=0 SILL_FINAL_KEY=0 SILL_ENABLE_FILES=0 SILL_ENABLE_LIVE_DRAG=0
images=0
for option in "$@"; do
    case "$option" in
        --direct-wireless|--audio) args+=("$option") ;;
        --files) export SILL_ENABLE_FILES=1 ;;
        --live-drag) export SILL_ENABLE_FILES=1 SILL_ENABLE_LIVE_DRAG=1 ;;
        --clipboard-images) images=1 ;;
        --retry-backoff) export SILL_RETRY_BACKOFF=1 ;;
        --fast-drain) export SILL_FAST_DRAIN=1 ;;
        --final-key) export SILL_FAST_DRAIN=1 SILL_FINAL_KEY=1 ;;
        --help)
            echo 'Studio.command [--direct-wireless] [--audio] [--files | --live-drag] [--clipboard-images] [--retry-backoff] [--fast-drain | --final-key]'
            exit 0 ;;
        *) echo 'Unknown option. Run Studio.command --help.' >&2; exit 2 ;;
    esac
done
if [[ $SILL_ENABLE_FILES == 0 ]]; then args+=(--no-files); fi
if [[ $images == 0 ]]; then args+=(--no-clipboard-images); fi
if /usr/sbin/lsof -nP -t -iTCP:"$port" -sTCP:LISTEN >/dev/null; then
    echo "$port already in use. No running host changed." >&2
    exit 1
fi
exec ./SillHost "${args[@]}"
