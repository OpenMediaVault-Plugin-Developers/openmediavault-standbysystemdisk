#!/bin/bash
# End-to-end test of os-clone on loop devices, in a privileged Debian 13
# container (make -C os-clone integration). It builds a fake "main" system,
# runs os-clone inside it against empty loop "disks", and checks the copy.
# No real disk is touched: only loop devices get a serial number.
#   LAYOUT=split   stick: ESP + /boot; disk: / + swap (the default)
#   LAYOUT=single  one disk: ESP, / (with /boot), swap
set -euo pipefail
LAYOUT=${LAYOUT:-split}

say() { printf '\n=== %s\n' "$*"; }
fail() { echo "FAIL: $*" >&2; exit 1; }

say "Tools"
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq --no-install-recommends python3 rsync dosfstools \
    e2fsprogs fdisk util-linux mount grub-efi-amd64-bin grub2-common \
    efibootmgr udev >/dev/null

# Partition nodes appear only on a devtmpfs.
mount -t devtmpfs devtmpfs /dev
mkdir -p /dev/pts /dev/shm
mount -t devpts devpts /dev/pts

W=/work
mkdir -p $W
truncate -s 3G $W/main-root.img
truncate -s 3G $W/main-stick.img
truncate -s 3G $W/sb-stick.img
truncate -s 4G $W/sb-root.img
truncate -s 1G $W/other.img
ROOT=$(losetup -P -f --show $W/main-root.img)
STICK=$(losetup -P -f --show $W/main-stick.img)
SBSTICK=$(losetup -P -f --show $W/sb-stick.img)
SBROOT=$(losetup -P -f --show $W/sb-root.img)
OTHER=$(losetup -P -f --show $W/other.img)
if [ "$LAYOUT" = split ]; then SWAP="${ROOT}p2"; else SWAP="${ROOT}p3"; fi
cleanup() {
    set +e
    swapoff "$SWAP" 2>/dev/null
    umount -R /m 2>/dev/null
    for d in $ROOT $STICK $SBSTICK $SBROOT $OTHER; do losetup -d "$d"; done
}
trap cleanup EXIT
export OS_CLONE_TEST_SERIALS="$ROOT=M2-ONE,$STICK=STICK-A,$SBSTICK=STICK-B,$SBROOT=M2-TWO,$OTHER=OTHER-1"

uuid() { blkid -s UUID -o value "$1"; }
mkfs.ext4 -q -L photos "${OTHER}"
mkdir -p /m
if [ "$LAYOUT" = split ]; then
    say "Main system: stick $STICK (ESP + /boot), disk $ROOT (/ + swap)"
    printf 'label: dos\nsize=512MiB, type=ef\nsize=2GiB, type=83\n' | sfdisk -q "$STICK"
    printf 'label: dos\nsize=2560MiB, type=83\ntype=82\n' | sfdisk -q "$ROOT"
    mkfs.vfat -F 32 -n OMVEFI_A "${STICK}p1" >/dev/null
    mkfs.ext4 -q -L omvboot-a "${STICK}p2"
    mkfs.ext4 -q "${ROOT}p1"
    mkswap "$SWAP" >/dev/null
    ESP="${STICK}p1"; ROOTFS="${ROOT}p1"; BOOTFS="${STICK}p2"
else
    say "Main system: one disk $ROOT (ESP, / with /boot, swap)"
    printf 'label: gpt\nsize=512MiB, type=U\nsize=2560MiB, type=L\ntype=S\n' | sfdisk -q "$ROOT"
    mkfs.vfat -F 32 "${ROOT}p1" >/dev/null
    mkfs.ext4 -q "${ROOT}p2"
    mkswap "$SWAP" >/dev/null
    ESP="${ROOT}p1"; ROOTFS="${ROOT}p2"; BOOTFS=""
fi
mount "$ROOTFS" /m
rsync -aAXHx --exclude='/work/*' --exclude=/m / /m/
mkdir -p /m/boot /m/m
[ -z "$BOOTFS" ] || mount "$BOOTFS" /m/boot
mkdir -p /m/boot/efi
mount "$ESP" /m/boot/efi
# A stand-in kernel: GRUB's 10_linux only needs the file names.
head -c 4096 /dev/urandom > /m/boot/vmlinuz-6.12.0-test-amd64
head -c 4096 /dev/urandom > /m/boot/initrd.img-6.12.0-test-amd64
{
    echo "UUID=$(uuid "$ROOTFS") / ext4 errors=remount-ro 0 1"
    [ -z "$BOOTFS" ] || echo "UUID=$(uuid "$BOOTFS") /boot ext4 defaults,noatime 0 2"
    echo "UUID=$(uuid "$ESP") /boot/efi vfat umask=0077 0 1"
    echo "UUID=$(uuid "$SWAP") none swap sw 0 0"
} > /m/etc/fstab
mkdir -p /m/etc/initramfs-tools/conf.d /m/etc/default
echo "RESUME=UUID=$(uuid "$SWAP")" > /m/etc/initramfs-tools/conf.d/resume
echo 'GRUB_TERMINAL=console' > /m/etc/default/grub
swapon "$SWAP"
for d in dev dev/pts proc sys; do mount --bind /$d /m/$d; done
chroot /m grub-install --target=x86_64-efi --efi-directory=/boot/efi \
    --bootloader-id=debian --force-extra-removable --no-nvram 2>&1 | tail -1
chroot /m update-grub 2>&1 | tail -2

install -m 755 /src/usr/sbin/os-clone /m/usr/local/sbin/os-clone
mkdir -p /m/etc/os-clone
{
    [ "$LAYOUT" = single ] || echo 'STANDBY_BOOT_SERIAL="STICK-B"'
    echo 'STANDBY_ROOT_SERIAL="M2-TWO"'
    echo 'NVRAM="no"'
    echo 'MAIL_ON_FAILURE="no"'
} > /m/etc/os-clone/os-clone.conf
oc() { chroot /m /usr/local/sbin/os-clone "$@"; }
expect() {  # expect <exit> <args...>
    local want=$1 rc=0; shift
    oc "$@" || rc=$?
    [ "$rc" = "$want" ] || fail "os-clone $* exited $rc, expected $want"
}

say "Dry run"
expect 0 --dry-run
[ -z "$(lsblk -no FSTYPE "$SBROOT" | tr -d ' \n')" ] || fail "dry run wrote"

say "Refuse a disk with data"
sed -i 's/M2-TWO/OTHER-1/' /m/etc/os-clone/os-clone.conf
out=$(oc --trigger manual || true); echo "$out"
grep -q 'holds something other than an earlier copy' <<<"$out" \
    || fail "data disk not refused as holding data"
[ "$(blkid -s LABEL -o value "$OTHER")" = photos ] || fail "data disk changed"
sed -i 's/OTHER-1/M2-TWO/' /m/etc/os-clone/os-clone.conf

if [ "$LAYOUT" = split ]; then
    say "Refuse a disk the system runs from"
    sed -i 's/"STICK-B"/"M2-ONE"/' /m/etc/os-clone/os-clone.conf
    expect 4 --trigger manual
    sed -i 's/"M2-ONE"/"STICK-B"/' /m/etc/os-clone/os-clone.conf

    say "Standby set to the running stick reads as running from the standby"
    sed -i 's/"STICK-B"/"STICK-A"/' /m/etc/os-clone/os-clone.conf
    expect 3 --trigger manual
    sed -i 's/"STICK-A"/"STICK-B"/' /m/etc/os-clone/os-clone.conf

    say "Missing stick setting"
    sed -i '/STANDBY_BOOT_SERIAL/d' /m/etc/os-clone/os-clone.conf
    expect 2 --trigger manual
    sed -i '1i STANDBY_BOOT_SERIAL="STICK-B"' /m/etc/os-clone/os-clone.conf
fi

say "Missing standby"
sed -i 's/M2-TWO/GONE/' /m/etc/os-clone/os-clone.conf
expect 5 --trigger manual
sed -i 's/GONE/M2-TWO/' /m/etc/os-clone/os-clone.conf

say "First copy (prepares both standby devices)"
# What is on the disk under a mount (a write cache, tmpfs on /var/log)
# must reach the copy.
mkdir -p /m/var/log/under-a-mount
echo kept > /m/var/log/under-a-mount/file
mount -t tmpfs tmpfs /m/var/log
expect 0 --trigger manual
umount /m/var/log
python3 -c 'import json,sys; s=json.load(open("/m/var/lib/os-clone/status.json")); print(s); assert s["result"]=="ok" and s["last_clone"]' \
    || fail "status"

say "Check"
expect 0 --check

say "The copy"
mkdir -p /c
mount -o ro "$(blkid -L omv-standby)" /c
[ "$(cat /c/var/log/under-a-mount/file 2>/dev/null)" = kept ] \
    || fail "what is under a mount was not copied"
test -d /c/run/os-clone/source && [ -z "$(ls -A /c/run/os-clone/source)" ] \
    || [ ! -e /c/run/os-clone/source ] || fail "the source view was copied"
grep -qx "from=M2-ONE" /c/etc/os-clone/standby-stamp || fail "stamp: from"
if [ "$LAYOUT" = split ]; then want=STICK-A; else want=; fi
grep -qx "from_boot=$want" /c/etc/os-clone/standby-stamp || fail "stamp: from_boot"
umount /c
mount -o ro "$(blkid -L omv-standby)" /c
[ "$LAYOUT" = single ] || mount -o ro "$(blkid -L omv-standby-boot)" /c/boot
mount -o ro "$(blkid -L STANDBY_EFI)" /c/boot/efi
cat /c/etc/fstab
cat /c/etc/initramfs-tools/conf.d/resume
if [ "$LAYOUT" = single ]; then
    [ "$(lsblk -no PKNAME "$(blkid -L STANDBY_EFI)")" = "$(basename "$SBROOT")" ] \
        || fail "the ESP is not on the standby disk"
    SBBOOT_UUID=$(blkid -s UUID -o value "$(blkid -L omv-standby)")
else
    SBBOOT_UUID=$(blkid -s UUID -o value "$(blkid -L omv-standby-boot)")
fi
for u in "$(uuid "$ROOTFS")" "$(uuid "$ESP")" ${BOOTFS:+"$(uuid "$BOOTFS")"} "$(uuid "$SWAP")"; do
    if grep -rqs -- "$u" /c/etc/fstab /c/etc/initramfs-tools/conf.d/resume /c/boot/grub/grub.cfg; then
        fail "the copy still names main UUID $u"
    fi
done
grep -q "root=UUID=$(blkid -s UUID -o value "$(blkid -L omv-standby)")" /c/boot/grub/grub.cfg \
    || fail "grub.cfg does not boot the standby root"
grep -q "search .*$SBBOOT_UUID" /c/boot/grub/grub.cfg \
    || fail "grub.cfg does not search the standby /boot"
grep -q 'os_clone=standby' /c/boot/grub/grub.cfg || fail "no marker"
grep -q 'OMV standby' /c/boot/grub/grub.cfg || fail "no menu name"
if [ "$LAYOUT" = split ]; then PREFIX=msdos2; else PREFIX=gpt3; fi
grep -a -q "$PREFIX" /c/boot/efi/EFI/debian/grubx64.efi || fail "grubx64.efi does not look in ($PREFIX)/grub"
test -f /c/boot/efi/EFI/BOOT/BOOTX64.EFI || fail "no fallback loader"
test -f /c/boot/vmlinuz-6.12.0-test-amd64 || fail "kernel not copied"
grep -q 'STANDBY CLONE' /c/etc/issue.d/os-clone-standby.issue || fail "no banner"
test ! -e /m/etc/issue.d/os-clone-standby.issue || fail "banner on main"
grep 'menuentry ' /c/boot/grub/grub.cfg | head -2
umount -R /c

say "Second copy (reuses the earlier copy, deletes removed files)"
touch /m/root/gone-next-time
expect 0 --trigger manual
rm /m/root/gone-next-time
expect 0 --trigger manual
mount -o ro "$(blkid -L omv-standby)" /c
test ! -e /c/root/gone-next-time || fail "deleted file kept"
umount /c

say "A standby that was started is left alone"
mount "$(blkid -L omv-standby)" /c
mkdir -p /c/var/lib/os-clone
echo 1796000000 > /c/var/lib/os-clone/standby-started
touch /c/root/work-done-on-the-standby
umount /c
expect 10 --trigger timer
mount -o ro "$(blkid -L omv-standby)" /c
test -e /c/root/work-done-on-the-standby || fail "the started standby was written"
umount /c
expect 0 --trigger manual --overwrite-started
mount -o ro "$(blkid -L omv-standby)" /c
test ! -e /c/var/lib/os-clone/standby-started || fail "mark kept after overwrite"
test ! -e /c/root/work-done-on-the-standby || fail "standby not replaced"
umount /c

say "Hold after a pre-update copy"
python3 - <<'EOF'
import json
p = "/m/var/lib/os-clone/status.json"
s = json.load(open(p))
s["last_apt_clone"] = s["last_clone"]
json.dump(s, open(p, "w"))
EOF
expect 7 --trigger timer

say "apt hook: skip variable"
OS_CLONE_SKIP=1 chroot /m /usr/local/sbin/os-clone --apt-hook | grep -q OS_CLONE_SKIP \
    || fail "skip not honoured"

say "Busy"
(chroot /m python3 -c 'import fcntl,time; f=open("/run/os-clone.lock","a"); fcntl.flock(f, fcntl.LOCK_EX); time.sleep(5)' &)
sleep 1
expect 6 --trigger manual
sleep 5

say "Running from the standby is refused"
echo 'STANDBY_ROOT_SERIAL="M2-ONE"' >> /m/etc/os-clone/os-clone.conf
expect 3 --trigger timer
sed -i '$d' /m/etc/os-clone/os-clone.conf

say "ALL PASSED"
