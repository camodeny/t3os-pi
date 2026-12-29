"""The Raspberry Pi port: the image that pi/build.sh makes, and the parts of t3os that differ there."""
import json
import os
import re
import shutil
import struct
import subprocess
import sys
import tarfile
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
STICK = REPO / "stick"
PI = REPO / "pi"
START = 2048  # the first sector of the boot partition
COMMIT = "a" * 40


def image(path: Path) -> None:
    """A small disk with a FAT partition, like the one of Ubuntu's image for the Pi."""
    sectors = 40 * 2048
    table = bytearray(512)
    table[446:462] = struct.pack("<B3sB3sII", 0, b"\0" * 3, 0x0C, b"\0" * 3, START, sectors)
    table[510:] = b"\x55\xaa"
    with path.open("wb") as file:
        file.write(table)
        file.truncate((START + sectors) * 512)
    part = f"{path}@@{START * 512}"
    subprocess.run(["mformat", "-i", part, "-T", str(sectors), "-h", "16", "-s", "63", "::"], check=True)
    default = path.with_suffix(".user-data")
    default.write_text("#cloud-config\nchpasswd: {users: [{name: ubuntu, password: ubuntu, type: text}]}\n")
    subprocess.run(["mcopy", "-i", part, str(default), "::user-data"], check=True)


@unittest.skipUnless(shutil.which("mcopy") and shutil.which("mformat"), "needs mtools")
class ImageTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(tmp.cleanup)
        cls.tmp = Path(tmp.name).resolve()
        cls.tree = cls.tmp / "t3os"
        cls.tree.mkdir()
        for name in ("stick", "pi", "docs", "bin"):
            shutil.copytree(REPO / name, cls.tree / name, ignore=shutil.ignore_patterns(".cache", "__pycache__"))
        for name in ("README.md", "UPDATING.md", "CHANGELOG.md", "SECURITY.md"):
            shutil.copy(REPO / name, cls.tree)
        (cls.tree / "VERSION").write_text(f"version=1.2.3\nstage=alpha\ncommit={COMMIT}\n")
        image(cls.tmp / "ubuntu.img")
        (cls.tmp / "keys.pub").write_text("ssh-ed25519 AAAA one@example\nssh-ed25519 BBBB two@example\n")
        (cls.tmp / "wifi").write_text("a password\n")
        cls.out = cls.tmp / "pi.img"
        env = {"PATH": os.environ["PATH"], "HOME": str(cls.tmp), "BASE_ISO": str(cls.tmp / "ubuntu.img"),
               "OUT_ISO": str(cls.out), "SSH_KEYS_FILE": str(cls.tmp / "keys.pub"), "T3OS_USER": "tester",
               "T3OS_NAME": 'Test "T" Person', "T3OS_TIMEZONE": "Europe/Oslo", "WIFI_SSID": "Example",
               "WIFI_PASS_FILE": str(cls.tmp / "wifi")}
        cls.result = subprocess.run([str(cls.tree / "pi/build.sh")], env=env, text=True, capture_output=True)
        if cls.result.returncode:
            raise AssertionError(cls.result.stdout + cls.result.stderr)
        part = f"{cls.out}@@{START * 512}"
        cls.boot = cls.tmp / "boot"
        cls.boot.mkdir()
        subprocess.run(["mcopy", "-s", "-i", part, "::*", str(cls.boot)], check=True)
        cls.files = tarfile.open(cls.boot / "t3os/files.tar.gz")
        cls.addClassCleanup(cls.files.close)

    def read(self, name):
        return self.files.extractfile(name).read().decode()

    def test_the_default_user_with_a_known_password_is_gone(self):
        text = (self.boot / "user-data").read_text()
        self.assertNotIn("ubuntu:", text)
        self.assertNotIn("password: ubuntu", text)
        self.assertNotRegex(text, "@[A-Z_]+@")
        self.assertTrue(text.startswith("#cloud-config\n"))
        self.assertIn('- name: "tester"\n', text)
        self.assertIn('ssh_authorized_keys: ["ssh-ed25519 AAAA one@example", "ssh-ed25519 BBBB two@example"]\n', text)
        self.assertIn(r'gecos: "Test \"T\" Person"', text)

    def test_the_archive_belongs_to_root_and_has_no_mac_files(self):
        for member in self.files:
            self.assertEqual((member.uid, member.gid, member.uname), (0, 0, "root"), member.name)
            self.assertFalse(Path(member.name).name.startswith("._"), member.name)

    def test_it_has_the_pi_files_and_not_those_for_a_pc(self):
        names = set(self.files.getnames())
        for line in (PI / "not-on-pi.txt").read_text().splitlines():
            if not line.startswith("#"):
                self.assertTrue((STICK / "root" / line).is_file(), f"{line} is not in stick/root any more")
                self.assertNotIn(f"root/{line}", names)
        for path in (PI / "root").rglob("*"):
            if path.is_file():
                self.assertIn(f"root/{path.relative_to(PI / 'root')}", names)
        self.assertFalse(any(name.startswith("debs") for name in names))
        self.assertIn("root/usr/local/share/t3os/guide/README.md", names)

    def test_settings(self):
        settings = self.read("settings").splitlines()
        self.assertIn("T3OS_TARGET=pi", settings)
        self.assertIn("T3OS_INSTALL_PING=0", settings)  # it is not from the t3os team
        self.assertIn('password: "a password"', self.read("wifi.yaml"))
        # The Pi's Wi-Fi card does not use many 5 GHz channels without a country.
        self.assertTrue(self.read("wifi.yaml").endswith('\n      regulatory-domain: "NO"\n'))
        self.assertEqual(json.loads(self.read("history.jsonl"))["commit"], COMMIT)

    def test_the_image_is_private(self):
        self.assertEqual(self.out.stat().st_mode & 0o077, 0)


class TargetTests(unittest.TestCase):
    def test_every_program_that_reads_the_target_agrees(self):
        """build.sh writes this line. The t3os command and the doctor look for exactly it."""
        self.assertIn('echo "T3OS_TARGET=$target"', (STICK / "build.sh").read_text())
        for path in (STICK / "root/usr/local/bin/t3os", REPO / "bin/t3os-doctor"):
            self.assertIn('"T3OS_TARGET=pi" in ', path.read_text())

    def test_the_kernel(self):
        script = '. "$1"; echo "$kernel_package"'
        for env, kernel in (({}, "linux-image-generic-hwe-26.04-edge"), ({"T3OS_TARGET": "pi"}, "linux-image-raspi")):
            result = subprocess.run(["bash", "-c", script, "x", str(STICK / "root/usr/local/lib/t3os/packages.sh")],
                                    env={**env, "PATH": os.environ["PATH"]}, text=True, capture_output=True)
            self.assertEqual(result.stdout.strip(), kernel, result.stderr)

    def test_swap_is_a_file_of_at_most_an_eighth_of_the_disk(self):
        script = r"""
. "$1"
df() { echo size; echo $((disk_gib * 1073741824)); }
awk() { echo 8; }
blkid() { :; }
fallocate() { echo "fallocate $2"; : >"$3"; }
mkswap() { :; }
systemctl() { :; }
swapon() { :; }
grep() { return 0; }
storage_pi "$2/swap.img"
ls "$2"
"""
        for disk, size in ((29, 3), (119, 14), (476, 32)):
            with self.subTest(disk=disk), tempfile.TemporaryDirectory() as tmp:
                result = subprocess.run(["bash", "-euc", script, "x", str(STICK / "root/usr/local/lib/t3os/storage.sh"), tmp],
                                        env={"PATH": os.environ["PATH"], "disk_gib": str(disk)}, text=True, capture_output=True)
                self.assertEqual(result.stdout.split("\n")[:2], [f"fallocate {size}G", "swap.img"], result.stderr)

    def test_reports_do_not_go_to_the_t3os_team(self):
        text = (STICK / "root/usr/local/bin/t3os").read_text()
        with tempfile.TemporaryDirectory() as tmp:
            settings = Path(tmp, "settings")
            settings.write_text("T3OS_TARGET=pi\nT3OS_USER=tester\n")
            command = Path(tmp, "t3os")
            command.write_text(text.replace('"/etc/t3os/settings"', repr(str(settings))))
            result = subprocess.run([sys.executable, str(command), "feedback", "bug", "--area", "other", "--expected", "a",
                                     "--actual", "b"], text=True, capture_output=True, env={"HOME": tmp, "PATH": os.environ["PATH"]})
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("nothing was sent", result.stdout + result.stderr)
            self.assertFalse(Path(tmp, ".local").exists())


class DevToolsTests(unittest.TestCase):
    def test_an_arm_pc_gets_only_arm_downloads(self):
        """Every download with a processor in its name must be the one for this processor."""
        have = "git gh tig btop tmux fnm cloc curl bun vp pnpm opencode npx"
        for machine, right, wrong in (("aarch64", r"aarch64|arm64", r"x86_64|amd64|linux64"),
                                      ("x86_64", r"x86_64|amd64|linux64|yt-dlp_linux$", r"aarch64|arm64")):
            with self.subTest(machine=machine), tempfile.TemporaryDirectory() as tmp:
                stubs = dict.fromkeys(have.split(), "") | {
                    "uname": f'[ "$1" = -s ] && echo Linux || echo {machine}',
                    "bun": "mkdir -p ~/.bun/bin; cp $0 ~/.bun/bin/ccusage",
                    "curl": """for url; do :; done
echo "$url" >>"$HOME/urls"
case "$*" in *redirect_url*) echo https://github.com/a/b/releases/tag/v1.0 ;; *go.dev/VERSION*) echo go1.0 ;; *) exit 22 ;; esac"""}
                for name, text in stubs.items():
                    Path(tmp, name).write_text(f"#!/bin/sh\n{text}\n")
                    Path(tmp, name).chmod(0o755)
                for name in ("bash", "cat", "chmod", "cp", "head", "install", "ls", "mkdir", "mktemp", "rm", "tar", "ln", "mv"):
                    Path(tmp, name).symlink_to(shutil.which(name))
                subprocess.run(["bash", str(STICK / "install-linux-user.sh")], text=True, capture_output=True,
                               env={"HOME": tmp, "PATH": tmp})
                urls = [url for url in Path(tmp, "urls").read_text().split()
                        if "/download/" in url or "go.dev/dl/" in url]
                self.assertEqual(len(urls), 11, urls)
                for url in urls:
                    self.assertRegex(url, right)
                    self.assertIsNone(re.search(wrong, url), url)


class SetupTests(unittest.TestCase):
    def test_late_sh_runs_in_the_system_itself_only_on_a_pi(self):
        text = (STICK / "late.sh").read_text()
        code = text.split("t=${T3OS_ROOT-/target}\n")[1].split("screen step 3")[0]
        for env, root, ran in (({}, "/target", "curtin in-target -- id"), ({"T3OS_ROOT": ""}, "", "id")):
            script = f'curtin() {{ echo "curtin $*"; }}\nid() {{ echo id; }}\nsrc=x\nt=${{T3OS_ROOT-/target}}\n{code}\necho "[$t]"; in_target id'
            result = subprocess.run(["sh", "-c", script], env={**env, "PATH": os.environ["PATH"]}, text=True, capture_output=True)
            self.assertEqual(result.stdout.splitlines(), [f"[{root}]", ran], result.stderr)

    def test_the_keys_leave_the_boot_partition(self):
        """Every user on the Pi can read that partition."""
        text = (PI / "setup.sh").read_text()
        end = text.split('sh "$src/late.sh"')[1]
        self.assertIn('rm -rf "$boot/t3os"', end)
        self.assertIn('>"$boot/user-data"', end)


if __name__ == "__main__":
    unittest.main()
