# 小米平板 6S Pro 内屏亮度与 HDR 测试

Adreno 740 2.19.38.0 通过 Windows 快捷设置调节亮度。按 `Win+A`，将亮度拉到 100% 即请求双路背光 HBM 最高档。99% 对应常规亮度上限。开启 HDR 后仍可调暗。Windows 可能因节电或温控降低亮度。长时间使用高亮会增加耗电和发热，尚未验证 Android 厂商热管理策略在 Windows 上的等效行为。

驱动通过 WDDM Brightness 3 提供 4096 个相对亮度档位。实际滑条步数由 Windows 决定。旧接口仍支持 0–100%。双 KTZ8866 使用 11 位亮度码，相邻逻辑档位可能映射到同一个亮度码。最低档保留可读亮度，息屏才关闭背光。HBM 写入会核对两颗芯片，写入失败时尝试恢复常规上限。日志中的 `verified=1` 仅证明寄存器回读一致。

HDR 标称峰值为 900 尼特，全屏参考值为 700 尼特，实际亮度需要仪器测量。内屏接受 RGB10 输入，在 8 位 DSC 输出之前应用抖动。已删除旧版强制切换面板至 10 位的试验代码。Windows 显示 8 位是预期行为。

## 如果 Windows 仍显示 300 尼特

仅连接内屏，用当前用户在包根目录打开 PowerShell。以下命令默认只读。

```powershell
.\scripts\Check-ShengHdrProfile.ps1
```

仅当当前用户为 XMI6500 内屏选用了 `Xiaomi Pad 6S Pro.icc` 且其 MHC2 峰值为 300 尼特时，才考虑用 `-Action UseDriver` 移除此 HDR 关联。原文件保留。用 `-Action Restore` 恢复关联。两个操作均支持 `-WhatIf`。如果已经有其他校准，请保留原设置。此工具不会自动运行。

## 参考

- [小米产品规格](https://www.mi.com/global/product/xiaomi-pad-6s-pro-124/specs/)
- [MiCode sheng 背光实现](https://github.com/MiCode/vendor_opensource_display-drivers/blob/6461221b68908b990e1fa2b60feaa812cb944ef5/msm/mi_disp/mi_backlight_ktz8866.c)
- [MiCode N81A DSC 参数](https://github.com/MiCode/vendor_qcom_proprietary_display-devicetree/blob/0af012cb525b81e293ddc83a5a5c41538946489a/display/dsi-panel-n81a-36-02-0a-dualdsi-dsc-lcd-video-qcomcommon.dtsi)
