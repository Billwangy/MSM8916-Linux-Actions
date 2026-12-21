# MSM8916-Linux-Actions

面向高通 msm8916（OpenStick 4G 棒，464MB 内存 / 3.3G eMMC）的 Debian 13 / Ubuntu 26.04 LTS 镜像；另有 Arch Linux ARM（`rolling`，仅 `jz02v10` 实验支线）。产物为 rootfs ext4 + boot 镜像，fastboot 刷入。

## 固件内容

- 默认核心：`base` + `gpu` + `cli` + `docker`；工作流 `software` 输入可选 `default`（核心）、`all`（全部）或逗号分隔 ID
- 入口：USB 网卡 `192.168.100.1` + USB 串口；WiFi 热点 `MSM8916-Ninethree`（密码 `12345678`）；USB 主机模式 + 热点/NAT
- 功能：GPU 离屏渲染与 Venus 视频硬解/硬编（仅 `jz02v10`）、蓝牙（板载/外接，默认关）、磁盘自动扩容、zram、外接存储自动挂载、4G 用户态、apt / pacman 源
- 账号：`root` / `12345678`、`user` / `12345678`（可 sudo），首次登录建议 `passwd`

## 软件清单

未选中的软件不安装，对应服务不出现在 `svc list` 中；所有服务默认不启动。

| 软件 | 说明 | 端口 / 入口 |
| --- | --- | --- |
| `base` | 基础系统与硬件支持：SSH、USB、WiFi、蓝牙、4G、自动挂载、软件源 | — |
| `gpu` | Adreno 306 离屏渲染 + Venus 硬解/硬编（仅 `jz02v10`） | `/dev/dri/renderD128`、`/dev/video0`、`/dev/video1` |
| `cli` | 命令行工具：yazi（含预览）、ouch、btop、cmatrix、git、fd、rg、fzf、zoxide、glow、vim、tmux 等 | — |
| `docker` | Docker + Compose + DPanel Lite（默认关闭） | DPanel `:8807` |
| `cockpit` | Cockpit 系统面板，含六页自写工具 | `https://<设备IP>:90` |
| `glances` | 系统监控：CPU / 温度 / 内存 / IP，免密 | `:61208` |
| `samba` | Samba 共享 `/srv/files`，账号 `user` | `\\<设备IP>\share` |
| `aria2` | aria2 下载 + AriaNg 界面 | AriaNg `:6801`，RPC `:6800` |
| `qbittorrent` | BT 下载，首次密码见日志 | `:8082` |
| `syncthing` | 文件同步，数据 `/var/lib/syncthing` | `:8384` |
| `typecho` | Typecho 博客（Nginx + PHP + SQLite） | `:8083` |
| `dufs` | 文件服务 / WebDAV，root，目录 `/srv/files` | `:5050` |
| `filebrowser` | 文件管理，`admin`，首次密码见日志 | `:8081` |
| `cloudflared` | Cloudflare Tunnel：`cf-tunnel set-token '<token>'` | 无面板 |
| `frpc` | frp 内网穿透，配置 `/etc/frp/frpc.toml` | 无面板 |
| `mihomo` | 代理 + Zashboard 面板，secret 即 root 密码 | 代理 `:7890`，面板 `:9090/ui` |
| `simadmin` | SimAdmin 蜂窝管理：SIM / 短信 / DDNS | `:3000` |
| `fn-knock` | fn-knock 安全网关：反代 / 认证 / WAF / 隧道 | 面板 `:7991`，业务 `:7999` |

## 支持的机型

`jz02v10`、`ufi001c`、`ufi001b`、`ufi003`、`ufi103s`、`qrzl903`、`w001`、`uz801`、`mf32`、`mf601`、`wf2`、`sp970v10`、`sp970v11`

仅 `jz02v10` 为实机验证机型，其余机型按同一套方案适配。

## 刷机

原厂 `jz02v10` 只有 9008 模式，首次刷机需先做全分区备份并刷解锁版 aboot，步骤见 [`flash/README.md`](flash/README.md)（也可用 `Build_bootloader` 工作流自建）。

已运行 Debian / Ubuntu 的设备：

```sh
systemctl reboot --reboot-argument=bootloader
fastboot devices                    # 看到序列号即进入 fastboot

fastboot flash boot lk2nd.img       # 引导器只需刷一次
zstd -d rootfs-msm8916-debian-trixie-jz02v10.img.zst
fastboot flash rootfs rootfs-msm8916-debian-trixie-jz02v10.img

ssh root@192.168.100.1              # 重启约 30 秒后
```

Arch 支线将 rootfs 换成 `rootfs-msm8916-arch-rolling-jz02v10.img.zst`；引导层在 boot / aboot 分区，重刷 rootfs 不影响它。

## 访问与命令

| 项 | 地址 / 方式 | 说明 |
| --- | --- | --- |
| 系统账号 | `ssh root@192.168.100.1` | `root` / `12345678`、`user` / `12345678`（可 sudo） |
| USB 网卡 | 设备 `192.168.100.1` | 电脑自动获取 `192.168.100.10-254` |
| WiFi 热点 | `192.168.101.1` | SSID `MSM8916-Ninethree`，密码 `12345678`，客户端 `192.168.101.10-100` |
| USB 串口 | 电脑 COM 口 | 网络故障时兜底 |
| USB 主机模式 | 从路由器 DHCP 获取地址 | `usb-mode host` 切换 |

```sh
svc list / up <服务> / down <服务> / where <服务> / open <服务> / logs <服务>
docker-mode on|off|status ; dpanel up|down|logs|update
bluetooth-mode on|off|status
wifi-mode ap|client ; wifi-relay set <名称> <密码> / on / off
usb-mode host|device [--temp]
temp ; wol add nas <MAC> ; wol nas
fw status|on|keep|off
msm8916-backup / -restore ; msm8916-help
```

`svc up` 启动服务并设为自启，`svc down` 停止并取消。Docker 默认关闭，`docker-mode on` 开启并自启；1Panel、CasaOS 等第三方面板未预装，464MB 内存一次只运行一个。

## 功能用法

### USB 主机模式

`usb-mode host` 切换（重启保持，`--temp` 仅本次）。支持 RTL8152/8153、SR9900A/9700/9800、AX8817x/88179、SMSC 75xx/95xx 网卡，插入后自动 DHCP。供电约 500mA，大功率设备需带供电扩展坞；主机模式下勿在 `nmtui` 停用有线网口，`wlan0` 由 hostapd 管理，勿在 `nmtui` 操作。

### WiFi 热点与中继

热点开机自启；修改 `/etc/hostapd/wlan-ap.conf` 后执行 `systemctl restart wifi-ap`。仅支持 2.4G 20MHz，实测下行 24–35 Mbps、上行 48–59 Mbps；蓝灯表示有客户端连接。

中继：`wifi-relay set <名称> <密码>` 后执行 `wifi-relay on`，热点保持并同时连上游；上游换信道时客户端会短暂掉线重连。

### 外接存储

插入 U 盘 / 移动硬盘 / SD 卡自动挂载（需 `usb-mode host`）：`/media/<卷标>` 为系统路径，`/srv/files/usb-<卷标>` 供 dufs / Samba / FileBrowser 访问。支持 vfat / exfat / NTFS / ext4 / xfs / btrfs / f2fs / iso9660，写保护设备自动只读挂载。

### Adreno 306 GPU 与 Venus

仅 `jz02v10`：Adreno 306 以 render-only 提供离屏渲染（`/dev/dri/renderD128`），Venus 提供视频硬解/硬编（`/dev/video0` 解码、`/dev/video1` 编码），固件与 Mesa freedreno 已预装。

```sh
ls -l /dev/dri/ /dev/video*
EGL_PLATFORM=gbm eglinfo | grep -i -E 'renderer|version'
```

实测：`FD307`，OpenGL 3.1 Core / OpenGL ES 3.0；离屏渲染 256×256 约 0.51 ms/帧、1024×1024 约 8.06 ms/帧（Mesa 26.0.3，加载后可用内存约 350MB）。

- GPU 无显示输出、仅 RGB；**不要 `rmmod msm`**；GLES 3.0 应用异常可设 `MESA_GLES_VERSION_OVERRIDE=2.0`
- Venus 需宽高 32 对齐（如 1280×736），ffmpeg 需 `-force_key_frames`；`ffmpeg`、`v4l-utils` 需自行安装

### 蓝牙

bluez 已装但默认关闭；板载 WCN3620（`hci0`）与外接 USB 适配器均支持，实测可正常扫描周边设备。

```sh
bluetooth-mode on|off|status
bluetoothctl             # scan on / pair / connect / trust
```

`/etc/bluetooth/main.conf` 已设 `ControllerMode = dual`、`SecureConnections = off`；内核支持 RFCOMM、BNEP、HIDP、HCIVHCI，可用于串口、蓝牙网络共享与经典键鼠。

### 4G / 插卡

已装 ModemManager、libqmi、libmbim、rmtfs；本机 aboot 屏蔽 modem，以下需在未屏蔽机型使用：

1. 基带与校准：9008 备份的 `0.modem.fat` 内 `image/*` 放 `/lib/firmware/`；`23.persist.img` 内 `WCNSS_qcom_wlan_nv.bin` 放 `/lib/firmware/wlan/prima/`
2. 不插卡开机，QPST `Service Programming` 连 9091 端口：`Read from Phone` → `UMTS System` → `Perf Service Domain` 改 `CS and PS` → `Write to Phone`
3. 浏览器访问 `192.168.100.1` →「因特网 → SIM 卡切换」选外置卡（密码 `UFIadmin88888`）；重启后 `mmcli -m 0` 可见 modem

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
| `Build_MSM8916_Debian` | `build-debian.yml` | `device` / `kver_major` / `software` / `upload` / `runner` |
| `Build_MSM8916_Ubuntu` | `build-ubuntu.yml` | 同上 |
| `Build_MSM8916_Arch` | `build-arch.yml` | `kver_major` / `software` / `upload`，仅 `jz02v10` |
| `Update_upstream_release` | `update-upstream.yml` | 每周探测上游稳定版 |
| `Build_bootloader` | `build-bootloader.yml` | 自建 lk1st / lk2nd，产物走 artifact |

发布标签：`MSM8916-Debian13-<n>`、`MSM8916-Ubuntu2604-<n>`、`MSM8916-Arch-<n>`（prerelease）。

## Arch Linux ARM（实验支线）

- 仅 `jz02v10`，滚动产物不可复现；刷机、账号、热点、`svc` 与面板沿用同一套 overlay，更新用 `pacman -Syu`
- 无 `rmtfs` / `qrtr-tools`、不支持 exFAT；`msm8916-backup` 仅备份文件；设备内说明为 Debian / Ubuntu 文案
- 尚未真机验证 fastboot 启动；详情见 [`docs/arch-linux-poc.md`](docs/arch-linux-poc.md)

## 许可证

自有文件（workflow、脚本、overlay、配置表）GPL-3.0；`dts/` 设备树源自 Linux 内核（GPL-2.0），逐文件以 SPDX 为准。
