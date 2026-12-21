# Adreno 306 固件（GPU）

来源：上游 `linux-firmware`（`qcom/a300_pm4.fw`、`qcom/a300_pfp.fw`），
许可 `LICENSE.qcom`（Redistributable）。本仓库只放了这两个 10KB 的小文件，
不随 WCNSS/基带固件混放。

| 文件 | 大小 | sha256 | 作用 |
| --- | --- | --- | --- |
| `a300_pm4.fw` | 9220 B | `f78c57e879e96a2c0ceeea31dbd30f7f1d4526f9c876e80481c654f08daaecd3` | Adreno 306 命令流微码（PM4） |
| `a300_pfp.fw` | 1156 B | `b6e66400d46d52dc343d370b94362d564a765994bda47dc026961dd47a9ca7a9` | Adreno 306 片元/顶点处理器微码（PFP） |

构建时由 `scripts/build-rootfs.sh` / `scripts/build-rootfs-arch.sh` 复制到 rootfs 的
`/lib/firmware/qcom/`（内核按 `qcom/a300_pm4.fw`、`qcom/a300_pfp.fw` 请求）。

配套条件（缺一不可）：

1. 设备树 `&gpu { status = "okay"; };`（当前只对 `jz02v10` 启用，见 `dts/msm8916-thwc-jz02v10.dts`）；
2. `/etc/modprobe.d/msm-gpu-render-only.conf`：`options msm separate_gpu_kms=1`；
3. Mesa freedreno 用户态（`libgl1-mesa-dri` 里的 `kgsl_dri.so` 等 / Arch `mesa`）。

参考实现与真机验证：`Evsdrg/UFI-debian-new-kernel`（7.2.9 + UFI103s，render-only 跑通 GLES 3.0 FD307）。
