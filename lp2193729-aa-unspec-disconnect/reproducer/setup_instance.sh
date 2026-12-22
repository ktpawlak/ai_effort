#!/bin/bash
# One-time preparation of a fresh Ubuntu cloud instance (tested on AWS, 26.04 resolute
# and 26.10 stonking). Usage: ./setup_instance.sh [kernel-version ...]
#   e.g. ./setup_instance.sh 7.0.0-56-generic 7.0.0-57-generic
# Installs firefox snap, optional extra kernels (enables -proposed with low pin),
# and makes GRUB usable for one-shot boots (grub-reboot).
set -eu
sudo snap install firefox
if [ $# -gt 0 ]; then
	CODENAME=$(. /etc/os-release; echo "$VERSION_CODENAME")
	SRC=/etc/apt/sources.list.d/ubuntu.sources
	grep -q -- "$CODENAME-proposed" $SRC || \
		sudo sed -i "s/^Suites: $CODENAME $CODENAME-updates $CODENAME-backports$/& $CODENAME-proposed/" $SRC
	printf 'Package: *\nPin: release a=%s-proposed\nPin-Priority: 100\n' "$CODENAME" | \
		sudo tee /etc/apt/preferences.d/proposed >/dev/null
	sudo apt-get update -qq
	for k in "$@"; do sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "linux-image-$k"; done
fi
# Cloud images force root=PARTUUID which makes non-cloud (generic) kernels fail to
# boot and silently fall back to the default entry.
[ -f /etc/default/grub.d/40-force-partuuid.cfg ] && sudo mv /etc/default/grub.d/40-force-partuuid.cfg /root/
sudo sed -i 's/^GRUB_DEFAULT=.*/GRUB_DEFAULT=saved/' /etc/default/grub
sudo update-grub
echo
echo "Boot entries (use with: sudo grub-reboot '<submenu>><entry>' && sudo reboot):"
sudo grep -o "gnulinux-advanced-[a-f0-9-]*" /boot/grub/grub.cfg | head -1 | sed 's/^/  submenu: /'
sudo grep -o "gnulinux-[0-9][^']*-advanced-[a-f0-9-]*" /boot/grub/grub.cfg | sort -u | sed 's/^/  entry:   /'
