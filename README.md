# MSM8916-Linux-Actions

面向高通 msm8916（OpenStick 系列 4G 棒）的 Debian / Ubuntu 服务器镜像，另有 Arch Linux ARM 实验支线（仅 `jz02v10`）。产物为 rootfs ext4 镜像 + boot 镜像，fastboot 直接刷入。

## 固件内容

默认核心（`software=default`）= `base` + `gpu` + `cli` + `docker`，刷完即有：

- USB 网卡 `192.168.100.1` + USB 串口；支持 USB 主机模式与 WiFi 热点/NAT
- Docker + Compose + DPanel Lite（默认关闭，`docker-mode on` 开启）
- Adreno 306 离屏渲染 GPU（`/dev/dri/renderD128`）与 Venus 视频硬解/硬编（`/dev/video0`、`/dev/video1`），仅 `jz02v10`
- 蓝牙 bluez + `bluetooth-mode`（板载 WCN3620 / 外接 USB 适配器，默认关闭）
- 命令行：`yazi`/`ya`/`ouch`、`btop`、`cmatrix`、`git`、`fd`、`rg`、`fzf`、`zoxide`、`glow`、`vim`、`tmux`、`htop`、`ncdu` 等
- 磁盘自动扩容、zram、外接存储自动挂载、4G 用户态、完整 apt / pacman 源
- 系统账号 `root` / `12345678`、`user` / `12345678`；WiFi 热点 `MSM8916-Ninethree` / `12345678`

## 目标发行版

| 发行版 | suite | 说明 |
| --- | --- | --- |
| Debian 13 | `trixie` | stable |
| Ubuntu 26.04.1 LTS | `resolute` | LTS |
| Arch Linux ARM | `rolling` | 仅 `jz02v10` 实验支线 |

`Update_upstream_release` 工作流每周探测上游稳定版并更新 `config/distros.conf`。

## 软件清单与可选软件

清单来源 `config/software.conf`，共 18 项（4 核心 + 14 可选）。工作流 `software` 输入（Debian / Ubuntu / Arch 均支持）：

| 输入值 | 含义 |
| --- | --- |
| `default`（默认） | 核心：`base` + `gpu` + `cli` + `docker` |
| `all` | 全部 18 项 |
| `cockpit,samba,glances` | 核心 + 逗号分隔的指定可选 ID |

可选软件未被选中时不安装；未选软件的辅助命令与 Cockpit 自写页会被清理。所有服务默认不启动，用 `svc` 管理，`svc list` 只显示已安装的服务。构建结束会检查 apt / pacman 依赖完整性。

| ID | 默认 | 分类 | 软件 | Debian / Ubuntu 包 | Arch 包 | 说明 |
| --- | --- | --- | --- | --- | --- | --- |
| `base` | 是（核心） | 系统 | 基础系统与硬件支持 | `apt`, `systemd`, `systemd-sysv`, `udev`, `openssh-server`, `iproute2`, `iputils-ping`, `kmod`, `usbutils`, `e2fsprogs`, `sudo`, `ca-certificates`, `less`, `nano`, `procps`, `psmisc`, `sysfsutils`, `ethtool`, `net-tools`, `passwd`, `initramfs-tools`, `network-manager`, `dnsmasq-base`, `wpasupplicant`, `iw`, `wireless-regdb`, `rfkill`, `systemd-timesyncd`, `fastfetch`, `locales`, `modemmanager`, `libqmi-utils`, `libmbim-utils`, `rmtfs`, `systemd-zram-generator`, `curl`, `wget`, `rsync`, `htop`, `qrtr-tools`, `hostapd`, `nftables`, `iptables`, `etherwake`, `exfat-fuse`, `ntfs-3g`, `plocate`, `bluez` | `bash`, `coreutils`, `filesystem`, `findutils`, `grep`, `gawk`, `sed`, `tar`, `gzip`, `bzip2`, `xz`, `zstd`, `systemd`, `systemd-sysvcompat`, `sudo`, `openssh`, `ca-certificates`, `less`, `nano`, `procps-ng`, `psmisc`, `sysfsutils`, `ethtool`, `net-tools`, `shadow`, `iproute2`, `iputils`, `kmod`, `usbutils`, `e2fsprogs`, `util-linux`, `networkmanager`, `dnsmasq`, `wpa_supplicant`, `iw`, `wireless-regdb`, `hostapd`, `modemmanager`, `libqmi`, `libmbim`, `zram-generator`, `nftables`, `iptables`, `wol`, `ntfs-3g`, `plocate`, `curl`, `wget`, `rsync`, `htop`, `fastfetch`, `bluez`, `bluez-utils` | SSH、NetworkManager、USB 网卡/串口、WiFi 热点与中继、蓝牙用户态（bluez，默认关）、ModemManager/4G、zram、自动挂载用户态、apt/pacman 源 |
| `gpu` | 是（核心） | 硬件 | Adreno 306 GPU 离屏渲染（EGL/GLES） | `libgl1-mesa-dri`, `libegl1`, `libegl-mesa0`, `libgles2`, `libdrm-freedreno1`, `libgbm1`, `mesa-utils` | `mesa`, `libdrm`, `mesa-utils` | jz02v10 设备树启用 gpu 节点；内置 a300_pm4/pfp 固件；modprobe separate_gpu_kms=1 暴露 /dev/dri/renderD128；Mesa freedreno（kgsl_dri.so）与 eglinfo/glxinfo |
| `cockpit` | 否（可选） | 面板 | Cockpit 系统管理面板 | Debian: `cockpit`, `cockpit-system`, `cockpit-networkmanager`, `cockpit-storaged`<br>Ubuntu: `cockpit`, `cockpit-system`, `cockpit-networkmanager`, `cockpit-storaged`, `cockpit-files` | `cockpit`, `cockpit-files`, `cockpit-storaged` | :90，可选；含文件页（Debian 从 backports 补 cockpit-files）与自写 apps/search/ports/docker/temp/wol 六页 |
| `cli` | 是（核心） | 工具 | 命令行工具与终端应用 | `vim-tiny`, `tmux`, `file`, `tree`, `zip`, `unzip`, `ncdu`, `zstd`, `jq`, `btop`, `cmatrix`, `chafa`, `7zip`, `poppler-utils`, `resvg`, `git`, `fd-find`, `ripgrep`, `fzf`, `zoxide`, `glow` | `vim`, `tmux`, `file`, `tree`, `zip`, `unzip`, `ncdu`, `zstd`, `jq`, `btop`, `cmatrix`, `chafa`, `7zip`, `poppler`, `resvg`, `git`, `fd`, `ripgrep`, `fzf`, `zoxide`, `glow` | yazi/ya 与 ouch 静态二进制；vim、tmux、btop、cmatrix、fd、ripgrep、fzf、zoxide、glow、git 与 yazi 预览依赖（chafa/7z/pdftoppm/jq/resvg） |
| `glances` | 否（可选） | 监控 | Glances 系统监控面板 | `glances`, `python3-jinja2` | `glances`, `python-jinja` | :61208 Web 面板，含 IP/公网归属卡片；Debian/Ubuntu 自动补 Web UI 与 netifaces2 |
| `docker` | 是（核心） | 容器 | Docker + Compose + DPanel Lite | Debian: `docker.io`, `docker-cli`, `docker-compose`<br>Ubuntu: `docker.io`, `docker-compose-v2` | `docker`, `containerd`, `docker-compose`, `docker-buildx` | 核心；默认关闭，docker-mode on 开启；含 dpanel 脚本与国内镜像源配置 |
| `samba` | 否（可选） | 服务 | Samba 文件共享 | `samba`, `samba-common-bin` | `samba` | SMB/CIFS 共享 /srv/files，smbpasswd 初始化 user 账号 |
| `aria2` | 否（可选） | 服务 | aria2 下载引擎 + AriaNg | `aria2`, `nginx` | `aria2`, `nginx` | RPC :6800，AriaNg :6801 自动连本机 RPC |
| `qbittorrent` | 否（可选） | 服务 | qBittorrent BT 下载 | `qbittorrent-nox` | `qbittorrent-nox` | WebUI :8082，数据在 /var/lib/qbittorrent |
| `syncthing` | 否（可选） | 服务 | Syncthing 文件同步 | `syncthing` | `syncthing` | WebUI :8384，数据在 /var/lib/syncthing |
| `typecho` | 否（可选） | 博客 | Typecho 博客（Nginx + PHP） | `nginx`, `php-fpm`, `php-sqlite3`, `php-mbstring`, `php-curl`, `php-xml`, `php-gd` | `nginx`, `php`, `php-fpm`, `php-gd` | :8083，SQLite；PHP 套接字与版本在构建时按发行版生成 |
| `dufs` | 否（可选） | 文件 | dufs 文件服务器 | —（静态二进制/脚本） | —（静态二进制/脚本） | HTTP/WebDAV :5050，官方 aarch64 静态二进制，数据 /srv/files |
| `filebrowser` | 否（可选） | 文件 | FileBrowser 文件管理 | —（静态二进制/脚本） | —（静态二进制/脚本） | 中文文件管理 :8081，官方 aarch64 静态二进制 |
| `cloudflared` | 否（可选） | 隧道 | Cloudflare Tunnel | —（静态二进制/脚本） | —（静态二进制/脚本） | cloudflared.service，配置模板 /etc/cloudflared/tunnel.env.example |
| `frpc` | 否（可选） | 隧道 | frpc 内网穿透 | —（静态二进制/脚本） | —（静态二进制/脚本） | 官方 frp 静态二进制，配置 /etc/frp/frpc.toml |
| `mihomo` | 否（可选） | 代理 | mihomo 代理 + Zashboard 面板 | —（静态二进制/脚本） | —（静态二进制/脚本） | 代理 :7890，控制面板 :9090/ui，配置 /etc/mihomo |
| `simadmin` | 否（可选） | 面板 | SimAdmin 蜂窝管理 | —（静态二进制/脚本） | —（静态二进制/脚本） | SIM/eSIM、短信、蜂窝与 DDNS 面板 :3000，官方 aarch64 静态包 |
| `fn-knock` | 否（可选） | 网关 | fn-knock 安全网关 | —（静态二进制/脚本） | —（静态二进制/脚本） | 反代 + 认证 + WAF + 隧道，管理面板 :7991，业务入口 :7999 |

说明：`—` 表示无 apt/pacman 包，由构建脚本安装官方 aarch64 静态二进制；`aria2` / `typecho` 自动带 `nginx`；`docker` 附 DPanel Lite 脚本；Debian 的 `cockpit-files` 由 backports 补齐。

## 支持的机型

构建时选机型；`all` 会把全部机型各编一次。机型表在 `config/devices.conf`，设备树在 `dts/`。

| 机型 | 厂商 / 型号 | 设备树 | 说明 |
| --- | --- | --- | --- |
| `ufi001c` | Zhihe UFI001C | `msm8916-thwc-ufi001c` | 社区参考板，适配最充分 |
| `ufi001b` | Zhihe UFI001B | `msm8916-thwc-ufi001b` | 与 UFI001C 同系列，LED 极性不同 |
| `ufi003` | Zhihe UFI003 | `msm8916-thwc-ufi001c` | 复用 UFI001C 设备树 |
| `ufi103s` | Zhihe UFI103S | `msm8916-thwc-ufi001c` | 复用 UFI001C 设备树 |
| `qrzl903` | Zhihe QRZL903 | `msm8916-thwc-ufi001c` | 复用 UFI001C 设备树 |
| `w001` | Zhihe W001 | `msm8916-thwc-ufi001c` | 复用 UFI001C 设备树 |
| `jz02v10` | Zhihe JZ02V10 | `msm8916-thwc-jz02v10` | 主力验证机型 |
| `uz801` | YiMing UZ801 | `msm8916-yiming-uz801v3` | 影响面最广，V3.0 最稳 |
| `mf32` | XinXun MF32 | `msm8916-ufi-mf32` | 独立 dts |
| `mf601` | BenTeng MF601 | `msm8916-ufi-mf601` | dts 自包含 |
| `wf2` | XinXun WF2 | `msm8916-xinxun-wf2` | 基于 mifi.dtsi |
| `sp970v10` | GeXing SP970 V10 | `msm8916-gexing-sp970` | 与 V11 共用 dts |
| `sp970v11` | GeXing SP970 V11 | `msm8916-gexing-sp970` | 与 V10 共用 dts |

除 `jz02v10` 外，其余机型按同一套方案适配，未逐台实机验证。

## 刷机

### 全新设备：先解锁 fastboot

原厂 `jz02v10` 只有 9008（EDL）模式。首次刷机需先做 **9008 全分区备份 → 刷解锁版 aboot**，步骤见 [`flash/README.md`](flash/README.md)。解锁版 aboot 也可用 `Build_bootloader` 工作流自建。

### 刷入系统

已运行 Debian / Ubuntu 的设备：

```sh
systemctl reboot --reboot-argument=bootloader
fastboot devices                    # 看到序列号即进入 fastboot

fastboot flash boot lk2nd.img       # 引导器只需刷一次
zstd -d rootfs-msm8916-debian-trixie-jz02v10.img.zst
fastboot flash rootfs rootfs-msm8916-debian-trixie-jz02v10.img

# 重启约 30 秒后
ssh root@192.168.100.1
```

Arch 支线把 rootfs 文件名换成 `rootfs-msm8916-arch-rolling-jz02v10.img.zst` 即可。引导层在 boot / aboot 分区，重刷 rootfs 不影响它；`root=` 通过文件系统 UUID 挂载。

## 账号、地址与服务

| 项 | 地址 | 账号 / 说明 |
| --- | --- | --- |
| 系统账号 | `ssh root@192.168.100.1` | `root` / `12345678`、`user` / `12345678`（可 sudo），首次登录建议 `passwd` |
| USB 网卡 | 设备 `192.168.100.1` | 电脑从 `192.168.100.10-254` 自动取地址 |
| WiFi 热点 | SSID `MSM8916-Ninethree`，`192.168.101.1` | 密码 `12345678`，客户端 `192.168.101.10-100` |
| USB 串口 | 电脑上的 COM 口 | 网络故障时兜底 |
| USB 主机模式 | 从路由器 DHCP 取地址 | `usb-mode host` 切换 |

服务面板（不写协议时均为 `http://<设备IP>:端口`）：

| 服务 | 软件 ID | 地址 / 命令 | 使用说明 |
| --- | --- | --- | --- |
| Cockpit | `cockpit`（可选） | `https://<设备IP>:90` | 自签证书点「继续访问」，账号 root |
| DPanel | `docker`（核心） | `:8807` | 先 `docker-mode on`，再 `dpanel up / down / logs / update` |
| SimAdmin | `simadmin` | `:3000` | `svc up simadmin`，SIM / 短信 / DDNS |
| fn-knock | `fn-knock` | `:7991` | `svc up fn-knock`，安全网关 |
| Samba | `samba` | `\\<设备IP>\share` | `svc up samba`，user 账号，共享 `/srv/files` |
| dufs | `dufs` | `:5050` | `svc up dufs`，root，支持 WebDAV |
| FileBrowser | `filebrowser` | `:8081` | `svc up filebrowser`，admin，首次密码看日志 |
| AriaNg + aria2 | `aria2` | `:6801`（RPC `:6800`） | `svc up aria2`，打开 6801 自动连本机 RPC |
| qBittorrent | `qbittorrent` | `:8082` | `svc up qbittorrent`，首次密码看日志 |
| Syncthing | `syncthing` | `:8384` | `svc up syncthing`，目录 `/var/lib/syncthing` |
| Typecho | `typecho` | `:8083` | `svc up typecho`，首次打开按向导选 SQLite |
| mihomo | `mihomo` | `:9090/ui`（代理 `7890`） | `svc up mihomo`，secret 即 root 密码 |
| Glances | `glances` | `:61208` | `svc up glances`，CPU / 温度 / 内存 / IP 监控，免密 |
| Cloudflare Tunnel | `cloudflared` | 无面板 | `cf-tunnel set-token '<token>'`，模板 `/etc/cloudflared/tunnel.env.example` |
| frpc | `frpc` | 无面板 | `svc up frpc`，配置 `/etc/frp/frpc.toml` |
| Docker | `docker`（核心） | `docker` / `docker compose` | 默认关闭，`docker-mode on` 开启并自启 |

选 `cockpit` 时侧栏另带六页自写工具：应用、文件搜索、端口、Docker、温度、网络唤醒。

### `svc`

```sh
svc list              # 状态 / 自启 / 端口 / 说明
svc up qbittorrent    # 启动并设为自启（支持简写 svc up qb）
svc down qbittorrent  # 停止并取消自启
svc where dufs        # 程序 / 配置 / 数据路径
svc open filebrowser  # 访问地址与初始账号
svc logs mihomo       # 跟踪日志
```

### 常用命令

```sh
temp                            # 六路温度
wol add nas AA:BB:CC:DD:EE:FF   # 保存唤醒目标；wol nas 发包
fw status / on / keep / off     # 可选防火墙，默认关，90 秒不 keep 自动回滚
usb-mode host / device          # 切换主机 / 设备模式
wifi-mode ap / client           # 开热点 / 改用 nmtui 连路由器
wifi-relay set / on / off       # 热点照开，同时连上游路由器
docker-mode on / off            # 开 / 关 Docker，断电重启后保持
dpanel up / down / logs         # DPanel 面板
bluetooth-mode on / off / status # 开 / 关蓝牙并设置自启
msm8916-backup / -restore       # 重刷前后备份恢复
msm8916-help                    # 打开设备内使用说明
```

### Docker

Docker 随核心安装但默认关闭（`docker.service`、`docker.socket` 均不自启）：

```sh
docker-mode on        # 启动 + 开机自启
docker-mode off       # 停止 + 取消自启
docker-mode           # 查看状态与运行中的容器
dpanel up             # DPanel :8807，需要 Docker 已开启
```

1Panel、CasaOS 等第三方面板未预装，需在已安装 Docker 的基础上自行部署；464MB 内存一次只运行一个面板。

## 功能使用

### USB 主机模式

```sh
usb-mode              # 查看当前状态
usb-mode host         # 切主机模式，重启后保持
usb-mode device       # 切回设备模式
usb-mode host --temp  # 仅本次切换
```

支持 RTL8152/8153、CoreChip SR9900A/SR9700/SR9800、ASIX AX8817x/AX88179、SMSC 75xx/95xx 网卡，插入后 NetworkManager 自动建 DHCP 连接。供电约 500mA，大功率设备需接带供电扩展坞。主机模式下唯一入口是有线网口，不要在 `nmtui` 中停用它；`wlan0` 由 hostapd 管理，勿在 `nmtui` 里操作。

### WiFi 热点与中继

热点开机自动启动，不依赖 USB：

```sh
nano /etc/hostapd/wlan-ap.conf     # 修改 ssid / wpa_passphrase
systemctl restart wifi-ap
wifi-mode client                   # 关闭热点，改用 nmtui 连路由器
```

蓝灯表示热点是否有客户端连接。实测下行 24–35 Mbps、上行 48–59 Mbps；仅支持 2.4G 20MHz。

中继模式（热点保持开启，同时连接上游路由器）：

```sh
wifi-relay set <WiFi名称> <密码>
wifi-relay on
wifi-relay status
wifi-relay off
```

同一网卡同一时刻只能处于一个信道，上游切换信道时热点会跟随并导致客户端短暂掉线重连。

### 外接存储

U 盘、移动硬盘、SD 卡插入自动挂载，拔出自动卸载（需 `usb-mode host`）：

| 挂载点 | 用途 |
| --- | --- |
| `/media/<卷标>` | 系统路径，Cockpit「存储」页可见 |
| `/srv/files/usb-<卷标>` | dufs / Samba / FileBrowser 直接访问 |

支持 vfat / exfat / NTFS / ext4 / xfs / btrfs / f2fs / iso9660，中文文件名正常；写保护设备自动只读挂载。

### Adreno 306 GPU 与 Venus

`jz02v10` 的 Adreno 306 以 render-only 方式提供离屏 EGL / OpenGL ES 渲染，Venus 提供视频硬解/硬编：

| 组成 | 内容 |
| --- | --- |
| GPU 设备树与参数 | `dts/msm8916-thwc-jz02v10.dts` 启用 `&gpu`；`/etc/modprobe.d/msm-gpu-render-only.conf`：`options msm separate_gpu_kms=1`；`/etc/modules-load.d/msm-gpu.conf` |
| GPU 固件与用户态 | `/lib/firmware/qcom/a300_{pm4,pfp}.fw`；Mesa freedreno（`kgsl_dri.so`、`libEGL`、`libGLESv2`、`libgbm`、`mesa-utils`） |
| Venus | `/lib/firmware/qcom/venus-1.8/{venus.mbn,venus.mdt}`；`/dev/video0` 解码、`/dev/video1` 编码 |

```sh
ls -l /dev/dri/ /dev/video*
EGL_PLATFORM=gbm eglinfo | grep -i -E 'renderer|version'
```

实测（6.18.70，Mesa 26.0.3）：`renderD128` 正常，`FD307`，OpenGL 3.1 Core / OpenGL ES 3.0；FBO 离屏清屏读回正确，256×256 约 0.51 ms/帧，1024×1024 约 8.06 ms/帧；加载后可用内存约 350MB。

注意：
- GPU 无显示输出，仅支持 RGB；**不要 `rmmod msm`**（render-only 下会崩溃）。GLES 3.0 个别应用异常可设 `MESA_GLES_VERSION_OVERRIDE=2.0`。
- Venus 编码要求宽高 32 对齐（1280×736、1280×768 可用，1280×720 不支持），ffmpeg 需 `-force_key_frames`；用户态工具（`ffmpeg`、`v4l-utils`）需自行安装。
- 464MB 内存下避免持续满载。

### 蓝牙

板载 WCN3620 蓝牙通过 WCNSS SMD（`btqcomsmd`，`hci0`）工作，也支持外接 USB 蓝牙适配器。bluez 已装，但 `bluetooth.service` 默认关闭：

```sh
bluetooth-mode on        # 启动 + 开机自启
bluetooth-mode off       # 停止 + 取消自启
bluetooth-mode status
bluetoothctl             # scan on / pair / connect / trust
```

实测板载蓝牙可正常扫描周边设备；`/etc/bluetooth/main.conf` 已配置 `ControllerMode = dual`、`SecureConnections = off`、`AutoEnable = true`。内核支持 RFCOMM、BNEP、HIDP、HCIVHCI，可用于串口、蓝牙网络共享与经典键鼠。

### 4G / 插卡

镜像已装 `modemmanager`、`libqmi-utils`、`libmbim-utils`、`rmtfs` 与相关内核模块；本机 aboot 屏蔽了 modem，以下步骤需在未屏蔽机型上使用：

1. **刷入基带固件与 WiFi 校准**：从 9008 备份的 `0.modem.fat` 提取 `image/*` 到 `/lib/firmware/`；`23.persist.img` 的 `WCNSS_qcom_wlan_nv.bin` 放到 `/lib/firmware/wlan/prima/`。
2. **修改基带配置**：不插卡开机，通过 QPST 的 `Service Programming` 连接 9091 端口，`Read from Phone` → `UMTS System` → `Perf Service Domain` 改为 `CS and PS` → `Write to Phone`。
3. **切换外置卡槽**：访问 `192.168.100.1` →「因特网 → SIM 卡切换」选择外置卡（密码 `UFIadmin88888`），重启后 `mmcli -m 0` 可见 modem。

## 系统更新

| 层 | 方式 | 是否刷机 | 数据 |
| --- | --- | --- | --- |
| 用户态软件 | `apt update && apt upgrade`（Arch：`pacman -Syu`） | 否 | 保留 |
| 内核 + 设备树 | `fastboot flash boot boot-*.img` | 只刷 boot | 保留 |
| rootfs 大版本 | 重刷 rootfs 镜像 | 是 | 清空，先 `msm8916-backup` |

内核不通过 apt 更新。不要跨大版本执行 `apt full-upgrade`。重刷与恢复细节见设备内 `msm8916-help`。

## 构建

| 工作流 | 文件 | 输入 |
| --- | --- | --- |
| `Build_MSM8916_Debian` | `build-debian.yml` | 机型 `device` / 内核系列 `kver_major` / 可选软件 `software` / 是否发布 `upload` / 构建机 `runner` |
| `Build_MSM8916_Ubuntu` | `build-ubuntu.yml` | 同上 |
| `Build_MSM8916_Arch` | `build-arch.yml` | `kver_major` / `software` / `upload`，仅 `jz02v10` |
| `Update_upstream_release` | `update-upstream.yml` | 每周探测上游稳定版 |
| `Build_bootloader` | `build-bootloader.yml` | 自建 lk1st / lk2nd，产物走 artifact |

发布标签：`MSM8916-Debian13-<n>`、`MSM8916-Ubuntu2604-<n>`、`MSM8916-Arch-<n>`（prerelease）。内核按输入哈希缓存，只改 `software` 或文档不会重新编译内核。

## Arch Linux ARM（实验支线）

- 仅支持 `jz02v10`，使用原生 arm64 runner，滚动发行版产物不可复现
- 刷机、账号、热点、`svc` 与面板沿用同一套 overlay；软件更新使用 `pacman -Syu`
- 差异：无 `rmtfs` / `qrtr-tools`、不支持 exFAT；`msm8916-backup` 仅备份文件；设备内使用说明为 Debian / Ubuntu 文案
- 尚未在真机验证 fastboot 启动；完整细节见 [`docs/arch-linux-poc.md`](docs/arch-linux-poc.md)

## 已知限制

- WiFi 下行 24–35 Mbps、上行 48–59 Mbps；中继模式只能跟随上游信道
- 本机 aboot 屏蔽 4G modem，4G / 短信功能未在本机验证
- USB 取电，无电池，不支持 WOL 唤醒；大功率外设需带供电扩展坞
- 464MB 内存：qBittorrent、FileBrowser、mihomo 等服务不建议长期同时运行
- GPU 仅 `jz02v10` 启用，render-only 无显示输出；`rmmod msm` 会崩溃
- Venus 需 32 对齐分辨率，用户态工具未预装
- 蓝牙默认关闭；外接 USB 蓝牙的经典连接能力依赖新内核（已包含）
- Arch 支线未真机验证，且不支持 rmtfs/qrtr 与 exFAT
- 可选软件未安装时，对应命令 / 面板不会出现在镜像中；`svc list` 仅显示已安装服务

## 许可证

自有文件（workflow、脚本、overlay、配置表）GPL-3.0；`dts/` 设备树源自 Linux 内核（GPL-2.0），逐文件以 SPDX 为准。
