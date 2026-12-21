# Arch Linux ARM 支线（PoC）：包映射与改造点清单

> 状态：PoC 已打通构建并接入 Release 发布（tag `MSM8916-Arch-<run_number>`）。范围限定为
> **jz02v10 单机型**、**只支持原生 arm64 runner**。与主线共用 `config/software.conf`
> 软件清单与 `software` 可选软件输入（见第 6 节）；本支线主体仍是新增独立文件，只对共用
> 文件做向后兼容的增量修改（见「对主线的增量改动」）。

## 1. 事实基线

- 上游 rootfs：`ArchLinuxARM-aarch64-latest.tar.gz`（约 829 MB，tarball 自带
  165 个包、`linux-aarch64 7.1.6`、linux-firmware 全家桶、man/doc/内核 dtbs）。
- 构建时下到的仓库快照（tuna `archlinuxarm/aarch64`）：`systemd 262.2`、`glibc 2.43`、
  `python 3.14.10`、`docker 29.10.2`、`cockpit 350`、`samba 4.25`、`nginx 1.30.9`、
  `php 8.5.13`、`glances 4.5.9`。Arch 是滚动发行版，版本随构建日期变。
- Arch 布局：`/usr/sbin -> bin`、`/lib -> usr/lib`（merged-usr）；Python 包在
  `/usr/lib/python3.14/site-packages`（不是 Debian 的 `dist-packages`）。
- Arch 仓库里的 `glances` 自带编译好的 Web UI（`outputs/static/public`），
  且 4.5.9 的 `ip` 插件已不再依赖 netifaces（不再需要 netifaces2 补丁）。

## 2. 包映射（Debian/Ubuntu → Arch Linux ARM）

状态：`✓` = 同名/直接安装，`→` = 改名，`内置` = Arch 主包已包含，`—` = 暂不支持。

| Debian / Ubuntu 包 | Arch 包 | 说明 |
| --- | --- | --- |
| apt / dpkg | —（pacman 自带） | bootstrap 换成 ALARM tarball，不使用 apt |
| systemd / systemd-sysv / udev | systemd / systemd-sysvcompat | tarball 已含 |
| locales | glibc | Arch 用 `locale-gen` + `/etc/locale.conf` |
| passwd | shadow | `useradd`/`chpasswd` 在 shadow 里 |
| initramfs-tools | mkinitcpio | initrd 路径仍产出 `/boot/initrd.img-<KREL>` |
| rfkill | util-linux | Arch 无独立 rfkill 包 |
| systemd-timesyncd | systemd（内置） | 单元随 systemd 提供 |
| openssh-server | openssh | 单元名是 `sshd.service`（不是 `ssh.service`） |
| iproute2 / iputils-ping | iproute2 / iputils ✓ | |
| kmod / usbutils / e2fsprogs | ✓ | |
| sudo / ca-certificates / less / nano | ✓ | Arch 用 `wheel` 组，不建 `sudo` 组 |
| procps / psmisc / sysfsutils / ethtool / net-tools | procps-ng / psmisc / sysfsutils / ethtool / net-tools | |
| network-manager | networkmanager | 单元/配置路径一致 |
| dnsmasq-base / wpasupplicant / iw / wireless-regdb / hostapd | dnsmasq / wpa_supplicant / iw / wireless-regdb / hostapd | |
| fastfetch / curl / wget / rsync / htop | ✓ | |
| btop / cmatrix | btop / cmatrix | Debian main、Ubuntu universe 与 Arch extra 都有同名包 |
| yazi（文件管理器） | —（静态包） | 三个发行版源里都没有；两条支线统一从 GitHub 拉 `v26.9.1` 的 `aarch64-unknown-linux-musl` 静态包，装到 `/usr/local/bin/{yazi,ya}` |
| chafa / 7zip / poppler-utils / jq / resvg | chafa / 7zip / poppler / jq / resvg | yazi 的预览依赖（无图形协议终端字符图兜底、压缩包、PDF、JSON、SVG）；Arch 的 `poppler` 自带 `pdftoppm`，`7zip` 提供 `/usr/bin/7z` |
| modemmanager | modemmanager | |
| libqmi-utils / libmbim-utils | libqmi / libmbim | 工具可能少于 Debian 的 -utils 包 |
| rmtfs / qrtr-tools | — | ALARM core/extra 没有对应包；4G 相关服务跳过 |
| systemd-zram-generator | zram-generator | 配置文件路径同为 `/etc/systemd/zram-generator.conf` |
| docker.io | docker | Arch `docker` 已含 CLI |
| docker-cli | 内置（docker） | |
| docker-compose / docker-compose-v2 | docker-compose | |
| （无） | containerd | Arch `docker.service` 需要 `containerd.service` |
| cockpit | cockpit | 主包已含 systemd / networkmanager 模块 |
| cockpit-system | 内置（cockpit） | Arch 不拆子包 |
| cockpit-networkmanager | 内置（cockpit） | |
| cockpit-storaged | cockpit-storaged | |
| cockpit-sosreport | — | Arch 没有对应包（不影响主功能） |
| cockpit-files | cockpit-files | 包存在，装到 `/usr/share/cockpit/files` |
| samba / samba-common-bin | samba | 单元名是 `smb.service`/`nmb.service`（不是 `smbd`/`nmbd`） |
| aria2 / qbittorrent-nox / syncthing / nginx | ✓ | |
| php-fpm | php-fpm | 单元名不带版本：`php-fpm.service` |
| php-sqlite3 / php-mbstring / php-curl / php-xml | 内置（php） | Arch 把多数扩展编进主包，无同名独立包 |
| php-gd | php-gd | 单独包 |
| unzip / zip / file / tree / ncdu / zstd / tmux | ✓ | |
| vim-tiny | vim | Arch 无 vim-tiny；`/usr/bin/vim` 可用 |
| nftables | nftables | |
| etherwake | wol | 命令名不同；arch overlay 放一个 `etherwake` 包装脚本 |
| exfat-fuse | — | ALARM 只有 `exfatprogs`（依赖内核 exfat 模块，本机内核没有）；PoC 暂不支持 exFAT 挂载 |
| ntfs-3g | ntfs-3g | |
| plocate | plocate | |
| glances / python3-jinja2 | glances / python-jinja | Arch glances 4.5.9 自带 Web UI，不需要 PyPI 补文件 |
| bluez（蓝牙用户态） | bluez / bluez-utils | Arch 拆分 daemon 与 CLI 工具；默认 `bluetooth.service` 同样禁用，`bluetooth-mode on` 开启 |
| （新增） | venus 固件 | 与主线同一份 `firmware/venus/venus.mbn`，复制到 `/lib/firmware/qcom/venus-1.8/` |
| （额外） | iptables / tzdata | 默认 nft 后端；时区数据 |

## 3. 改造点清单

| 环节 | 现状（Debian/Ubuntu） | Arch 支线做法 | 状态 |
| --- | --- | --- | --- |
| bootstrap | `mmdebstrap` + 包名预检 | 下载 ALARM tarball 解包到 `$OUT`；`pacman-key --init/--populate archlinuxarm` | 已实现 |
| 包源 | 写 Debian/Ubuntu sources.list + keyring | `/etc/pacman.d/mirrorlist` 多源：官方 `mirror.archlinuxarm.org` 第一 + tuna/ustc/bfsu 兜底；tarball 走 `os.archlinuxarm.org`；chroot 内写公共 DNS（ALARM 的 `/etc/resolv.conf` 是软链，删掉后写真实文件）；删 `var/cache/pacman/pkg` | 已实现 |
| 裁剪 | dpkg `path-exclude` + 事后删 man/doc | pacman.conf 加 `NoExtract`（man/doc/info）+ 删除自带内核/固件/启动文件 | 已实现 |
| 内核 | 直接覆盖模块/启动文件 | 移除 tarball 的 `linux-aarch64`、`linux-firmware-*`、`/boot/*`、`/usr/lib/modules/*` 后再铺本项目内核与 WCNSS 固件 | 已实现 |
| initramfs | `update-initramfs -c -k <KREL>` | 写最小 `/etc/mkinitcpio.conf`（base/udev/modconf/block/filesystems/fsck），`mkinitcpio -k <KREL> -z gzip -g /boot/initrd.img-<KREL>`；产物是「未压缩 early CPIO 头 + gzip 主体」，头字节 070701 不代表没压缩；生成的 initrd 需 `chmod 644`（mkinitcpio 默认 0600，mkbootimg 用普通用户读） | 已实现 |
| 账号 | `useradd -G sudo`，`/usr/sbin/nologin` | Arch 用 `wheel`；nologin 用 `/usr/bin/nologin`；`/etc/sudoers.d/user` 不变 | 已实现 |
| SSH | `systemctl enable ssh` | `systemctl enable sshd.service` | 已实现 |
| Nginx | Debian 包提供 `sites-available/sites-enabled`、`snippets/fastcgi-php.conf`，用户 `www-data` | arch overlay 自带 `/etc/nginx/nginx.conf`（`user http;` + include sites-enabled）与 `typecho.conf`（内联 fastcgi 参数）；`/srv/typecho` 属主 `http:http` | 已实现 |
| PHP-FPM | 按发行版探测 `php8.x-fpm.sock` | Arch 固定 `/run/php-fpm/php-fpm.sock`、单元 `php-fpm.service`；共用 `svc` 的 `php_fpm_unit()` 做兼容扩展 | 已实现 |
| Samba | `smbd.service`/`nmbd.service` | 共用 `svc` 增加 `smbd→smb`、`nmbd→nmb` 的回退解析（仅当原单元不存在时） | 已实现 |
| Glances | drop-in 覆盖 `-s` 单元 + sed 打开公网 IP；补 PyPI 前端 + netifaces2 | Arch `glances.service` 自带 `EnvironmentFile=/etc/conf.d/glances`，overlay 提供空的该文件；Web UI 由包自带；4.5.9 无需 netifaces2 | 已实现 |
| 时区/语言 | `/etc/default/locale`、`/etc/timezone` | `/etc/locale.conf`（`zh_CN.UTF-8`）+ `locale-gen`；`/etc/localtime` 软链 | 已实现 |
| WOL | 调 `etherwake` | arch overlay 提供 `/usr/local/bin/etherwake` → `exec wol "$@"` | 已实现 |
| Docker | 禁用 docker/containerd | 同样禁用 `docker.service docker.socket containerd.service`；配置 `daemon.json` 不变 | 已实现 |
| 4G/rmtfs | 启用 rmtfs | 无 rmtfs 包，`systemctl enable` 容错跳过；ModemManager 保留 | 已知差异 |
| 备份恢复 | `dpkg --get-selections` / apt 还原 | 共用脚本在 Arch 上自动退化为「只备份文件，不还原包列表」；文档注明 | 已知限制 |
| 文档/help | 写 Debian/Ubuntu 命令（apt 等） | 使用说明仍是主线内容；PoC 在本文档写 Arch 差异，不改共用使用说明 | 已知限制 |
| 工作流 | `build-debian.yml` / `build-ubuntu.yml` 走 `build-image.yml` | 新增独立 `build-arch.yml`（复用同一 kernel cache key；`publish` job 发布到 Release，tag `MSM8916-Arch-<run_number>`，`upload` 输入可关；`software` 输入透传，同主线） | 已实现 |
| GPU | 主线选择性装 Mesa freedreno + 固件 + modprobe | `want gpu` 时同主线复制 `a300_pm4/pfp.fw`、断言 `find usr/lib -name kgsl_dri.so` 与 `libEGL.so.1`/`libGLESv2.so.2`；包为 `mesa libdrm mesa-utils` | 已实现 |
| 可选软件 | `software` 输入选 ID | `build-rootfs-arch.sh` 解析 `SOFTWARE_IDS`/`want`，`pacman` 包与静态二进制、nginx/docker/glances 配置均按选择安装；末尾 `pacman -Dk` 断言依赖完整 | 已实现 |
| 镜像说明 | `assemble-image.sh` 默认写 Debian | 给 `assemble-image.sh` 加 `arch` 分支（OS/Label/Docker 文案），Debian/Ubuntu 分支保持原样 | 已实现 |

## 4. 对主线的增量改动（必须保持 Debian/Ubuntu 行为不变）

1. `scripts/overlay/common/usr/local/bin/svc`
   - `php_fpm_unit()` 正则 `^php[0-9.]+-fpm\.service$` 扩成可匹配 `php-fpm.service`；
     回退默认从 `php8.4-fpm.service` 改为先用已探测到的单元，找不到时返回 `php-fpm.service`。
   - `unit_of()` 增加 samba 单元回退：`smbd.service → smb.service`、`nmbd.service → nmb.service`
     （仅当原单元 `systemctl cat` 不存在时）。
2. `scripts/assemble-image.sh`
   - `DISTRO=arch` 时 INFO 的发行版标识写 `Arch Linux ARM` / `Arch 官方`；其他 distro 不进入新分支。

新增文件：

- `scripts/build-rootfs-arch.sh`
- `scripts/overlay/distro/arch/etc/nginx/nginx.conf`
- `scripts/overlay/distro/arch/etc/nginx/sites-available/typecho.conf`
- `scripts/overlay/distro/arch/etc/conf.d/glances`
- `scripts/overlay/distro/arch/usr/local/bin/etherwake`
- `.github/workflows/build-arch.yml`

## 5. PoC 验收标准与已知限制

验收：

- `Build_MSM8916_Arch` 在 `ubuntu-24.04-arm` 上完成 rootfs 制作 + 镜像组装；
- 产出 `rootfs-msm8916-arch-rolling-jz02v10.img.zst` 与 `boot-msm8916-arch-rolling-jz02v10.img`；
- 镜像内存在 `/boot/Image.gz`、`/boot/dtb/msm8916-thwc-jz02v10.dtb`、`/boot/initrd.img-<KREL>`、
  `/usr/bin/pacman`、`/etc/systemd/system/...` 等断言通过。

验收状态（2026-12-17）：`Build_MSM8916_Arch #7`（run 50003001193）与 `#8`（run 50003580054，提交 `5b611d6`）成功。
artifact `image-arch-rolling-jz02v10`（约 694MB，zip）：`rootfs-...img.zst` 642MB、`boot-...img` 22.2MB
（kernel 8.26MB 含 dtb + ramdisk 13.9MB）、`INFO.txt`、sha256；rootfs 2.5GB；pacman 装 279 包。
`publish` job 已接入 Release（tag `MSM8916-Arch-<run_number>`）；真机（fastboot flash 后启动）尚未验证。

已知限制（PoC 阶段接受）：

- 仅 `jz02v10`、仅原生 arm64 runner；其他机型/x86 未适配。
- Arch 为滚动发行版，每次构建拉当天最新包，构建结果不可复现；未实机验证。
- 4G 的 `rmtfs`/`qrtr-tools`、exFAT 挂载暂不支持；`msm8916-backup/restore` 的 apt 包清单在 Arch 上不生效。
- 使用说明/MOTD/help 仍沿用主线内容（apt 命令等），后续再按发行版分叉文档。
- Release 产物命名与主线一致为 prerelease；`upload=false` 时只上传 artifact 不发布。

## 6. 软件清单与可选软件（`software` 输入）

Arch 支线与主线（Debian / Ubuntu）**共用**唯一来源 `config/software.conf` 与
`scripts/software.py`：每项 8 列 `id|默认|分类|名称|Debian 包|Ubuntu 包(=同 Debian)|
Arch 包|说明`，共 18 项。默认只装核心 4 项 `base`、`gpu`、`cli`、`docker`；其余 14 项
（`cockpit`、`glances`、`samba`、`aria2`、`qbittorrent`、`syncthing`、`typecho`、`dufs`、
`filebrowser`、`cloudflared`、`frpc`、`mihomo`、`simadmin`、`fn-knock`）为可选。

- 构建入口 `Build_MSM8916_Arch` 的 `software` 输入：`default`（核心）/ `all`（全部）/
  逗号分隔 ID（核心 + 指定可选，如 `cockpit,samba,glances`）。
- `scripts/build-rootfs-arch.sh` 用 `software.py --distro arch --selection "$SOFTWARE" --shell`
  得到 `SOFTWARE_PKGS` / `SOFTWARE_IDS` / `SOFTWARE_NAMES`；`PKGS_ARCH` 由清单生成，静态
  二进制（yazi/ya、ouch、dufs、cloudflared、frpc、mihomo、filebrowser、aria2+AriaNg、
  typecho、simadmin、fn-knock）与 nginx/docker/glances 的配置只在 `want <id>` 时安装。
- 未选软件的自写命令/页面（`cf-tunnel`、`/usr/share/cockpit`）在 overlay 后清理；服务单元带
  `ConditionPathExists`，`svc list`/`json` 只列二进制存在的服务；蓝牙默认禁用。
- Arch 包列全部经华为云 Arch Linux ARM 索引预检（核心 + 可选合计 91 个包，新增 bluez/bluez-utils
  与 Venus 固件后待下次构建重验）；工具名差异
  （如 `fd`、`poppler`、`wol`）见上表。构建末尾 `sudo chroot "$OUT" pacman -Dk` 校验依赖完整。
- 镜像 `*.INFO.txt` 的「软件选择 / 包含软件 / 可选服务」跟随所选 ID 生成。
- 说明：主线与 Arch 的 `overlay` 模板（`svc` 表、nginx 站点、modprobe/modules-load 等）
  始终打包，未选的软件只是不装包，以后手动装包可直接沿用配置。
