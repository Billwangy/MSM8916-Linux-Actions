# MSM8916-Linux-Actions

给**高通 msm8916（OpenStick 系列 4G 棒子）**构建 **Debian / Ubuntu 服务器版**镜像；
另有 **Arch Linux ARM** 实验支线（仅 `jz02v10`，见「Arch Linux ARM 支线」）。

产物为 rootfs ext4 镜像 + 内核 boot 镜像，fastboot 直接刷；rootfs 是从发行版官方源
bootstrap 的定制系统。

刷完就有：

- USB 网卡 `192.168.100.1` + USB 串口，插上就能 SSH，网络坏了串口兜底
- USB 主机模式：接网卡当有线网关
- WiFi 热点 + NAT，客户端可直接上网
- Docker（三个国内加速）、Cockpit 中文面板、DPanel 容器面板
- 12 个常用服务预装，默认不自启，`svc up <名字>` 开
- 命令行工具：`btop`、`yazi`（文件管理器）、`cmatrix`，另有 `vim-tiny`、`tmux`、`htop`、`ncdu` 等
- 磁盘自动扩容、zram 交换、外接存储自动挂载

## 目标发行版

| 发行版 | suite | 版本 |
| --- | --- | --- |
| Debian 13 | `trixie` | 当前 stable |
| Ubuntu 26.04.1 LTS | `resolute` | LTS |
| Arch Linux ARM | `rolling` | 滚动，仅 `jz02v10` 实验支线 |

跟随上游稳定版的更新由 `Update_upstream_release` 工作流负责：探测到新版且所有 apt
源就绪后，自动改 `config/distros.conf`。

## Arch Linux ARM 支线

主线（Debian / Ubuntu）之外另有一条 Arch Linux ARM（ALARM）支线，独立 workflow
`Build_MSM8916_Arch` + `scripts/build-rootfs-arch.sh`，与主线互不影响。

- **范围**：只支持 `jz02v10` 单机型，只跑原生 arm64 runner（`ubuntu-24.04-arm`），不提供 x86 / qemu。
- **构建方式**：下载 ALARM 官方 aarch64 tarball → `pacman -Syu` 安装同一套软件 → 覆盖本仓库的
  mainline 内核与 WCNSS 固件 → 铺 overlay（common + distro/arch）→ chroot 内配置 → 组装镜像。
  Arch 是滚动发行版，每次构建拉当天最新包，**产物不可复现**。
- **产物**：`rootfs-msm8916-arch-rolling-jz02v10.img.zst`、`boot-msm8916-arch-rolling-jz02v10.img`、
  `.INFO.txt`、`.sha256`；发布到 Release 时 tag 为 `MSM8916-Arch-<run_number>`，标题
  `MSM8916 Arch · Ninethree 构建 #<run_number>`（prerelease，与主线一致）。
- **刷机与使用**：与主线相同（lk2nd + `fastboot flash rootfs` / `boot`）；账号密码、`svc`、
  WiFi 热点、Cockpit、面板与预装服务沿用同一套 overlay。软件更新用 `pacman -Syu` 而不是
  `apt update && apt upgrade`。
- **已知差异 / 限制**：
  - 4G 的 `rmtfs` / `qrtr-tools` 在 ALARM 仓库没有对应包，未安装（ModemManager 保留）；
  - exFAT 挂载暂不支持（ALARM 只有 `exfatprogs`，本机内核无 exfat 模块）；
  - `msm8916-backup` / `-restore` 在 Arch 上只备份文件，不还原包清单（apt 逻辑不生效）；
  - 设备内 `msm8916-help` / 使用说明仍是 Debian / Ubuntu 文案；
  - 仅 `jz02v10`，真机 fastboot 启动尚未验证。
- 完整包映射与改造点见 [`docs/arch-linux-poc.md`](docs/arch-linux-poc.md)。

## 支持的机型

13 个机型共用 8 份设备树（同系列的几个型号硬件几乎一致，差异在 dts 里处理）。
构建时在 Actions 里选机型；选 `all` 会把 13 个全编一遍（每个约 20MB 的 boot 镜像，
rootfs 各机型共用一份参数，产物仍逐机型打包）。

| 机型 | 厂商 / 型号 | 设备树 | 说明 |
| --- | --- | --- | --- |
| `ufi001c` | Zhihe UFI001C | `msm8916-thwc-ufi001c` | 社区最早的参考板，适配最充分 |
| `ufi001b` | Zhihe UFI001B | `msm8916-thwc-ufi001b` | 与 UFI001C 同系列，LED 极性不同 |
| `ufi003` | Zhihe UFI003 | `msm8916-thwc-ufi001c` | 复用 UFI001C 设备树 |
| `ufi103s` | Zhihe UFI103S | `msm8916-thwc-ufi001c` | 复用 UFI001C 设备树 |
| `qrzl903` | Zhihe QRZL903 | `msm8916-thwc-ufi001c` | 复用 UFI001C 设备树 |
| `w001` | Zhihe W001 | `msm8916-thwc-ufi001c` | 复用 UFI001C 设备树 |
| `jz02v10` | Zhihe JZ02V10 | `msm8916-thwc-jz02v10` | 本项目主力验证机型（本文档所有实测都在这台上） |
| `uz801` | YiMing UZ801 | `msm8916-yiming-uz801v3` | 影响面最大的一类，V3.0 最稳 |
| `mf32` | XinXun MF32 | `msm8916-ufi-mf32` | 独立 dts，带额外外设节点 |
| `mf601` | BenTeng MF601 | `msm8916-ufi-mf601` | dts 自包含，无 include |
| `wf2` | XinXun WF2 | `msm8916-xinxun-wf2` | 基于 mifi.dtsi |
| `sp970v10` | GeXing SP970 V10 | `msm8916-gexing-sp970` | 与 V11 共用 dts |
| `sp970v11` | GeXing SP970 V11 | `msm8916-gexing-sp970` | 与 V10 共用 dts，WiFi 芯片可能不同 |

表在 `config/devices.conf`（工作流的下拉选项和 Release 说明都从它读），设备树在 `dts/`。
新增机型：加一行 + 放一份 dts，不需要改构建脚本。

除 `jz02v10` 外，其余机型都是「按同一套做法适配、未逐台实机验证」。硬件差异主要在
LED / 按键 / SIM 卡槽的 GPIO，以及板载 WiFi 是 wcn3620 还是别的芯片。

## 刷机

### 全新设备：先解锁 fastboot

原厂 jz02v10 只有 9008（EDL）、没有 fastboot。第一次刷机要先做
**9008 全分区备份 → 刷解锁版 aboot**，文件与步骤见 [`flash/README.md`](flash/README.md)。
做完这一步，下面这套流程才能用。

那份 aboot 也可以用工作流 `Build_bootloader` 自己编（lk1st + qtestsign 签名），
产物在 run 的 artifact 里，见同一份说明的「自建 bootloader」。

### 已经在跑 Debian / Ubuntu

fastboot 在引导层里，先让它带参数重启：

```sh
systemctl reboot --reboot-argument=bootloader
fastboot devices            # 看到序列号才算进去
```

然后：

```sh
# 1) 引导器只需刷一次
fastboot flash boot lk2nd.img

# 2) 刷根分区
zstd -d rootfs-msm8916-debian-trixie-jz02v10.img.zst
fastboot flash rootfs rootfs-msm8916-debian-trixie-jz02v10.img

# 3) 重启约 30 秒，电脑上出现新网卡
ssh root@192.168.100.1
```

Arch 支线流程相同，把 rootfs 文件名换成 `rootfs-msm8916-arch-rolling-jz02v10.img.zst` 即可。

引导层（lk1st / lk2nd）在 boot / aboot 分区，**重刷 rootfs 不会动到它**，
刷完起不来还能再进 fastboot。`root=` 用文件系统 UUID，与分区号无关。

## 账号、地址与预装软件

系统账号与网络入口：

| 项 | 地址 | 账号 / 说明 |
| --- | --- | --- |
| 系统账号 | `ssh root@192.168.100.1` | `root` / `12345678`、`user` / `12345678`（带 sudo），首次登录 `passwd` 改 |
| USB 网卡 | 设备 `192.168.100.1` | 电脑从 `192.168.100.10-254` 取地址，插上约 30 秒出现 |
| WiFi 热点 | SSID `MSM8916-Ninethree`，`192.168.101.1` | 密码同系统账号，客户端 `192.168.101.10-100` |
| USB 串口 | 电脑上一个 COM 口 | 波特率随意，网络坏了兜底 |
| USB 主机模式 | 从路由器 DHCP 取地址 | `usb-mode host` 切过去 |

面板与服务（不写端口前缀的地址均为 `http://<设备IP>:端口`）：

| 服务 | 地址 / 命令 | 开关 / 账号 |
| --- | --- | --- |
| Cockpit | `https://<设备IP>:90` | 常驻，自签证书点「继续访问」；账号 root |
| DPanel | `:8807` | `dpanel up / down / logs / update` |
| SimAdmin | `:3000` | `svc up simadmin`，SIM / 短信 / DDNS |
| fn-knock | `:7991` | `svc up fn-knock`，安全网关 |
| Samba | `\\<设备IP>\share` | `svc up samba`，`user` 账号，共享 `/srv/files` |
| dufs | `:5050` | `svc up dufs`，`root`，支持 WebDAV |
| FileBrowser | `:8081` | `svc up filebrowser`，`admin`，首次密码看日志 |
| AriaNg + aria2 | `:6801`（RPC `:6800`） | `svc up aria2`；打开 6801 会自动连本机 RPC，不用手填（密钥即 root 密码，在 `/etc/aria2/aria2.conf`） |
| qBittorrent | `:8082` | `svc up qbittorrent`，首次密码看日志 |
| Syncthing | `:8384` | `svc up syncthing`，目录 `/var/lib/syncthing` |
| Typecho | `:8083` | `svc up typecho`，首次打开是安装向导，选 SQLite |
| mihomo | `:9090/ui`（zashboard 面板，代理 `7890`） | `svc up mihomo`，secret 即 root 密码（在 `/etc/mihomo/config.yaml`） |
| Glances | `:61208` | `svc up glances`，系统监控（CPU / 温度 / 内存 / 内网+公网 IP，Web 面板免密） |
| Cloudflare Tunnel | 无面板（Zero Trust 网站后台管） | `cf-tunnel set-token '<token>'`，步骤见 `/etc/cloudflared/tunnel.env.example` |
| frpc | 无面板 | `svc up frpc`，配置 `/etc/frp/frpc.toml` |
| Docker | `docker` / `docker compose` | **默认关闭**，`docker-mode on` 打开（会设为自启），日志单文件 10MB、最多 2 份 |

Cockpit 侧栏另有六页自写工具：应用、文件搜索、端口、Docker、温度、网络唤醒。

### `svc`

服务默认全部不自启，`svc up` 启动并设为自启，`svc down` 停止并取消。

```sh
svc list              # 状态 / 自启 / 端口 / 说明
svc up qbittorrent    # 简写 svc up qb
svc down qbittorrent
svc where dufs        # 程序 / 配置 / 数据 路径
svc open filebrowser  # 访问地址与初始账号
svc logs mihomo       # 跟日志
```

`typecho` 由 nginx + php-fpm 组成，`svc up/down` 只动 php-fpm，nginx 一直开着。

### 自己的命令

```sh
temp                            # 六路温度
wol add nas AA:BB:CC:DD:EE:FF   # 保存唤醒目标；wol nas 发包
fw status / on / keep / off     # 可选防火墙，默认关，90 秒不 keep 自动回滚
usb-mode host / device          # 切主机 / 回设备模式
wifi-mode ap / client           # 开热点 / 关热点改用 nmtui 连路由器
wifi-relay set / on / off       # 热点照开，同时连上游路由器
docker-mode on / off            # 开 / 关 Docker，选择会留到下次断电重启
msm8916-backup / -restore       # 重刷前后搬状态
msm8916-help                    # 设备内使用说明
```

### Docker

默认关闭（`docker.service` 和 `docker.socket` 都没自启）。开一次就一直记得：

```sh
docker-mode on        # 启动 + 开机自启；之后断电重启仍然起来
docker-mode off       # 停止 + 取消自启；之后断电重启不会起来
docker-mode           # 看状态（运行中？会自启？几个容器在跑）
dpanel up             # 容器面板 :8807，需要 Docker 先开着
```

`docker-mode on` 会等 `docker info` 通了才返回，不用自己 sleep。之所以连 `docker.socket`
一起关，是因为 socket 激活会让"已停止"的 docker 在有人访问 `/var/run/docker.sock`
时自己复活 —— dockerd 本来就会监听那个 socket，关掉激活不影响任何用法。

### 第三方面板：1Panel 与 CasaOS（未预装）

两者都要先 `docker-mode on`。464MB 上实测对比如下（内存含系统基线，`available` 越大越宽裕）：

| 项 | 1Panel v2.5.1 | CasaOS v0.4.15 |
| --- | --- | --- |
| 定位 | 服务器运维：防火墙、文件、终端、计划任务、应用商店 | 家庭 NAS：Docker 应用商店 + 文件 / 相册 / 影视 / 云盘 |
| 入口 | 安装时指定端口（如 `:9999`） | `http://<设备IP>`（80） |
| 常驻进程 | 2 个（core + agent），约 90–125MB | 7 个（app-management 52M、casaos 30M、local-storage 30M、message-bus 24M、user-service 22M、gateway 17M、rclone 47M）≈ 190MB，另加 Docker 栈约 40MB |
| 整体内存 | used 179MB / available 285MB / swap 25MB（只开 Docker 时 149 / 315） | 带 rclone：used 252MB / available 212MB / swap 46MB；停 rclone：241 / 223 |
| 磁盘 | `/opt/1panel` 264MB，另带一整套 Docker | 约 400MB（`/var/lib/casaos` 45MB、`/DATA` 空目录） |
| 卸载 | `1pctl uninstall`（会问是否删数据） | `casaos-uninstall` |

需要注意：

- **1Panel 的防火墙是独立规则**：在 1Panel 里开过防火墙的，卸载后 `1PANEL_*` 链仍留在内核，
  只放行 22 / 80 / 443 / 9999，其余入站一律 DROP。卸载后要 `nft list ruleset | grep 1PANEL`
  确认并清掉（IPv4、IPv6 各一套）。
- **CasaOS 会动系统**：装 udevil / devmon（自动挂 U 盘，与自带的 `automount` 不冲突）、
  samba / cifs-utils / mergerfs，并写 `docker.service.d/override.conf`（`DOCKER_MIN_API_VERSION=1.24`）后重启 Docker。
- **CasaOS 的 rclone 只为云盘挂载**：不用就 `systemctl disable --now rclone`，少一个常驻进程（代价：云盘挂载不可用，启动时 `log.log` 记一条 `rclone.sock` 找不到）。
- **给 CasaOS 限内存**：6 个 Go 服务加 systemd drop-in（`/etc/systemd/system/casaos-*.service.d/mem.conf`）：`Environment=GOMEMLIMIT=<12–32MiB>` + `GOGC=50`，实测匿名内存合计 97MB → 76MB（app-management 32MiB、local-storage 20MiB、message-bus 14MiB、casaos 14MiB、user-service/gateway 12MiB）。
- **zram 加大**：`/etc/systemd/zram-generator.conf` 的 `zram-size` 从 `min(ram / 2, 1024)` 改成 `min(ram / 4 * 3, 1024)`，232MB → 348MB 可压缩 swap，只有用到才占内存。
- **应用商店源**：默认配置带 `casaos.app/store/main.zip` 和 `github.com/bigbeartechworld/.../master.zip` 两个源；后者走 GitHub，国内不通会不停报 404 / `lstat`，删掉该行只留 `casaos.app` 即可（182 个应用）。
- **日志里的正常噪音**：`smartctl` 对 eMMC / USB 硬盘盒返回 1（"failed to enable S.M.A.R.T"）、`nvidia-smi not found`、网页终端用 CasaOS 面板账号登录报 `connect ssh error`（终端要填系统账号 `root` / `12345678`）——都不影响使用。
- 磁盘 3.3G 的机器上先清掉安装临时目录（`/var/tmp/casaos-installer` 约 320MB），否则剩余空间会掉到 700MB 以下。
- 464MB 内存一次只跑一个面板；1Panel 与 CasaOS 不要同时开。

## USB 主机模式

这些棒子只有一个 USB 口，主机模式和设备模式互斥，默认设备模式。

```sh
usb-mode              # 看当前状态
usb-mode host         # 切主机，重启后仍是主机
usb-mode device       # 切回设备模式
usb-mode host --temp  # 只切这一次，重启回默认
```

支持 RTL8152/8153、CoreChip SR9900A / SR9700 / SR9800、ASIX AX8817x / AX88179、
SMSC 75xx / 95xx。网口、手机 USB 共享、随身 WiFi 插上后 NetworkManager 自动建 DHCP
连接，不用手动配；调优先级改 `ipv4.route-metric`（数字小的优先）。

切过去就没有 USB 网卡和串口，**第一次先用 `--temp`**。供电约 500mA，大功率设备
要接带供电的扩展坞。

主机模式下你的唯一入口就是那根网线：`nmtui` 里对它点 Deactivate 会当场失联（设备照常
运行，拔插网线或 `nmcli connection up "Wired connection 1"` 就回来）。`wlan0` 别在
`nmtui` 里动 —— 热点归 hostapd 管，切模式用 `wifi-mode`。

## WiFi 热点

开机自动起，不依赖 USB。

```sh
nano /etc/hostapd/wlan-ap.conf     # ssid= / wpa_passphrase=
systemctl restart wifi-ap
wifi-mode client                   # 关热点，改用 nmtui 连路由器
```

蓝灯表示热点上有没有客户端：有客户端亮，没有就灭（红灯是电源心跳，绿灯不用）。

实测下行 24-35 Mbps、上行 48-59 Mbps（单次测速波动较大，同一手机同一位置）。
链路本身到 MCS7 / 72 Mbps。40MHz 用不了，别加 `ht_capab=[HT40-]`。

**中继：热点照开，同时连上游路由器**。热点仍是 `wlan0`，另建 `wlan1` 连家里的路由器，
客户端连热点就能借路由器上网。上游断了会自动重连，热点全程不受影响。

```sh
wifi-relay set <家里的WiFi名称> <密码>
wifi-relay on
wifi-relay status                  # 热点 / 上游 / 地址 / 默认路由
wifi-relay off                     # 回到纯热点
```

同一个网卡同一时刻只能待在一个信道，所以热点会自动跟着上游换信道（客户端会掉一次线，
自动重连）。`wifi-relay on` 会先确认内核支持 AP+STA 并发，不支持就直接拒绝并说明原因，
不会去动正在跑的热点。

## 外接存储

U 盘、移动硬盘、SD 卡插上自动挂，拔掉自动卸（需 `usb-mode host`）。

| 挂载点 | 用途 |
| --- | --- |
| `/media/<卷标>` | 系统路径，Cockpit「存储」页可见 |
| `/srv/files/usb-<卷标>` | 同一份内容，dufs / Samba / FileBrowser 直接访问 |

支持 vfat / exfat / NTFS / ext4 / xfs / btrfs / f2fs / iso9660，中文名正常。
写保护的盘（开关拨到 lock、卡锁上）自动按只读挂载 —— 挂成可写会让内核不停给该设备
发 uevent，udevd 跑满一个核、内存涨到几百兆。

## 4G / 插卡

镜像保留 4G 能力：`modemmanager`、`libqmi-utils`、`libmbim-utils`、`rmtfs` 已装，
内核侧 `QCOM_Q6V5_MSS` / `BAM_DMUX` / `RMNET` / `QRTR` / `WWAN` 齐备。

本机 aboot 屏蔽了 modem（见 `flash/README.md` 的「想释放内存」），所以下面三步
**在这台设备上无法验证**；换未屏蔽机型时按此操作：

**1. 基带固件与 WiFi 校准**（每台设备专属，不能打包）

从 9008 全分区备份里取：

| 来源 | 内容 | 放到 |
| --- | --- | --- |
| `0.modem.fat` | `image/` 下全部文件 | `/lib/firmware/` |
| `23.persist.img` | `WCNSS_qcom_wlan_nv.bin` | `/lib/firmware/wlan/prima/` |

```sh
scp -r image/*             root@192.168.100.1:/lib/firmware/
scp WCNSS_qcom_wlan_nv.bin root@192.168.100.1:/lib/firmware/wlan/prima/
```

**2. 改基带配置**（不插卡开机；插卡用过的先拔卡恢复出厂，全程别插）

设备起来后会出现 `9091` 端口。用 QPST 的 `Service Programming` 连上：
`Read from Phone` → `UMTS System` → `Perf Service Domain` 从 `PS Only` 改成
`CS and PS` → `Write to Phone`。不改这项用不了卡、也收不到短信。

**3. 切到外置卡槽**

浏览器打开 `192.168.100.1`（默认 `admin`），左侧「因特网 → SIM 卡切换」，
选外置卡，密码 `UFIadmin88888`。

重启后 `mmcli -m 0` 能看到 modem 即成功。

## 系统更新

| 层 | 怎么升 | 要刷机 | 数据 |
| --- | --- | --- | --- |
| 用户态软件 | `apt update && apt upgrade`（Arch：`pacman -Syu`） | 否 | 保留 |
| 内核 + 设备树 | `fastboot flash boot boot-*.img` | 只刷 boot（约 19MB） | 保留 |
| rootfs 大版本 | 重刷 rootfs 镜像 | 是 | 清空，先 `msm8916-backup` |

内核不走 apt：发行版内核不支持这颗 SoC。重刷前的备份还原、刷坏怎么退，见设备内
`msm8916-help` 的「九、进 fastboot 与重刷」。

**不要 `apt full-upgrade` 跨大版本**（如 trixie → forky）：没验证过，且内核不会跟着升。
预装软件各自更新：`dpanel update` 拉新镜像，`knock` 更新 fn-knock，其余跟 `apt upgrade`。

## 构建

Actions 页面上两个对称入口（Debian / Ubuntu 输入相同：机型 / 内核系列 / 是否发布 / 构建机），
外加一个 Arch 支线入口：

| 入口 | 文件 | 说明 |
| --- | --- | --- |
| `Build_MSM8916_Debian` | `build-debian.yml` | 固定 distro=debian |
| `Build_MSM8916_Ubuntu` | `build-ubuntu.yml` | 固定 distro=ubuntu |
| `Build_MSM8916_Arch` | `build-arch.yml` | Arch Linux ARM 支线，固定 jz02v10；输入 内核系列 / 是否发布 |
| `Update_upstream_release` | `update-upstream.yml` | 每周探测上游稳定版，不编译 |
| `Build_bootloader` | `build-bootloader.yml` | 自建 lk1st / lk2nd，产物走 artifact，不发 Release |

Debian / Ubuntu 的构建逻辑只有一份，在 `build-image.yml` 里（`workflow_call` 复用），两个入口不直接跑它；
Arch 支线是独立的 `build-arch.yml` + `scripts/build-rootfs-arch.sh`，只复用了内核缓存与 `assemble-image.sh`。

想同时出 Debian 和 Ubuntu 就分别点两次，会并行跑。发布产物带 `Debian13` / `Ubuntu2604` / `Arch`
前缀，如 `MSM8916-Debian13-37`、`MSM8916-Ubuntu2604-12`、`MSM8916-Arch-10`。

内核只编一次、之后复用：`out/kernel` 按「内核版本 + defconfig + fragment + 机型表 +
dts + 补丁 + 构建脚本」的哈希做 `actions/cache`，输入没变就**直接跳过编译**
（只改文档、overlay 时必命中），跳过前会核对 Image.gz、版本号、dtb 份数、模块数。
输入变了才重编，此时源码包与 ccache 也会命中，少下一次 140MB 的 tarball。

**内核可复现**：构建时固定 `KBUILD_BUILD_USER/HOST/TIMESTAMP`（时刻取源码包 `Makefile`
的 mtime），所以同一份输入两次构建出的 `Image.gz` 字节一致 —— Debian 与 Ubuntu 拿到的
内核是同一份字节，缓存里的产物也能与重编结果逐字节对账。

`fn-knock` 的发布包按版本号缓存下载，不再每次重下几十 MB（实测省 60 秒上下）。

机型与设备树的对应关系见上面「支持的机型」。

## 已知限制

- **WiFi 下行 24-35 Mbps、上行 48-59 Mbps**：AP 模式没有发送帧聚合，要跑满用 USB 网卡
- **中继只能同信道**：一块网卡同一时刻只在一个信道，上游换信道时热点得跟着搬（客户端掉一次线）
- **4G 用不了**：本机 aboot 屏蔽了 modem；换未屏蔽机型 + 自备基带固件，步骤见「4G / 插卡」
- **USB 取电**：拔掉即断电，无电池，不能被 WOL 唤醒
- **内存 464MB**：qBittorrent、FileBrowser、mihomo 别长期同时开；第三方面板（1Panel 约 100MB / CasaOS 约 190MB）一次只开一个
- **Arch 支线（PoC）**：仅 `jz02v10`、未上真机验证；不支持 rmtfs/qrtr、exFAT；包为滚动版，构建不可复现

## 许可证

自有文件（workflow、脚本、overlay、配置表）GPL-3.0；`dts/` 设备树源自 Linux 内核
（GPL-2.0），逐文件以 SPDX 为准。
