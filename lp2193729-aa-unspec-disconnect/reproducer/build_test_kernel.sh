#!/bin/bash
# Build a patched bzImage on the instance itself that reuses the installed
# modules/initrd of the stock kernel (no packaging needed, ~4 min on 32+ cores).
# Usage: ./build_test_kernel.sh <abi-version> <patch>
#   e.g. ./build_test_kernel.sh 7.0.0-57.57 ../patches/resolute-7.0-0001-*.patch
# Result: /boot/vmlinuz-<rel>-generic-aafix + GRUB entry; boot with grub-reboot.
set -eu
VER=$1; PATCH=$(realpath "$2")
REL=$(echo "$VER" | sed 's/^\([0-9.]*-[0-9]*\)\..*/\1/')-generic       # 7.0.0-57-generic
UPV=$(echo "$VER" | cut -d- -f1)                                         # 7.0.0
sudo sed -i 's/^Types: deb$/Types: deb deb-src/' /etc/apt/sources.list.d/ubuntu.sources
sudo apt-get update -qq
sudo DEBIAN_FRONTEND=noninteractive apt-get build-dep -y -qq "linux=$VER"
sudo apt-get install -y -qq dpkg-dev
mkdir -p ~/src && cd ~/src
[ -d "linux-$UPV" ] || apt-get source -qq "linux=$VER"
cd "linux-$UPV"
patch -p1 -N < "$PATCH"
cp "/boot/config-$REL" .config
# Only vmlinuz is rebuilt: module BTF will not match the new vmlinux BTF.
./scripts/config -e MODULE_ALLOW_BTF_MISMATCH -d LOCALVERSION_AUTO
make -s olddefconfig KERNELRELEASE="$REL"
# KERNELRELEASE must equal the stock one (Makefile SUBLEVEL differs from Ubuntu's
# x.y.0) so vermagic and /lib/modules/$(uname -r) match the installed modules.
make -s -j"$(nproc)" KERNELRELEASE="$REL" bzImage
sudo cp arch/x86/boot/bzImage "/boot/vmlinuz-$REL-aafix"
sudo cp "/boot/initrd.img-$REL" "/boot/initrd.img-$REL-aafix"
sudo cp "/boot/config-$REL" "/boot/config-$REL-aafix"
sudo update-grub
sudo grep -o "gnulinux-$REL-aafix-advanced-[a-f0-9-]*" /boot/grub/grub.cfg | head -1
