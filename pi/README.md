# t3os on a Raspberry Pi

**This is an unofficial port.** It is not made, endorsed or supported by T3 Tools. Do not report
its problems to the [t3os project](https://github.com/pingdotgg/t3os).

It turns a spare Raspberry Pi into a headless box for coding agents, like t3os does with a PC:
Claude Code, Codex, OpenCode and T3 Code, the dev tools, Chrome, the agent screens, the firewall,
and `sudo` without a password. Read [what t3os does to a machine](../README.md#what-it-does-to-the-pc)
and [Security](../docs/security.md) first. Both are true here too.

## What you need

- **A Raspberry Pi 5, 500 or 4, or a Compute Module 5 or 4.** 8 GB of RAM or more is better. 4 GB
  is enough for the install and one small job at a time. A Pi 3 or a Zero has too little memory.
- **An SSD, if you can.** Agents write a lot, and an SD card is slow and wears out. The setup needs
  32 GB. Use 128 GB or more.
- **The power supply for your Pi.** A weak one causes crashes that look like software problems.
- **A fan or a heat sink** for a Pi 5. Builds and browsers keep all processors busy.
- An Ethernet cable for the first start, if you can. Wi-Fi also works.
- A Mac or Linux computer with 10 GB free, to make the card or SSD.

## Status

**Tested on two real Pis,** on 2026-12-29: both are a Raspberry Pi 5 with 8 GB of RAM, a 128 GB SD
card and only Wi-Fi (5 GHz). The whole install works, with nothing to type on the Pi, and so do the
restarts, the kernel update, Tailscale, Claude Code, Codex, and an agent screen with Chrome. The
hardware watchdog is on. The GPU driver (V3D) loads. The Pi reached 60 °C and did not slow down.

The install took 50 minutes on the first Pi and 26 on the second. On the first, two package
downloads took 23 minutes, at 400 to 600 KB/s. `wait.sh` can print `no progress for 15 minutes`
during such a download. That alone is not a problem.

On the second Pi, `t3 up` could not install the T3 Code service, and the setup still said `ready`.
Since then, the setup checks for the service and tries that step again. The new check has run on
that Pi, but not yet in a whole install. On a Pi without the service, run `t3 up --lan --yes`.

`tests/pi-vm.sh` runs the whole install in a virtual machine, with Ubuntu's image and kernel for
the Pi.

**Not tested:** a Pi 4, 500 or Compute Module, a start from an SSD, whether Chrome uses the GPU, a
restart by the watchdog after a real freeze, and days of heavy work.

## Set it up

Run everything on your own computer.

1. **Get the files and the tools.**

   ```sh
   git clone -b raspberry-pi https://github.com/camodeny/t3os-pi.git && cd t3os-pi
   brew install mtools                               # macOS
   sudo apt install curl python3 mtools openssh-client  # Ubuntu or Debian
   ```

2. **Write the settings.** You need an SSH key (`ssh-keygen -t ed25519`). The Pi accepts only that
   key.

   ```sh
   mkdir -p ~/.config/t3os/secrets && chmod -R go= ~/.config/t3os
   cat > ~/.config/t3os/build.env <<'EOF'
   SSH_KEYS_FILE=~/.ssh/id_ed25519.pub
   T3OS_HOSTNAME=t3os-pi
   EOF
   ```

   For Wi-Fi, Tailscale or another login name, add the
   [lines for a PC](../docs/setup-by-hand.md#2-write-the-settings). They are the same.

3. **Build the image.** The first time, this downloads 1.5 GB.

   ```sh
   T3OS_CONFIG=~/.config/t3os/build.env pi/build.sh
   ```

   Write down the build ID in the last line. The image has your keys and passwords in it, so keep
   it private.

4. **Write it to the SD card or the SSD** (in a USB case or adapter). **This erases the whole
   disk.** Find its name, check the model and the size that the command shows, and type `erase`.

   ```sh
   diskutil list                          # Mac, for example disk4
   lsblk -d -o NAME,TRAN,SIZE,MODEL       # Linux, for example sdb or mmcblk0
   pi/flash.sh disk4
   ```

5. **Start the Pi with it.** It installs the t3os files, restarts, downloads and installs
   everything else, and restarts again. Do not turn it off. A screen on the Pi shows the steps, and
   so does this command on your computer:

   ```sh
   stick/wait.sh <user> <build-id> t3os-pi    # ends with `ready: <address>`
   ```

6. **Connect.** Go on with [step 5 for a PC](../docs/setup-by-hand.md#5-connect). From there, all
   steps are the same.

To start from an NVMe or USB SSD, the Pi's boot order must allow it. Without an SD card in it, a Pi
5 with current firmware tries the SSD by itself. If it does not, set the order with
[raspi-config or Raspberry Pi Imager](https://www.raspberrypi.com/documentation/computers/raspberry-pi.html#raspberry-pi-bootloader-configuration).

## What is different from a PC

| | PC | Raspberry Pi |
|---|---|---|
| How it installs | A USB stick with Ubuntu's installer | Ubuntu's ready-made image for the Pi. You write it to the disk of the Pi |
| Kernel | Linux 7.3 from Ubuntu 26.10 | Ubuntu's kernel for the Pi, with its updates. If a new one does not start, the Pi goes back to the last one |
| Disk | LVM, with XFS volumes for `/home` and T3 Code | One ext4 volume. Swap is a file, `/swap.img` |
| First start | Many packages come from the USB stick | The Pi downloads them all |
| Processor speed | Always the highest | Ubuntu's setting, for less heat |
| Memory for each agent screen | 6 GB | Half of the memory |
| `t3os feedback`, install ping | Go to the t3os team | Off |
| Updates with `t3os update` | Releases of t3os | Releases of this fork. There are none yet |

- On ext4, a copy of a big folder is a real copy, and not a quick clone. The doctor says so
  (`limits.reflink`). That is expected.
- Updates of Ubuntu, Chrome, Claude Code, Codex, the GitHub CLI and Tailscale install by themselves,
  as on a PC.

## How it works

1. `build.sh` runs `stick/build.sh` with `T3OS_TARGET=pi`. It takes Ubuntu's image, and `image.sh`
   puts `user-data`, `setup.sh` and the t3os files on its boot partition. The files are
   `stick/root` without those in `not-on-pi.txt`, and with those in `root/` on top.
2. At the first start, cloud-init makes your user, and runs `setup.sh`. That runs `stick/late.sh`,
   as Ubuntu's installer does on a PC. Then it deletes the keys from the boot partition and
   restarts the Pi. Log: `/var/log/cloud-init-output.log`.
3. `t3os-firstboot` does the rest, as on a PC. Log: `journalctl -u t3os-firstboot`.

A deleted file can stay readable on an SD card for somebody who takes it. That is also true for the
logins that your agents get later, because the disk is not encrypted.

## Follow t3os

The work is on the branch `raspberry-pi`. `main` is a copy of t3os.

```sh
git remote add upstream https://github.com/pingdotgg/t3os.git
git fetch upstream && git merge upstream/main
python3 -m unittest discover tests && tests/pi-vm.sh
```
