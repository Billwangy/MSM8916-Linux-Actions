#!/usr/bin/env bash
# Arch Linux ARM 支线（PoC）的 rootfs 制作脚本。
#
# 与主线 build-rootfs.sh（Debian/Ubuntu，mmdebstrap）完全独立：
#   - bootstrap：下载 ALARM 的 aarch64 通用 rootfs tarball，解包后用 pacman
#   - 只在原生 arm64 runner 上跑（aarch64 二进制直接 chroot 执行，不用 qemu）
#   - 复用 kernel 产物、scripts/install-fn-knock.sh、assemble-image.sh、overlay/common
#   - Arch 专属文件在 scripts/overlay/distro/arch/
#
# 输入环境变量：
#   BOARD / DTB       来自 config/devices.conf（PoC 只验证 jz02v10）
#   KERNEL_DIR        内核产物目录（build-kernel.sh 的输出）
#   OUT               rootfs 输出目录，默认 ./out/rootfs
#   MIRROR            ALARM 镜像根，默认官方 mirror.archlinuxarm.org（tarball 走 os.archlinuxarm.org）
#                     GitHub runner 访问 tuna 经常被 RST，所以官方优先、国内镜像只写进 mirrorlist 兜底
#   WITH_INITRAMFS    是否生成 initramfs，默认 true
#
# 设计说明与包映射见 docs/arch-linux-poc.md。

set -euo pipefail

DISTRO="${DISTRO:-arch}"
SUITE="${SUITE:-rolling}"
BOARD="${BOARD:?需要 BOARD}"
DTB="${DTB:?需要 DTB}"
KERNEL_DIR="${KERNEL_DIR:?需要 KERNEL_DIR}"
REPO="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${OUT:-$PWD/out/rootfs}"
MIRROR="${MIRROR:-http://mirror.archlinuxarm.org}"
MIRROR="${MIRROR%/}"
WITH_INITRAMFS="${WITH_INITRAMFS:-true}"

log() { printf '\n=== %s ===\n' "$*"; }

# 软件清单唯一来源：config/software.conf（README「软件清单」同源）
SOFTWARE="${SOFTWARE:-default}"
SW_ENV=$(python3 "$REPO/scripts/software.py" --distro arch --selection "$SOFTWARE" --shell) || exit 1
eval "$SW_ENV"
want() { case " $SOFTWARE_IDS " in *" $1 "*) return 0;; esac; return 1; }
log "软件选择：$SOFTWARE → $SOFTWARE_IDS（$SOFTWARE_COUNT 项）"

if [ "$(uname -m)" != "aarch64" ]; then
  echo "::error::Arch PoC 只支持原生 arm64 runner（ubuntu-24.04-arm），当前 $(uname -m)"
  exit 1
fi

trap 'cleanup' EXIT
cleanup() {
  set +e
  # /dev/pts 必须先于 /dev 卸载
  for m in dev/pts dev proc sys; do
    t="$OUT/$m"
    mountpoint -q "$t" 2>/dev/null || continue
    sudo umount "$t" 2>/dev/null || sudo umount -l "$t" 2>/dev/null
  done
  if grep -q " $OUT/" /proc/mounts; then
    echo "::warning::rootfs 里仍有挂载点未卸载："
    grep " $OUT/" /proc/mounts | sed 's/^/  /'
  fi
  rm -f /tmp/setup-chroot-arch.sh /tmp/arch-rootfs.tar.gz 2>/dev/null || true
  set -e
}

# ---- 1. 下载并解包 ALARM 通用 rootfs ----
log "下载 Arch Linux ARM aarch64 rootfs"
TARBALL=/tmp/arch-rootfs.tar.gz
# tarball 只在 os.archlinuxarm.org 上（mirror.archlinuxarm.org 没有 /os/）；
# GitHub runner 访问 tuna 经常 RST，所以官方源优先，tuna 只做兜底
if ! curl -fL --retry 3 --retry-delay 3 -m 900 -o "$TARBALL" \
      "http://os.archlinuxarm.org/os/ArchLinuxARM-aarch64-latest.tar.gz"; then
  echo "  os.archlinuxarm.org 下载失败，退回 MIRROR=$MIRROR"
  curl -fL --retry 3 --retry-delay 3 -m 900 -o "$TARBALL" \
    "$MIRROR/os/ArchLinuxARM-aarch64-latest.tar.gz"
fi
echo "  $(du -h "$TARBALL" | cut -f1)  $(sha256sum "$TARBALL" | cut -c1-16)…"

log "解包 rootfs"
rm -rf "$OUT"; mkdir -p "$OUT"
sudo tar -xzf "$TARBALL" -C "$OUT"
sudo test -x "$OUT/usr/bin/pacman" || { echo "::error::解包后没有 /usr/bin/pacman"; exit 1; }
sudo du -sh "$OUT"

# 挂载点：后面所有 chroot（pacman-key / pacman / 配置 / mkinitcpio）都要用
sudo mkdir -p "$OUT/dev" "$OUT/dev/pts" "$OUT/proc" "$OUT/sys"
sudo mount --bind /dev "$OUT/dev"
sudo mount --bind /dev/pts "$OUT/dev/pts"
sudo mount -t proc proc "$OUT/proc"
sudo mount -t sysfs sys "$OUT/sys"

# chroot 里 pacman 要能解析域名。
# 坑：ALARM 的 /etc/resolv.conf 是指向 /run/systemd/resolve/stub-resolv.conf 的软链，
# 直接 cp 会写穿到 /run 里（且 $OUT/run 空），chroot 里看到的仍是坏软链 → 全部域名解析失败；
# 所以先删软链写真实文件。宿主机若用 127.0.0.53 stub（systemd-resolved），chroot 内无效，要滤掉。
# 直接写公共 DNS（1.1.1.1 构建机快，223.5.5.5 设备上国内兜底），不带宿主 nameserver：
# 构建机多半是内网 DNS，写进镜像设备上会先等它超时才切到下一个
sudo rm -f "$OUT/etc/resolv.conf"
printf 'nameserver 1.1.1.1\nnameserver 223.5.5.5\nnameserver 8.8.8.8\n' | \
  sudo tee "$OUT/etc/resolv.conf" >/dev/null
sudo chroot "$OUT" getent hosts os.archlinuxarm.org >/dev/null 2>&1 || \
  echo "::warning::chroot 内 DNS 解析仍失败（检查 $OUT/etc/resolv.conf）"

# ---- 2. 源与 pacman 配置 ----
log "配置 ALARM 镜像源与 pacman"
sudo mkdir -p "$OUT/etc/pacman.d"
# 多源：MIRROR 第一（构建时官方源最快），国内镜像写进 mirrorlist 给设备上 pacman 兜底/加速
{
  printf 'Server = %s/$arch/$repo\n' "$MIRROR"
  for m in https://mirrors.tuna.tsinghua.edu.cn/archlinuxarm \
           https://mirrors.ustc.edu.cn/archlinuxarm \
           https://mirrors.bfsu.edu.cn/archlinuxarm; do
    [ "$m" = "$MIRROR" ] || printf 'Server = %s/$arch/$repo\n' "$m"
  done
} | sudo tee "$OUT/etc/pacman.d/mirrorlist" >/dev/null
sudo python3 - "$OUT/etc/pacman.conf" <<'PY'
import re, sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
orig = s
if 'NoExtract' not in s:
    # 和 Debian 侧 dpkg path-exclude 等价：man/doc/info 不落盘。locale 保留（中文界面要用）
    add = ('NoExtract = usr/share/man/*\n'
           'NoExtract = usr/share/doc/*\n'
           'NoExtract = usr/share/info/*\n')
    assert '[options]\n' in s
    s = s.replace('[options]\n', '[options]\n' + add, 1)
    print("  已给 pacman.conf 加 NoExtract（man/doc/info）")
# chroot 下 /proc/mounts 里是宿主机路径（.../out/rootfs/var/cache/pacman/pkg），
# CheckSpace 匹配不到 cachedir 的挂载点，会误报
# "could not determine cachedir mount point ... not enough free disk space" 并中止安装
s2 = re.sub(r'(?m)^CheckSpace\b', '#CheckSpace', s)
if s2 != s:
    s = s2
    print("  已关闭 CheckSpace（chroot 内挂载点路径和 /proc/mounts 对不上）")
if s != orig:
    open(p, 'w', encoding='utf-8').write(s)
PY

log "初始化 pacman keyring（archlinuxarm）"
sudo chroot "$OUT" /bin/bash -c 'export LC_ALL=C; pacman-key --init && pacman-key --populate archlinuxarm' 2>&1 | tail -6

# ---- 3. 移除 ALARM 自带内核与固件（本项目自带 6.18 内核）----
log "移除 ALARM 自带内核 / 固件"
sudo chroot "$OUT" /bin/bash -c '
set -e
pkgs=$(pacman -Qq | grep -E "^linux-firmware" || true)
pacman -Rdd --noconfirm linux-aarch64 $pkgs
' 2>&1 | tail -8
sudo rm -rf "$OUT/boot/"* "$OUT/usr/lib/modules/"* 2>/dev/null || true
sudo mkdir -p "$OUT/boot/dtb" "$OUT/usr/lib/modules"
echo "  剩余 /usr/lib/firmware $(sudo du -sh "$OUT/usr/lib/firmware" 2>/dev/null | cut -f1)"

# ---- 4. 安装软件包 ----
# 软件清单在 config/software.conf（README 同源）。全部来自 ALARM core/extra；
# 静态二进制（yazi/ouch/dufs/...）和 fn-knock/simadmin 在下面第 6-7 节按需落盘。
log "pacman -Syu 安装 Arch 软件包（${SOFTWARE_COUNT} 个软件：$SOFTWARE_IDS）"
# shellcheck disable=SC2086
sudo chroot "$OUT" /bin/bash -c "export LC_ALL=C; pacman -Syu --noconfirm --needed --disable-download-timeout $(echo "$SOFTWARE_PKGS" | tr ',' ' ')" 2>&1 | tail -30

# 安装完整性断言：缺一个关键二进制就早退，别拖到 chroot 配置阶段
check_bins() {
  for f in "$@"; do
    sudo test -x "$OUT/$f" || { echo "::error::rootfs 里缺 $f"; exit 1; }
  done
}
check_bins usr/bin/pacman usr/bin/systemctl usr/bin/sshd usr/bin/bluetoothctl
want cockpit && check_bins usr/lib/cockpit/cockpit-ws
want cli && check_bins usr/bin/btop usr/bin/cmatrix usr/bin/chafa usr/bin/7z usr/bin/pdftoppm usr/bin/jq usr/bin/resvg usr/bin/git usr/bin/fd usr/bin/rg usr/bin/fzf usr/bin/zoxide usr/bin/glow usr/bin/vim
want gpu && check_bins usr/bin/eglinfo
want docker && check_bins usr/bin/dockerd usr/bin/docker
want samba && check_bins usr/bin/smbd
if want aria2 || want typecho; then check_bins usr/bin/nginx; fi
want typecho && check_bins usr/bin/php-fpm usr/bin/php
want glances && check_bins usr/bin/glances
echo "  ✓ 关键可执行文件齐全"
if want cockpit; then
  sudo test -f "$OUT/usr/share/cockpit/files/index.html" || echo "  ::warning::未找到 cockpit-files 的 /usr/share/cockpit/files/index.html（继续）"
fi

# 镜像内 pacman 源断言：pacman-mirrorlist 升级可能写 .pacnew，但原 mirrorlist 不应被换掉
grep -q "$MIRROR" "$OUT/etc/pacman.d/mirrorlist" || {
  echo "::error::/etc/pacman.d/mirrorlist 不是 $MIRROR"; cat "$OUT/etc/pacman.d/mirrorlist"; exit 1; }

# ---- 5. 装内核 / 固件 ----
# ALARM tarball 自带 /etc/systemd/network/{eth,en}.network（networkd 的默认配置，行尾有 CR）；
# 本项目用 NetworkManager + overlay 的网络配置，不需要它们，删掉（否则后面的 CR 校验会报错）
sudo rm -f "$OUT/etc/systemd/network/eth.network" "$OUT/etc/systemd/network/en.network"
log "安装内核到 rootfs"
KREL=$(cat "$KERNEL_DIR/kernel-version.txt")
sudo cp -f "$KERNEL_DIR/Image.gz" "$OUT/boot/Image.gz"
sudo cp -f "$KERNEL_DIR/dtb/${DTB}.dtb" "$OUT/boot/dtb/"
sudo cp -f "$KERNEL_DIR/dtb/"*.dtb "$OUT/boot/dtb/"

# Arch 是 merged-usr：/lib -> usr/lib；用 chroot 视角解析真实路径
LIBREAL=$(sudo chroot "$OUT" readlink -f /lib 2>/dev/null || echo /usr/lib)
MODROOT="$OUT${LIBREAL}/modules"
sudo mkdir -p "$MODROOT"
sudo rm -rf "$MODROOT/$KREL"
sudo cp -a "$KERNEL_DIR/modules/lib/modules/$KREL" "$MODROOT/"
sudo chroot "$OUT" test -d "/lib/modules/$KREL" || { echo "::error::chroot 内看不到 /lib/modules/$KREL"; exit 1; }
echo "  内核 $KREL（.ko $(sudo chroot "$OUT" find "/lib/modules/$KREL" -name '*.ko*' | wc -l) 个），dtb $(sudo ls "$OUT/boot/dtb" | wc -l) 份"

if [ -d "$REPO/firmware/wcnss" ]; then
  log "安装 WCNSS 无线固件"
  FWROOT="$OUT${LIBREAL}/firmware"
  sudo mkdir -p "$FWROOT/wlan/prima"
  sudo cp -f "$REPO/firmware/wcnss/"wcnss.* "$FWROOT/"
  sudo cp -f "$REPO/firmware/wcnss/wlan_nv/WCNSS_qcom_wlan_nv.bin" "$FWROOT/wlan/prima/"
  n=$(sudo chroot "$OUT" sh -c 'ls /lib/firmware/wcnss.* 2>/dev/null | wc -l')
  echo "  wcnss.* $n 个文件"
  [ "$n" -ge 9 ] || { echo "::error::WCNSS 固件不全"; exit 1; }
fi

# Venus 视频编解码固件（qcom/venus-1.8；venus.mdt 与 venus.mbn 内容相同）
if [ -d "$REPO/firmware/venus" ]; then
  log "安装 Venus 视频编解码固件"
  FWROOT_V="$OUT${LIBREAL}/firmware/qcom/venus-1.8"
  sudo mkdir -p "$FWROOT_V"
  sudo cp -f "$REPO/firmware/venus/venus.mbn" "$FWROOT_V/venus.mbn"
  sudo cp -f "$REPO/firmware/venus/venus.mbn" "$FWROOT_V/venus.mdt"
  sudo test -f "$FWROOT_V/venus.mbn" || { echo "::error::Venus 固件缺失"; exit 1; }
  echo "  ✓ Venus venus-1.8 固件就位"
fi

if want gpu; then
  log "安装 Adreno 306 GPU 固件与用户态断言"
  FWROOT_GPU="$OUT${LIBREAL}/firmware"
  sudo mkdir -p "$FWROOT_GPU/qcom"
  [ -d "$REPO/firmware/adreno" ] && sudo cp -f "$REPO/firmware/adreno/"a300_*.fw "$FWROOT_GPU/qcom/"
  for f in a300_pm4.fw a300_pfp.fw; do
    sudo test -f "$FWROOT_GPU/qcom/$f" || { echo "::error::缺少 Adreno 固件 /lib/firmware/qcom/$f"; exit 1; }
  done
  sudo test -n "$(sudo find "$OUT/usr/lib" -name kgsl_dri.so 2>/dev/null | head -1)" || {
    echo "::error::Arch Mesa 里找不到 freedreno 驱动 kgsl_dri.so"; exit 1; }
  sudo test -e "$OUT/usr/lib/libEGL.so.1" || { echo "::error::缺 libEGL.so.1"; exit 1; }
  sudo test -e "$OUT/usr/lib/libGLESv2.so.2" || { echo "::error::缺 libGLESv2.so.2"; exit 1; }
  echo "  ✓ Adreno a300_pm4/pfp 固件 + Mesa freedreno（kgsl_dri.so）"
fi

# ---- 6. fn-knock（可选软件，复用主线安装器）----
if want fn-knock; then
  log "预装 fn-knock"
  OUT="$OUT" REPO="$REPO" bash "$REPO/scripts/install-fn-knock.sh"
else
  echo "  跳过 fn-knock（未选择）"
fi

# ---- 7. 官方静态二进制（与主线同一套版本，按所选软件安装）----
log "安装官方静态二进制（按所选软件）"
svc_tmp=/tmp/svcpkg-arch
sudo rm -rf "$svc_tmp"; mkdir -p "$svc_tmp"
fetch() {
  curl -fsSL --retry 3 --retry-delay 2 -m 300 -o "$2" "$1" || { echo "::error::下载失败：$1"; exit 1; }
}
untar_pick() {
  d="$svc_tmp/x.$$"; mkdir -p "$d"
  tar xzf "$1" -C "$d" || { echo "::error::解包失败 $1"; exit 1; }
  P=$(find "$d" -maxdepth 3 -type f -name "$2" | head -1)
  [ -n "$P" ] || { echo "::error::$1 里找不到 $2"; exit 1; }
}
chk_arch() {
  f="$1"
  [ -x "$f" ] || { echo "::error::${f#$OUT/} 没有可执行位"; exit 1; }
  mag=$(od -An -tx1 -j0 -N4 "$f" | tr -d ' \n')
  mach=$(od -An -tx1 -j18 -N2 "$f" | tr -d ' \n')
  [ "$mag" = "7f454c46" ] || { echo "::error::${f#$OUT/} 不是 ELF"; exit 1; }
  [ "$mach" = "b700" ] || { echo "::error::${f#$OUT/} 不是 aarch64（e_machine=$mach）"; exit 1; }
}
GB=https://github.com
sudo mkdir -p "$OUT/usr/local/bin"

if want cli; then
  # yazi + ya（ALARM 仓库没有 yazi）；ouch 0.8.3（musl 静态，yazi 压缩包预览/解压）
  fetch "$GB/sxyazi/yazi/releases/download/v26.9.1/yazi-aarch64-unknown-linux-musl.zip" "$svc_tmp/yazi.zip"
  mkdir -p "$svc_tmp/yazi"
  unzip -q -o "$svc_tmp/yazi.zip" -d "$svc_tmp/yazi"
  yazi_bin=$(find "$svc_tmp/yazi" -maxdepth 3 -type f -name yazi | head -1)
  ya_bin=$(find "$svc_tmp/yazi" -maxdepth 3 -type f -name ya | head -1)
  [ -n "$yazi_bin" ] && [ -n "$ya_bin" ] || { echo "::error::yazi 压缩包里找不到 yazi / ya"; exit 1; }
  sudo install -m 755 "$yazi_bin" "$OUT/usr/local/bin/yazi"
  sudo install -m 755 "$ya_bin" "$OUT/usr/local/bin/ya"
  chk_arch "$OUT/usr/local/bin/yazi"; chk_arch "$OUT/usr/local/bin/ya"
  fetch "$GB/ouch-org/ouch/releases/download/0.8.3/ouch-aarch64-unknown-linux-musl.tar.gz" "$svc_tmp/ouch.tgz"
  untar_pick "$svc_tmp/ouch.tgz" ouch
  sudo install -m 755 "$P" "$OUT/usr/local/bin/ouch"
  chk_arch "$OUT/usr/local/bin/ouch"
  echo "  ✓ yazi / ya / ouch"
fi

if want dufs; then
  fetch "$GB/sigoden/dufs/releases/download/v0.47.0/dufs-v0.47.0-aarch64-unknown-linux-musl.tar.gz" "$svc_tmp/dufs.tgz"
  sudo mkdir -p "$OUT/opt/dufs"
  untar_pick "$svc_tmp/dufs.tgz" dufs
  sudo install -m 755 "$P" "$OUT/opt/dufs/dufs"
  chk_arch "$OUT/opt/dufs/dufs"; echo "  ✓ dufs"
fi

if want cloudflared; then
  fetch "$GB/cloudflare/cloudflared/releases/download/2026.12.0/cloudflared-linux-arm64" "$svc_tmp/cloudflared"
  sudo mkdir -p "$OUT/opt/cloudflared"
  sudo install -m 755 "$svc_tmp/cloudflared" "$OUT/opt/cloudflared/cloudflared"
  chk_arch "$OUT/opt/cloudflared/cloudflared"; echo "  ✓ cloudflared"
fi

if want frpc; then
  fetch "$GB/fatedier/frp/releases/download/v0.72.0/frp_0.72.0_linux_arm64.tar.gz" "$svc_tmp/frp.tgz"
  sudo mkdir -p "$OUT/opt/frp"
  untar_pick "$svc_tmp/frp.tgz" frpc
  sudo install -m 755 "$P" "$OUT/opt/frp/frpc"
  chk_arch "$OUT/opt/frp/frpc"
  untar_pick "$svc_tmp/frp.tgz" frps
  sudo install -m 755 "$P" "$OUT/opt/frp/frps"
  chk_arch "$OUT/opt/frp/frps"; echo "  ✓ frpc / frps"
fi

if want mihomo; then
  fetch "$GB/MetaCubeX/mihomo/releases/download/v1.19.34/mihomo-linux-arm64-v1.19.34.gz" "$svc_tmp/mihomo.gz"
  sudo mkdir -p "$OUT/opt/mihomo"
  gunzip -f "$svc_tmp/mihomo.gz"
  sudo install -m 755 "$svc_tmp/mihomo" "$OUT/opt/mihomo/mihomo"
  chk_arch "$OUT/opt/mihomo/mihomo"
  fetch "$GB/Zephyruso/zashboard/releases/download/v3.30.0/dist-no-fonts.zip" "$svc_tmp/zashboard.zip"
  sudo rm -rf "$OUT/etc/mihomo/ui"
  sudo mkdir -p "$OUT/etc/mihomo/ui"
  mkdir -p "$svc_tmp/zashboard"
  unzip -q -o "$svc_tmp/zashboard.zip" -d "$svc_tmp/zashboard"
  if [ -d "$svc_tmp/zashboard/dist" ]; then
    sudo cp -a "$svc_tmp/zashboard/dist/." "$OUT/etc/mihomo/ui/"
  else
    sudo cp -a "$svc_tmp/zashboard/." "$OUT/etc/mihomo/ui/"
  fi
  [ -f "$OUT/etc/mihomo/ui/index.html" ] || { echo "::error::Zashboard 缺 index.html"; exit 1; }
  echo "  ✓ mihomo + Zashboard"
fi

if want filebrowser; then
  fetch "$GB/gtsteffaniak/filebrowser/releases/download/v2.1.0-stable/linux-arm64-filebrowser" "$svc_tmp/filebrowser"
  sudo mkdir -p "$OUT/opt/filebrowser"
  sudo install -m 755 "$svc_tmp/filebrowser" "$OUT/opt/filebrowser/filebrowser"
  chk_arch "$OUT/opt/filebrowser/filebrowser"; echo "  ✓ FileBrowser"
fi

if want aria2; then
  fetch "$GB/mayswind/AriaNg/releases/download/1.3.15/AriaNg-1.3.15.zip" "$svc_tmp/ariang.zip"
  sudo mkdir -p "$OUT/opt/ariang"
  unzip -q -o "$svc_tmp/ariang.zip" -d "$svc_tmp/ariang"
  if [ -f "$svc_tmp/ariang/index.html" ]; then
    aria_src="$svc_tmp/ariang"
  else
    aria_src=$(dirname "$(find "$svc_tmp/ariang" -maxdepth 2 -name index.html | head -1)")
  fi
  sudo cp -a "$aria_src/." "$OUT/opt/ariang/"
  sudo python3 - "$OUT/opt/ariang/index.html" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
if "ariaNgAutoRpc" not in s:
    js = ('<script id="ariaNgAutoRpc">(function(){try{var h=location.hash||"";'
          'if(!h||h==="#"||h==="#!"){var sec=btoa(atob("MTIzNDU2Nzg="));'
          'var proto=location.protocol==="https:"?"https":"http";'
          'location.replace(location.pathname+"#!/settings/rpc/set/"+proto+"/"'
          '+location.hostname+"/6800/jsonrpc/"+encodeURIComponent(sec));}}catch(e){}})();</script>')
    i = s.find("</head>")
    assert i >= 0, "no </head>"
    open(p, "w", encoding="utf-8").write(s[:i] + js + "\n" + s[i:])
    print("AriaNg: 已注入自动 RPC 配置")
PY
  [ -f "$OUT/opt/ariang/index.html" ] || { echo "::error::AriaNg 缺 index.html"; exit 1; }
  echo "  ✓ AriaNg"
fi

if want typecho; then
  fetch "$GB/typecho/typecho/releases/download/v1.3.0/typecho.zip" "$svc_tmp/typecho.zip"
  sudo mkdir -p "$OUT/srv/typecho"
  mkdir -p "$svc_tmp/typecho"
  unzip -q -o "$svc_tmp/typecho.zip" -d "$svc_tmp/typecho"
  if [ -f "$svc_tmp/typecho/index.php" ]; then
    tc_src="$svc_tmp/typecho"
  else
    tc_src=$(dirname "$(find "$svc_tmp/typecho" -maxdepth 2 -name index.php | head -1)")
  fi
  sudo cp -a "$tc_src/." "$OUT/srv/typecho/"
  [ -f "$OUT/srv/typecho/index.php" ] || { echo "::error::Typecho 缺 index.php"; exit 1; }
  echo "  ✓ Typecho"
fi

if want simadmin; then
  log "安装 SimAdmin"
  fetch "$GB/3899/SimAdmin/releases/download/v1.2.5/simadmin-aarch64-v1.2.5.tar.gz" "$svc_tmp/simadmin.tgz"
  rm -rf "$svc_tmp/simadmin"; mkdir -p "$svc_tmp/simadmin"
  tar xzf "$svc_tmp/simadmin.tgz" -C "$svc_tmp/simadmin"
  sa_bin=$(find "$svc_tmp/simadmin" -maxdepth 3 -type f -name simadmin | head -1)
  [ -n "$sa_bin" ] || { echo "::error::SimAdmin 里找不到主程序"; exit 1; }
  sa_dir=$(dirname "$sa_bin")
  [ -d "$sa_dir/www" ] || { echo "::error::SimAdmin 里缺 www/"; exit 1; }
  sudo mkdir -p "$OUT/opt/simadmin"
  sudo install -m 755 "$sa_bin" "$OUT/opt/simadmin/simadmin"
  sudo cp -a "$sa_dir/www" "$OUT/opt/simadmin/www"
  [ -f "$sa_dir/meta.json" ] && sudo install -m 644 "$sa_dir/meta.json" "$OUT/opt/simadmin/meta.json" || true
  chk_arch "$OUT/opt/simadmin/simadmin"
  echo "  ✓ SimAdmin"
fi

# Glances（Arch 包自带 Web UI 与 glances.service，ip 插件 4.5.9 起不再需要 netifaces2）
if want glances; then
  log "检查 Glances 包布局"
  GL_STATIC=$(sudo find "$OUT/usr/lib" -type d -path "*/glances/outputs/static/public" 2>/dev/null | head -1)
  [ -n "$GL_STATIC" ] && [ -f "$GL_STATIC/glances.js" ] || {
    echo "::error::Arch glances 包里没有 outputs/static/public/glances.js"; exit 1; }
  sudo test -f "$OUT/etc/glances/glances.conf" || { echo "::error::缺少 /etc/glances/glances.conf"; exit 1; }
  echo "  ✓ Glances Web UI 静态文件由包自带"
fi

# ---- 8. overlay ----
log "铺 overlay：common → distro/arch → device"
for d in "$REPO/scripts/overlay/common" "$REPO/scripts/overlay/distro/arch" "$REPO/scripts/overlay/device/$BOARD"; do
  if [ -d "$d" ]; then
    echo "  $(basename "$(dirname "$d")")/$(basename "$d")"
    sudo cp -a "$d/." "$OUT/"
  fi
done

# 未选中的可选软件：清掉只属于它的辅助命令 / 自写页面
if ! want cloudflared; then
  sudo rm -f "$OUT/usr/local/bin/cf-tunnel"
  sudo rm -rf "$OUT/etc/cloudflared"
fi
if ! want cockpit; then
  sudo rm -rf "$OUT/usr/share/cockpit" "$OUT/etc/systemd/system/cockpit.socket.d"
fi
# bluez 的 ConfigurationDirectoryMode=555；overlay 拷出来默认 755，启动会报权限不匹配告警
if [ -d "$OUT/etc/bluetooth" ]; then
  sudo chmod 555 "$OUT/etc/bluetooth"
fi

# ---- 8.2 可执行位 / 基础断言 ----
sudo chmod 755 "$OUT"/usr/local/bin/* "$OUT"/usr/local/sbin/* 2>/dev/null || true
exec_bad=0
for f in $(find "$OUT/usr/local/bin" "$OUT/usr/local/sbin" -type f 2>/dev/null); do
  head -1 "$f" 2>/dev/null | grep -q '^#!' || continue
  [ -x "$f" ] || { echo "::error::$f 没有可执行位"; exec_bad=$((exec_bad+1)); }
done
[ "$exec_bad" -eq 0 ] || exit 1
echo "  ✓ /usr/local/{bin,sbin} 脚本均可执行"

if want cockpit; then
  for p in ports docker temp wol apps search; do
    for f in manifest.json index.html app.js style.css; do
      [ -f "$OUT/usr/share/cockpit/$p/$f" ] || { echo "::error::缺少 $p 插件文件 $f"; exit 1; }
    done
  done
  echo "  ✓ 六个自写 Cockpit 页就位"
fi

[ -f "$OUT/etc/udev/rules.d/61-automount.rules" ] || { echo "::error::缺少 automount udev 规则"; exit 1; }
[ -f "$OUT/etc/systemd/system/automount@.service" ] || { echo "::error::缺少 automount@.service"; exit 1; }
[ -x "$OUT/usr/local/sbin/automount" ] || { echo "::error::automount 缺失"; exit 1; }
[ -f "$OUT/usr/share/doc/msm8916/使用说明.md" ] || { echo "::error::缺少使用说明"; exit 1; }
[ -x "$OUT/usr/local/bin/msm8916-help" ] || { echo "::error::msm8916-help 缺失"; exit 1; }

if want gpu; then
  [ -f "$OUT/etc/modprobe.d/msm-gpu-render-only.conf" ] || { echo "::error::overlay 缺 msm-gpu-render-only.conf"; exit 1; }
  grep -q 'separate_gpu_kms=1' "$OUT/etc/modprobe.d/msm-gpu-render-only.conf" || { echo "::error::msm-gpu-render-only.conf 没写 separate_gpu_kms=1"; exit 1; }
  grep -qx 'msm' "$OUT/etc/modules-load.d/msm-gpu.conf" || { echo "::error::modules-load.d/msm-gpu.conf 没写 msm"; exit 1; }
  echo "  ✓ GPU 模块参数与开机加载配置就位"
fi
if want cli; then
  [ -x "$OUT/usr/local/bin/yazi" ] && [ -x "$OUT/usr/local/bin/ya" ] && [ -x "$OUT/usr/local/bin/ouch" ] || {
    echo "::error::yazi/ouch 没装到 /usr/local/bin"; exit 1; }
fi

# 蓝牙用户态 + 默认配置（bluetooth.service 在 chroot 里 disable）
[ -x "$OUT/usr/bin/bluetoothctl" ] || { echo "::error::缺少 bluez（/usr/bin/bluetoothctl）"; exit 1; }
[ -x "$OUT/usr/local/bin/bluetooth-mode" ] || { echo "::error::缺少 bluetooth-mode"; exit 1; }
[ -f "$OUT/etc/bluetooth/main.conf" ] || { echo "::error::缺少 /etc/bluetooth/main.conf"; exit 1; }
grep -q '^SecureConnections = off' "$OUT/etc/bluetooth/main.conf" || { echo "::error::main.conf 未设 SecureConnections = off"; exit 1; }
echo "  ✓ 蓝牙用户态（bluez / bluetooth-mode）与配置就位"

# Arch 专属 nginx 配置断言
grep -q '^user http;' "$OUT/etc/nginx/nginx.conf" || { echo "::error::Arch nginx.conf 未设 user http"; exit 1; }
[ -f "$OUT/etc/nginx/sites-available/typecho.conf" ] || { echo "::error::缺少 arch typecho.conf"; exit 1; }
grep -q '/run/php-fpm/php-fpm.sock' "$OUT/etc/nginx/sites-available/typecho.conf" || {
  echo "::error::typecho.conf 的 php-fpm socket 不是 /run/php-fpm/php-fpm.sock"; exit 1; }
echo "  ✓ Arch nginx / php-fpm 配置就位"

[ -x "$OUT/usr/bin/vim" ] || { echo "::error::rootfs 里没有 vim"; exit 1; }
echo "  ✓ 编辑器：vim"

# ---- 8.3 overlay 完整性与格式自检（与主线同一套规则）----
log "校验 overlay 文件"
cr_bad=0
for f in $(find "$OUT/usr/local" "$OUT/etc/systemd" -type f 2>/dev/null); do
  if grep -qI $'\r' "$f" 2>/dev/null; then
    echo "::error::$f 含 CR（行尾必须是 LF）"; cr_bad=$((cr_bad+1))
  fi
done
[ "$cr_bad" -eq 0 ] || exit 1

sh_bad=0
for f in $(find "$OUT/usr/local/bin" "$OUT/usr/local/sbin" -type f 2>/dev/null); do
  head -1 "$f" 2>/dev/null | grep -q '^#!.*sh' || continue
  if head -1 "$f" | grep -q 'bash'; then
    bash -n "$f" 2>/tmp/shn.err || { echo "::error::$f 语法错误（bash）：$(head -2 /tmp/shn.err | tr '\n' ' ')"; sh_bad=$((sh_bad+1)); }
  else
    sh -n "$f" 2>/tmp/shn.err || { echo "::error::$f 语法错误（sh）：$(head -2 /tmp/shn.err | tr '\n' ' ')"; sh_bad=$((sh_bad+1)); }
  fi
done
[ "$sh_bad" -eq 0 ] || exit 1
[ -x "$OUT/bin/bash" ] || { echo "::error::rootfs 没有 /bin/bash"; exit 1; }

fn_bad=0
for f in $(find "$OUT/usr/local/bin" "$OUT/usr/local/sbin" -type f 2>/dev/null); do
  head -1 "$f" 2>/dev/null | grep -q '^#!.*sh' || continue
  for fn in $(grep -oE '^[A-Za-z_][A-Za-z0-9_]*\(\)' "$f" 2>/dev/null | tr -d '()' | sort -u); do
    if command -v "$fn" >/dev/null 2>&1; then
      echo "::error::$(basename "$f") 里的函数 $fn() 与系统命令同名"; fn_bad=$((fn_bad+1))
    fi
  done
done
[ "$fn_bad" -eq 0 ] || exit 1

bad=0
for f in $(find "$OUT/etc/systemd/system" -type f \( -name '*.service' -o -name '*.conf' \) 2>/dev/null); do
  first=$(grep -m1 -vE '^\s*(#|$)' "$f" 2>/dev/null || true)
  case "$first" in
    \[*) ;;
    *) echo "::error::$f 第一个有效行不是 [Section]：$first"; bad=$((bad+1)) ;;
  esac
done
[ "$bad" -eq 0 ] || exit 1
echo "  ✓ 无 CR，脚本语法/函数名/systemd 单元格式正常"

sudo chown -R root:root "$OUT/etc" "$OUT/usr/local" "$OUT/opt" 2>/dev/null || true
sudo chmod 600 "$OUT"/etc/NetworkManager/system-connections/*.nmconnection 2>/dev/null || true

# ---- 9. chroot 配置 ----
log "chroot 内配置（Arch）"
cat > /tmp/setup-chroot-arch.sh <<'CHROOT'
set -e
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
want() { case " $SOFTWARE_IDS " in *" $1 "*) return 0;; esac; return 1; }

# chroot 里 systemctl enable 可能被 systemd 拒绝，原来的 `|| true` 会把错误吞掉。
# 这里失败时把真实错误打出来，并按单元 [Install] 的 WantedBy/RequiredBy 手工建软链兜底。
enable_unit() {
  local u="$1" f="" t targets ok=0 err=""
  if systemctl enable "$u" >/dev/null 2>&1; then return 0; fi
  err=$(systemctl enable "$u" 2>&1 | tr '\n' ' ' | cut -c1-200)
  for p in "/etc/systemd/system/$u" "/usr/lib/systemd/system/$u" "/lib/systemd/system/$u"; do
    [ -f "$p" ] && { f="$p"; break; }
  done
  if [ -z "$f" ] && [ "${u#*@}" != "$u" ]; then
    tpl="${u%%@*}@.service"
    for p in "/etc/systemd/system/$tpl" "/usr/lib/systemd/system/$tpl" "/lib/systemd/system/$tpl"; do
      [ -f "$p" ] && { f="$p"; break; }
    done
  fi
  if [ -n "$f" ]; then
    targets=$(awk '/^\[/{sec=$0;next} sec=="[Install]" && /^(WantedBy|RequiredBy)=/{sub(/^[^=]*=/,"");print}' "$f")
    for t in $targets; do
      mkdir -p "/etc/systemd/system/$t.wants"
      ln -sfn "$f" "/etc/systemd/system/$t.wants/$u"
      ok=1
    done
  fi
  if [ "$ok" = 1 ]; then
    echo "  ::warning::systemctl enable $u 失败（$err）→ 已按 [Install] 手工建软链"
    return 0
  fi
  echo "  ::warning::systemctl enable $u 失败（$err）"
  return 1
}
disable_unit() {
  local u
  for u in "$@"; do
    if ! systemctl disable "$u" >/dev/null 2>&1; then
      find /etc/systemd/system -type l -name "$u" -delete 2>/dev/null || true
    fi
  done
  return 0
}
mask_unit() {
  systemctl mask "$1" >/dev/null 2>&1 && return 0
  ln -sfn /dev/null "/etc/systemd/system/$1"
  return 0
}

echo "$BOARD" > /etc/hostname
printf '127.0.0.1\tlocalhost\n127.0.1.1\t%s\n' "$BOARD" > /etc/hosts

# 默认的 alarm 用户带着公开默认密码，删掉
id alarm >/dev/null 2>&1 && userdel -r alarm >/dev/null 2>&1 || true

# 账号：root / 12345678，user / 12345678（带 sudo）。Arch 的 sudo 组是 wheel
echo 'root:12345678' | chpasswd
id user >/dev/null 2>&1 || useradd -m -s /bin/bash -G wheel user
echo 'user:12345678' | chpasswd
echo 'user ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/user
chmod 440 /etc/sudoers.d/user
getent group docker >/dev/null || groupadd -r docker

# SSH（Arch 单元名是 sshd.service）
mkdir -p /etc/ssh/sshd_config.d
printf 'PasswordAuthentication yes\nPermitRootLogin yes\n' > /etc/ssh/sshd_config.d/10-defaults.conf
enable_unit sshd.service || true

disable_unit NetworkManager-wait-online.service

# 基础服务（与主线一致；个别单元在 Arch 上不存在时容错）
enable_unit usb-mode.service || true
enable_unit wifi-ap.service || true
enable_unit led-wlan.service || true
chmod 600 /etc/wifi-relay.conf >/dev/null 2>&1 || true
disable_unit hostapd.service
enable_unit hotspot-nat.service || true
disable_unit fn-knock.service
disable_unit docker.service docker.socket containerd.service
# 蓝牙默认不开启：bluez 装好、硬件就绪；需要时 bluetooth-mode on
disable_unit bluetooth.service
if systemctl is-enabled bluetooth.service >/dev/null 2>&1; then
  echo "::error::bluetooth.service 仍然开机自启"; exit 1
fi
if want cockpit; then enable_unit cockpit.socket || true; fi
enable_unit ModemManager.service || true
enable_unit rmtfs.service || true
enable_unit resize-rootfs.service || true
enable_unit systemd-timesyncd.service || true
enable_unit usb-gadget.service || true
enable_unit NetworkManager.service || true
disable_unit systemd-networkd.service
enable_unit getty@ttyMSM0.service || true
enable_unit getty@ttyGS0.service || true
mask_unit serial-getty@ttyMSM0.service

# 一体化服务账号与目录
NOLOGIN=/usr/bin/nologin
getent group qbt >/dev/null || groupadd -r qbt
getent passwd qbt >/dev/null || useradd -r -g qbt -d /var/lib/qbittorrent -s "$NOLOGIN" qbt
getent group fb >/dev/null || groupadd -r fb
getent passwd fb >/dev/null || useradd -r -g fb -d /var/lib/filebrowser -s "$NOLOGIN" fb
getent group srv >/dev/null || groupadd -r srv
getent passwd srv >/dev/null || useradd -r -g srv -m -d /var/lib/syncthing -s "$NOLOGIN" srv

mkdir -p /srv/files /srv/downloads /srv/typecho
mkdir -p /var/lib/qbittorrent /var/lib/filebrowser /var/lib/aria2 /var/lib/syncthing
touch /var/lib/aria2/session
chmod 644 /var/lib/aria2/session
mkdir -p /var/lib/filebrowser/.cache
chown -R qbt:qbt /var/lib/qbittorrent
chown -R fb:fb /var/lib/filebrowser
chown -R srv:srv /var/lib/syncthing
chown -R http:http /srv/typecho
chown -R fb:fb /srv/files
chmod 775 /srv/files
usermod -aG fb root 2>/dev/null || true

# nginx：Arch 包没有 sites-enabled，由 arch overlay 的 nginx.conf include
if want aria2 || want typecho; then
  mkdir -p /etc/nginx/sites-enabled /var/log/nginx
  rm -f /etc/nginx/sites-enabled/*
  for s in typecho ariang; do
    case "$s" in
      typecho) want typecho || continue ;;
      ariang)  want aria2  || continue ;;
    esac
    ln -sf "/etc/nginx/sites-available/$s.conf" "/etc/nginx/sites-enabled/$s.conf"
  done
  nginx -t >/tmp/nginx-t.log 2>&1 || { echo "::error::nginx 配置有误"; cat /tmp/nginx-t.log; exit 1; }
  enable_unit nginx.service || true
fi

enable_unit plocate-updatedb.timer || true
disable_unit php-fpm.service
disable_unit smb.service nmb.service samba-bgqd.service
disable_unit glances.service
# 4.5.9 默认已经是公网查询开启；这里保留 sed 兼容旧配置
sed -i '/^\[ip\]/,/^\[/{s/^public_disabled=True/public_disabled=False/}' /etc/glances/glances.conf 2>/dev/null || true

if command -v smbpasswd >/dev/null 2>&1; then
  printf '12345678\n12345678\n' | smbpasswd -s -a user >/dev/null 2>&1 || \
    echo "  注意：smbpasswd 初始化失败，首次共享时手工执行 sudo smbpasswd -a user"
  testparm -s >/dev/null 2>&1 || echo "  ::warning::smb.conf 有语法问题"
fi

if want docker; then
  mkdir -p /etc/docker /var/lib/docker
  cat > /etc/docker/daemon.json <<'DOCKERD'
{
  "log-driver": "json-file",
  "log-opts": { "max-size": "10m", "max-file": "2" },
  "data-root": "/var/lib/docker",
  "registry-mirrors": [
    "https://docker.m.daocloud.io",
    "https://docker.1ms.run",
    "https://docker.1panel.live"
  ]
}
DOCKERD
fi

mkdir -p /etc/systemd
cat > /etc/systemd/zram-generator.conf <<'ZRAM'
[zram0]
zram-size = min(ram / 2, 1024)
compression-algorithm = lzo-rle
ZRAM
mkdir -p /etc/sysctl.d
printf 'vm.swappiness=100\n' > /etc/sysctl.d/99-zram.conf

# 语言与时区（Arch 用 /etc/locale.conf）
# 新版 Arch glibc 已移除 locale-gen / /etc/locale.gen（或改为可选）；有就调，没有就直接 localedef
if [ -f /etc/locale.gen ]; then
  sed -i 's/^# *zh_CN.UTF-8 UTF-8/zh_CN.UTF-8 UTF-8/' /etc/locale.gen 2>/dev/null || true
  sed -i 's/^# *en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' /etc/locale.gen 2>/dev/null || true
  command -v locale-gen >/dev/null 2>&1 && locale-gen >/dev/null 2>&1 || true
fi
[ -d /usr/lib/locale/zh_CN.utf8 ] || \
  localedef -i zh_CN -f UTF-8 /usr/lib/locale/zh_CN.utf8 >/dev/null 2>&1 || true
[ -d /usr/lib/locale/zh_CN.utf8 ] || echo "  ::warning::zh_CN.UTF-8 locale 未生成"
printf 'LANG=zh_CN.UTF-8\n' > /etc/locale.conf
if [ -e /usr/share/zoneinfo/Asia/Shanghai ]; then
  ln -sf /usr/share/zoneinfo/Asia/Shanghai /etc/localtime
fi

printf '%s\n' 'if [ -n "$PS1" ] && [ "${SHLVL:-1}" = "1" ] && command -v fastfetch >/dev/null 2>&1; then' \
              '    fastfetch 2>/dev/null || true' \
              'fi' > /etc/profile.d/90-fastfetch.sh
chmod 644 /etc/profile.d/90-fastfetch.sh

# 构建标识
OSNAME="Arch Linux ARM"
cat > /etc/issue <<ISSUE
MSM8916 $OSNAME (Ninethree) \\n \\l
ISSUE
: > /etc/motd

rm -f /etc/issue.d/cockpit.issue
if want cockpit; then mask_unit cockpit-issue.service; fi

# /etc/os-release 在 Arch 是指向 ../usr/lib/os-release 的软链，追加会穿透过去
grep -q '^BUILD_BY=' /etc/os-release 2>/dev/null || echo 'BUILD_BY="Ninethree"' >> /etc/os-release
printf 'IMAGE_ID="msm8916-%s"\nIMAGE_VERSION="%s"\n' "$DISTRO" "$KREL" >> /etc/os-release

printf '# <file system>  <mount point>  <type>  <options>  <dump>  <pass>\n' > /etc/fstab

# ---- initramfs（mkinitcpio，不走 autodetect，避免探测到构建机而非目标机）----
if [ "$WITH_INITRAMFS" = "true" ]; then
  cat > /etc/mkinitcpio.conf <<'MK'
MODULES=()
BINARIES=()
FILES=()
HOOKS=(base udev modconf block filesystems fsck)
COMPRESSION="gzip"
MK
  # mkinitcpio.conf.d/ 的 drop-in 优先级高于主配置，里面若设了 COMPRESSION 会把 gzip 覆盖掉
  # （上轮 initrd 头字节不是 1f8b 就是这个原因）。只注释 drop-in 里的 COMPRESSION，其他保留。
  if [ -d /etc/mkinitcpio.conf.d ]; then
    for f in /etc/mkinitcpio.conf.d/*.conf; do
      [ -f "$f" ] || continue
      if grep -qE '^[[:space:]]*COMPRESSION=' "$f"; then
        sed -i -E 's/^([[:space:]]*)(COMPRESSION=)/\1#\2/' "$f"
        echo "  已注释 $f 的 COMPRESSION（统一用主配置的 gzip）"
      fi
    done
  fi
  depmod -a "$KREL"
  # 上一轮踩到：COMPRESSION="gzip" 写在主配置里没生效，mkinitcpio 42 生成了未压缩 cpio
  # （头 070701，13.9MB）。用 -z 显式覆盖压缩器，别依赖配置变量。
  mkinitcpio -k "$KREL" -z gzip -g "/boot/initrd.img-$KREL" >/tmp/mkinitcpio.log 2>&1 || {
    echo "::error::mkinitcpio 失败"; tail -30 /tmp/mkinitcpio.log; exit 1; }
  test -f "/boot/initrd.img-$KREL" || { echo "::error::mkinitcpio 没产出 initrd"; exit 1; }
  # mkinitcpio 生成的 initrd 是 root 0600，assemble-image.sh 用普通用户 mkbootimg 读会 Permission denied
  chmod 644 "/boot/initrd.img-$KREL"
  echo "  ✓ initrd.img-$KREL  $(stat -c %s "/boot/initrd.img-$KREL") 字节  头=$(head -c 4 "/boot/initrd.img-$KREL" | od -An -tx1 | tr -d ' \n')"
  # mkinitcpio 42 的输出 = 未压缩 early CPIO（microcode/ACPI override，即使没有也是空段，头 070701）
  # + 压缩主体（gzip）。所以文件头不是 1f8b 不代表没压缩，以 mkinitcpio 日志为准。
  grep -q 'gzip-compressed initcpio image' /tmp/mkinitcpio.log && \
    echo "  ✓ mkinitcpio 报告 gzip 压缩主体" || \
    echo "  ::warning::mkinitcpio 日志未出现 gzip-compressed 字样，检查 /tmp/mkinitcpio.log"
  grep -iE 'compress|gzip|zstd' /tmp/mkinitcpio.log | tail -2 | sed 's/^/    /' || true
else
  echo "  ::warning::按参数跳过 initramfs —— 此时 cmdline 不能用 root=UUID="
fi
CHROOT

sudo cp /tmp/setup-chroot-arch.sh "$OUT/tmp/setup-chroot-arch.sh"
sudo chroot "$OUT" /bin/bash -c \
  "BOARD='$BOARD' KREL='$KREL' DISTRO='$DISTRO' WITH_INITRAMFS='$WITH_INITRAMFS' SOFTWARE_IDS='$SOFTWARE_IDS' bash /tmp/setup-chroot-arch.sh"
sudo rm -f "$OUT/tmp/setup-chroot-arch.sh"

# 环境完整性：pacman 本地数据库依赖自洽（核心 + 本次所选软件）
sudo chroot "$OUT" pacman -Dk >/tmp/pacman-dk.log 2>&1 || {
  echo "::error::pacman -Dk 失败：rootfs 里依赖数据库不一致"; cat /tmp/pacman-dk.log; exit 1; }
echo "  ✓ pacman -Dk 通过（依赖完整）"

if sudo test -s "$OUT/etc/motd"; then
  echo "::error::/etc/motd 不是空的"; exit 1
fi
echo "  ✓ MOTD 已清空"

# chroot 里 systemctl enable 如果被 systemd 拒绝，上面那些 || true 会把它吞掉。
# 这里用落盘的 wants 符号链接反查，确保关键单元真的设成了开机自启。
# 注意：chroot 里 enable 建的软链指向绝对路径（/usr/lib/systemd/system/xxx.service），
# 在宿主机上 test -e 会跟随软链去看宿主机路径——Arch 单元在 Ubuntu runner 上不存在 → 误判悬空。
# 所以必须 test -L 只认链接本身（或宿主上确实存在的 -e 兼容普通文件）。
has_link() { sudo test -L "$1" || sudo test -e "$1"; }
for u in NetworkManager.service sshd.service usb-mode.service wifi-ap.service \
         usb-gadget.service resize-rootfs.service; do
  has_link "$OUT/etc/systemd/system/multi-user.target.wants/$u" || {
    echo "::error::$u 没有设成开机自启（chroot 里 systemctl enable 失败？）"; exit 1; }
done
if want aria2 || want typecho; then
  has_link "$OUT/etc/systemd/system/multi-user.target.wants/nginx.service" || {
    echo "::error::nginx.service 没有设成开机自启"; exit 1; }
fi
has_link "$OUT/etc/systemd/system/sysinit.target.wants/systemd-timesyncd.service" || {
  echo "::error::systemd-timesyncd.service 没有设成开机自启"; exit 1; }
if want cockpit; then
  if ! has_link "$OUT/etc/systemd/system/sockets.target.wants/cockpit.socket" \
     && ! has_link "$OUT/etc/systemd/system/multi-user.target.wants/cockpit.socket"; then
    echo "::error::cockpit.socket 没有设成开机自启"; exit 1
  fi
fi
echo "  ✓ 关键单元开机自启已落盘"

if [ "$WITH_INITRAMFS" = "true" ]; then
  INITRD="$OUT/boot/initrd.img-$KREL"
  sudo test -f "$INITRD" || { echo "::error::缺少 $INITRD"; exit 1; }
  sig=$(sudo head -c 4 "$INITRD" | od -An -tx1 | tr -d ' \n')
  case "$sig" in
    1f8b*)          echo "  ✓ initrd 格式：gzip" ;;
    28b52ffd*)      echo "  ✓ initrd 格式：zstd" ;;
    04224d18*)      echo "  ✓ initrd 格式：lz4" ;;
    30373037*|c771*) echo "  ✓ initrd 头是 early CPIO（未压缩早段），压缩主体见 mkinitcpio 日志（gzip）" ;;
    *)              echo "::warning::initrd 头字节未知：$sig" ;;
  esac
fi

# ---- 10. 清理 ----
log "清理"
sudo rm -rf "$OUT/var/cache/pacman/pkg/"* "$OUT/tmp/"* "$OUT/var/lib/pacman/sync/"* 2>/dev/null || true
sudo truncate -s 0 "$OUT/etc/machine-id"
# 用说明：Arch 首次装包需先 pacman -Sy（镜像里已清 sync 索引，省 ~10MB）
echo "  （pacman 缓存与 sync 索引已清，设备上装包前先 pacman -Sy）"

log "rootfs 就绪"
sudo du -sh "$OUT" 2>/dev/null || true
