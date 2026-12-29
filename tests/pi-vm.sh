#!/usr/bin/env bash
# The full online install test of the Raspberry Pi image, in a VM. Run it before you write a card.
#
#   tests/pi-vm.sh
#
# Builds an image from this checkout with throwaway keys, and starts it with the Pi's own kernel,
# from the image. It waits for first boot to finish, and then checks the box. On a Mac with an
# Apple processor or an arm64 Linux PC with KVM. Needs qemu, mtools and
# fdtput (from dtc, on Ubuntu device-tree-compiler), and 25 GB of disk.
#   VM_MEMORY   default 4G, like a small Pi
#   VM_DISK     default 64G. The file grows only with what the VM writes
#   KEEP=1      leave the VM running at the end, for a look inside
#
# A VM is not a Pi. This does not test the Pi's boot firmware, its Wi-Fi, GPU, watchdog, SD card
# slot, power or heat. Logs stay in stick/.cache/pi-vm/.
set -euo pipefail
umask 077
root=$(cd "$(dirname "$0")/.." && pwd)
work=$root/stick/.cache/pi-vm
port=2232
t3_port=2233
fail() { echo "pi-vm: FAIL: $*" >&2; exit 1; }
case "$(uname -s) $(uname -m)" in
  "Darwin arm64") accel=hvf ;;
  "Linux aarch64") accel=kvm ;;
  *) fail "needs an arm64 Mac or Linux PC. Any other one would take hours" ;;
esac

rm -rf "$work"
mkdir -p "$work/bin"
ssh-keygen -q -t ed25519 -N "" -f "$work/id"
env -i HOME="$work" PATH="$PATH" T3OS_HOME="$work/keys" SSH_KEYS_FILE="$work/id.pub" T3OS_USER=tester \
  T3OS_HOSTNAME=t3os-pi-vm T3OS_TIMEZONE=America/Los_Angeles OUT_ISO="$work/pi.img" "$root/pi/build.sh"
boot="$work/pi.img@@$((2048 * 512))"
mcopy -n -i "$boot" ::current/vmlinuz ::current/initrd.img ::current/cmdline.txt "$work/"
# The serial port of the VM has another name.
cmdline=$(sed 's/console=serial0,115200/console=ttyAMA0/' "$work/cmdline.txt")
qemu-img resize -q -f raw "$work/pi.img" "${VM_DISK:-64G}"

echo "t3os-pi-vm $(cut -d' ' -f1,2 "$work/keys/ssh_host_ed25519_key.pub")" >"$work/known_hosts"
cat >"$work/ssh_config" <<CONFIG
Host t3os-pi-vm
  HostName 127.0.0.1
  Port $port
  User tester
  HostKeyAlias t3os-pi-vm
  IdentityFile "$work/id"
  IdentitiesOnly yes
  UserKnownHostsFile "$work/known_hosts"
  BatchMode yes
  ConnectTimeout 10
  ServerAliveInterval 10
  LogLevel ERROR
CONFIG
# The doctor calls plain ssh, so give it one that knows the VM.
printf '#!/bin/sh\nexec %s -F "%s" "$@"\n' "$(command -v ssh)" "$work/ssh_config" >"$work/bin/ssh"
chmod +x "$work/bin/ssh"
export PATH="$work/bin:$PATH"
box() { ssh t3os-pi-vm "$@"; }

vm=
trap '[[ -z $vm || -n ${KEEP:-} ]] || kill $vm 2>/dev/null || true' EXIT
machine=(-accel "$accel" -cpu host -smp 4 -m "${VM_MEMORY:-4G}" -display none)
# Ubuntu's flash-kernel writes kernel updates to the boot partition, and stops on anything that
# does not call itself a Raspberry Pi. So change the name in the VM's own device tree.
qemu-system-aarch64 "${machine[@]}" -machine virt,dumpdtb="$work/vm.dtb" >/dev/null 2>&1
fdtput -t s "$work/vm.dtb" / model "Raspberry Pi 5 Model B Rev 1.0"
qemu-system-aarch64 "${machine[@]}" -machine virt -dtb "$work/vm.dtb" \
  -kernel "$work/vmlinuz" -initrd "$work/initrd.img" -append "$cmdline" \
  -drive if=none,id=disk,format=raw,file="$work/pi.img" -device virtio-blk-pci,drive=disk \
  -netdev user,id=lan,hostfwd=tcp:127.0.0.1:$port-:22,hostfwd=tcp:127.0.0.1:$t3_port-:3773 \
  -device virtio-net-pci,netdev=lan -serial file:"$work/serial.log" &
vm=$!

# First boot restarts at the end. Its unit is then skipped (ConditionResult=no).
deadline=$((SECONDS + 5400)) last=
until [[ $(box 'systemctl show -p ConditionResult --value t3os-firstboot; test -e /var/lib/t3os/done && echo done' 2>/dev/null) == $'no\ndone' ]]; do
  kill -0 $vm 2>/dev/null || fail "the VM stopped"
  now=$(box "sed -n 's/^  t3os: //p' /etc/issue" 2>/dev/null || true)
  [[ -z $now || $now == "$last" ]] || echo "$((SECONDS / 60)) min: $now"
  last=${now:-$last}
  ((SECONDS < deadline)) || fail "not ready after 90 minutes. Last status: $last"
  sleep 10
done
box 'timeout 300 systemctl is-system-running --wait || systemctl --failed --no-legend
  timeout 300 systemctl --user is-system-running --wait || systemctl --user --failed --no-legend' || true
box 'journalctl -b all -o short-iso --no-pager; journalctl --user -b all --no-pager' >"$work/journal.log" || true

echo "== status"
box cat /etc/issue >"$work/issue"
grep -o 't3os: .*' "$work/issue"
grep -q 't3os: ready: ' "$work/issue" || fail "first boot did not end with ready"

echo "== machine"
box 'uname -rm; getconf PAGESIZE; id; df -h / /boot/firmware; swapon --show; free -h' || fail "cannot look at the machine"
box 'uname -r | grep -q raspi && dpkg-query -W -f "\${Status}\n" linux-image-raspi | grep -q "ok installed" &&
  ! dpkg-query -W "linux-image-generic*" 2>/dev/null | grep .' || fail "wrong kernel packages"
box 'test "$(df --output=size -BG / | tail -n 1 | tr -dc 0-9)" -ge 55' || fail "/ did not grow to the size of the disk"
box 'grep -qw memory /sys/fs/cgroup/cgroup.controllers &&
  test "$(systemctl show -p RuntimeWatchdogUSec --value)" = 1min &&
  test "$(cat /proc/sys/vm/swappiness)" = 10' || fail "memory limits, the watchdog setting or swappiness are wrong"

echo "== kernel updates"
# A real Pi starts the kernel in new/ once, and keeps it when that works (piboot-try). This VM always
# starts the kernel that it began with.
box 'sudo flash-kernel >/dev/null 2>&1; ls -d /boot/firmware/{current,new,old} 2>/dev/null
  new=$(ls /boot/vmlinuz-*-raspi | sort -V | tail -n 1); echo "newest kernel: ${new#*-}, running: $(uname -r)"
  dir=/boot/firmware/new; [ -d $dir ] || dir=/boot/firmware/current
  sudo cmp "$new" $dir/vmlinuz && sudo test -s $dir/initrd.img && grep -q root= $dir/cmdline.txt &&
  test -s $dir/bcm2712-rpi-5-b.dtb && test -s $dir/bcm2711-rpi-4-b.dtb' || fail "a kernel update does not reach the boot partition"

echo "== nothing secret is left on the boot partition"
# Everybody on the Pi can read it, and so can everybody who gets the card.
box 'test ! -e /boot/firmware/t3os && ! grep -qE "passwd|ssh-|tester" /boot/firmware/user-data &&
  sudo sh -c "! grep -rlE \"OPENSSH PRIVATE\" /boot/firmware /run /var/lib/cloud 2>/dev/null | grep ." &&
  test -e /etc/cloud/cloud-init.disabled && ! id ubuntu 2>/dev/null &&
  sudo passwd -S tester | grep -q " L "' || fail "there are keys on the boot partition, or a login that should not be there"

echo "== packages"
box 'test -z "$(dpkg --audit)" && sudo apt-get check -qq &&
  ! dpkg-query -W -f "\${Package} \${db:Status-Status}\n" snapd kdump-tools 2>/dev/null | grep " installed"' || fail "the packages are not right"

echo "== programs"
# Each one must run, not only exist: a file for the wrong processor exists too.
box 'bash -lc "set -e
  for tool in claude codex t3 opencode node pnpm bun uv go cargo gh rg fd just delta lazygit tig tokei cloc hyperfine yt-dlp ffmpeg fnm ccusage google-chrome-stable tailscale; do
    case \$tool in go | ffmpeg) flag=-version ;; *) flag=--version ;; esac
    [ \$tool != go ] || flag=version
    printf \"%-22s \" \$tool
    timeout 60 \$tool \$flag 2>&1 </dev/null | grep -m 1 . || { echo FAILS; exit 1; }
  done"' || fail "a program does not run"

echo "== services"
box 'systemctl --user is-active t3os-update-agents.timer t3code.service t3os-display t3os-spaced; systemctl is-active t3os-firewall' ||
  fail "a service is not active"
curl -fsS -m 10 --retry 5 --retry-all-errors "http://127.0.0.1:$t3_port/api/auth/session" | grep -o '"authenticated":false' ||
  fail "T3 Code does not accept other devices, or lets them in without a pairing code"

echo "== doctor"
"$root/bin/t3os-doctor" --json t3os-pi-vm >"$work/doctor.json" || true
python3 - "$work/doctor.json" <<'PY' || fail "the doctor found a problem"
import json, sys
# As in vm-install.sh: no rollback, no Tailscale key, and stick/desktop.sh has not run.
expected = {"sandbox.snapshots", "boot.tailscale", "screen.desktop-mcp"}
[host] = json.load(open(sys.argv[1]))
print(host.get("error", f"{len(host['checks'])} checks"))
bad = "error" in host
for name, check in host["checks"].items():
    if check["status"] in ("WARN", "FAIL"):
        bad |= check["status"] == "FAIL" and name not in expected
        print(check["status"], name, check["detail"], "(expected)" if name in expected else "")
sys.exit(bad)
PY

echo "== t3os command"
box 't3os info; t3os guide >/dev/null' || fail "t3os info does not work"
report=$(box 't3os feedback bug --area other --expected x --actual y' 2>&1 || true)
[[ $report == *"nothing was sent"* ]] || fail "a report would go to the t3os team: $report"
[[ -z ${KEEP:-} ]] || echo "the VM still runs: ssh -F $work/ssh_config t3os-pi-vm. Stop it with: kill $vm"
echo "pi-vm: PASS"
