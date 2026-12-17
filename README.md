# NanoPi R5C drivers for OpenWrt 25.12.6

Use **four receive queues and two transmit queues on each RTL8125B port**
with the [r8169 backport](linux/) for Linux 6.12.112. The packages target
the NanoPi R5C running [OpenWrt 25.12.6 for rockchip/armv8](https://downloads.openwrt.org/releases/25.12.6/targets/rockchip/armv8/).
The Ethernet change works independently of the optional MT7922 patches.

[Download the signed APK bundle](https://github.com/guilhem/nanopi-r5c-openwrt/releases/download/openwrt-25.12.6-r8169-r3/nanopi-r5c-apks-25.12.6-r3.tar.gz) · [Release notes and checksums](https://github.com/guilhem/nanopi-r5c-openwrt/releases/tag/openwrt-25.12.6-r8169-r3) · [Build from source](#build-and-verify)

| Package | Purpose | Evidence |
| --- | --- | --- |
| [`kmod-r8169` r3](https://github.com/guilhem/nanopi-r5c-openwrt/releases/download/openwrt-25.12.6-r8169-r3/kmod-r8169-6.12.112-r3.apk) | RSS, CachyMod dual TX and both TX completion fixes | Tested on both R5C ports. Five parallel TCP streams exercised the LAN in both directions. |
| [`kmod-r8125-rss` r2](https://github.com/guilhem/nanopi-r5c-openwrt/releases/download/openwrt-25.12.6-r8169-r3/kmod-r8125-rss-6.12.112.9.016.01-r2.apk) | Alternative Realtek 9.016.01 driver with four RX queues | Package installation tested in an isolated root. |
| [Seven mt76 APKs](https://github.com/guilhem/nanopi-r5c-openwrt/releases/download/openwrt-25.12.6-r8169-r3/nanopi-r5c-mt76-25.12.6-r4.tar.gz) | MT7922 channel surveys and reported transmit power | Built and checked together. The Ethernet test kept the existing Wi-Fi packages. |

For individual patches, see [r8169](linux/), [r8125](r8125/) and [mt76](mt76/).
The separate downloads contain the individual packages. Use the complete
bundle for the signed feed instructions below.

Choose **one** Ethernet driver. Dual TX with this r8169 backport requires
XID `641`, multi-vector MSI-X and at least 22 vectors per port. Keep all
four cores online for four RX queues. The APKs contain the driver changes.
A matching system needs no kernel flash.

## Check the board and packages

Replacing the driver can disconnect both ports. Use a serial console and
keep a known-good boot medium available. On the board, check the board ID,
kernel package and current Ethernet driver.

```sh
cat /tmp/sysinfo/board_name
apk list --installed | grep -E '^(kernel-|kmod-r81|kmod-mt79)'
```

Continue with the example only for `friendlyarm,nanopi-r5c` with
`kernel-6.12.112~5eacf764ba9415e5d7ff4aecb2e45c4d-r1` and the stock
`kmod-r8125-rss` package. Never force a kernel ABI mismatch.

In an empty directory on the board, download the bundle or copy it from
another machine. Verify the digest against a trusted copy of this revision
before extracting it. Each build generates a new public key.

```sh
(
    set -e
    file=nanopi-r5c-apks-25.12.6-r3.tar.gz
    wget -O "$file" "https://github.com/guilhem/nanopi-r5c-openwrt/releases/download/openwrt-25.12.6-r8169-r3/$file"
    echo "62f654a4c014a90e7d325c1bb8e60a7100bc5dd4bcf325bc872299c58de3ba7b  $file" | sha256sum -c -
    tar -xzf "$file"
    cd dist
    sha256sum -c SHA256SUMS
)
```

Expect `OK` for every file. For a local build, use the generated `dist/`
directory and its own checksums instead.

## Switch from stock r8125-rss to r8169

Keep the official OpenWrt feeds available for dependencies. Run this
preview from the parent of `dist/`. The temporary key directory leaves the
system trust store unchanged.

```sh
(
    set -e
    keys=$(mktemp -d)
    trap 'rm -rf "$keys"' EXIT
    cp /etc/apk/keys/*.pem dist/nanopi.pem "$keys/"
    apk --keys-dir "$keys" verify dist/packages.adb dist/*.apk
    apk --keys-dir "$keys" --repository "$PWD/dist/packages.adb" add --simulate \
        '!kmod-r8125-rss' 'kmod-r8169=6.12.112-r3'
)
```

Expect APK to replace `kmod-r8125-rss` with `kmod-r8169` and install any
missing Realtek firmware, MII, MDIO and PHY dependencies. Stop if the
plan changes the kernel, Wi-Fi packages or unrelated services.

From the console, repeat the block with `--simulate` removed to install.
Check that `/etc/modules-boot.d/r8169` contains `r8169` and the previous
`r8125-rss` entry is gone. Check any custom driver overrides before
rebooting. The loaded driver can remain active until reboot. APK pins
`kmod-r8169` to this build, so revisit that pin before changing kernels.

To return to the stock driver on this release, use the official feeds
from the console. Check the preview below, then remove `--simulate` and
reboot. Keep a working connection to the feeds or a bootable backup for
recovery.

```sh
apk add --simulate '!kmod-r8169' 'kmod-r8125-rss=6.12.112.9.016.01-r1'
```

For the patched vendor driver instead, use the signed local feed and
select `'!kmod-r8169' 'kmod-r8125-rss=6.12.112.9.016.01-r2'`. To preview
the optional Wi-Fi update separately, replace the two Ethernet arguments
in the signed feed preview with `'kmod-mt7921e=6.12.112.2026.03.19~39c960c3-r4'`.
The mt76 modules that share new symbols must be upgraded together.

## Verify the drivers on a test board

After boot, run these checks with `ethtool`. Adjust the interface names
to match the board.

```sh
for port in eth0 eth1; do
    ethtool -i "$port"
    ethtool -l "$port"
    ls "/sys/class/net/$port/queues"
done
cat /sys/class/net/eth*/queues/tx-*/tx_timeout
grep 'ITS-PCI-MSIX' /proc/interrupts
dmesg | grep -Ei 'NETDEV WATCHDOG|transmit queue.*timed out|r8169'
```

For the optional Wi-Fi update, also check the active interface with `iw`.

```sh
iw dev phy0-ap0 info
iw dev phy0-ap0 survey dump
sleep 10
iw dev phy0-ap0 survey dump
```

* **Ethernet** — Verify the selected driver with `ethtool -i`. Expect
  `RX: 4` and `TX: 2` under the current settings in `ethtool -l`, plus
  `rx-0` through `rx-3` and `tx-0` through `tx-1` on each port. With
  insufficient MSI-X vectors, `r8169` falls back to one combined channel.
  Repeat five parallel TCP transfers in both directions and check
  `/proc/interrupts` for activity on RX vectors 0–3 and TX vectors 16 and 18.
  Verify that both TX timeout counters stay at zero. Repeat after a link
  renegotiation. Check `dmesg` for TX watchdogs and resets, and watch for
  stalled reception. Queue counts alone do not demonstrate stability.
* **Wi-Fi** — The primary channel should be marked in use and gain about
  10,000 ms of active time. Repeat with client traffic and after changing
  channels. Busy time should increase under load without exceeding active
  time. The power readout is a calculated ceiling. Measuring radiated power
  requires RF equipment.

## Build and verify

Use an unprivileged x86-64 Linux account with the
[OpenWrt build prerequisites](https://openwrt.org/docs/guide-developer/toolchain/install-buildsystem),
Bash, curl, bc, binutils, kmod, xz and zstd. Use a short local path without
spaces and allow 8 GiB of free disk space. The build downloads sources,
the SDK and signed OpenWrt packages. Run from this checkout.

```sh
TMPDIR="$PWD" JOBS=8 ./build.sh
(cd dist && sha256sum -c SHA256SUMS)
```

Look for `Verified kernel and packages` and an `OK` for every file.
Move an existing `dist/` aside before rebuilding. The build removes its
temporary directory, including the per-build private key.

| Output in `dist/` | Use |
| --- | --- |
| `kernel.img` | U-Boot FIT containing Linux 6.12.112 and the R5C device tree. It contains no root filesystem or bootloader. Never pass it to sysupgrade or write it as a disk image. |
| `kmod-r8125-rss-*.apk`, `kmod-r8169-*.apk` | Mutually exclusive Ethernet packages. OpenWrt supplies their dependencies. |
| Seven `kmod-mt*.apk` files | Five modules and two firmware packages at revision 4. The MT7921e PCIe driver also handles the MT7922. |
| `packages.adb`, `nanopi.pem` | Signed APK index and public verification key. Authenticate the key independently before trusting a transferred build. |
| `SHA256SUMS`, `licenses/` | File checksums and redistribution terms. |

The build compares the kernel configuration, built-in modules and exports
with the release SDK. It verifies signatures, installs the drivers and
official dependencies into a temporary ARM64 root without running package
scripts, and checks module symbols. It also checks the compiled ARM64
`rtl_tx` for the acquire load and the vector status register address.

## Patch sources

[Realtek 9.016.01](https://github.com/RealtekNIC/Realtek-RTL8125-Series-driver/blob/7a5b9713043cef55ebb8433e722141e6ba2ab6fd/src/r8125_n.c#L15061-L15077)
declares four RX and two TX queues for the RTL8125B (XID `641`).
[Linux 6.12.112](https://github.com/gregkh/linux/blob/v6.12.112/net/core/dev.c#L3178-L3195)
selects two RX queues on four cores. The [r8125 patch](r8125/) selects
four on this board while retaining Realtek's MSI-X and hardware checks.

[The Linux series](linux/) adapts Javen Xu's RSS infrastructure and
[Vlad Banea's RTL8125B proposal](https://lists.openwall.net/netdev/2026/11/11/560)
to the OpenWrt kernel. It includes the [TX descriptor recheck](https://lists.openwall.net/netdev/2026/11/29/209)
and a separate [ARM64 TX ordering fix](https://lists.openwall.net/netdev/2026/12/15/153).
[A board-specific change](linux/999-r8169-use-four-rx-queues-on-nanopi-r5c.patch)
selects four RX queues when all four R5C cores are online. Linux 6.12 would
otherwise select two. IRQ affinity determines which CPUs handle the traffic.
RX ring exhaustion remains an open question in the proposal. This
`r8169` implementation excludes UDP ports from the RTL8125B hash.

[The dual TX backport](linux/999-r8169-v3-cachymod-dual-tx.patch) adapts
[CachyMod's Linux 6.18 patch](https://github.com/ms178/archpkgbuilds/blob/ca35c94d1360f126fe9f859c5dfbdd29f6768e40/packages/linux-cachymod-6.18/1020-r8169-rtl8125-multi-queue-godlike.patch).
The two TX rings use 32-byte descriptors, separate byte queue limits and
MSI-X vectors 16 and 18. The port uses Realtek's
[descriptor write-back mode](https://github.com/openwrt/rtl8125/blob/9.018.00/r8125_n.c#L20819-L20896)
with `TxNoClose` disabled. This keeps both the descriptor recheck and
the ARM64 acquire load active on each ring. Test this combination on
the target hardware before deploying. Other boards retain one TX ring.

[The mt76 series](mt76/) backports the [channel survey change](https://github.com/openwrt/mt76/commit/bbde131e8f2c50d540d69d6c9c3b01dc3becf046),
[shared power calculation](https://github.com/openwrt/mt76/commit/1e05654e6aecead4e12e0b06dcaa3ac247af9388)
and [per-link reporting](https://github.com/openwrt/mt76/commit/994443de60baf3079300e4269b012021eec86f49)
to mt76 `39c960c3`. With two channel contexts, the survey tracks the last
one assigned or changed. [The SDK patch](sdk.patch) builds the modified
Ethernet source and sets the APK revisions and dependencies.
