# MSM8916-Linux-Actions

面向高通 msm8916（OpenStick 系列 4G 棒，464MB 内存 / 3.3G eMMC）的 Debian / Ubuntu 服务器镜像，另有 Arch Linux ARM 实验支线（仅 `jz02v10`）。产物为 rootfs ext4 镜像 + boot 镜像，fastboot 直接刷入。

## 固件内容

- 系统：Debian 13（`trixie`）、Ubuntu 26.04.1 LTS（`resolute`）；Arch Linux ARM（`rolling`，仅 `jz02v10` 实验支线）
- 默认核心：`base` + `gpu` + `cli` + `docker`
- 网络入口：USB 网卡 `192.168.100.1` + USB 串口；WiFi 热点 `MSM8916-Ninethree`（密码 `12345678`）；USB 主机模式 + 热点/NAT
- GPU：Adreno 306 离屏渲染（`/dev/dri/renderD128`）与 Venus 视频硬解/硬编（`/dev/video0`、`/dev/video1`），仅 `jz02v10`
- 蓝牙：bluez，支持板载 WCN3620 与外接 USB 适配器，默认关闭
- 其他：磁盘自动扩容、zram、外接存储自动挂载、4G 用户态、完整 apt / pacman 源
- 账号：`root` / `12345678`、`user` / `12345678`（可 sudo），首次登录建议 `passwd`

## 软件清单

`software` 输入（Debian / Ubuntu / Arch 工作流）：`default`（核心）、`all`（全部），或逗号分隔的软件 ID（如 `cockpit,samba,glances`）。未选中的软件不安装，对应服务不会出现在 `svc list` 中；所有服务默认不启动。

| 软件 | 说明 | 端口 / 入口 |
| --- | --- | --- |
| `base` | 基础系统与硬件支持：SSH、USB 网卡/串口、WiFi 热点与中继、蓝牙、4G 用户态、zram、自动挂载、apt / pacman 源 | — |
| `gpu` | Adreno 306 离屏渲染 GPU + Venus 视频硬解/硬编（仅 `jz02v10`） | `/dev/dri/renderD128`、`/dev/video0`、`/dev/video1` |
| `cli` | 命令行工具：yazi（含预览）、ouch、btop、cmatrix、git、fd、rg、fzf、zoxide、glow、vim、tmux、htop、ncdu 等 | — |
| `docker` | Docker + Compose + DPanel Lite（默认关闭） | DPanel `:8807` |
| `cockpit` | Cockpit 系统管理面板（另含应用/搜索/端口/Docker/温度/唤醒六页） | `https://<设备IP>:90` |
| `glances` | Glances 系统监控：CPU / 温度 / 内存 / IP，免密 | `:61208` |
| `samba` | Samba 文件共享，账号 `user`，共享 `/srv/files` | `\\<设备IP>\share` |
| `aria2` | aria2 下载 + AriaNg 界面，自动连本机 RPC | AriaNg `:6801`，RPC `:6800` |
| `qbittorrent` | qBittorrent 下载，首次密码见日志 | `:8082` |
| `syncthing` | Syncthing 文件同步，数据 `/var/lib/syncthing` | `:8384` |
| `typecho` | Typecho 博客（Nginx + PHP + SQLite） | `:8083` |
| `dufs` | dufs 文件服务 / WebDAV，root，目录 `/srv/files` | `:5050` |
| `filebrowser` | FileBrowser 文件管理，`admin`，首次密码见日志 | `:8081` |
| `cloudflared` | Cloudflare Tunnel：`cf-tunnel set-token '<token>'`，模板 `/etc/cloudflared/tunnel.env.example` | 无面板 |
| `frpc` | frp 内网穿透，配置 `/etc/frp/frpc.toml` | 无面板 |
| `mihomo` | mihomo 代理 + Zashboard，secret 即 root 密码 | 代理 `:7890`，面板 `:9090/ui` |
| `simadmin` | SimAdmin 蜂窝管理：SIM / 短信 / DDNS | `:3000` |
| `fn-knock` | fn-knock 安全网关：反代 / 认证 / WAF / 隧道 | 面板 `:7991`，业务 `:7999` |

## 支持的机型

`jz02v10`、`ufi001c`、`ufi001b`、`ufi003`、`ufi103s`、`qrzl903`、`w001`、`uz801`、`mf32`、`mf601`、`wf2`、`sp970v10`、`sp970v11`

仅 `jz02v10` 为实机验证机型，其余机型按同一套方案适配。

## 刷机

原厂 `jz02v10` 只有 9008（EDL）模式，首次刷机需先做 9008 全分区备份并刷解锁版 aboot，步骤见 [`flash/README.md`](flash/README.md)；解锁版 aboot 也可用 `Build_bootloader` 工作流自建。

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

Arch 支线将 rootfs 文件名换成 `rootfs-msm8916-arch-rolling-jz02v10.img.zst`。引导层位于 boot / aboot 分区，重刷 rootfs 不影响它。

## 访问与命令

| 项 | 地址 / 方式 | 说明 |
| --- | --- | --- |
| 系统账号 | `ssh root@192.168.100.1` | `root` / `12345678`、`user` / `12345678`（可 sudo） |
| USB 网卡 | 设备 `192.168.100.1` | 电脑自动获取 `192.168.100.10-254` |
| WiFi 热点 | `192.168.101.1` | SSID `MSM8916-Ninethree`，密码 `12345678`，客户端 `192.168.101.10-100` |
| USB 串口 | 电脑 COM 口 | 网络故障时兜底 |
| USB 主机模式 | 从路由器 DHCP 获取地址 | `usb-mode host` 切换 |

```sh
svc list                        # 已安装服务：状态 / 自启 / 端口 / 说明
svc up qbittorrent              # 启动并设为自启（支持简写 svc up qb）
svc down qbittorrent            # 停止并取消自启
svc where / open / logs <服务>  # 路径 / 访问地址与账号 / 日志

docker-mode on / off / status   # Docker 开关，选择断电重启后保持
dpanel up / down / logs / update
bluetooth-mode on / off / status
wifi-mode ap / client           # 开热点 / 改用 nmtui 连路由器
wifi-relay set / on / off       # 热点照开，同时连上游路由器
usb-mode host / device          # 切换主机 / 设备模式（--temp 仅本次）
temp                            # 六路温度
wol add nas AA:BB:CC:DD:EE:FF   # 保存唤醒目标；wol nas 发包
fw status / on / keep / off     # 可选防火墙，默认关，90 秒不 keep 自动回滚
msm8916-backup / -restore       # 重刷前后备份恢复
msm8916-help                    # 设备内使用说明
```

Docker 默认关闭，`docker-mode on` 开启并自启；1Panel、CasaOS 等第三方面板未预装，464MB 内存一次只运行一个面板。

## 功能用法

### USB 主机模式

```sh
usb-mode              # 查看状态
usb-mode host         # 切主机模式，重启后保持
usb-mode host --temp  # 仅本次切换
```

支持 RTL8152/8153、CoreChip SR9900A/SR9700/SR9800、ASIX AX8817x/AX88179、SMSC 75xx/95xx 网卡，插入后 NetworkManager 自动建 DHCP 连接。供电约 500mA，大功率设备需带供电扩展坞。主机模式下唯一入口是有线网口，不要在 `nmtui` 中停用它；`wlan0` 由 hostapd 管理，勿在 `nmtui` 里操作。

### WiFi 热点与中继

热点开机自动启动，不依赖 USB：

```sh
nano /etc/hostapd/wlan-ap.conf     # 修改 ssid / wpa_passphrase
systemctl restart wifi-ap
```

蓝灯表示热点有客户端连接；仅支持 2.4G 20MHz，实测下行 24–35 Mbps、上行 48–59 Mbps。

中继模式热点保持开启，同时连接上游路由器：

```sh
wifi-relay set <WiFi名称> <密码>
wifi-relay on
wifi-relay status
wifi-relay off
```

同一网卡同一时刻只能处于一个信道，上游换信道时热点会跟随并导致客户端短暂掉线重连。

### 外接存储

U 盘、移动硬盘、SD 卡插入自动挂载、拔出自动卸载（需 `usb-mode host`）：

| 挂载点 | 用途 |
| --- | --- |
| `/media/<卷标>` | 系统路径，Cockpit「存储」页可见 |
| `/srv/files/usb-<卷标>` | dufs / Samba / FileBrowser 直接访问 |

支持 vfat / exfat / NTFS / ext4 / xfs / btrfs / f2fs / iso9660，中文文件名正常；写保护设备自动只读挂载。

### Adreno 306 GPU 与 Venus

`jz02v10` 的 Adreno 306 以 render-only 方式提供离屏 EGL / OpenGL ES 渲染，Venus 提供视频硬解/硬编：

| 组成 | 内容 |
| --- | --- |
| GPU 配置 | `dts/msm8916-thwc-jz02v10.dts` 启用 `&gpu`；`/etc/modprobe.d/msm-gpu-render-only.conf`：`options msm separate_gpu_kms=1`；`/etc/modules-load.d/msm-gpu.conf` |
| GPU 固件与用户态 | `/lib/firmware/qcom/a300_{pm4,pfp}.fw`；Mesa freedreno（`kgsl_dri.so`、`libEGL`、`libGLESv2`、`libgbm`、`mesa-utils`） |
| Venus | `/lib/firmware/qcom/venus-1.8/{venus.mbn,venus.mdt}`；`/dev/video0` 解码、`/dev/video1` 编码 |

```sh
ls -l /dev/dri/ /dev/video*
EGL_PLATFORM=gbm eglinfo | grep -i -E 'renderer|version'
```

实测（6.18.70，Mesa 26.0.3）：`renderD128` 正常，`FD307`，OpenGL 3.1 Core / OpenGL ES 3.0；FBO 离屏清屏读回正确，256×256 约 0.51 ms/帧，1024×1024 约 8.06 ms/帧；加载后可用内存约 350MB。

- GPU 无显示输出，仅支持 RGB；**不要 `rmmod msm`**（render-only 下会崩溃）；GLES 3.0 个别应用异常可设 `MESA_GLES_VERSION_OVERRIDE=2.0`
- Venus 编码要求宽高 32 对齐（1280×736、1280×768 可用，1280×720 不支持），ffmpeg 需 `-force_key_frames`；`ffmpeg`、`v4l-utils` 需自行安装
- 464MB 内存下避免持续满载

### 蓝牙

板载 WCN3620 通过 WCNSS SMD（`btqcomsmd`，`hci0`）工作，也支持外接 USB 蓝牙适配器。bluez 已装，默认关闭：

```sh
bluetooth-mode on        # 启动 + 开机自启
bluetooth-mode off       # 停止 + 取消自启
bluetooth-mode status
bluetoothctl             # scan on / pair / connect / trust
```

实测板载蓝牙可正常扫描周边设备；`/etc/bluetooth/main.conf` 已设 `ControllerMode = dual`、`SecureConnections = off`、`AutoEnable = true`。内核支持 RFCOMM、BNEP、HIDP、HCIVHCI，可用于串口、蓝牙网络共享与经典键鼠。

### 4G / 插卡

镜像已装 `modemmanager`、`libqmi-utils`、`libmbim-utils`、`rmtfs` 与相关内核模块；本机 aboot 屏蔽 modem，以下步骤需在未屏蔽机型上使用：

1. **刷入基带固件与 WiFi 校准**：从 9008 备份的 `0.modem.fat` 提取 `image/*` 到 `/lib/firmware/`；`23.persist.img` 的 `WCNSS_qcom_wlan_nv.bin` 放到 `/lib/firmware/wlan/prima/`
2. **修改基带配置**：不插卡开机，通过 QPST 的 `Service Programming` 连接 9091 端口，`Read from Phone` → `UMTS System` → `Perf Service Domain` 改为 `CS and PS` → `Write to Phone`
3. **切换外置卡槽**：访问 `192.168.100.1` →「因特网 → SIM 卡切换」选择外置卡（密码 `UFIadmin88888`），重启后 `mmcli -m 0` 可见 modem

## 系统更新

| 层 | 方式 | 是否刷机 | 数据 |
| --- | --- | --- | --- |
| 用户态软件 | `apt update && apt upgrade`（Arch：`pacman -Syu`） | 否 | 保留 |
| 内核 + 设备树 | `fastboot flash boot boot-*.img` | 只刷 boot | 保留 |
| rootfs 大版本 | 重刷 rootfs 镜像 | 是 | 清空，先 `msm8916-backup` |

内核不通过 apt 更新；不要跨大版本执行 `apt full-upgrade`。

## 构建

| 工作流 | 文件 | 输入 |
| --- | --- | --- |
| `Build_MSM8916_Debian` | `build-debian.yml` | 机型 `device` / 内核系列 `kver_major` / 可选软件 `software` / 是否发布 `upload` / 构建机 `runner` |
| `Build_MSM8916_Ubuntu` | `build-ubuntu.yml` | 同上 |
| `Build_MSM8916_Arch` | `build-arch.yml` | `kver_major` / `software` / `upload`，仅 `jz02v10` |
| `Update_upstream_release` | `update-upstream.yml` | 每周探测上游稳定版 |
| `Build_bootloader` | `build-bootloader.yml` | 自建 lk1st / lk2nd，产物走 artifact |

发布标签：`MSM8916-Debian13-<n>`、`MSM8916-Ubuntu2604-<n>`、`MSM8916-Arch-<n>`（prerelease）。内核按输入哈希缓存，只改 `software` 或文档不会重编内核。

## Arch Linux ARM（实验支线）

- 仅支持 `jz02v10`，产物为滚动版、不可复现
- 刷机、账号、热点、`svc` 与面板沿用同一套 overlay；软件更新用 `pacman -Syu`
- 无 `rmtfs` / `qrtr-tools`、不支持 exFAT；`msm8916-backup` 仅备份文件；设备内说明为 Debian / Ubuntu 文案
- 尚未在真机验证 fastboot 启动；详情见 [`docs/arch-linux-poc.md`](docs/arch-linux-poc.md)

## 许可证

自有文件（workflow、脚本、overlay、配置表）GPL-3.0；`dts/` 设备树源自 Linux 内核（GPL-2.0），逐文件以 SPDX 为准。
