#!/usr/bin/env bash
# Build a cloud-init NoCloud seed image (seed.iso) for a new dev VM.
#
#   scripts/make-seed.sh --hostname devbox --key ~/.ssh/devvm-login.pub [--key more.pub] [--user NAME] [--ref main] [--out seed.iso] [--print]
#
# Attach the result to the VM as a CD-ROM. cloud-init reads it on first boot.
# Safe to re-run: it overwrites the output, and every build gets a fresh
# instance-id, so cloud-init treats a VM booted from it as a new machine.
# Works on Linux (needs cloud-localds, apt package cloud-image-utils) and on
# macOS (uses the built-in hdiutil, nothing to install).

set -euo pipefail

HOSTNAME_="" USER_="${USER}" REF="main" OUT="seed.iso" KEYS=() PRINT=false
REPO="jacksonblankenship/dotfiles"

while (( $# )); do
  case "$1" in
    --hostname) HOSTNAME_="$2"; shift 2 ;;
    --key)      KEYS+=("$2"); shift 2 ;;
    --user)     USER_="$2"; shift 2 ;;
    --ref)      REF="$2"; shift 2 ;;
    --out)      OUT="$2"; shift 2 ;;
    --print)    PRINT=true; shift ;;   # print the rendered user-data and stop
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

[[ -n "$HOSTNAME_" ]] || { echo "--hostname is required" >&2; exit 2; }
(( ${#KEYS[@]} ))     || { echo "at least one --key is required" >&2; exit 2; }
if ! command -v cloud-localds >/dev/null && ! command -v hdiutil >/dev/null; then
  echo "need cloud-localds (Linux: apt install cloud-image-utils) or hdiutil (macOS)" >&2; exit 1
fi

here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT

keys_yaml=""
for k in "${KEYS[@]}"; do
  [[ -f "$k" ]] || { echo "key file not found: $k" >&2; exit 1; }
  [[ "$k" == *.pub ]] || { echo "refusing a non-.pub key file: $k" >&2; exit 1; }
  keys_yaml+="      - $(head -n1 "$k")"$'\n'
done

bootstrap_url="https://raw.githubusercontent.com/${REPO}/${REF}/bootstrap.sh"

awk -v host="$HOSTNAME_" -v user="$USER_" -v url="$bootstrap_url" -v keys="${keys_yaml%$'\n'}" '
  /@@SSH_KEYS@@/ { print keys; next }
  { gsub(/@@HOSTNAME@@/, host); gsub(/@@USER@@/, user); gsub(/@@BOOTSTRAP_URL@@/, url); print }
' "$here/cloud-init/user-data.tmpl" > "$work/user-data"

if $PRINT; then cat "$work/user-data"; exit 0; fi

printf 'instance-id: %s-%s\nlocal-hostname: %s\n' "$HOSTNAME_" "$(date +%Y%m%d%H%M%S)" "$HOSTNAME_" > "$work/meta-data"

if command -v cloud-localds >/dev/null; then
  cloud-localds "$OUT" "$work/user-data" "$work/meta-data"
else
  # macOS: an ISO with the volume label "cidata" holding the two files is all
  # NoCloud looks for. Joliet keeps the file names intact.
  mkdir "$work/cidata"; cp "$work/user-data" "$work/meta-data" "$work/cidata/"
  rm -f "$OUT"
  hdiutil makehybrid -quiet -iso -joliet -default-volume-name cidata -o "$OUT" "$work/cidata"
fi
echo "wrote $OUT (hostname=$HOSTNAME_ user=$USER_ ref=$REF keys=${#KEYS[@]})"
