# Venus 视频编解码固件（msm8916）

- `venus.mbn`：来自 linux-firmware `qcom/venus-1.8/venus.mbn`（Ubuntu 包
  `linux-firmware-qualcomm-graphics` 20261124.git9a364ea4 解压，992976 字节，
  sha256 `f2089a12976b5c798a13742ff5bfea76521f114623c584052426ab0a5dc0870c`）。
- linux-firmware 里 `qcom/venus-1.8/venus.mdt` 是指向 `venus.mbn` 的软链，内容相同；
  构建脚本把这一份同时拷成 `venus.mbn` 和 `venus.mdt` 到 `/lib/firmware/qcom/venus-1.8/`。
- 对应 `&venus` 节点（dtsi 已 `status = "okay"`）。放上固件后 qcom-venus 探针成功，
  出现 `/dev/video0`（解码）与 `/dev/video1`（编码）；缺固件时 probe 返回 -22。
- 用户态编码/解码需另装 `v4l-utils` / `ffmpeg` / `gstreamer` 之类；镜像只带固件与内核驱动。
