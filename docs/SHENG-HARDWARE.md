# 小米平板 6S Pro 12.4 硬件信息与频率测试

## 核对 HWiNFO 和 Windows 硬件信息

在 PowerShell 7 中运行 `./scripts/Get-ShengHardware.ps1 -Json`。下列字段可与 HWiNFO 的“主板 → SMBIOS DMI”逐项对照。

- `Smbios.Ranks` 来自 Type 17。安装版固件核对 SMEM 603 v7 中的两段 Rank 容量，只有合计与板载内存容量一致才填写。四条 Type 37 记录连接同一个内存设备，通道数和 Rank 数分别报告。
- `Smbios.UsbCPorts` 和 `Smbios.OnboardDevices` 分别读取 Type 8、Type 41。Adreno 740、Aqstic 和 UFS 控制器使用片上设备记录。第三方工具仍可能需要自己的显卡型号数据库。
- `Panel` 读取内屏 XMI6500 的 EDID 名称和详细时序。只有单屏且能确认活动显示模式时才列出 `Current mode`。在一台 12 GB 平板上，Windows 当前为 3048 × 2032、120 Hz，驱动生成的首条 EDID 时序换算约 98.88 Hz。实际帧率需要另行测量。
- 主板与机箱按固件实际分配的句柄关联。安装版只从启动设备树对应节点读取版本、序列号、资产标签等字段。整机序列号只用于 Type 1。缺少可靠来源的字段保留为空，脚本默认不导出序列号。

旧固件缺少相应记录时，新的查询脚本也可能返回空值。刷新固件后，HWiNFO 是否采用新记录仍取决于它读取的接口。

## 8、12、16 GB 版 CPU 反馈

`a169d18` 实机启动时固件报告安装表成功，但 Windows 在 8 个核心上均记录事件 54，CPU 7 仍为 2925 MHz。此次启动的 `HalAmuInformation` 返回 0，系统未确认 AMU 可用。

`fa060f3` 单独构建 `UEFI-sheng-12gb-feedback-test.img`。它保留 DDR 和 128 MiB SGVR，在显存预留区之前申请 4 KiB 共享页。成功后向 Windows 提供 `SHNGPMU1`，用系统内存描述反馈计数。设备树最高档只用于测试标称值，不修改实际频率或温控。从 v1.9.3.1 起，安装包的三套固件都包含该接口。8 GB 使用 `0x93FFFF000`，12 和 16 GB 使用 `0xA3FFFF000`。安装器自动预装 QcomCpuPerf 0.1.3.0。早期 12 GB 实验版已显示 3.19 GHz，8 GB 和 16 GB 未实机验证。

重启后运行 `./scripts/Get-ShengHardware.ps1 -Json -IncludeCppcBootLog`，查看 `CpuFrequency` 下的 `FeedbackDevicePresent` 和 `FeedbackProblemCode`。前者表示当前能否枚举 `ACPI\SHNG0010`，后者为 28 时表示尚未安装驱动。空值表示无法确定或没有对应设备。设备枚举成功不能证明 Windows 已启用 CPPC。还需检查事件 54、55 及 `PpmMaxMHz`。驱动完成首次有效采样前，反馈计数保持为零。采样可能增加功耗。刷写此实验版存在启动和休眠风险。

## 12 GB 版 Windows CPU 频率测试

`UEFI-sheng-12gb-cppc-test.img` 仅适用于 12 GB 版 sheng。`a169d18` 保留 DDR 识别、四通道记录和 128 MiB 的 SGVR 显存预留。选择 Windows Boot Manager 直接启动 `\EFI\Microsoft\Boot\bootmgfw.efi` 时，固件尝试安装 `SHNGCPPC` 表。日常版和安装包不启用本次 CPU 试验。刷写测试版可能影响启动或休眠，恢复可能需要另一台电脑。

### 基准速度与加速档

测试版为 8 个核心提供 ACPI `_CPC` v3 和 `_PSD`。设备树给出的三个域的最高档分别为 2016、2803.2、3187.2 MHz。旧版把最高档同时作为标称值。新版读取 EPSS 频率表，按照 [Linux 高通驱动的加速标志](https://github.com/torvalds/linux/blob/master/drivers/cpufreq/qcom-cpufreq-hw.c) 区分常规档和加速档，用最高常规档推算 `NominalPerformance` 和 `NominalFrequency`，保留 `HighestPerformance`。若超大核最高常规档为 2956.8 MHz，表中标称值为 2957 MHz。该推算不能代替厂商的持续性能标定。引导调试输出中 `CPPC domain` 后两项以 100 kHz 为单位。

实机启动 `28ba988` 后，UEFI 日志记录了 `CPPC domain 1 nominal/peak (100 kHz): 0/28032` 和 `CPPC SSDT: Unsupported`。Windows 只枚举到一张 SSDT，CPU 7 报告 2925 MHz。该次启动后，调频驱动采样覆盖了大核 20 档和超大核 21 档，频率与设备树逐项一致。启动阶段失败的具体行仍未知。

`a169d18` 在单个域启动读取失败时，保留该域由设备树生成的静态标称估计值（该域最高档），继续检查其他域。日志中的 `DTB fallback` 会列出失败原因、索引和原始值。静态估计值不代表持续频率。生成表的边界或偏移无效时仍会中止安装。

在管理员 PowerShell 7 中运行 `(./scripts/Get-ShengHardware.ps1 -Json -IncludeCppcBootLog | ConvertFrom-Json).CpuFrequency` 可额外读取系统 EFI 分区 `uefi_ring.log` 中的 CPPC 行。无需挂载分区。日志可能残留上次启动的内容，请结合本次启动的 SSDT 数量和事件核对。`CPPC SSDT: Success` 只说明固件安装了表，Windows 是否启用仍需检查。

反馈仍依赖 Arm AMU 周期和参考计数器。引导核心缺少预期的 AMU 特性或计时器频率不为 19.2 MHz 时跳过安装。Windows 还会检查 AMU 计数器启用状态，固件不会强制开启计数器。`28ba988` 将自主模式的 `Desired` 和 `Performance Limited` 存储移到独立的保留页，以测试 Windows 的非缓存映射。它们尚未与调频驱动交换数据，Windows 不能通过它们设置频率或读取真实热限制。`SM8550Perf` 继续负责调频和温控。此试验不改电压、硬件频率表或温度阈值。事件 54 的原因还未确认。

### 在 Windows ARM64 上对比频率

SM8550Perf 2.3.11.0 在屏幕点亮时记录每个频率域上次请求的档位、请求寄存器回读和 EPSS 域状态。只有连续两次读到丢失的最高档请求，且负载、温控和上限都允许时，驱动才会补发一次。域频率偏低本身不会触发补发。补发遵循上游三档温控的第一温度阈值，保守、均衡、激进档分别为 90°C、95°C、100°C。没有有效设置时沿用保守档。常规构建在临时目录应用补丁，保留上游子模块原文件。

独立的 2.3.12.0 诊断版可用 `python scripts/patch_sm8550perf_turbo.py --output out/perf-diag --diagnostics` 准备源码。日常构建不包含新增的中断状态读取。安装诊断版后，手动运行 `WinShengCpuVerify.exe --diagnostics` 会先验证频率表，再请求驱动在下一次调频采样时读取三个 CPU 域的中断状态。只读 `INTR_STATUS`，不清除中断，不调整电压或温控。读取硬件状态有系统崩溃风险。默认运行不触发这项读取。

每个采样序号只输出一次，空列表示没有新的观测值。用 `prior_kHz` 对照同一行的 `readback_kHz` 和 `domain_kHz`，避免把下一次请求与上一次的反馈配对。`peak_domain_at_top_kHz` 为驱动启动后最高档请求与回读一致时的累计峰值。末尾的本次峰值只统计本轮新样本。

在一台 12 GB 设备上，CPU 7 的最高档 3187.2 MHz 对应 `core_count=1`，上一档 2956.8 MHz 对应 5。CPU 3–6 的 2803.2 MHz 对应 4，2707.2 MHz 对应 5。小核 2016 MHz 对应 3。Windows 的单线程负载并不保证其他性能核已经断电。一次 44.4°C 的短测中，X3 的三条独立最高档回读都显示 2956.8 MHz，周期计数最高窗口均值为 2954.69 MHz。中断状态第 2 位在低档也曾置位，可能保留了早先的事件，不能据此判定电压或过热导致了限制。

`tools/WinShengCpuVerify.c` 可用文件开头的 llvm-mingw 命令编译。手动运行 `WinShengCpuVerify.exe` 会短暂占用 CPU 7，采集 16 个约 10 毫秒的窗口。程序只读 `SM8550Perf` 状态，在用户模式读取 PMU 周期计数器，以周期差除以经过时间，估算每个窗口的平均 MHz。检测到温控介入、传感器温度达到 90°C 或状态异常时停止。该工具不会安装驱动，也不随开机运行。

在一台 12 GB 设备上，Windows PPM 报告 2924 MHz。一次测试的 16 个窗口两端驱动均请求 3187.2 MHz，最高窗口均值约 2955 MHz。窗口两端请求相同不能保证中途频率恒定。短采样不能排除更短的加速，也无法单独判断硬件限制来源。

重启后查看 `Get-ShengHardware.ps1 -Json` 的以下结果。独立包的 `before-cppc.json` 记录刷入前状态。

- `CpuFrequency.SsdtCount` 是 Windows 枚举到的 SSDT 总数。注册表可能只列出第一张表。`ShengCppcTablePresent` 为空时无法确认表的身份。
- `CpuFrequency.CppcDisabledCpus` 列出本次启动事件 54 报告的组号和核心编号。空列表只表示未读到对应事件。
- `CpuFrequency.BootPerformance` 记录本次启动事件 55 中的各核数据。`Implementation` 全为 0 表示 Windows 未报告性能管理实现。事件中的标称数值可能在所有核心上相同。
- `CpuFrequency.PpmMaxMHz[7]` 与 `Processor.MaxClockSpeed` 可分别核对 CPU 7 和 WMI 的最高频率。另看任务管理器的基准速度。如果 Windows 枚举到新表后仍显示约 2925 MHz，请检查事件 55 中的性能管理实现。
- 这些读数不能证明实际运行在 3187 MHz，`PrimeRequestMaxMHz` 也只是短时间内驱动请求的最高值。

### 首次试验和格式修正

在 12 GB 实机启动 `1d2bc6a` 后，Windows 枚举到两张 SSDT，8 个核心均记录事件 54，提示固件问题导致 CPPC 被禁用。CPU 7 和 WMI 均报告 2922 MHz。`421d750` 把 `_CPC` 第 13 项（Counter Wraparound Time）从整数 0 改为全零的寄存器描述符，以符合本机 Windows FxPPM 的解析要求。构建会检查 8 个包中每一项的类型。在 `9f12d70` 上重启后，8 个核心仍记录事件 54，Windows 报告 2924 MHz。固件上限为 3187 MHz，驱动曾请求 3187.2 MHz。日志没有给出 CPPC 失败的具体字段。硬件脚本按系统日志中最新的内核启动事件 12 的记录编号筛选事件 54 和 55，避免启动校时遗漏事件。`before-cppc-v2.json` 为第一次试验后的对照数据。

### 合并版的内存通道与 GPU 读数

`9f12d70` 在上述 CPU 修正基础上，针对 SMEM 603 v7 识别到的四通道配置，增加 4 条 SMBIOS Type 37 记录。每条通道引用同一个板载 Type 17 设备，按每通道一个负载建模。总容量和设备数不变。`Channel records` 统计实际关联成功的记录，`Channel #` 可来自 SMEM。CPU-Z ARM64 1.06 的 `Channel #` 实测为空。`8b9648c` 的 DDR 和 CPPC 测试镜像在确认四通道后，将 Type 17 的位置名称改为 `Onboard LPDDR5 (4 ch)`，方便只显示位置名称的工具识别。该改动不控制 `Channel #`。

Adreno 740 与 CPU 共用系统内存。2.19.7.0 驱动向 Windows 固定报告 3200 MHz 和 51.2 GB/s，无法据此确认工具显示的 1600 MHz。当前 KMD 在 SGVR 生效时按 4224 MHz 的 DDR 时钟计划报告等效速率。按每周期两次传输、64 位总线估算为 8448 MT/s 和 67.584 GB/s。其他批次可能有不同的频率计划。此改动仅影响读数，不会改变硬件时钟。刷入 UEFI 不会自动更新显卡驱动。

2.19.10.0 将 WDDM 的 `MemoryFrequency` 和 `MaxMemoryFrequency` 都固定为 4224000000 Hz（4224 MHz），超频字段保持为 0。显存频率显示取自这台设备的 DDR 计划上限，无法反映即时负载或实际工作频率。

当前分支的 2.19.16.0 沿用 2.19.15.0 的上报方式。驱动把等效传输速率写入 WDDM 频率字段，`Get-ShengHardware.ps1` 将该值列为 `Reported transfer rate`（8448 MT/s），`Reported RAM clock` 留空。`GpuMemory` 保留原始字段，便于和旧版驱动对照。

SMEM 603 提供频率计划。高通 Kalama 的 `soc_sleep_stats.c` 可通过 AOP 同步各 DDR 档位的累计驻留时间，两次采样的差值可用于估算区间平均频率。当前 Windows 驱动尚未提供此接口，也未验证可读取的瞬时 DDR 时钟源。2.19.9.0 的实时和超频字段保留为 0，CPU-Z ARM64 1.06 的 Graphics 页面实测显示 0.0 MHz。WDDM 的上限字段与实时字段独立。请勿通过临时内核驱动直接探测 AMU 或内存时钟寄存器，实机测试期间发生过异常重启。

### CPU-Z ARM64 1.06 显存频率显示修正

在 12 GB sheng 和 Adreno 740 驱动 2.19.10.0 上，Windows 固定上报 4224 MHz。CPU-Z ARM64 1.06 的 Graphics 页将 MHz 读数再乘以 0.125，因而显示 528.0 MHz。可选脚本 [patch_cpuz_arm64_memory.py](../scripts/patch_cpuz_arm64_memory.py) 仅将该系数改为 1。本机验证副本显示 4224.0 MHz。数值仍由驱动提供，脚本不会改变硬件频率或启用实时测量。

**副本的 CPUID 数字签名会失效。** 如需保留有效签名，请使用原版，并通过 `Get-ShengHardware.ps1` 的 `Reported RAM clock` 查看 WDDM 读数。

如需生成本地副本，请自行从 [CPUID](https://www.cpuid.com/softwares/cpu-z-arm64.html) 获取原版并解压。在仓库根目录用 Python 3 执行以下命令，将路径替换为本机原版的位置。

```powershell
python scripts/patch_cpuz_arm64_memory.py "$HOME\Downloads\cpuz-arm64_1.06\cpuz_arm64.exe"
```

脚本只接受已验证的 1.06 构建，写入前会校验原版和生成结果的 SHA-256。副本 `cpuz_arm64_sheng.exe` 保存在原版旁边，若已存在则停止。脚本不会运行程序、修改原版或安装驱动。可随时打开原版恢复原有显示。

## 旧版启动请求测试

`UEFI-sheng-12gb-prime-test.img` 仅供 12 GB 版 sheng 验证 Windows 启动时的 CPU 频率识别。该镜像采用 Android Boot v4 格式，不能当作单独的 FD 或双启动补丁使用。它没有自动恢复功能。保留现有可启动环境和恢复手段。仅查看硬件清单无需安装镜像。

## 如何核对 Windows 报告值

在 PowerShell 中运行以下只读命令。项目中的清单脚本位于 `scripts` 目录，独立测试包中它与镜像放在一起。

```powershell
Get-CimInstance Win32_Processor | Select-Object Name,MaxClockSpeed,CurrentClockSpeed
.\Get-ShengHardware.ps1
```

`-Json` 参数可输出 JSON。独立测试包中的 `current-*.json` 可用于对照刷写前的本机记录。请分别比较 `Processor`、`Cache`、`Memory` 和 `PlatformInfo`。内存厂商、配置速率等字段取决于平台协议是否能返回有效数据。固件无法确认的批次信息可能留空。存储列表中的多个条目可能属于同一块 UFS 芯片的不同逻辑单元。

## 查看 CPU、内存和 GPU 字段

```powershell
.\Get-ShengHardware.ps1 -FieldsOnly
.\Get-ShengHardware.ps1 -FieldsOnly -Json
.\Get-ShengHardware.ps1 -FieldsOnly -IncludeMemorySerial
```

`HardwareFields` 表中的 `Value` 是记录值，`Source` 说明它来自哪个接口或规格。`--` 和 JSON 的 `null` 表示当前没有可展示的值。内存序列号默认隐藏。最后一条命令仅供本机查看，导出并分享前请移除序列号。脚本不会修改注册表、驱动或固件。CPU-Z、GPU-Z 等工具还会使用自己的芯片资料库及驱动接口，项目清单中的字段不保证出现在这些工具内。

| 组件与栏目 | 取值和限制 |
|---|---|
| CPU Architecture、Fab、Technology、Model | Armv9-A、AArch64，台积电 4 nm，Snapdragon 8 Gen 2（SM8550）。3187.2 MHz 与 SM8550-AB 档位相符，脚本不凭最高频率断定具体料号。Windows 的 ARMv8 兼容描述保留原样。 |
| CPU 和 GPU 的 TDP | 未找到可核验的独立热设计功耗。充电功率、驱动中的功耗估计和温控阈值不能代替 TDP。 |
| 内存 Channel #、Frequency | 优先采用 SMEM v7 中 1 至 8 范围内的有效通道数，缺失时采用关联的 Type 37 记录数，二者均不可用时标明小米内核 EBI 四通道配置。实时频率、最高计划频点和配置传输率分开显示。 |
| 内存 Module Manuf.、Part Number、Week/Year、Serial Number | 厂商、部件号和序列号取自 Windows 的内存记录。板载 LPDDR5X 未提供可读取的 SPD 生产日期，SMEM 603 也不含生产周次、完整料号或序列号。 |
| GPU Perf Level、Shader/SoC | WDDM 节点 0 返回驱动请求的频率。`hw.c` 中 GMU 等级 2 至 9 顺序对应 220、295、348、401、475、550、615、680 MHz，空闲请求 124.8 MHz 对应等级 1。其他值留空。没有独立的着色器和 SoC 实时时钟读数。 |
| GPU Board Manuf.、Code Name、Technology、Revision | 板厂取自主板。集成 Adreno 740 和 CPU 共用制程。项目芯片 ID `0x43050A01` 对应 Linux 的 C510v2、A7xx Gen 2，GMU 目标 ID 为 `0x07020100`。实际芯片步进未确认。 |
| GPU Cores、ROPs/TMUs | Mesa 为 FD740 定义 6 个 SP。其性能计数模型按每个 SP 两个 USPTP、每个 USPTP 128 个 ALU 计算，合计 1536。这个模型不能直接推算 ROP 或 TMU 数量。 |
| GPU Memory Size、Type、Vendor、Bus Width | 专用容量和共享额度分别来自 WDDM。类型、厂商和数据宽度取自共用的系统内存。3 MiB 片上 GMEM 用于分块渲染，不计入独立显存。 |

规格依据包括[小米平板产品页](https://www.mi.com/global/product/xiaomi-pad-6s-pro-124/)、[小米同款 SoC 的工艺说明](https://www.mi.com/global/product/poco-f6-pro/)、[高通产品简报](https://www.qualcomm.com/content/dam/qcomm-martech/dm-assets/documents/Snapdragon-8-Gen-2-Product-Brief.pdf#page=2)和[小米内核的 EBI 配置](https://github.com/MiCode/Xiaomi_Kernel_OpenSource/blob/29db5d592c5b577aa9d9611da988a5e071d100dd/drivers/interconnect/qcom/kalama.c#L1822-L1828)。

GPU 型号与单元数参见 [Linux Adreno 目录](https://github.com/torvalds/linux/blob/f6d1bb828be5f391126146200bc99f4b4ad0fee3/drivers/gpu/drm/msm/adreno/a7xx_catalog.c#L341-L361)、[Mesa FD740 配置](https://github.com/chaotic-cx/mesa-mirror/blob/7b63d3ca792494f5248602b75965c60463454ffe/src/freedreno/common/freedreno_devices.py#L1262-L1280)、[SP 与 CCU 的对应关系](https://github.com/chaotic-cx/mesa-mirror/blob/7b63d3ca792494f5248602b75965c60463454ffe/src/freedreno/common/freedreno_dev_info.h#L83-L87)和[性能计数模型](https://github.com/chaotic-cx/mesa-mirror/blob/7b63d3ca792494f5248602b75965c60463454ffe/src/freedreno/perfcntrs/freedreno_perfcntr.c#L401-L405)。


## 怎样判断频率和硬件读数

| 清单字段 | 来源与用途 |
|---|---|
| `Processor.MaxClockSpeed` | Windows WMI 处理器报告值，单位 MHz。 |
| `CpuFrequency.SmbiosMaxMHz` | 固件 SMBIOS Type 4 的最高频率，取整到 MHz。 |
| `CpuFrequency.PpmMaxMHz`、`PpmCurrentMHz`、`PpmLimitMHz` | Windows 处理器电源管理接口的逐核值，最后一项对应 sheng 的 CPU 7。 |
| `CpuFrequency.PerformanceImplementation` | 本次开机 Kernel-Processor-Power 事件 55 报告的性能状态实现类型集合。`[0]` 表示这些事件均报告 None，空数组表示没有可用数据。 |
| `CpuFrequency.PrimeRequestMinMHz`、`PrimeRequestMaxMHz` | 对 SM8550Perf 的 12 次只读短采样，表示超大核请求的频率范围。`PrimeUserCapMHz` 为 0 表示用户没有设置上限。驱动不支持查询时看 `Notes`。 |
| `GpuMemory` | 从主显示设备的 WDDM 接口读取渲染能力、专用和共享内存字节数。共享值为共享额度，不代表已用显存。 |
| `Memory`、`PlatformInfo` | 分别对应 SMBIOS 内存记录和平台描述。没有可靠来源的厂商、部件号和速率可能留空。 |

在 12 GB 实机验证 `6325240` 后，SMBIOS 标称 3187 MHz，CPU 7 的 Windows PPM 报告 2925 MHz，SM8550Perf 采样中出现了 3187.2 MHz 请求，事件 55 的性能状态类型仍为 None。启动时的一次请求没有让 Windows 获得持续的性能反馈。这组数据无法确认瞬时硬件频率，也无法据此认定存在 2.92 GHz 的硬件限频。

`Cache` 的 SMBIOS Type 7 汇总共享 L3 为 8192 KiB。在这台设备上，Windows 逻辑处理器接口为八个核心分别列出一份 8192 KiB，任务管理器合计 64 MiB。显卡为集成式 Adreno 740，WDDM 可报告 0 专用显存。`Display.AdapterRAM` 是驱动提供的兼容值，和 WDDM 分段查询可能不同。

## 任务管理器内存显示测试

`5aa977c` 只在 12 GB DDR 测试镜像中修改 SMBIOS。Type 16 和 Type 17 各描述一个已装配的板载内存设备。板载内存无法拆换，四通道不代表四个插槽。本版将外形从 Row of Chips 改为 Chip，类型仍按 SMBIOS 的 LPDDR5 家族编码 `0x23` 报告。Windows 可能省略某些栏目。

当 SMEM 记录与已观察到的四通道计划特征匹配，且平台尚未填写速率时，测试版按最高启用频点 4224 MHz 和每周期两次传输的假设，将 8448 MT/s 写入 Type 17 的最大及配置速率。此处假设启用上限对应配置上限，**8448 MT/s 是用于测试界面显示的估算值**。它未经独立测量。固件不修改内存频率、时序或电压，也不会为不匹配的频率表指定速率。`DdrProbe.EstimatedRateMTs` 和 `HardwareFields` 中的来源可用于识别此估算。

重启后可在任务管理器的“性能 → 内存”查看显示情况，并对照以下系统读数。

```powershell
Get-CimInstance Win32_PhysicalMemoryArray | Select-Object MemoryDevices,Use
Get-CimInstance Win32_PhysicalMemory | Select-Object DeviceLocator,FormFactor,SMBIOSMemoryType,Speed,ConfiguredClockSpeed,Manufacturer
```

## 独立 DDR 读取测试

`UEFI-sheng-12gb-ddr-test.img` 只适用于 12 GB sheng 的独立 UEFI 启动布局。它在启动时只读高通 SMEM 项目 603，不修改 DDR 时钟、电压或时序，也不启用 Prime 启动调频实验。更新启动分区有无法启动的风险，测试版没有自动回退功能。

`b6d4e4e` 在实机上找到了 536 字节的记录，但整体验证失败后连同厂商信息一起丢弃。旧日志没有保存失败字段。`6ec2119` 按 v7 布局独立处理身份和频率计划，且仅在识别 LPDDR5 或 LPDDR5X 和已知 MR5 代码时补充 Type 17 厂商。已由平台填写的厂商会保留。

在一台 12 GB sheng 上重启验证后，固件读到 `MR5=0xFF` 和 4 个通道，SMBIOS Type 17 与 Windows 均报告 Micron。11 个计划项中有 10 个有效项、1 个启用的零频点，最高有效项为 4224 MHz。旧版会因为零频点拒绝整条记录。其他批次仍需读取各自的 MR5，不能统一指定厂商。

`Type` 显示项目写入的 `LPDDR5X` 平台标签，`Firmware type` 显示 SMEM 类型码。本次实机为 `8`（LPDDR5），两者有差异。仅凭这两个字段无法核定具体颗粒型号。频率计划同样不足以确认实时频率和 Windows 配置速率。

重启进入 Windows 后，可在 PowerShell 中查看以下各项。

```powershell
$info = .\Get-ShengHardware.ps1 -Json | ConvertFrom-Json
$info.Memory
$info.DdrProbe
$info.PlatformInfo | Where-Object { $_ -like 'DDR:*' }
```

- `Memory.Manufacturer` 是 Windows 从 Type 17 读取的结果。`DdrProbe.Mr5` 为固件记录的厂商代码，`0x01`、`0x06`、`0x13` 和 `0xFF` 分别对应 Samsung、SK hynix、长鑫和 Micron。`DeviceType` 为 8 或 9 时分别代表 LPDDR5 和 LPDDR5X。未知代码保留在诊断中。没有 v7 诊断时 `DdrProbe` 为空，可以从 `PlatformInfo` 区分未交接、未找到和长度不支持等情况。
- `ReportedChannels` 和 `ReportedRows` 保留原始通道数和计划行数。固件固定检查 14 个槽位。`UsedRows`、`ZeroRows` 和 `OutOfRangeRows` 分别计数已启用的有效行、零频点和超出 1000 至 5000000 kHz 范围的行。`PlanNotes` 解释 `flags`，位值 1 表示计数范围外有启用项，2 表示启用字节大于 1，4 表示有重复或下降的频点。
- `MaxPlanKHz` 只代表最高有效计划频点。没有有效行时留空。小米设备树中的频率表也以 kHz 表示。当前没有可靠的换算依据将其写入以 MT/s 表示的 Type 17 速率字段。该记录不提供完整 SPD 时序、模块序列号和部件号。

### 数据来源

- [高通 DDR 驱动](https://github.com/Rivko/android-firmware-qti-sdm670/blob/main/boot_images/QcomPkg/Include/api/boot/ddr_drivers.h#L96)给出项目编号。[构建所用 DDRDetails.h](https://github.com/UniXNU/uefi-sheng/blob/sheng/Silicon/Qualcomm/QcomPkg/Include/Protocol/DDRDetails.h)定义 AArch64 布局，编译时校验长度和字段偏移。
- [高通 Linux SMEM 驱动](https://github.com/torvalds/linux/blob/f6d1bb828be5f391126146200bc99f4b4ad0fee3/drivers/soc/qcom/smem_dramc.c)通过长度推断结构版本，并扫描 v7 的全部 14 个频率槽位。[SM8550 的 MR5 解码示例](https://github.com/LineageOS/android_kernel_motorola_sm8550-modules/blob/e1b7dc6e6c462351535a9a3ef8cf4719af1be4d1/motorola/drivers/mmi_info/mmi_ram_info.c#L171-L226)提供了厂商代码对照。
- [小米 sheng 的 Kalama 设备树](https://github.com/MiCode/kernel_devicetree/blob/c4e85e1569f8acbbfe8e6dd694623aa56e424c60/qcom/kalama.dtsi#L2999-L3010)和 [DCVS 单位说明](https://github.com/MiCode/kernel_devicetree/blob/c4e85e1569f8acbbfe8e6dd694623aa56e424c60/bindings/soc/qcom/qcom%2Cdcvs.txt#L24-L29)可用于对照频率计划。

## 频率测试的范围

- 仅当直接启动 `\EFI\Microsoft\Boot\bootmgfw.efi` 并退出 UEFI 启动服务时，测试版才检查超大核频率表。频率表无效、最高档不匹配、已有相同或更高请求、任一超大核温度读数无效或达到 80 °C 时，跳过本次请求。
- 通过检查后，固件仅请求一次芯片已有的 3187.2 MHz 档位。该请求可能增加启动功耗和发热，持续到后续调频组件更新它。日常版、常规安装包和看门狗测试版不启用该功能。
- Windows 的 `MaxClockSpeed` 以整数 MHz 表示。对比原值和 3187 即可判断启动时请求是否影响系统报告。`CurrentClockSpeed` 可能随负载变化，数值相同也无法证明实测频率。SM8550Perf 的请求记录、SMBIOS 上限和 Windows 电源管理读数各有用途。
- 尚未实现 Windows PEP/CPPC 的动态性能反馈。仅凭静态表或启动时的一次请求，无法保证 Windows 能显示实时频率。

## 硬件描述的依据

- `Resources/sheng.dtb` 记录了三个调频域的最高档位 2016、2803.2、3187.2 MHz，以及每个 CPU 的缓存引用。`scripts/sheng_pptt.py` 根据这些引用生成 ACPI PPTT，两个小核共享的 L2 和所有核心共享的 L3 各计算一次。整颗芯片的 L1 指令和数据缓存各 288 KiB，L2 合计 3456 KiB，L3 为 8192 KiB。部分 Windows 版本可能按逻辑处理器重复计数。
- SMBIOS Type 4 描述 ARMv9 处理器，Type 7 提供缓存容量，Type 11 提供平台与外设型号，Type 17 描述板载 LPDDR5X。Windows 的设备驱动仍负责枚举实际外设。
- 在 UEFI 子模块根目录运行 `python scripts/sheng_pptt.py` 可检查表与设备树是否一致。更新设备树后，使用 `--write` 重新生成并审阅差异。
