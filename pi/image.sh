# shellcheck shell=bash
# Sourced by stick/build.sh for a Raspberry Pi. Unpacks Ubuntu's image, and puts three things on
# its boot partition (FAT): cloud-init's user-data, setup.sh, and an archive of the t3os files.
# FAT has no file modes, and everybody on the Pi can read it, so setup.sh deletes them.
# shellcheck disable=SC2154 # build.sh sets these
{
  [[ -n ${OUT_ISO:-} ]] || rm -f "$cache"/t3os-pi-*.img "$cache"/t3os-pi-*.img.part
  rm -f "$out" "$out.part"
  umask 077
  echo "build: unpacking $iso_name (about 5 GB, takes a minute or two)"
  # The archive belongs to root, without the names, dates and extra attributes of this computer.
  # The last line is the offset of the boot partition, for mtools.
  offset=$(python3 - "$base" "$out.part" "$stage/t3os" "$stage/files.tar.gz" <<'PY'
import lzma, os, shutil, struct, sys, tarfile
base, image, files, archive = sys.argv[1:]
with (lzma.open if base.endswith(".xz") else open)(base, "rb") as source, open(image, "wb") as out:
    shutil.copyfileobj(source, out, 1 << 22)

def root(member):
    member.uid = member.gid = 0
    member.uname = member.gname = "root"
    return member

with tarfile.open(archive, "w:gz") as tar:
    for name in sorted(os.listdir(files)):
        tar.add(os.path.join(files, name), name, filter=root)
with open(image, "rb") as file:
    table = file.read(512)
kind, start = table[450], struct.unpack("<I", table[454:458])[0]
if table[510:] != b"\x55\xaa" or kind not in (0x0b, 0x0c) or not start:
    sys.exit("build: the first partition of Ubuntu's image is not FAT")
print(start * 512)
PY
  ) || { rm -f "$out.part"; fail "could not unpack Ubuntu's image. See the error above"; }
  # -o: replace Ubuntu's user-data, which has a user with a known password.
  export MTOOLS_SKIP_CHECK=1
  {
    mmd -i "$out.part@@$offset" ::t3os &&
      mcopy -o -i "$out.part@@$offset" "$stage/user-data" ::user-data &&
      mcopy -i "$out.part@@$offset" "$root/pi/setup.sh" ::t3os/setup.sh &&
      mcopy -i "$out.part@@$offset" "$stage/files.tar.gz" ::t3os/files.tar.gz
  } || { rm -f "$out.part"; fail "could not write to the boot partition of the image. See the error above"; }
  # It gets its name when it is complete, so flash.sh never writes half an image.
  mv "$out.part" "$out"
}
