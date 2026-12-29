#!/usr/bin/env bash
# Writes the Raspberry Pi image to an SD card or a USB SSD, and checks every byte. It ERASES the
# whole disk. stick/flash.sh does the work. It asks first, and refuses internal disks.
#
#   pi/flash.sh disk4       macOS (a whole disk from `diskutil list`)
#   pi/flash.sh sdb         Linux (a whole disk from `lsblk`, also mmcblk0 for an SD card slot)
set -euo pipefail
T3OS_TARGET=pi exec "$(cd "$(dirname "$0")/.." && pwd)/stick/flash.sh" "$@"
