#!/usr/bin/env bash
# Development only: builds the Motiv8 Mic driver and installs it on this Mac,
# the same way the release package does. Asks for your password (sudo).
#
#   scripts/install-driver.sh            build + install
#   scripts/install-driver.sh --remove   uninstall
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
HAL="/Library/Audio/Plug-Ins/HAL"
DRIVER="$HAL/Motiv8Mic.driver"

if [[ "${1:-}" == "--remove" ]]; then
  sudo rm -rf "$DRIVER"
else
  "$ROOT/scripts/build-driver.sh"
  sudo mkdir -p "$HAL"
  sudo rm -rf "$DRIVER"
  sudo ditto "$ROOT/build/driver/Motiv8Mic.driver" "$DRIVER"
  sudo chown -R root:wheel "$DRIVER"
fi
# SIP blocks `launchctl kickstart` on coreaudiod; killing it makes launchd restart it.
sudo killall coreaudiod
echo "Done. Core Audio restarted."
