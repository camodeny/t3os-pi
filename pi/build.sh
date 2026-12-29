#!/usr/bin/env bash
# Builds the t3os image for a Raspberry Pi, on macOS or Linux.
#
#   T3OS_CONFIG=~/.config/t3os/build.env pi/build.sh     build the image
#   pi/build.sh fetch                                    only download Ubuntu's image
#
# The settings are those of stick/build.sh, which does the work. It takes Ubuntu's own image for
# the Raspberry Pi and adds your settings and the t3os files to its boot partition. The result is
# stick/.cache/t3os-pi-<version>-<commit>.img. It holds the Wi-Fi password, the Tailscale key and
# the SSH host key, so keep it private. Needs curl, python3, ssh-keygen and mtools.
set -euo pipefail
T3OS_TARGET=pi exec "$(cd "$(dirname "$0")/.." && pwd)/stick/build.sh" "$@"
