#!/bin/sh
# Installs the t3os files at the first start of a Raspberry Pi, as root, from cloud-init (see
# user-data). On a PC, Ubuntu's installer and stick/late.sh do this. Log:
# /var/log/cloud-init-output.log
set -eu
boot=/boot/firmware
src=/run/t3os-setup # in memory, because it has the keys
say() { # on the login screen, and in the log
  echo "t3os: $1"
  printf 't3os for Raspberry Pi (unofficial)\nUbuntu 26.04 \\n (\\l)\n\n  IPv4: \\4\n\n  t3os: %s\n\n' "$1" >/etc/issue
  agetty --reload 2>/dev/null || true
}
trap '[ $? -eq 0 ] || say "setup failed. Look in /var/log/cloud-init-output.log, over SSH or with an agent"' EXIT

say "installing the t3os files"
# cloud-init has already grown / to the size of the disk.
size=$(($(df --output=size -B1 / | tail -n 1) / 1000000000))
if [ "$size" -lt 28 ]; then
  say "this card or SSD is too small (${size} GB). t3os needs 32 GB, and 128 GB or more is better"
  trap - EXIT
  exit 1
fi
install -d -m 700 "$src"
tar -xzf "$boot/t3os/files.tar.gz" -C "$src"
T3OS_SOURCE=$src T3OS_ROOT='' sh "$src/late.sh"

# The boot partition cannot hide a file from other users, so take the keys and the password hash
# off it. cloud-init has done its work, and must not make its default user at a later start.
printf '#cloud-config\n# t3os used this at the first start and then emptied it.\n' >"$boot/user-data"
rm -rf "$boot/t3os"
rm -rf /var/lib/cloud/instance/user-data.txt* /var/lib/cloud/instance/cloud-config.txt \
  /var/lib/cloud/seed
touch /etc/cloud/cloud-init.disabled
sync
touch "$src/done"
