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

## 七档刷新率测试（Adreno 740 2.19.39.0）

内屏使用小米 N81A 量产面板的三组时序，提供 30、48、50、60、90、120、144 Hz。首选模式仍为 120 Hz。在 Windows“设置 → 系统 → 屏幕 → 高级显示”中手动选择。切换时驱动核对两路 DSI 完成状态及扫描时序，异常时尝试恢复上一个档位。请保存工作后再试，出现花屏、闪烁或触控异常时回到 120 Hz。

2.19.39.0 提供离散刷新率，不含原生 DRR。若 Windows 的“可变刷新频率”仍显示“不支持”，可通过下列命令单独检查七档是否可用。

只连接内屏，在包根目录执行。第一条只读，第二条临时切到 90 Hz，三秒后尝试恢复。第三条是可选的空闲切档，30 秒没有输入时降到 60 Hz，恢复操作后切回启动脚本时的刷新率。它不会自行启动，也不检测视频帧率。播放视频和游戏时可用 Ctrl+C 退出。请勿同时使用其他刷新率自动切换工具。

```powershell
.\scripts\Invoke-ShengRefresh.ps1
.\scripts\Invoke-ShengRefresh.ps1 -Action Trial -TrialHz 90
.\scripts\Invoke-ShengRefresh.ps1 -Action Auto -IdleHz 60 -IdleSeconds 30
```

脚本不保存系统显示配置。检测到手动改档或连接外屏时会停止接管。强制结束进程或改变屏幕拓扑后可能需要手动选回原档位。

## Windows 动态刷新率与 HDR10 测试（Adreno 740 2.19.41.0）

请勿安装 2.19.40.0。实机出现过系统找不到活动显示路径的故障。2.19.41.0 保留原有启动和外接显示路径，仅在枚举内屏目标模式时请求 V2 接口。若 Windows 拒绝该模式集，驱动会重建固定档位。

驱动使用 WDDM 3.0 和 VidPn V2。仅内屏的 120 Hz 模式提供 60 Hz 下限。Windows 下发慢帧间隔连续三次后，驱动尝试切到 60 Hz，快速帧或取消延长请求时恢复 120 Hz。两档共用小米的水平时序和面板指令。144 Hz、外接 DP 和复制屏不参与动态切换。实际仅有两档，不能据此认定支持游戏逐帧连续可变刷新率或 FreeSync。

在“高级显示”选择内屏 120 Hz 后检查动态刷新率是否可用。请先停止可选的空闲切档脚本。Windows 需要实际下发帧时长，驱动日志出现 `N81A DRR` 并记录物理频率变化才能确认切换。切换失败后驱动尝试恢复并暂停动态请求。可继续手动选择固定档。

HDR10 静态元数据用于选择高光曲线。内容峰值缺失时参考母版亮度，无效值沿用基础曲线。物理链路保留 8 位 DSC 和抖动。此功能不包含 HDR10+ 动态元数据或第三方认证，Windows 的 HDR 认证栏可能仍然显示未找到。
