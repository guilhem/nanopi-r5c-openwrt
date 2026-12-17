#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
set -euo pipefail
umask 022
export PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C
here=$(dirname "$(realpath "$0")")
out=$here/dist
[[ ! -e $out && ! -L $out ]] || { echo "Move $out aside before rebuilding." >&2; exit 1; }
jobs=${JOBS:-$(nproc)}
work=$(mktemp -d "$(realpath "${TMPDIR:-$here}")/.r5c.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
cd "$work"
mirror=https://downloads.openwrt.org/releases/25.12.6
target=$mirror/targets/rockchip/armv8
version=6.12.112
abi=5eacf764ba9415e5d7ff4aecb2e45c4d
linux=$work/linux-$version
sdk=$work/sdk
headers=$sdk/build_dir/target-aarch64_generic_musl/linux-rockchip_armv8/linux-$version
host=$sdk/staging_dir/host/bin
toolchain=$sdk/staging_dir/toolchain-aarch64_generic_gcc-14.3.0_musl/bin

unpack() {
    curl -fsSL --retry 3 "$1" -o archive
    echo "$2  archive" | sha256sum -c -
    mkdir "$3"
    tar --no-same-owner --strip-components=1 -xf archive -C "$3"
}

unpack "$target/openwrt-sdk-25.12.6-rockchip-armv8_gcc-14.3.0_musl.Linux-x86_64.tar.zst" \
    2a45cbfa7e6cce588d006039205afba03bd242e90d2df4dc442920716a642ce0 sdk
unpack https://codeload.github.com/openwrt/openwrt/tar.gz/64900e756efa667774214f9c6b17c113222e01f7 \
    c80b17d67a75b3a647d82187329bfdbf83b237f895d45b2beae3aad8a73f813a base
unpack "https://cdn.kernel.org/pub/linux/kernel/v6.x/linux-$version.tar.xz" \
    164dc9d1f6c93c61a15e1f071c48379b467f2b17c469cce7223471968208ed03 "$linux"
unpack https://sources.openwrt.org/openwrt-keyring-2025.12.10~f0670054.tar.zst \
    a8e0c09678109c576a54ed5101ac83131015533da899c10d9e276c200cf97b1b keyring

# Follow OpenWrt's Kernel/Patch/Default order, then apply the local driver series.
cp -a base/target/linux/generic/files/. "$linux/"
for patches in base/target/linux/{generic/{backport,pending,hack},rockchip/patches}-6.12; do
    base/scripts/patch-kernel.sh "$linux" "$patches"
done
for patch in "$here"/linux/*.patch; do
    patch --batch --forward --fuzz=0 -p1 -d "$linux" < "$patch"
done

mkdir result
(
    export STAGING_DIR=$sdk/staging_dir/target-aarch64_generic_musl
    export PATH=$toolchain:$PATH
    export SOURCE_DATE_EPOCH=1792273538
    KBUILD_BUILD_TIMESTAMP=$(date -u -d "@$SOURCE_DATE_EPOCH" '+%a %b %e %T %Y')
    export KBUILD_BUILD_TIMESTAMP KBUILD_BUILD_USER=builder KBUILD_BUILD_HOST=buildhost KBUILD_BUILD_VERSION=0
    export ARCH=arm64 CROSS_COMPILE=aarch64-openwrt-linux-musl-
    export KCFLAGS="-ffile-prefix-map=$linux=target-aarch64_generic_musl/linux-rockchip_armv8/linux-$version -fno-caller-saves"
    cp "$headers/.config" "$linux/"
    make -C "$linux" RUSTC=false PAHOLE=false olddefconfig
    diff -u "$headers/.config" "$linux/.config"
    make -j"$jobs" -C "$linux" RUSTC=false PAHOLE=false KERNELRELEASE="$version" \
        Image rockchip/rk3568-nanopi-r5c.dtb
    diff -u <(awk '$3=="vmlinux"' "$headers/Module.symvers" | sort) <(sort "$linux/vmlinux.symvers")
    cmp "$headers/modules.builtin" "$linux/modules.builtin"
    cp "$linux/modules.builtin.modinfo" "$headers/"

    # Match the Rockchip kernel-bin, lzma and FIT recipes.
    "${CROSS_COMPILE}objcopy" -O binary -R .reginfo -R .notes -R .note -R .comment \
        -R .mdebug -R .note.gnu.build-id -S "$linux/vmlinux" Image
    "$host/lzma" e Image -lc1 -lp2 -pb2 Image.lzma
    base/scripts/mkits.sh -D friendlyarm_nanopi-r5c -o kernel.its -k Image.lzma \
        -C lzma -d "$linux/arch/arm64/boot/dts/rockchip/rk3568-nanopi-r5c.dtb" \
        -a 0x03000000 -e 0x03000000 -c config-1 -A arm64 -v "$version"
    PATH="$linux/scripts/dtc:$PATH" "$host/mkimage" -f kernel.its result/kernel.img
)

(
    cd "$sdk"
    mkdir -p package/{firmware,libs}
    cp -a ../base/package/kernel/{mt76,mac80211,r8125} package/kernel/
    cp "$here"/r8125/*.patch package/kernel/r8125/patches/
    cp -a ../base/package/firmware/wireless-regdb package/firmware/
    cp -a ../base/package/libs/libnl-tiny package/libs/
    cp "$here"/mt76/*.patch package/kernel/mt76/patches/
    patch --batch --fuzz=0 -p1 < "$here/sdk.patch"
    # The release SDK defaults to packaging over a thousand unrelated modules.
    sed -i '/^config PACKAGE_kmod-r8169$/b; /^config PACKAGE_kmod-/{n;n;s/default m$/default n/;}' Config-build.in
    cat >.config <<'EOF'
# CONFIG_ALL is not set
# CONFIG_ALL_KMODS is not set
# CONFIG_ALL_NONSHARED is not set
# CONFIG_SIGNED_PACKAGES is not set
CONFIG_PACKAGE_kmod-mt7921e=m
CONFIG_PACKAGE_kmod-mt7922-firmware=m
CONFIG_PACKAGE_kmod-r8169=m
CONFIG_PACKAGE_kmod-r8125-rss=m
CONFIG_PACKAGE_mt76-test=m
EOF
    make defconfig
    grep -Fx CONFIG_PACKAGE_kmod-r8169=m .config
    grep -Fx CONFIG_PACKAGE_kmod-r8125-rss=m .config
    make -j"$jobs" package/kernel/mt76/compile package/kernel/r8125/compile
)

# Check both TX fixes before the SDK strips local symbols from the APK.
# On this ARM64 SDK, rtl_tx acquires cur_tx and reads ISR_VEC_MAP_REG (0xd04).
"$toolchain/aarch64-openwrt-linux-musl-objdump" \
    -d --disassemble=rtl_tx "$linux/drivers/net/ethernet/realtek/r8169.ko" >rtl_tx.asm
grep -w ldar rtl_tx.asm
grep -w 0xd04 rtl_tx.asm

apk=$host/apk
bin=$sdk/bin/targets/rockchip/armv8/packages
wifi=$version.2026.03.19~39c960c3-r4
vendor=$version.9.016.01-r2
cp "$bin/kmod-r8169-$version-r3.apk" "$bin/kmod-r8125-rss-$vendor.apk" \
   "$bin"/kmod-{mt76-core,mt76-connac,mt792x-common,mt7921-common,mt7921e,mt7921-firmware,mt7922-firmware}-"$wifi.apk" result/
mkdir keys root
cp "$sdk/public-key.pem" result/nanopi.pem
cp result/nanopi.pem keyring/apk/openwrt-25.12.pem keys/
(
    cd result
    for file in ./*.apk; do
        "$apk" --allow-untrusted adbsign --reset-signatures --sign-key "$sdk/private-key.pem" "$file"
    done
    "$apk" --keys-dir "$work/keys" mkndx --sign-key "$sdk/private-key.pem" --output packages.adb ./*.apk
    "$apk" --keys-dir "$work/keys" verify packages.adb ./*.apk
)

# Resolve the signed packages against the release feed without running target scripts.
printf '%s\n' "$work/result/packages.adb" "$target/packages/packages.adb" \
    "$target/kmods/$version-1-$abi/packages.adb" "$mirror/packages/aarch64_generic/base/packages.adb" >repos
install_test() {
    "$apk" --arch aarch64_generic --root "$work/root" --repositories-file "$work/repos" \
        --keys-dir "$work/keys" --no-cache --logfile=no add --usermode --initdb --no-scripts "$@"
    touch root/lib/modules/"$version"/modules.order
    depmod -b root -aen -F "$linux/System.map" "$version" >/dev/null 2>diagnostics
    if [[ -s diagnostics ]]; then cat diagnostics >&2; exit 1; fi
}
install_test "kernel=$version~$abi-r1" "kmod-r8169=$version-r3" "kmod-mt7921e=$wifi"
modules=root/lib/modules/$version
test -s root/lib/firmware/mediatek/WIFI_RAM_CODE_MT7922_1.bin
test -s root/lib/firmware/rtl_nic/rtl8125b-2.fw
grep -Fx r8169 root/etc/modules-boot.d/r8169
for symbol in mt76_phy_chandef_set mt76_connac_get_rate_power_limit mt792x_get_txpower; do
    nm -u "$modules"/mt*.ko | grep -w "$symbol"
done
nm -u "$modules/r8169.ko" | grep -w netif_set_real_num_queues
nm -u "$modules/r8169.ko" | grep -w __num_online_cpus
strings "$modules/r8169.ko" | grep -Fx friendlyarm,nanopi-r5c
strings "$modules/r8169.ko" | grep -F "%u RX / %u TX queues"
install_test '!kmod-r8169' "kmod-r8125-rss=$vendor"
test ! -e "$modules/r8169.ko"
grep -Fx r8125 root/etc/modules-boot.d/r8125-rss
strings "$modules/r8125.ko" | grep -Fx friendlyarm,nanopi-r5c
strings "$modules/r8125.ko" | grep -Fx '9.016.01-NAPI-RSS'
nm -u "$modules/r8125.ko" | grep -w netif_set_real_num_tx_queues

cp -r "$here/licenses" result/
(cd result && sha256sum kernel.img nanopi.pem packages.adb ./*.apk licenses/* >SHA256SUMS)
mkdir "$out"
cp -r result/. "$out/"
echo "Verified kernel and packages in $out"
