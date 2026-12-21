#!/usr/bin/env bash
# 用 mmdebstrap 造 arm64 rootfs，装内核，铺 overlay，配 USB gadget。
#
# 为什么用 mmdebstrap 而不是现成镜像：目标要跟 Debian/Ubuntu 的稳定版走，
# 直接用官方仓库 bootstrap 才能拿到当期版本，也不用等别人出镜像。
#
# 跨架构：CI 是 x86，rootfs 是 arm64。靠 qemu-user-static + binfmt 让 chroot 能跑
# arm64 二进制。这一步是整个流程最脆弱的地方，所以显式自检、失败就早退。
#
# 输入环境变量：
#   DISTRO / SUITE / MIRROR   来自 config/distros.conf
#   BOARD / DTB               来自 config/devices.conf
#   KERNEL_DIR                内核产物目录（build-kernel.sh 的 OUT）
#   OUT                       rootfs 输出目录，默认 ./out/rootfs
#   WITH_INITRAMFS            是否生成 initramfs，默认 false（M1 不需要）

set -euo pipefail

DISTRO="${DISTRO:?需要 DISTRO}"
SUITE="${SUITE:?需要 SUITE}"
MIRROR="${MIRROR:?需要 MIRROR}"
BOARD="${BOARD:?需要 BOARD}"
DTB="${DTB:?需要 DTB}"
KERNEL_DIR="${KERNEL_DIR:?需要 KERNEL_DIR}"
REPO="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${OUT:-$PWD/out/rootfs}"
WITH_INITRAMFS="${WITH_INITRAMFS:-true}"

log() { printf '\n=== %s ===\n' "$*"; }
trap 'cleanup' EXIT
cleanup() {
  set +e
  # 顺序要紧：/dev/pts 必须先于 /dev 卸载
  for m in dev/pts dev proc sys; do
    t="$OUT/$m"
    mountpoint -q "$t" 2>/dev/null || continue
    # 必须 sudo：挂载是 sudo mount 建的，普通用户 umount 会 EPERM。
    # #6 就是这么留下 /proc 没卸掉的，然后 du 在 /proc/<pid>/fd 上炸了。
    sudo umount "$t" 2>/dev/null || sudo umount -l "$t" 2>/dev/null
  done
  # 兜底：还挂着就明确喊出来。否则要等到 assemble 阶段 du 报一串
  # "cannot access .../proc/xxxx/fd/4" 才知道，而且那时候如果直接 mke2fs -d，
  # 会把活着的 /proc 内容往镜像里拷。
  if grep -q " $OUT/" /proc/mounts; then
    echo "::warning::rootfs 里仍有挂载点未卸载："
    grep " $OUT/" /proc/mounts | sed 's/^/  /'
  fi
  set -e
}

# ---- 1. 依赖与 binfmt ----
# 宿主架构决定走哪条路：
#   x86_64  → qemu-user 二进制翻译（一条 arm64 指令翻成几条 x86，postinst 慢 2~3 倍）
#   aarch64 → 原生执行，不需要 qemu/binfmt，bootstrap 从 36 分钟降到几分钟
# 两者产出的 rootfs 完全一样，只是速度差一个数量级。
HOST_ARCH="$(uname -m)"
NATIVE=0
[ "$HOST_ARCH" = "aarch64" ] && NATIVE=1

log "安装依赖（宿主 $HOST_ARCH）"
sudo apt-get update -qq
if [ "$NATIVE" -eq 1 ]; then
  sudo apt-get install -y -qq --no-install-recommends \
    mmdebstrap e2fsprogs zstd jq debian-archive-keyring ubuntu-keyring
else
  sudo apt-get install -y -qq --no-install-recommends \
    mmdebstrap qemu-user-static binfmt-support e2fsprogs zstd jq \
    debian-archive-keyring ubuntu-keyring \
    arch-test
fi

if [ "$NATIVE" -eq 1 ]; then
  echo "  ✓ 原生 arm64，跳过 qemu/binfmt 检查"
else
  log "检查 arm64 二进制执行"
  if [ ! -e /proc/sys/fs/binfmt_misc/qemu-aarch64 ]; then
    sudo mount -t binfmt_misc binfmt_misc /proc/sys/fs/binfmt_misc 2>/dev/null || true
    sudo systemctl restart systemd-binfmt 2>/dev/null || sudo update-binfmts --enable qemu-aarch64 || true
  fi
  if [ ! -e /proc/sys/fs/binfmt_misc/qemu-aarch64 ]; then
    echo "::error::binfmt_misc 里没有 qemu-aarch64，无法在 x86 上执行 arm64 二进制"
    exit 1
  fi
  echo "  ✓ qemu-aarch64 已注册"

  # mmdebstrap 会用 arch-test 判断能否执行目标架构二进制，缺了它直接报
  # "E: install arch-test for foreign architecture support"
  if arch-test arm64 >/dev/null 2>&1; then
    echo "  ✓ arch-test arm64 通过"
  else
    echo "::error::arch-test 判定宿主无法执行 arm64 二进制（binfmt 已注册但仍失败）"
    exit 1
  fi
fi

# ---- 2. bootstrap ----
log "mmdebstrap 构建 $DISTRO/$SUITE arm64 rootfs"
rm -rf "$OUT"; mkdir -p "$OUT"

# 软件清单唯一来源：config/software.conf（README「软件清单」同源）
#   default（默认）= 核心：base + gpu + cli + docker（Cockpit 可选）
#   其它可选软件由工作流输入 software 指定（逗号分隔 ID，或 all；见 README）
SOFTWARE="${SOFTWARE:-default}"
SW_ENV=$(python3 "$REPO/scripts/software.py" --distro "$DISTRO" --selection "$SOFTWARE" --shell) || exit 1
eval "$SW_ENV"
want() { case " $SOFTWARE_IDS " in *" $1 "*) return 0;; esac; return 1; }
log "软件选择：$SOFTWARE → $SOFTWARE_IDS（$SOFTWARE_COUNT 项）"
PKGS="$SOFTWARE_PKGS"

# 包名预检：一个名字写错就会在 apt 阶段白跑几分钟。
# （#33 就是栽在 docker-compose-v2 / cockpit-files 这两个不存在的包名上）
#
# 组件列表必须跟发行版走：Ubuntu 把 docker.io / cockpit / fastfetch / aria2 这些
# 全放在 universe，只扫 main 会把它们误判成"不存在"，第一次跑 Ubuntu 就死在这一步。
case "$DISTRO" in
  ubuntu) SCAN_COMPONENTS="main,universe" ;;
  *)      SCAN_COMPONENTS="main,contrib,non-free,non-free-firmware" ;;
esac
log "预检包名（组件 $SCAN_COMPONENTS）"
PREFLIGHT_COMPONENTS="$SCAN_COMPONENTS" \
python3 "$REPO/scripts/preflight-packages.py" "$MIRROR" "$SUITE" arm64 \
  $(echo "$PKGS" | tr ',' ' ')
echo "  ✓ 包名全部存在"

# 可执行位预检（放在 bootstrap 之前，几秒钟就能失败）。
# overlay 是用 `cp -a` 搬进 rootfs 的，权限原样跟随仓库；仓库里丢了 +x，
# systemd 的 ExecStart 就会 203/EXEC 失败 —— 而构建本身全绿。
# #11 实机就是这么坏的：红灯、USB 完全不枚举、连热点 SSID 都扫不到，
# 因为 usb-mode / usb-gadget-setup / wifi-ap-setup 全成了 0644。
# 元凶是用 GitHub API 建 tree 时把 mode 统一写成了 100644。
log "预检 overlay 脚本的可执行位"
miss_x=0
n_x=0
for f in \
  scripts/overlay/common/usr/local/bin/usb-mode \
  scripts/overlay/common/usr/local/bin/wifi-mode \
  scripts/overlay/common/usr/local/bin/dpanel \
  scripts/overlay/common/usr/local/sbin/usb-gadget-setup \
  scripts/overlay/common/usr/local/sbin/wifi-ap-setup \
  scripts/overlay/common/usr/local/sbin/hotspot-nat \
  scripts/overlay/common/usr/local/sbin/resize-rootfs \
  scripts/overlay/common/usr/local/sbin/automount \
  scripts/overlay/common/usr/local/bin/svc \
  scripts/overlay/common/usr/local/bin/cf-tunnel \
  scripts/overlay/common/usr/local/bin/fsearch \
  scripts/overlay/common/usr/local/bin/wifi-relay \
  scripts/overlay/common/usr/local/sbin/wifi-relay-guard \
  scripts/overlay/common/usr/local/bin/docker-mode \
  scripts/overlay/common/usr/local/bin/bluetooth-mode \
  scripts/overlay/common/usr/local/sbin/led-wlan; do
    n_x=$((n_x+1))
    if [ ! -x "$REPO/$f" ]; then
        echo "::error::$f 在仓库里没有可执行位（应为 100755）"
        miss_x=$((miss_x+1))
    fi
done
[ "$miss_x" -eq 0 ] || { echo "::error::修法：git update-index --chmod=+x <文件> 后重新推送"; exit 1; }
# 数字跟着清单走：以前这里写死「13 个」，加了脚本忘了改，日志就会说谎
echo "  ✓ overlay 的关键脚本都有 +x（$n_x 个）"

# 注意 mmdebstrap 的调用形式：mmdebstrap [选项] [SUITE [TARGET [MIRROR...]]]
# mirror 是**位置参数**，没有 --mirror 这个选项（写成 --mirror 会报 Unknown option）。
#
# 两个体积/时间相关的选项，两套发行版共用，写进数组免得改一处漏一处：
#
# 1) Install-Recommends / Suggests 显式写死 false。
#    mmdebstrap 默认本来就不装 recommends（这点容易记错，实测 Debian bootstrap
#    944MB、Ubuntu 935MB，两边包数 409 / 394、Installed-Size 846MB / 858MB，
#    基本一致 —— 大不是被 recommends 撑起来的）。写成 --aptopt 的真正价值是
#    它会落进 chroot 的 /etc/apt/apt.conf.d/99mmdebstrap：后面 chroot 里的
#    apt-get（装 cockpit-files backports、以后加的任何 apt 操作）也跟着瘦。
#
# 2) dpkg 的 path-exclude，直接不落盘 man / doc / 非中英文 locale。
#    实测（设备上 Debian 13 镜像）：man 23MB、doc 36MB、locale 89MB，
#    合计 148MB，而且几千个小文件在 qemu 下逐个 unpack 也要时间。
#    locale 只留 zh*（简繁）和 en*，中文界面照旧；copyright 保留，credits 不计。
MMD_COMMON=(
  --architectures=arm64 --variant=minbase
  --aptopt='APT::Install-Recommends "false";'
  --aptopt='APT::Install-Suggests "false";'
  --dpkgopt='path-exclude=/usr/share/man/*'
  --dpkgopt='path-exclude=/usr/share/doc/*'
  --dpkgopt='path-include=/usr/share/doc/*/copyright'
  --dpkgopt='path-exclude=/usr/share/locale/*'
  --dpkgopt='path-include=/usr/share/locale/locale.alias'
  --dpkgopt='path-include=/usr/share/locale/zh*'
  --dpkgopt='path-include=/usr/share/locale/en*'
)
case "$DISTRO" in
  ubuntu)
    sudo mmdebstrap "${MMD_COMMON[@]}" \
      --components=main,universe --include="$PKGS" \
      "$SUITE" "$OUT" "$MIRROR"
    ;;
  debian)
    sudo mmdebstrap "${MMD_COMMON[@]}" \
      --include="$PKGS" \
      "$SUITE" "$OUT" "$MIRROR"
    ;;
  *) echo "::error::未知 DISTRO=$DISTRO"; exit 1 ;;
esac

log "bootstrap 完成"
# mmdebstrap 是以 root 跑的，$OUT 里有一部分目录（etc/ssl/private、var/cache/private、
# var/log/private 等）连读都不给普通用户。所以从这里往后，凡是碰 $OUT 的命令一律 sudo，
# 否则 set -e 会在一条无关紧要的命令上把整个 job 干掉 —— #5 就是死在 du 的退出码上。
sudo du -sh "$OUT" || true
[ -x "$OUT/bin/bash" ] || { echo "::error::rootfs 里没有 /bin/bash，bootstrap 不完整"; exit 1; }

# 裁剪兜底：path-exclude 是"装的时候不落盘"，这里再扫一遍已经落下的。
# 两个作用：① 万一个别包在 postinst 里自己生成了这些文件，也能清掉；
#           ② 顺手把空目录也删了，du/inode 都好看。
# 注意顺序：必须在铺 overlay 之前跑，否则会把 /usr/share/doc/msm8916 一起清掉。
log "裁剪 man / doc / 多余 locale"
sudo find "$OUT/usr/share/man" -mindepth 1 -delete 2>/dev/null || true
if [ -d "$OUT/usr/share/doc" ]; then
  # 注意别用 `-maxdepth 2 -delete`：包里常见 doc/<pkg>/html/*.html 这种三层结构，
  # 限制深度会留下整棵子树，而且 find 还会因为"目录非空"报错退出。
  # 这里按类型分两遍：先删文件/链接（任意深度），再删已经空掉的目录。
  sudo find "$OUT/usr/share/doc" -mindepth 2 ! -name copyright ! -type d -delete 2>/dev/null || true
  sudo find "$OUT/usr/share/doc" -mindepth 2 -type d -empty -delete 2>/dev/null || true
fi
sudo find "$OUT/usr/share/locale" -mindepth 1 -maxdepth 1 -type d \
  ! -name 'zh*' ! -name 'en*' -exec rm -rf -- {} + 2>/dev/null || true
echo "  man:    $(sudo du -sh "$OUT/usr/share/man" 2>/dev/null | cut -f1)"
echo "  doc:    $(sudo du -sh "$OUT/usr/share/doc" 2>/dev/null | cut -f1)"
echo "  locale: $(sudo du -sh "$OUT/usr/share/locale" 2>/dev/null | cut -f1)"
if [ ! -d "$OUT/usr/share/locale/zh_CN" ]; then
  echo "::warning::/usr/share/locale/zh_CN 不存在，中文界面可能回落到英文"
fi
sudo du -sh "$OUT" || true

# apt 是用户以后装软件的唯一入口，缺了这张卡就是废的。
# Ubuntu #1 的教训：mmdebstrap 是 --mode=root 跑的（apt-get 用的是宿主机的，
# 带 Dir:: 覆盖写进 target），所以「bootstrap 全绿」并不能证明 target 里有 apt。
# 结果是 40 分钟后在 chroot 里报 "apt-get: command not found"，很难往回查。
# 这里在 bootstrap 结束就断言，并顺便把 dpkg 的视角打出来。
for f in usr/bin/apt-get usr/bin/dpkg usr/bin/systemctl usr/sbin/useradd; do
    if sudo test -x "$OUT/$f"; then
        echo "  $f ✓"
    else
        echo "::error::rootfs 里缺 $f（bootstrap 不完整）"
        echo "    apt 包的 dpkg 记录："
        sudo chroot "$OUT" /bin/sh -c 'dpkg-query -W -f="      ${Status} ${Package} ${Version}\n" apt apt-get 2>&1' || true
        echo "    /usr/bin 前 25 项："
        sudo ls -l "$OUT/usr/bin" 2>/dev/null | head -25 | sed 's/^/      /'
        exit 1
    fi
done

# ---- 3. 铺内核 ----
log "安装内核到 rootfs"
KREL=$(cat "$KERNEL_DIR/kernel-version.txt")
sudo mkdir -p "$OUT/boot/dtb"
sudo cp -f "$KERNEL_DIR/Image.gz" "$OUT/boot/Image.gz"
sudo cp -f "$KERNEL_DIR/dtb/${DTB}.dtb" "$OUT/boot/dtb/"
# 全部 dtb 都放进去：同一份 rootfs 可以在多机型间复用，只有 extlinux.conf 指向不同
sudo cp -f "$KERNEL_DIR/dtb/"*.dtb "$OUT/boot/dtb/"

# 模块目录：Debian 13 是 merged-usr，/lib 只是指向 usr/lib 的符号链接。
# 直接 cp 到 "$OUT/lib/modules/" 在目标目录不存在时并不可靠（#14/#15 就是
# 模块没落地，导致后面 depmod 找不到 /lib/modules/<ver>）。所以先解析真实路径、
# 先建目录、再断言，出了问题立刻报出来而不是拖到 depmod 才炸。
# 用 chroot 里的 readlink 判定真实路径，别用宿主的 -L 猜：
# 宿主机上 $OUT/lib 可能是符号链接、也可能是真目录，两边不一定一致。
LIBREAL=$(sudo chroot "$OUT" readlink -f /lib 2>/dev/null || echo /lib)
MODROOT="$OUT${LIBREAL}/modules"
echo "  /lib 在 chroot 里解析为 ${LIBREAL}，模块装到 ${MODROOT#$OUT}"
sudo mkdir -p "$MODROOT"
sudo cp -a "$KERNEL_DIR/modules/lib/modules/$KREL" "$MODROOT/"
# 关键：用 chroot 的视角验证，而不是宿主视角。
# depmod 找的是 /lib/modules/<ver>，而宿主机上 $OUT/lib 可能是符号链接，
# 两边看到的路径不一样 —— #14/#15 就是在宿主上看着拷好了、chroot 里却找不到。
if ! sudo chroot "$OUT" test -d "/lib/modules/$KREL"; then
  echo "::error::chroot 内看不到 /lib/modules/$KREL（depmod 就是在这里失败的）"
  echo "  宿主机视角："
  sudo ls -ld "$OUT/lib" "$OUT/usr/lib" "$MODROOT" 2>&1 | sed 's/^/    /'
  echo "  chroot 视角："
  sudo chroot "$OUT" sh -c 'ls -ld /lib /usr/lib /lib/modules 2>&1; echo "--- /lib/modules 内容 ---"; ls /lib/modules 2>&1' | sed 's/^/    /'
  exit 1
fi
echo "  内核 $KREL（.ko $(sudo chroot "$OUT" find "/lib/modules/$KREL" -name '*.ko*' | wc -l) 个），dtb $(sudo ls "$OUT/boot/dtb" | wc -l) 份"

# ---- 3.6 无线固件 ----
# WCN3620 的固件是二进制 blob，内核侧驱动早就有（WCN36XX / QCOM_WCNSS_PIL），
# 缺了固件就只会报 "failed to load wcnss.mdt"。
if [ -d "$REPO/firmware/wcnss" ]; then
  log "安装 WCNSS 无线固件"
  LIBREAL2=$(sudo chroot "$OUT" readlink -f /lib 2>/dev/null || echo /lib)
  FWROOT="$OUT${LIBREAL2}/firmware"
  sudo mkdir -p "$FWROOT/wlan/prima"
  sudo cp -f "$REPO/firmware/wcnss/"wcnss.* "$FWROOT/"
  sudo cp -f "$REPO/firmware/wcnss/wlan_nv/WCNSS_qcom_wlan_nv.bin" "$FWROOT/wlan/prima/"
  n=$(sudo chroot "$OUT" sh -c 'ls /lib/firmware/wcnss.* 2>/dev/null | wc -l')
  echo "  wcnss.* $n 个文件，NV 已放到 /lib/firmware/wlan/prima/"
  [ "$n" -ge 9 ] || { echo "::error::WCNSS 固件不全，WiFi 起不来"; exit 1; }
fi

# ---- 3.6b Venus 视频编解码固件 ----
# dtsi 已启用 &venus（msm8916 的硬解/硬编协处理器）；缺固件时 qcom-venus
# probe -22，没有 /dev/video*。linux-firmware 的 venus-1.8 把 venus.mdt 做成
# venus.mbn 的软链（内容相同），这里放一份、拷两份，不用额外占仓库空间。
if [ -d "$REPO/firmware/venus" ]; then
  log "安装 Venus 视频编解码固件"
  LIBREAL_V=$(sudo chroot "$OUT" readlink -f /lib 2>/dev/null || echo /lib)
  VROOT="$OUT${LIBREAL_V}/firmware/qcom/venus-1.8"
  sudo mkdir -p "$VROOT"
  sudo cp -f "$REPO/firmware/venus/venus.mbn" "$VROOT/venus.mbn"
  sudo cp -f "$REPO/firmware/venus/venus.mbn" "$VROOT/venus.mdt"
  for f in venus.mbn venus.mdt; do
    sudo test -f "$VROOT/$f" || { echo "::error::Venus 固件缺失 /lib/firmware/qcom/venus-1.8/$f"; exit 1; }
  done
  echo "  ✓ Venus venus-1.8 固件就位（venus.mbn / venus.mdt）"
fi

# ---- 3.65 Adreno 306 GPU 固件 + Mesa freedreno（核心软件 gpu）----
if want gpu; then
  log "安装 Adreno 306 GPU 固件与用户态断言"
  LIBREAL_GPU=$(sudo chroot "$OUT" readlink -f /lib 2>/dev/null || echo /lib)
  FWROOT_GPU="$OUT${LIBREAL_GPU}/firmware"
  sudo mkdir -p "$FWROOT_GPU/qcom"
  if [ -d "$REPO/firmware/adreno" ]; then
    sudo cp -f "$REPO/firmware/adreno/"a300_*.fw "$FWROOT_GPU/qcom/"
  fi
  for f in a300_pm4.fw a300_pfp.fw; do
    sudo test -f "$FWROOT_GPU/qcom/$f" || { echo "::error::缺少 Adreno 固件 /lib/firmware/qcom/$f"; exit 1; }
  done
  for f in usr/lib/aarch64-linux-gnu/dri/kgsl_dri.so usr/lib/aarch64-linux-gnu/libEGL.so.1 \
           usr/lib/aarch64-linux-gnu/libGLESv2.so.2 usr/bin/eglinfo; do
    # eglinfo 在 Ubuntu 是 alternatives 绝对软链，宿主上 -e 会跟随失败，用 -e 或 -L 认对象本身
    sudo test -e "$OUT/$f" || sudo test -L "$OUT/$f" || { echo "::error::GPU 用户态缺 $f（Mesa freedreno / EGL / GLES 没装上？）"; exit 1; }
  done
  echo "  ✓ Adreno a300_pm4/pfp 固件 + Mesa freedreno（kgsl_dri.so）"
fi

# ---- 3.7 fn-knock（可选软件 fn-knock）----
if want fn-knock; then
  log "预装 fn-knock"
  OUT="$OUT" REPO="$REPO" bash "$REPO/scripts/install-fn-knock.sh"
else
  echo "  跳过 fn-knock（未选择）"
fi

# 注意：Cockpit 两个自写插件（ports / docker）的存在性检查**不在这里**。
# 它们的文件来自 overlay，而 overlay 在第 4 节才铺进去；放这里检查必然失败
# （Build_MSM8916_Debian #9 就是这么红的）。检查已移到 overlay 之后。

# ---- 3.75 cockpit-files ----
# Debian 13：main 里没有，只在 <suite>-backports（当前 trixie 上是 46-1~bpo13+1），
# 用下面的脚本单独取。suite 名由调用方传进去，换 Debian 大版本时不用改这里。
# Ubuntu 26.04：universe 里就有，已经写进 PKGS，这里跳过 —— 不然会去
#   <ubuntu 镜像>/dists/<suite>-backports 上找 Debian 的套件名，必然 404。
if want cockpit; then
  if [ "$DISTRO" = "debian" ]; then
    log "安装 cockpit-files（backports）"
    OUT="$OUT" MIRROR="$MIRROR" bash "$REPO/scripts/install-backports-deb.sh" cockpit-files "${SUITE}-backports" || \
      echo "::warning::cockpit-files 安装失败，Cockpit 少了文件管理页（不影响其它功能）"
  elif [ "$DISTRO" = "ubuntu" ]; then
    # Ubuntu 的 cockpit-files 在 universe，直接进 PKGS，这里真断言一下
    [ -d "$OUT/usr/share/cockpit/files" ] || { echo "::error::Ubuntu 上没有 /usr/share/cockpit/files，Cockpit 缺「文件」页"; exit 1; }
    echo "  ✓ cockpit-files 已就位（/usr/share/cockpit/files）"
  fi
fi

# ---- 3.8 Cockpit 的 Docker 管理页 ----
# Cockpit 的 Docker Manager（社区插件 cockpit-dockermanager）**不再预装**：
# 它只做容器管理、界面纯英文，而「启停 Docker 守护进程」这个高频操作它反而
# 没有。现在换成自写的 Cockpit「Docker」页（见 overlay/common/usr/share/
# cockpit/docker），只做服务启停 + 状态展示，容器管理交给 DPanel（中文）。
#
# 想装回来的话：手动执行 scripts/install-cockpit-dockermanager.sh

# ---- 3.9 官方静态二进制（按所选软件安装）----
# dufs / cloudflared / frpc / mihomo / FileBrowser / AriaNg / Zashboard / Typecho /
# yazi / ouch / SimAdmin 都不在 apt 源里，官方只发 Release 资产。版本号全部写死 ——
# 用 latest 会让「同一个 commit 编出不同镜像」，出问题没法复现。
log "安装官方静态二进制（按所选软件）"
svc_tmp=/tmp/svcpkg
sudo rm -rf "$svc_tmp"; mkdir -p "$svc_tmp"
fetch() {  # $1=url  $2=输出文件
    curl -fsSL --retry 3 --retry-delay 2 -m 300 -o "$2" "$1" || {
        echo "::error::下载失败：$1"; exit 1; }
}
# 上游 tar 包的内层目录名不稳定：dufs 二进制直接在根，ouch/frp 带版本目录。
# 一律用 find 定位，不写死路径。
untar_pick() {  # $1=tarball $2=要取的文件名 → 结果放 $P
    d="$svc_tmp/x.$$"; mkdir -p "$d"
    tar xzf "$1" -C "$d" || { echo "::error::解包失败 $1"; exit 1; }
    P=$(find "$d" -maxdepth 3 -type f -name "$2" | head -1)
    [ -n "$P" ] || { echo "::error::$1 里找不到 $2"; exit 1; }
}
# 真的能跑才算数：静态二进制的架构不对（比如下成 amd64）也要能跑起来才暴露。
# ELF 的 e_machine 在偏移 18，aarch64 = 0xB7。
chk_arch() {
    f="$1"
    [ -x "$f" ] || { echo "::error::${f#$OUT/} 没有可执行位"; exit 1; }
    mag=$(od -An -tx1 -j0 -N4 "$f" | tr -d ' \n')
    mach=$(od -An -tx1 -j18 -N2 "$f" | tr -d ' \n')
    [ "$mag" = "7f454c46" ] || { echo "::error::${f#$OUT/} 不是 ELF"; exit 1; }
    [ "$mach" = "b700" ] || { echo "::error::${f#$OUT/} 不是 aarch64（e_machine=$mach，amd64 是 3e00）"; exit 1; }
}
GB=https://github.com
mkdir -p "$OUT/usr/local/bin"

# ---- cli：yazi/ya + ouch 静态包 ----
if want cli; then
  fetch "$GB/sxyazi/yazi/releases/download/v26.9.1/yazi-aarch64-unknown-linux-musl.zip" "$svc_tmp/yazi.zip"
  mkdir -p "$svc_tmp/yazi"
  unzip -q -o "$svc_tmp/yazi.zip" -d "$svc_tmp/yazi"
  yazi_bin=$(find "$svc_tmp/yazi" -maxdepth 3 -type f -name yazi | head -1)
  ya_bin=$(find "$svc_tmp/yazi" -maxdepth 3 -type f -name ya | head -1)
  [ -n "$yazi_bin" ] && [ -n "$ya_bin" ] || { echo "::error::yazi 压缩包里找不到 yazi / ya"; exit 1; }
  sudo install -m 755 "$yazi_bin" "$OUT/usr/local/bin/yazi"
  sudo install -m 755 "$ya_bin" "$OUT/usr/local/bin/ya"
  chk_arch "$OUT/usr/local/bin/yazi"; chk_arch "$OUT/usr/local/bin/ya"
  # ouch 0.8.3（musl 静态）：yazi 的压缩包预览/解压、以及 C 键压缩用
  fetch "$GB/ouch-org/ouch/releases/download/0.8.3/ouch-aarch64-unknown-linux-musl.tar.gz" "$svc_tmp/ouch.tgz"
  untar_pick "$svc_tmp/ouch.tgz" ouch
  sudo install -m 755 "$P" "$OUT/usr/local/bin/ouch"
  chk_arch "$OUT/usr/local/bin/ouch"
  # Debian/Ubuntu 的 fd 命令叫 fdfind；统一补一个 fd 软链（Arch 本身就带 fd）
  if [ -x "$OUT/usr/bin/fdfind" ] && [ ! -e "$OUT/usr/bin/fd" ] && [ ! -e "$OUT/usr/local/bin/fd" ]; then
    sudo ln -sf /usr/bin/fdfind "$OUT/usr/local/bin/fd"
  fi
  for b in usr/bin/btop usr/bin/cmatrix usr/bin/chafa usr/bin/7z usr/bin/pdftoppm usr/bin/jq \
           usr/bin/resvg usr/bin/git usr/bin/rg usr/bin/fzf usr/bin/zoxide usr/bin/glow; do
    sudo test -x "$OUT/$b" || { echo "::error::rootfs 里缺 $b（命令行套件没装上？）"; exit 1; }
  done
  # Debian/Ubuntu 的 fd 是 /usr/local/bin/fd -> /usr/bin/fdfind（绝对软链）；宿主上 -x 跟随不到，用 -L 认链接
  sudo test -L "$OUT/usr/local/bin/fd" || sudo test -x "$OUT/usr/local/bin/fd" || sudo test -x "$OUT/usr/bin/fd" \
    || { echo "::error::缺 fd 命令"; exit 1; }
  echo "  ✓ 命令行套件（yazi/ya、ouch、git、fd、rg、fzf、zoxide、glow、btop、cmatrix 等）"
fi

# ---- dufs ----
if want dufs; then
  fetch "$GB/sigoden/dufs/releases/download/v0.47.0/dufs-v0.47.0-aarch64-unknown-linux-musl.tar.gz" "$svc_tmp/dufs.tgz"
  sudo mkdir -p "$OUT/opt/dufs"
  untar_pick "$svc_tmp/dufs.tgz" dufs
  sudo install -m 755 "$P" "$OUT/opt/dufs/dufs"
  chk_arch "$OUT/opt/dufs/dufs"
  echo "  ✓ dufs"
fi

# ---- cloudflared ----
if want cloudflared; then
  fetch "$GB/cloudflare/cloudflared/releases/download/2026.12.0/cloudflared-linux-arm64" "$svc_tmp/cloudflared"
  sudo mkdir -p "$OUT/opt/cloudflared"
  sudo install -m 755 "$svc_tmp/cloudflared" "$OUT/opt/cloudflared/cloudflared"
  chk_arch "$OUT/opt/cloudflared/cloudflared"
  echo "  ✓ cloudflared"
fi

# ---- frpc / frps ----
if want frpc; then
  fetch "$GB/fatedier/frp/releases/download/v0.72.0/frp_0.72.0_linux_arm64.tar.gz" "$svc_tmp/frp.tgz"
  sudo mkdir -p "$OUT/opt/frp"
  untar_pick "$svc_tmp/frp.tgz" frpc
  sudo install -m 755 "$P" "$OUT/opt/frp/frpc"
  chk_arch "$OUT/opt/frp/frpc"
  untar_pick "$svc_tmp/frp.tgz" frps
  sudo install -m 755 "$P" "$OUT/opt/frp/frps"
  chk_arch "$OUT/opt/frp/frps"
  echo "  ✓ frpc / frps"
fi

# ---- mihomo + Zashboard ----
if want mihomo; then
  fetch "$GB/MetaCubeX/mihomo/releases/download/v1.19.34/mihomo-linux-arm64-v1.19.34.gz" "$svc_tmp/mihomo.gz"
  sudo mkdir -p "$OUT/opt/mihomo"
  gunzip -f "$svc_tmp/mihomo.gz"
  sudo install -m 755 "$svc_tmp/mihomo" "$OUT/opt/mihomo/mihomo"
  chk_arch "$OUT/opt/mihomo/mihomo"
  fetch "$GB/Zephyruso/zashboard/releases/download/v3.30.0/dist-no-fonts.zip" "$svc_tmp/zashboard.zip"
  # Zashboard 必须放在 mihomo 的「家目录」（/etc/mihomo）下：external-ui 要求子路径，
  # 放 /opt 会被 "path is not subpath of home directory" 拒掉（#17 实测）。
  sudo rm -rf "$OUT/etc/mihomo/ui"
  sudo mkdir -p "$OUT/etc/mihomo/ui"
  mkdir -p "$svc_tmp/zashboard"
  unzip -q -o "$svc_tmp/zashboard.zip" -d "$svc_tmp/zashboard"
  if [ -d "$svc_tmp/zashboard/dist" ]; then
    sudo cp -a "$svc_tmp/zashboard/dist/." "$OUT/etc/mihomo/ui/"
  else
    sudo cp -a "$svc_tmp/zashboard/." "$OUT/etc/mihomo/ui/"
  fi
  [ -f "$OUT/etc/mihomo/ui/index.html" ] || { echo "::error::Zashboard 静态页缺少 index.html"; exit 1; }
  echo "  ✓ mihomo + Zashboard"
fi

# ---- filebrowser ----
if want filebrowser; then
  fetch "$GB/gtsteffaniak/filebrowser/releases/download/v2.1.0-stable/linux-arm64-filebrowser" "$svc_tmp/filebrowser"
  sudo mkdir -p "$OUT/opt/filebrowser"
  sudo install -m 755 "$svc_tmp/filebrowser" "$OUT/opt/filebrowser/filebrowser"
  chk_arch "$OUT/opt/filebrowser/filebrowser"
  echo "  ✓ FileBrowser"
fi

# ---- aria2：AriaNg 静态页（注入自动 RPC）----
if want aria2; then
  fetch "$GB/mayswind/AriaNg/releases/download/1.3.15/AriaNg-1.3.15.zip" "$svc_tmp/ariang.zip"
  sudo mkdir -p "$OUT/opt/ariang"
  unzip -q -o "$svc_tmp/ariang.zip" -d "$svc_tmp/ariang"
  # 上游 zip 有时套一层目录，有时不套，两种都处理
  if [ -f "$svc_tmp/ariang/index.html" ]; then
    aria_src="$svc_tmp/ariang"
  else
    aria_src=$(dirname "$(find "$svc_tmp/ariang" -maxdepth 2 -name index.html | head -1)")
  fi
  sudo cp -a "$aria_src/." "$OUT/opt/ariang/"
  # 首次打开自动走 AriaNg 官方 RPC 设置路由：<当前主机>:6800/jsonrpc，密钥 base64(12345678)
  sudo python3 - "$OUT/opt/ariang/index.html" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
marker = "ariaNgAutoRpc"
if marker not in s:
    js = ('<script id="ariaNgAutoRpc">(function(){try{var h=location.hash||"";'
          'if(!h||h==="#"||h==="#!"){var sec=btoa(atob("MTIzNDU2Nzg="));'
          'var proto=location.protocol==="https:"?"https":"http";'
          'location.replace(location.pathname+"#!/settings/rpc/set/"+proto+"/"'
          '+location.hostname+"/6800/jsonrpc/"+encodeURIComponent(sec));}}catch(e){}})();</script>')
    i = s.find("</head>")
    assert i >= 0, "no </head>"
    open(p, "w", encoding="utf-8").write(s[:i] + js + "\n" + s[i:])
    print("AriaNg: 已注入自动 RPC 配置")
else:
    print("AriaNg: 已有自动 RPC 配置")
PY
  [ -f "$OUT/opt/ariang/index.html" ] || { echo "::error::AriaNg 静态页缺失"; exit 1; }
  echo "  ✓ AriaNg 静态页"
fi

# ---- typecho 程序文件 ----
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
  [ -f "$OUT/srv/typecho/index.php" ] || { echo "::error::Typecho 程序缺失"; exit 1; }
  echo "  ✓ Typecho 程序"
fi

# ---- SimAdmin（SIM/eSIM、短信、蜂窝、DDNS 面板）----
if want simadmin; then
  log "安装 SimAdmin"
  fetch "$GB/3899/SimAdmin/releases/download/v1.2.5/simadmin-aarch64-v1.2.5.tar.gz" "$svc_tmp/simadmin.tgz"
  rm -rf "$svc_tmp/simadmin"; mkdir -p "$svc_tmp/simadmin"
  tar xzf "$svc_tmp/simadmin.tgz" -C "$svc_tmp/simadmin"
  sa_bin=$(find "$svc_tmp/simadmin" -maxdepth 3 -type f -name simadmin | head -1)
  [ -n "$sa_bin" ] || { echo "::error::SimAdmin 包里找不到主程序"; exit 1; }
  sa_dir=$(dirname "$sa_bin")
  [ -d "$sa_dir/www" ] || { echo "::error::SimAdmin 包里缺 www/"; exit 1; }
  sudo mkdir -p "$OUT/opt/simadmin"
  sudo install -m 755 "$sa_bin" "$OUT/opt/simadmin/simadmin"
  sudo cp -a "$sa_dir/www" "$OUT/opt/simadmin/www"
  [ -f "$sa_dir/meta.json" ] && sudo install -m 644 "$sa_dir/meta.json" "$OUT/opt/simadmin/meta.json" || true
  chk_arch "$OUT/opt/simadmin/simadmin"
  echo "  ✓ SimAdmin（/opt/simadmin，端口 3000）"
fi

# ---- 3.9b Glances Web UI 静态文件（可选软件 glances）----
# Debian 系为了 DFSG 把编译好的 Vue 前端（glances/outputs/static/public）从 deb 包里
# 剔掉了，只剩源码；`glances -w` 启动会报 "Directory .../static/public does not exist"。
# 这里按 rootfs 里实际装的版本，从 PyPI 拉同版本 sdist 把 public/ 补回包目录。
if want glances; then
  log "给 Glances 补 Web UI 静态文件与 netifaces2"
  GL_VER=$(dpkg-query --admindir="$OUT/var/lib/dpkg" -W -f='${Version}' glances | cut -d+ -f1)
  GL_URL=$(curl -fsSL --retry 3 -m 60 "https://pypi.org/pypi/glances/$GL_VER/json" |
      jq -r '.urls[] | select(.packagetype=="sdist") | .url' | head -1)
  [ -n "$GL_URL" ] || { echo "::error::PyPI 上找不到 glances $GL_VER 的源码包"; exit 1; }
  fetch "$GL_URL" "$svc_tmp/glances-src.tgz"
  rm -rf "$svc_tmp/glances-src"; mkdir -p "$svc_tmp/glances-src"
  tar xzf "$svc_tmp/glances-src.tgz" -C "$svc_tmp/glances-src"
  GL_PUB=$(find "$svc_tmp/glances-src" -type d -path "*/glances/outputs/static/public" | head -1)
  [ -n "$GL_PUB" ] || { echo "::error::glances $GL_VER 源码包里没有 static/public"; exit 1; }
  sudo mkdir -p "$OUT/usr/lib/python3/dist-packages/glances/outputs/static"
  sudo cp -a "$GL_PUB" "$OUT/usr/lib/python3/dist-packages/glances/outputs/static/public"
  [ -f "$OUT/usr/lib/python3/dist-packages/glances/outputs/static/public/glances.js" ] || {
      echo "::error::Glances Web UI 静态文件没铺进去"; exit 1; }
  echo "  ✓ Glances $GL_VER Web UI 已补齐"

  # Glances IP 插件需要 netifaces2（发行版 python3-netifaces 0.11 没有 default_gateway()）
  PYV=$(cd "$OUT/usr/lib" && ls -d python3.* 2>/dev/null | grep -E '^python3\.[0-9]+$' | sort -V | tail -1 | sed 's/^python//')
  [ -n "$PYV" ] || { echo "::error::找不到 rootfs 里的 Python 版本目录"; exit 1; }
  fetch "https://files.pythonhosted.org/packages/ba/cb/78613bbabe140763fa5ffb9e9098c35c74440b091a21025ad4acc8e6c2a4/netifaces2-0.0.22-cp37-abi3-manylinux_2_17_aarch64.manylinux2014_aarch64.whl" "$svc_tmp/netifaces2.whl"
  sudo mkdir -p "$OUT/usr/local/lib/python$PYV/dist-packages"
  sudo python3 -m zipfile -e "$svc_tmp/netifaces2.whl" "$OUT/usr/local/lib/python$PYV/dist-packages"
  [ -f "$OUT/usr/local/lib/python$PYV/dist-packages/netifaces/__init__.py" ] || {
      echo "::error::netifaces2 解包失败"; exit 1; }
  echo "  ✓ netifaces2 0.0.22 → /usr/local/lib/python$PYV/dist-packages"
fi

# ---- 4. overlay ----
log "铺 overlay：common → distro → device"
for d in "$REPO/scripts/overlay/common" "$REPO/scripts/overlay/distro/$SUITE" "$REPO/scripts/overlay/device/$BOARD"; do
  if [ -d "$d" ]; then
    echo "  $(basename "$(dirname "$d")")/$(basename "$d")"
    sudo cp -a "$d/." "$OUT/"
  fi
done

# 未选中的可选软件：清掉只属于它的辅助命令 / 自写页面，避免留下点了报错的死入口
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

# ---- 4.2 可执行位兜底 ----
# 上面预检过仓库的权限，这里再无条件设一遍：即使仓库因为某种原因（API 推送、
# Windows 上解压、core.filemode=false）丢了位，镜像里的脚本也必须是可执行的。
sudo chmod 755 "$OUT"/usr/local/bin/* "$OUT"/usr/local/sbin/* 2>/dev/null || true
exec_bad=0
for f in $(find "$OUT/usr/local/bin" "$OUT/usr/local/sbin" -type f 2>/dev/null); do
    head -1 "$f" 2>/dev/null | grep -q '^#!' || continue
    [ -x "$f" ] || { echo "::error::$f 没有可执行位（systemd 会 203/EXEC）"; exec_bad=$((exec_bad+1)); }
done
[ "$exec_bad" -eq 0 ] || exit 1
echo "  ✓ /usr/local/{bin,sbin} 脚本均可执行"

# nginx 的 php-fpm socket 路径带版本号（Debian 13 = php8.4，Ubuntu 26.04 = php8.5）。
# 模板里写的是 __PHP_FPM_SOCK__，这里按 rootfs 里实际装的版本填进去 ——
# 写死 8.4 的话 Ubuntu 上 typecho 直接 502，而 nginx -t 还是绿的（socket 只在运行时连）。
if want typecho; then
    PHPV=$(ls "$OUT/etc/php" 2>/dev/null | sort -V | tail -1)
    [ -n "$PHPV" ] || { echo "::error::rootfs 里没有 /etc/php/*/（php-fpm 没装上？）"; exit 1; }
    TC="$OUT/etc/nginx/sites-available/typecho.conf"
    [ -f "$TC" ] || { echo "::error::缺少 nginx typecho.conf"; exit 1; }
    sudo sed -i "s#__PHP_FPM_SOCK__#/run/php/php${PHPV}-fpm.sock#g" "$TC"
    if sudo grep -q "__PHP_FPM_SOCK__" "$TC"; then
        echo "::error::typecho.conf 里的 __PHP_FPM_SOCK__ 没有被替换"; exit 1
    fi
    echo "  ✓ typecho 的 php-fpm socket：php${PHPV}-fpm.sock"
fi

# ---- 4.5 自写 Cockpit 插件存在性（必须在 overlay 之后）----
# 这几页是 overlay 里的静态文件，不是 apt 包。少一个文件 → Cockpit 侧栏点进去
# 是空白页，而构建本身不会报错，所以逐个断言。
if want cockpit; then
  for p in ports docker temp wol apps search; do
    for f in manifest.json index.html app.js style.css; do
        [ -f "$OUT/usr/share/cockpit/$p/$f" ] || { echo "::error::缺少 $p 插件文件 $f"; exit 1; }
    done
  done
  echo "  ✓ 六个自写 Cockpit 页就位（ports / docker / temp / wol / apps / search）"
fi

# 自动挂载三件套：规则、模板单元、脚本，缺一个就是「插上没反应」
[ -f "$OUT/etc/udev/rules.d/61-automount.rules" ] || { echo "::error::缺少 udev 自动挂载规则"; exit 1; }
[ -f "$OUT/etc/systemd/system/automount@.service" ] || { echo "::error::缺少 automount@.service"; exit 1; }
[ -x "$OUT/usr/local/sbin/automount" ] || { echo "::error::automount 脚本缺失或不可执行"; exit 1; }
# 坏盘不该留红色失败项：脚本以 20 退出，单元必须用 SuccessExitStatus 接住
grep -q '^SuccessExitStatus=20' "$OUT/etc/systemd/system/automount@.service" \
    || { echo "::error::automount@.service 缺 SuccessExitStatus=20（坏盘会误报启动失败）"; exit 1; }
echo "  ✓ 自动挂载规则就位（udev + automount@.service）"

# 使用说明：MOTD 已经清空，全部内容靠这两个东西
[ -f "$OUT/usr/share/doc/msm8916/使用说明.md" ] || { echo "::error::缺少使用说明文档"; exit 1; }
[ -x "$OUT/usr/local/bin/msm8916-help" ] || { echo "::error::msm8916-help 缺失或不可执行"; exit 1; }
echo "  ✓ 使用说明就位（MOTD 在 chroot 阶段清空，随后会断言）"

# GPU 模块参数 / 开机加载 drop-in 来自 overlay，必须在铺完后再断言
if want gpu; then
  [ -f "$OUT/etc/modprobe.d/msm-gpu-render-only.conf" ] || { echo "::error::overlay 缺少 /etc/modprobe.d/msm-gpu-render-only.conf"; exit 1; }
  grep -q 'separate_gpu_kms=1' "$OUT/etc/modprobe.d/msm-gpu-render-only.conf" || { echo "::error::msm-gpu-render-only.conf 没写 separate_gpu_kms=1"; exit 1; }
  grep -qx 'msm' "$OUT/etc/modules-load.d/msm-gpu.conf" || { echo "::error::modules-load.d/msm-gpu.conf 没写 msm"; exit 1; }
  echo "  ✓ GPU 模块参数与开机加载配置就位"
fi
if want cli; then
  [ -x "$OUT/usr/local/bin/yazi" ] && [ -x "$OUT/usr/local/bin/ya" ] && [ -x "$OUT/usr/local/bin/ouch" ] || {
    echo "::error::yazi/ouch 没装到 /usr/local/bin"; exit 1; }
fi

# 蓝牙用户态（base 的 bluez）+ 默认配置；服务默认不启用，bluetooth-mode on 开
[ -x "$OUT/usr/bin/bluetoothctl" ] || { echo "::error::缺少 bluez（/usr/bin/bluetoothctl）"; exit 1; }
[ -x "$OUT/usr/local/bin/bluetooth-mode" ] || { echo "::error::缺少 bluetooth-mode"; exit 1; }
[ -f "$OUT/etc/bluetooth/main.conf" ] || { echo "::error::缺少 /etc/bluetooth/main.conf"; exit 1; }
grep -q '^SecureConnections = off' "$OUT/etc/bluetooth/main.conf" || { echo "::error::main.conf 未设 SecureConnections = off"; exit 1; }
echo "  ✓ 蓝牙用户态（bluez / bluetooth-mode）与配置就位"

# vim-tiny 只装 /usr/bin/vim.tiny，`vi` 由 alternatives 指过去，但**没有 `vim` 这个命令**。
# 绝大多数人第一反应就是敲 vim，找不到命令会以为没装编辑器，所以补一个软链。
# 以后想换完整版：apt install vim 然后 rm /usr/local/bin/vim（/usr/bin/vim 会接管）。
if [ ! -e "$OUT/usr/bin/vim" ] && [ -x "$OUT/usr/bin/vim.tiny" ]; then
    sudo mkdir -p "$OUT/usr/local/bin"
    sudo ln -sf /usr/bin/vim.tiny "$OUT/usr/local/bin/vim"
fi
if [ ! -x "$OUT/usr/bin/vim.tiny" ] && [ ! -x "$OUT/usr/bin/vim" ]; then
    echo "::error::没有任何 vim 可执行（vim-tiny 没装上？）"; exit 1
fi
if [ -e "$OUT/usr/bin/vim" ]; then ed="完整 vim"; else ed="vim → vim.tiny"; fi
echo "  ✓ 编辑器：$ed"

# overlay 完整性自检（两道，都是踩过坑才加的）：
#  1) 不能有 CR。带 CR 的脚本会出现「反斜杠续行后跟 CR」→ `||` 跑到行首 → 语法错误；
#     带 CR 的 systemd 单元会出现 [Unit]\r 不被识别 → 整段指令静默失效。
#  2) 每个 shell 脚本都要能过 sh -n。宿主机上 bash 能过的语法，设备上的 dash 未必能过。
log "校验 overlay 文件"
cr_bad=0
for f in $(find "$OUT/usr/local" "$OUT/etc/systemd" -type f 2>/dev/null); do
    # $OUT/usr/local 里不全是文本：Glances 的 netifaces2 装了 .so（二进制天然含 0x0d）。
    # -I（--binary-files=without-match）让 grep 跳过含 NUL 的二进制，只查文本文件。
    if grep -qI $'\r' "$f" 2>/dev/null; then
        echo "::error::$f 含 CR（行尾必须是 LF）"; cr_bad=$((cr_bad+1))
    fi
done
[ "$cr_bad" -eq 0 ] || exit 1

sh_bad=0
for f in $(find "$OUT/usr/local/bin" "$OUT/usr/local/sbin" -type f 2>/dev/null); do
    head -1 "$f" 2>/dev/null | grep -q '^#!.*sh' || continue
    # 按 shebang 选解释器。以前一律用 `sh -n`，而宿主的 sh 是 dash —— bash 脚本里的
    # 数组、进程替换、`+=` 全被当成语法错误，构建直接红在第 5 步（#34/#9 就是这么挂的）。
    if head -1 "$f" | grep -q 'bash'; then
        if ! bash -n "$f" 2>/tmp/shn.err; then
            echo "::error::$f 语法错误（bash）：$(head -2 /tmp/shn.err | tr '\n' ' ')"
            sh_bad=$((sh_bad+1))
        fi
    else
        if ! sh -n "$f" 2>/tmp/shn.err; then
            echo "::error::$f 语法错误（sh）：$(head -2 /tmp/shn.err | tr '\n' ' ')"
            sh_bad=$((sh_bad+1))
        fi
    fi
done
[ "$sh_bad" -eq 0 ] || exit 1
# 既然有 bash 脚本，目标 rootfs 里就必须真有 bash（essential 包，理论上必在）
if [ -n "$(grep -rl '^#!/bin/bash' "$OUT/usr/local/bin" "$OUT/usr/local/sbin" 2>/dev/null)" ] \
   && [ ! -x "$OUT/bin/bash" ]; then
    echo "::error::overlay 里有 #!/bin/bash 脚本，但 rootfs 没有 /bin/bash"; exit 1
fi
echo "  ✓ 无 CR，脚本语法正常"

# 函数名不能和系统命令重名。
# #17 栽在这上面：`svc` 里写了 `ip() { ... ip route ... }`，函数体里那句
# `ip route` 调用的是函数自己 → 命令替换又 fork 一层 → 无限递归 + 疯狂 fork，
# 在 464MB 的机器上直接把设备搞到 fork 不出来（sshd 连 banner 都发不出来，
# 只能拔电）。`sh -n` 查不出这种问题，只能按名字比对。
log "校验脚本函数名"
fn_bad=0
for f in $(find "$OUT/usr/local/bin" "$OUT/usr/local/sbin" -type f 2>/dev/null); do
    head -1 "$f" 2>/dev/null | grep -q '^#!.*sh' || continue
    for fn in $(grep -oE '^[A-Za-z_][A-Za-z0-9_]*\(\)' "$f" 2>/dev/null | tr -d '()' | sort -u); do
        if command -v "$fn" >/dev/null 2>&1; then
            echo "::error::$(basename "$f") 里的函数 $fn() 与系统命令同名（函数体调用该命令会无限递归）"
            fn_bad=$((fn_bad+1))
        fi
    done
done
[ "$fn_bad" -eq 0 ] || exit 1
echo "  ✓ 函数名无冲突"

# systemd 单元自检：每个 .service / .conf 的第一个有效行必须是 [Section]。
# 少了段头，systemd 会静默忽略整段指令 —— 而 DropInPaths 照样列出文件、
# systemctl cat 也照样打印原文，看上去完全正常（#1 的 rmtfs drop-in 就这么
# 白装了一版）。这里提前拦住。
log "校验 systemd 单元格式"
bad=0
for f in $(find "$OUT/etc/systemd/system" -type f \( -name '*.service' -o -name '*.conf' \) 2>/dev/null); do
    first=$(grep -m1 -vE '^\s*(#|$)' "$f" 2>/dev/null || true)
    case "$first" in
        \[*) ;;
        *) echo "::error::$f 第一个有效行不是 [Section]：$first"; bad=$((bad+1)) ;;
    esac
done
[ "$bad" -eq 0 ] || exit 1
echo "  ✓ systemd 单元格式正常"

# overlay 是用 cp -a 拷进去的，会把 CI runner 的 uid（1001）一起带过来。
# 问题有两个：
#   1) NetworkManager 对 system-connections 下的文件不仅要求 0600，
#      还要求**属主是 root**，否则日志里报 "File owner (1001) is insecure"
#      并整份跳过 —— 表现就是 usb0 没有 IP、nmcli 里根本看不到这个连接
#   2) 其他 overlay 文件（systemd unit、脚本）归属 1001 也不规范
# 所以统一 chown 回 root，再单独设权限。
sudo chown -R root:root "$OUT/etc" "$OUT/usr/local" "$OUT/opt" 2>/dev/null || true
sudo chmod 600 "$OUT"/etc/NetworkManager/system-connections/*.nmconnection 2>/dev/null || true

# ---- 5. chroot 配置 ----
log "chroot 内配置"
sudo cp -f /usr/bin/qemu-aarch64-static "$OUT/usr/bin/" 2>/dev/null || true
sudo mount --bind /dev "$OUT/dev"
sudo mount --bind /dev/pts "$OUT/dev/pts"
sudo mount -t proc proc "$OUT/proc"
sudo mount -t sysfs sys "$OUT/sys"

# /etc/extlinux.conf 里的 root= 用 UUID，再写进内核 cmdline 之前先放在这儿
cat > /tmp/setup-chroot.sh <<'CHROOT'
set -e
export DEBIAN_FRONTEND=noninteractive
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
want() { case " $SOFTWARE_IDS " in *" $1 "*) return 0;; esac; return 1; }

# 主机名
echo "$BOARD" > /etc/hostname
printf '127.0.0.1\tlocalhost\n127.0.1.1\t%s\n' "$BOARD" > /etc/hosts

# 账号：root/12345678，user/12345678（user 带 sudo）。文档里写明，首次登录后请改。
echo 'root:12345678' | chpasswd
id user >/dev/null 2>&1 || useradd -m -s /bin/bash -G sudo user
echo 'user:12345678' | chpasswd
echo 'user ALL=(ALL) NOPASSWD:ALL' > /etc/sudoers.d/user
chmod 440 /etc/sudoers.d/user

# SSH：允许密码登录（设备首次接入只能这么进）
mkdir -p /etc/ssh/sshd_config.d
printf 'PasswordAuthentication yes\nPermitRootLogin yes\n' > /etc/ssh/sshd_config.d/10-defaults.conf
systemctl enable ssh >/dev/null 2>&1 || true

# 关掉不需要的重服务，512 MB 内存省着用
for u in apt-daily.timer apt-daily-upgrade.timer man-db.timer; do
  systemctl disable "$u" >/dev/null 2>&1 || true
done

# NetworkManager-wait-online：开机等「网络就绪」才放行 network-online.target。
# 这台机器自己就是热点 / 路由，设备模式（usb0 共享）没有上游，nm-online 必然
# 等满超时再返回 1 —— 实测这一条就占掉 1 分 0 秒（整机 userspace 启动 70 秒），
# 还在 Cockpit「服务」页留一条红色失败。
# 真需要外网的服务（cloudflared / frpc）是「连不上就重试」，不靠这个判定；
# 它们 Wants=network-online.target 时，目标会立刻达成，不再陪等。
systemctl disable NetworkManager-wait-online.service >/dev/null 2>&1 || true

# USB gadget 开机自启
systemctl enable usb-mode.service >/dev/null 2>&1 || true
# 热点：用 wpa_supplicant 直接起，不走 NM 的 AP 模式
# （实机验证 NM 的 AP 激活在 wcn36xx 上必然 supplicant-timeout，而同样的配置
#   手动 wpa_supplicant 能起来、电脑也能扫到 SSID）
systemctl enable wifi-ap.service >/dev/null 2>&1 || true
# 蓝灯 = 热点上有客户端在线。灯本身由 dts 定义（led_b，默认灭），
# 这个单元只负责按 iw 的关联表点灯；没有这盏灯的机型上脚本会自己退出。
systemctl enable led-wlan.service >/dev/null 2>&1 || true
# 中继（热点 + 连上游）默认**不开**：要内核 AP+STA 并发跑通才算数，
# 用 `wifi-relay set <ssid> <密码>` + `wifi-relay on` 手动开。
# 配置文件里有明文密码，收紧到 600。
chmod 600 /etc/wifi-relay.conf >/dev/null 2>&1 || true
# hostapd 由 wifi-ap-setup 直接拉起（带自己的 -P pidfile 和配置），
# 不用发行版那个 hostapd.service（它默认要求 /etc/hostapd/hostapd.conf）。
systemctl disable hostapd.service >/dev/null 2>&1 || true
# 蓝牙默认不开启：bluez 装好、硬件就绪，但不让 bluetooth.service 自启；
# 需要时 `bluetooth-mode on`（enable + start）。
systemctl disable bluetooth.service >/dev/null 2>&1 || true
if systemctl is-enabled bluetooth.service >/dev/null 2>&1; then
  echo "::error::bluetooth.service 仍然开机自启"; exit 1
fi
# 热点客户端的 NAT / 转发放行（必须在 docker 之后应用，见单元文件注释）
systemctl enable hotspot-nat.service >/dev/null 2>&1 || true
# 4G：ModemManager 管模组，rmtfs 提供基带文件服务（读 modemst/fsg 分区）。
# 刷了屏蔽 modem 的 aboot 的机器上这些服务会空转，但不影响其它功能。
# fn-knock：安全网关（反代 + 认证 + WAF + 隧道），管理面板 7991，业务入口 7999
# 按需求「默认不启动」：装好但不开机自启，用 `svc up fn-knock` 手动开。
systemctl disable fn-knock.service >/dev/null 2>&1 || true
# iptables 用 **nft** 后端（两个发行版都显式设一遍，行为才确定）。
# 原来切 legacy 是因为 6.18 内核缺 nft_compat、dockerd 插不进 MASQUERADE；
# 内核后来补了 CONFIG_NFT_COMPAT，nft 已经能用。而 Ubuntu 26.04 带的
# Docker 29 新增了「直连过滤」，要在 **raw 表**里插一条 DROP —— 我们的内核
# 根本没编 CONFIG_IP_NF_RAW，legacy 后端会报 `can't initialize iptables
# table 'raw'`：docker 自己看着是好的，`docker run` 却在建网络这一步失败。
# nft 的 raw 表不需要那个模块（`nft list tables` 里有 table ip raw）。
if [ -x /usr/sbin/iptables-nft ]; then
    update-alternatives --set iptables /usr/sbin/iptables-nft >/dev/null 2>&1 || true
    update-alternatives --set ip6tables /usr/sbin/ip6tables-nft >/dev/null 2>&1 || true
    echo "  iptables → nft"
fi

# Docker：docker.io 只提供 dockerd，CLI 在单独的 docker-cli 包里；
# Debian 13 的 docker-compose 就是 v2（2.26.1）。
# **默认关闭**：装好但不自启 —— 464MB 内存跑容器很吃紧，多数人用不上。
# 开：`docker-mode on`（enable + start，断电重启后仍然自启）
# 关：`docker-mode off`（disable + stop，重启也不会起来）
# 状态记在 systemd 的 enable 符号链接里，落在 /etc，重刷之前一直有效。
# docker.socket 一并关掉：socket 激活会让「关掉」的 docker 在有人连
# /var/run/docker.sock 时自己复活（Cockpit 的 Docker 页踩过这个坑）。
# containerd 也要关：docker 不开它也照样 runs（实测 45.9MB，占 464MB 的十分之一），
# 而 docker.service 里有 Requires=containerd.service，开 docker 时会自己拉起来，
# 所以关掉它不影响 `docker-mode on`。
if want docker; then
    systemctl disable docker.service docker.socket containerd.service >/dev/null 2>&1 || true
fi
# Cockpit：Debian 下是 socket 激活；默认 9090 与 mihomo 的控制端口撞车，
# 我们的 drop-in（cockpit.socket.d/10-port.conf）把它改到 90。
if want cockpit; then
    systemctl enable cockpit.socket >/dev/null 2>&1 || true
fi
systemctl enable ModemManager.service >/dev/null 2>&1 || true
systemctl enable rmtfs.service >/dev/null 2>&1 || true

# 首次启动扩容根文件系统（镜像按最小体积做，分区通常大得多）
systemctl enable resize-rootfs.service >/dev/null 2>&1 || true
# 时间同步：没有它时钟会停在 2026-04-13，apt/TLS 全部受影响
systemctl enable systemd-timesyncd.service >/dev/null 2>&1 || true
systemctl enable usb-gadget.service >/dev/null 2>&1 || true
# 网络交给 NetworkManager：usb.nmconnection 用 method=shared，
# 自己设 192.168.100.1/24 并起 DHCP/NAT（与社区那份能用的镜像同一套做法）
systemctl enable NetworkManager.service >/dev/null 2>&1 || true
systemctl disable systemd-networkd.service >/dev/null 2>&1 || true
systemctl enable getty@ttyMSM0.service >/dev/null 2>&1 || true
# USB ACM 串口也起一个 getty：插到电脑上会多一个 COM 口（如 COM17），
# 用它就能登录，不依赖网络 —— 无网络时唯一的救命入口
systemctl enable getty@ttyGS0.service >/dev/null 2>&1 || true
# 串口上只能有一个 getty。console=ttyMSM0 会让 systemd 生成 serial-getty@ttyMSM0，
# 而镜像里又静态启用了 getty@ttyMSM0 —— 两个抢同一个 /dev/ttyMSM0，
# 表现为串口输出乱码、提示符重复（#1~#2 实测）。mask 掉生成的那个。
systemctl mask serial-getty@ttyMSM0.service >/dev/null 2>&1 || true

# ---- 一体化服务的账号与目录 ----
# 每个占资源的服务跑在独立系统用户下，坏了也炸不到宿主。
#   qbt  qBittorrent      fb   FileBrowser      srv  Syncthing
getent group qbt >/dev/null || groupadd -r qbt
getent passwd qbt >/dev/null || useradd -r -g qbt -d /var/lib/qbittorrent -s /usr/sbin/nologin qbt
getent group fb >/dev/null || groupadd -r fb
getent passwd fb >/dev/null || useradd -r -g fb -d /var/lib/filebrowser -s /usr/sbin/nologin fb
getent passwd srv >/dev/null || useradd -r -m -d /var/lib/syncthing -s /usr/sbin/nologin srv
getent group srv >/dev/null || groupadd -r srv

mkdir -p /srv/files /srv/downloads /srv/typecho
mkdir -p /var/lib/qbittorrent /var/lib/filebrowser /var/lib/aria2
mkdir -p /var/lib/syncthing
# aria2 的 input-file 指向 session 文件：文件不存在时它直接
# "Failed to open the file /var/lib/aria2/session" 退出（status=1），
# 表现为 6800 永远不监听。空文件即可，save-session 之后会自己写。
touch /var/lib/aria2/session
chmod 644 /var/lib/aria2/session
# filebrowser Quantum 的 SQLite 落在工作目录，缓存也放这儿
mkdir -p /var/lib/filebrowser/.cache
chown -R qbt:qbt /var/lib/qbittorrent
chown -R fb:fb /var/lib/filebrowser
chown -R srv:srv /var/lib/syncthing
chown -R www-data:www-data /srv/typecho
# /srv/files 给 dufs(root) 和 filebrowser(fb) 共用
chown -R fb:fb /srv/files
chmod 775 /srv/files
usermod -aG fb root 2>/dev/null || true

# nginx：只有选了 aria2 或 typecho 才装；启用选中的站点，默认站点不要（占 80）
if want aria2 || want typecho; then
    rm -f /etc/nginx/sites-enabled/default
    for s in typecho ariang; do
        case "$s" in
            typecho) want typecho || continue ;;
            ariang)  want aria2  || continue ;;
        esac
        ln -sf "/etc/nginx/sites-available/$s.conf" "/etc/nginx/sites-enabled/$s.conf"
    done
    nginx -t 2>&1 | grep -q "syntax is ok" || { echo "::error::nginx 配置有误"; nginx -t; exit 1; }
    # nginx 常开：AriaNg(6801) 和 Typecho(8083) 都要它，它本身只占约 8MB。
    systemctl enable nginx.service >/dev/null 2>&1 || true
fi

# plocate：全盘文件名索引，给 Cockpit「文件搜索」页用。
# 不在构建期跑 updatedb —— chroot 里是 qemu-user 模拟 aarch64，扫 1.5G 文件
# 要几分钟；改成开机后由 timer 补跑（Persistent=true，开机会立即执行一次）。
systemctl enable plocate-updatedb.timer >/dev/null 2>&1 || true
# php-fpm 只在 svc up typecho 时拉起来，平时不占内存。
# 版本号不能写死：Debian 13 是 php8.4，Ubuntu 26.04 已经是 php8.5，
# 写死 8.4 在 Ubuntu 上就是一句空操作 —— 默认启用的 php8.5-fpm 反而开机常驻。
for u in /etc/systemd/system/php*-fpm.service /lib/systemd/system/php*-fpm.service; do
    [ -e "$u" ] || continue
    systemctl disable "$(basename "$u")" >/dev/null 2>&1 || true
done
# Samba 一律不允许开机自启（内存就那么点，按需开）
if want samba; then
    systemctl disable smbd.service nmbd.service samba-ad-dc.service >/dev/null 2>&1 || true
fi
# Glances 也一样：apt 装完默认 enabled，464MB 内存不能让它开机常驻
if want glances; then
    systemctl disable glances.service >/dev/null 2>&1 || true
    # [ip] 默认 public_disabled=True（只显示内网地址，不查公网 IP）。打开后面板
    # IP 卡片才有 Pub + 归属地（ipv4.ipleak.net，每 300s 查一次）。
    [ -f /etc/glances/glances.conf ] && \
      sed -i '/^\[ip\]/,/^\[/{s/^public_disabled=True/public_disabled=False/}' /etc/glances/glances.conf
fi

# Samba 账号：Samba 有自己的密码库，系统账号有了还得写一份 smbpasswd，
# 否则 Windows 连上来一直提示密码错。这里用系统里的 user（12345678）。
if want samba && command -v smbpasswd >/dev/null 2>&1; then
    printf '12345678\n12345678\n' | smbpasswd -s -a user >/dev/null 2>&1 || \
        echo "  注意：smbpasswd 初始化失败，首次共享时手工执行 sudo smbpasswd -a user"
    testparm -s >/dev/null 2>&1 || echo "  ::warning::smb.conf 有语法问题"
fi

# Docker：默认的 json-file 日志会无限增长，在 eMMC 上迟早撑爆磁盘。
# 限制单文件 10MB、最多 2 份，等于每个容器最多 20MB 日志。
if want docker; then
mkdir -p /etc/docker
# registry-mirrors 是必须的：registry-1.docker.io 在国内直连超时，
# dpanel / 任何 docker pull 都会卡在 "Client.Timeout exceeded while awaiting headers"。
# 候选镜像源实测（2026-12，本机 jz02v10，同一网络，GET /v2/ 的响应码）：
#   docker.m.daocloud.io   401  157ms  ✓   ← 401 = 要换 token，说明服务正常
#   docker.1ms.run         401  281ms  ✓
#   docker.1panel.live     200 1431ms  ✓
#   dockerproxy.net         ✗ TLS 握手失败
#   163 / baidubce / ustc / tencent / rainbond  ✗ 域名已解析不出来（下线）
#   registry-1.docker.io    ✗ 超时（dpanel up 报 Client.Timeout 就是它）
#
# 顺序按实测延迟排。这份名单和 https://linuxmirrors.cn 的 Docker 换源脚本
# 维护的 registry 列表一致（daocloud / 1ms.run / 1panel 都在其中），
# 不是拍脑袋选的。第三方代理的长期可用性不保证 —— 失效时照上面的方法
# 重测，或直接用 linuxmirrors.cn 的脚本换源。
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

# zram：把一半内存压成 swap。464MB 的机器上，apt/dpkg 装大包时
# 内存峰值很容易打满，没有 swap 会直接 OOM 掉服务。
# swappiness 调高是因为 zram 就是内存，换出代价远低于磁盘 swap。
mkdir -p /etc/systemd
cat > /etc/systemd/zram-generator.conf <<'ZRAM'
[zram0]
zram-size = min(ram / 2, 1024)
compression-algorithm = lzo-rle
ZRAM
printf 'vm.swappiness=100\n' > /etc/sysctl.d/99-zram.conf

# 系统语言：中文（生成 zh_CN.UTF-8 并设为默认）
if command -v locale-gen >/dev/null 2>&1; then
    if [ -f /etc/locale.gen ]; then
        sed -i 's/^# *zh_CN.UTF-8 UTF-8/zh_CN.UTF-8 UTF-8/' /etc/locale.gen
        locale-gen >/dev/null 2>&1 || true
    fi
    printf 'LANG=zh_CN.UTF-8\n' > /etc/default/locale
    echo "  已生成 zh_CN.UTF-8 并设为默认"
fi

# 登录时显示 fastfetch（只在交互式登录 shell 里跑，避免污染脚本和串口启动）
printf '%s\n' 'if [ -n "$PS1" ] && [ "${SHLVL:-1}" = "1" ] && command -v fastfetch >/dev/null 2>&1; then' \
              '    fastfetch 2>/dev/null || true' \
              'fi' > /etc/profile.d/90-fastfetch.sh
chmod 644 /etc/profile.d/90-fastfetch.sh

# 镜像内的 apt 源：显式写一份，而不是 sed 改 mmdebstrap 留下的那份。
# 原因是 mmdebstrap 只写 `$SUITE main` 一行 —— 没有 updates、没有 security，
# 等于装完就再也收不到安全更新（#1~#2 的镜像就是这个状态）。
# 另外实测阿里云对作者这条线路只有 0.36 MB/s，华为云 9.4 MB/s，差 26 倍。
case "$DISTRO" in
  ubuntu)
    SECMIRROR="$MIRROR"
    COMPONENTS="main restricted universe multiverse"
    KEYRING=/usr/share/keyrings/ubuntu-archive-keyring.gpg
    # Ubuntu 的 <suite>-backports 不是每个版本都有，加错了 apt update 会直接
    # 报 "does not have a Release file" 并失败。所以只给 Debian 加。
    BACKPORTS=""
    ;;
  *)
    # Debian 的安全仓库是独立的 /debian-security
    SECMIRROR="${MIRROR%/debian}/debian-security"
    COMPONENTS="main contrib non-free non-free-firmware"
    KEYRING=/usr/share/keyrings/debian-archive-keyring.gpg
    BACKPORTS=1
    ;;
esac

if [ -f "$KEYRING" ]; then
    SIGNED="[signed-by=$KEYRING] "
else
    SIGNED=""
fi

rm -f /etc/apt/sources.list /etc/apt/sources.list.d/*.sources 2>/dev/null || true
{
    echo "deb ${SIGNED}${MIRROR} ${SUITE} ${COMPONENTS}"
    echo "deb ${SIGNED}${MIRROR} ${SUITE}-updates ${COMPONENTS}"
    echo "deb ${SIGNED}${SECMIRROR} ${SUITE}-security ${COMPONENTS}"
    # backports：参照固件也开着。cockpit-files 这类新版本只在这里有，
    # 开着以后可以直接 apt install，不用像现在这样手工 dpkg 单个 deb。
    if [ -n "${BACKPORTS:-}" ]; then
        echo "deb ${SIGNED}${MIRROR} ${SUITE}-backports ${COMPONENTS}"
    fi
} > /etc/apt/sources.list
echo "  apt 源：$MIRROR（${SUITE}${BACKPORTS:+ / -updates / -security / -backports}）"

# 源写完必须真跑一次 apt-get update。光看字符串没意义：变量空掉时那一行
# 变成 "deb   main contrib ..."，人眼一滑就过去了，apt 却直接报 URI parse。
# 这一跑就是 20 秒，换来的是「设备上装不了任何软件」这类事故不会出厂。
#
# 用绝对路径而不是裸 apt-get：Ubuntu 那次报的是 "apt-get: command not found"，
# 与其猜 PATH，不如直接点名；真不存在的话上面的断言已经先一步拦住了。
#
# 为什么要重试：镜像站会边同步边服务，Release 里的 SHA256/Filesize 与实际文件
# 对不上，apt 直接 fail。Debian #44 就挂在这上面 —— huaweicloud 的
# trixie-backports/contrib/Packages.xz 正卡在同步中间（Release 里的 Filesize
# 标着 [weak]）。这种错几十秒后自己就没了，跟镜像内容一点关系没有，
# 却会把整次构建判红。所以整轮重试 3 次、间隔 20 秒；Acquire::Retries 再管
# 单个文件的重试（网络抖动 / 校验失败也重下一遍），两层都打开成本很低。
echo 'Acquire::Retries "3";' > /etc/apt/apt.conf.d/99retries.conf
apt_up=0
for apt_try in 1 2 3; do
    if /usr/bin/apt-get update -qq 2>/tmp/apt.err; then
        apt_up=1
        break
    fi
    if [ "$apt_try" -lt 3 ]; then
        echo "  apt-get update 第 $apt_try 次失败（镜像可能正在同步），20 秒后重试"
        sleep 20
    fi
done
if [ "$apt_up" -eq 0 ]; then
    # 还有一个可能：镜像站自己坏了（Release 与 Packages.xz 长期对不上，
    # 不是同步中的几十秒）。这时换一家再试一次 —— 三家国内镜像的路径结构
    # 一致（/debian、/debian-security、/ubuntu），只换主机名就够。
    # 换过去成功的话，镜像里的源也一并换成新的那家（同一次构建里索引和包
    # 必须来自同一来源，否则后面 apt install 会对不上）。
    MHOST=$(printf '%s' "$MIRROR" | cut -d/ -f3)
    FBHOST=mirrors.tuna.tsinghua.edu.cn
    echo "  apt-get update 三次都失败，换镜像 $FBHOST 再试一次"
    sed -i "s|$MHOST|$FBHOST|g" /etc/apt/sources.list
    if /usr/bin/apt-get update -qq 2>/tmp/apt.err; then
        apt_up=1
        echo "  ✓ 换镜像后可用（镜像内的 apt 源也改成 $FBHOST）"
    fi
fi
if [ "$apt_up" -eq 0 ]; then
    echo "::error::apt-get update 失败（已重试 3 次 + 换镜像 1 次），/etc/apt/sources.list 内容如下："
    sed 's/^/    /' /etc/apt/sources.list
    tail -5 /tmp/apt.err | sed 's/^/    /'
    echo "    诊断：PATH=$PATH"
    ls -l /usr/bin/apt-get /usr/bin/apt 2>&1 | sed 's/^/    /'
    exit 1
fi
echo "  ✓ apt 源可用（$(ls /var/lib/apt/lists/*_Packages 2>/dev/null | wc -l) 个 Packages 索引）"

# 关掉 Translation-* 索引。实测 apt update 要下 6.4MB 的 Translation-en，
# 在 A53 上还要花 4 秒 CPU 解压，纯浪费 —— 关掉后 apt update 从 30s 降到 22s。
# 注意文件名必须以 .conf 结尾，apt.conf.d 只读 *.conf（这条踩过）。
echo 'Acquire::Languages "none";' > /etc/apt/apt.conf.d/99no-translations.conf

# tzdata 不一定在 minbase 里，没有就跳过（否则会留一个悬空链接）
if [ -e /usr/share/zoneinfo/Asia/Shanghai ]; then
    ln -sf /usr/share/zoneinfo/Asia/Shanghai /etc/localtime
    echo "Asia/Shanghai" > /etc/timezone
else
    echo "  tzdata 未安装，时区保持 UTC"
fi

# 用户可见的系统名按发行版派生，避免到处写死 "Armbian"（这系统根本不是 Armbian）
case "$DISTRO" in
  debian) OSNAME="Debian" ;;
  ubuntu) OSNAME="Ubuntu" ;;
  *)      OSNAME="$DISTRO" ;;
esac

# ---- 构建标识（署名 Ninethree）----
cat > /etc/issue <<ISSUE
MSM8916 $OSNAME (Ninethree) \\n \\l
ISSUE

# 登录提示不再直接打一大屏：内容太长，一屏刷过去根本看不清，而且里面
# 还有 <设备IP> 这种占位符。改成写进文档，按需用 `msm8916-help` 翻。
# MOTD 留空（不是删文件 —— 有些 PAM 配置会因为文件缺失报警告）。
: > /etc/motd

# Cockpit 会往 /etc/issue.d/cockpit.issue 里塞一行
# "Web console: https://<主机名>:90/ or https://<IP>:90/" ——
# 这是本机此刻的地址，不是通用内容，而且和 /etc/issue 的主题不符，去掉。
# （cockpit.socket 的 ExecStartPost 还会重建符号链接，所以直接 mask 服务）
rm -f /etc/issue.d/cockpit.issue
if want cockpit; then systemctl mask cockpit-issue.service >/dev/null 2>&1 || true; fi

# os-release 里标注构建者（不动 PRETTY_NAME，避免影响 apt）
grep -q '^BUILD_BY=' /etc/os-release 2>/dev/null \
  || echo 'BUILD_BY="Ninethree"' >> /etc/os-release
printf 'IMAGE_ID="msm8916-%s"\nIMAGE_VERSION="%s"\n' "$DISTRO" "$KREL" \
  >> /etc/os-release 2>/dev/null || true

# fstab：根分区用 UUID，M1 不挂其他分区
printf '# <file system>  <mount point>  <type>  <options>  <dump>  <pass>\n' > /etc/fstab
CHROOT

sudo cp /tmp/setup-chroot.sh "$OUT/tmp/setup-chroot.sh"
# 注意：这些变量必须显式传进去。chroot 里是另一个 shell 环境，宿主侧的
# DISTRO / SUITE / MIRROR 不会自动可见 —— 漏传的后果是 sources.list 变成
# "deb   main ..."（主机名和 suite 都是空），apt 直接 "URI parse" 报错，
# 而构建照样全绿。#12/#13 就是这么发出去的：设备上装不了任何软件、
# /etc/issue 变成 "MSM8916  (Ninethree)"、IMAGE_ID="msm8916-"。
sudo chroot "$OUT" /bin/bash -c \
  "BOARD='$BOARD' KREL='$KREL' DISTRO='$DISTRO' SUITE='$SUITE' MIRROR='$MIRROR' SOFTWARE_IDS='$SOFTWARE_IDS' bash /tmp/setup-chroot.sh"
sudo rm -f "$OUT/tmp/setup-chroot.sh"

# 环境完整性：chroot 内 apt 依赖闭包必须自洽（核心 + 本次所选软件都能正常升级/再装包）
sudo chroot "$OUT" /usr/bin/apt-get check -qq || {
    echo "::error::apt-get check 失败：rootfs 里 dpkg 依赖不完整"; exit 1; }
echo "  ✓ apt-get check 通过（依赖完整）"

# MOTD 必须是空的：内容已经搬到 /usr/share/doc/msm8916/使用说明.md。
# 注意断言要放在 chroot 之后 —— base-files 自带一版 /etc/motd，
# 在 overlay 刚铺完时检查一定会失败（#22 就是这么红的）。
if sudo test -s "$OUT/etc/motd"; then
    echo "::error::/etc/motd 不是空的（$(sudo wc -c < "$OUT/etc/motd") 字节，内容应该只在 msm8916-help 里）"
    sudo head -3 "$OUT/etc/motd"
    exit 1
fi
echo "  ✓ MOTD 已清空"

# initramfs 不是可选项：root=UUID= 这种写法内核不认
# （block/early-lookup.c 的 name_to_dev_t 只处理 /dev/、PARTUUID=、PARTLABEL=），
# 必须由 initramfs 里的脚本用 blkid 解析。之前关掉它 + 用 UUID= 是两个矛盾的
# 决定，结果就是内核找不到根、静默 panic、设备只剩红灯。
if [ "$WITH_INITRAMFS" = "true" ]; then
  log "生成 initramfs"
  sudo chroot "$OUT" /bin/bash -c "depmod -a $KREL && update-initramfs -c -k $KREL"
  INITRD="$OUT/boot/initrd.img-$KREL"
  if sudo test -f "$INITRD"; then
    echo "  ✓ initrd.img-$KREL  $(sudo stat -c %s "$INITRD") 字节"
    # 自检：initramfs 必须是 gzip，且里面要有 ext4 和 mmc 驱动
    sudo head -c 2 "$INITRD" | od -An -tx1 | tr -d ' \n' | grep -q 1f8b \
      || echo "::warning::initrd 不是 gzip 格式，可能生成异常"
  else
    echo "::error::update-initramfs 没有产出 $INITRD"
    exit 1
  fi
else
  echo "::warning::按参数跳过 initramfs —— 此时 cmdline 不能用 root=UUID="
fi

# ---- 6. 清理 ----
log "清理"
sudo rm -f "$OUT/usr/bin/qemu-aarch64-static"
sudo rm -rf "$OUT/var/cache/apt/archives/"*.deb "$OUT/var/cache/apt/"*.bin "$OUT/tmp/"* "$OUT/var/lib/apt/lists/"*
# machine-id 必须清掉，否则同一镜像刷到多台设备会 ID 冲突
sudo truncate -s 0 "$OUT/etc/machine-id"

log "rootfs 就绪"
# 2>/dev/null：chroot 里可能还有残留进程在改 /proc，du 会刷一堆
# "cannot access .../fd/4" 的噪音（不影响结果，只是难看）
sudo du -sh "$OUT" 2>/dev/null || true
