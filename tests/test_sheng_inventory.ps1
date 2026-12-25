# Run the same read-only script on a hosted Windows runner or a real sheng.
$ErrorActionPreference = 'Stop'
$live = . "$PSScriptRoot/../scripts/Get-ShengHardware.ps1" -Json | ConvertFrom-Json
if (!$live.System -or !$live.Processor -or !$live.CpuFrequency) { throw 'Incomplete inventory' }
if ($live.Memory | Where-Object { $_.PSObject.Properties['SerialNumber'] }) { throw 'Unexpected private memory data' }
if ($live.System.Model -ne 'Pad 6S Pro 12.4' -and $live.HardwareFields.Count) { throw 'Unexpected sheng defaults' }
$ring = @('[WIN] 2. UFS=1 SCSI=1 BLK=134 FS=8', 'unrelated data',
    '[WIN] CPPC domain 1 DTB fallback: domain enable index=0 raw=0xFFFFFFFF',
    '[WIN] CPPC domain 1 nominal/peak (100 kHz): 28032/28032',
    '[WIN] CPPC SSDT: Success', '[WIN] CPPC SSDT: Unsupported')
$lines = @(Get-ShengCppcLogLines ($ring -join "`r`r`n"))
if ($lines.Count -ne 3 -or ($lines -join '|') -ne ($ring[2..4] -join '|')) { throw 'Unexpected CPPC firmware log' }
if (@(Get-ShengCppcLogLines $ring[4]).Count) { throw 'Accepted unframed CPPC output' }
$sample = @('DDR: SMEM 603 v7 MR5=0x06 type=9 ch=2 count=0', 'DDR: MR5 applied to Type 17',
    'DDR: plan kHz max=4224000 used=1 zero=1 bad=2', 'DDR: plan kHz first=4224000 last=4224000 flags=0x07')
$mock = @{
    System = @{ Manufacturer='Xiaomi'; Model='Pad 6S Pro 12.4' }
    Board = @{ Manufacturer='Xiaomi' }
    Processor = @{ Name='Snapdragon(TM) 8 Gen 2'; MaxClockSpeed=2924 }
    CpuFrequency = @{ ShengCppcTablePresent=$true; PpmMaxMHz=@(1670,1669,1669,2708,2708,2708,2708,2925); PerformanceImplementation=@(0) }
    Memory = @(@{ Manufacturer='SK hynix'; SerialNumber='TEST_ONLY'; DataWidth=64; BankLabel='LPDDR5X' })
    GpuMemory = @{ Name='Adreno 740'; DriverNodeHz=475000000; DedicatedVideoBytes=0; SharedSystemBytes=5GB }
    DdrProbe = Get-ShengDdrInventory $sample
}
if ($mock.DdrProbe.PlanNotes.Count -ne 3 -or $mock.DdrProbe.ZeroRows -ne 1 -or $mock.DdrProbe.OutOfRangeRows -ne 2) { throw 'Lost plan diagnostics' }
function Confirm-Field($Rows, $Field, $Expected) {
    $found = @($Rows | Where-Object { $_.Field -eq $Field })
    if ($found.Count -ne 1 -or $found[0].Value -ne $Expected) { throw "Unexpected value for $Field" }
}
# Use deliberately unrelated channel and rank counts. Upper Type 17 bits are flags.
$header = [byte[]]@(0,3,10,0,0,0,0,0)
$ramRow = [byte[]]::new(30)
$ramRow[0]=17; $ramRow[1]=28; $ramRow[2]=5; $ramRow[13]=48; $ramRow[27]=0x42
$records = [byte[]]@(
    8,9,6,0,0,0,0,0x23,0x10,0,0,
    8,9,7,0,0,0,0,0x12,0x10,0,0,
    41,11,8,0,1,0x90,1,255,255,255,255,65,0,0,
    41,11,9,0,1,0x07,1,255,255,255,255,66,0,0,
    41,11,10,0,1,0x83,1,255,255,255,255,67,0,0,
    127,4,255,255,0,0)
$mock.Smbios = [Sheng.CpuReader]::DecodeSmbios($header + $ramRow + $records)
$mock.Panel = @{ Product='XMI6500'; Name='Pad 6S Pro'; OnlyActiveMonitor=$true; EdidNativeModesHz=@(98.88,60.02) }
$mock.Display = @(@{ CurrentHorizontalResolution=3048; CurrentVerticalResolution=2032; CurrentRefreshRate=120 })
$panelFields = Get-ShengFields $mock
Confirm-Field $panelFields 'USB-C ports' 1
Confirm-Field $panelFields 'Onboard devices' 'UFS, Video'
Confirm-Field $panelFields 'Ranks' 2
Confirm-Field $panelFields 'EDID product' 'XMI6500'
Confirm-Field $panelFields 'EDID name' 'Pad 6S Pro'
Confirm-Field $panelFields 'EDID timings' '98.88, 60.02 Hz'
Confirm-Field $panelFields 'Current mode' '3048 x 2032 @ 120 Hz'
$mock.Panel.OnlyActiveMonitor=$false
$mock.Smbios = [Sheng.CpuReader]::DecodeSmbios($header + $ramRow + $ramRow)
if (Get-ShengFields $mock | Where-Object Field -In 'Current mode','Ranks','USB-C ports','Onboard devices') {
    throw 'Inferred a single-panel mode or unsupported SMBIOS data'
}
$ramRow[27]=0
$mock.Smbios = [Sheng.CpuReader]::DecodeSmbios($header + $ramRow)
if ($null -ne $mock.Smbios.Ranks) { throw 'Treated an unknown rank as a count' }
$mock.Panel=$null
$mock.Smbios=$null
$fields = Get-ShengFields $mock
foreach ($name in @('Qualcomm(R) Adreno(TM) 740', "Adreno$([char]0x2122) 740", 'Adreno 740')) {
    $mock.GpuMemory.Name = $name
    Confirm-Field (Get-ShengFields $mock) 'Code Name' 'C510v2 / A7xx Gen 2'
}
# An installed SSDT alone must not change the independently reported speeds.
Confirm-Field $fields 'Sheng CPPC table' $true
Confirm-Field $fields 'Prime PPM maximum' '2925 MHz'
Confirm-Field $fields 'Windows maximum' '2924 MHz'
Confirm-Field $fields 'Performance implementation' '0'
$mock.CpuFrequency.ShengCppcTablePresent = $null
$mock.CpuFrequency.SsdtCount = 2
$mock.CpuFrequency.FeedbackDevicePresent = $true
$mock.CpuFrequency.FeedbackProblemCode = 28
Confirm-Field (Get-ShengFields $mock) 'Feedback device present' $true
Confirm-Field (Get-ShengFields $mock) 'Feedback problem code' 28
$mock.CpuFrequency.FeedbackProblemCode = 0
Confirm-Field (Get-ShengFields $mock) 'Feedback problem code' 0
$mock.CpuFrequency.LinkedMemoryChannels = 4
$mock.CpuFrequency.SmbiosMaxMHz = 3187
$mock.CpuFrequency.SampleCount = 12
$mock.CpuFrequency.PrimeRequestMaxMHz = 3187.2
$mock.Memory[0].DeviceLocator='Onboard LPDDR5 (4 ch)'
$mock.GpuMemory.ReportedMaxMemoryHz = 4224000000L
$mock.GpuMemory.ReportedPeakBytesPerSec = 67584000000L
$mock.CpuFrequency.CppcDisabledCpus = @('0/0','0/7')
$rejected = Get-ShengFields $mock
if ($rejected | Where-Object Field -eq 'Sheng CPPC table') { throw 'Assumed identity of second SSDT' }
Confirm-Field $rejected 'SSDT count' 2
Confirm-Field $rejected 'Windows maximum' '2924 MHz'
Confirm-Field $rejected 'Firmware maximum' '3187 MHz'
Confirm-Field $rejected 'Highest Prime request' '3187.2 MHz'
Confirm-Field $rejected 'Device locator' 'Onboard LPDDR5 (4 ch)'
Confirm-Field $rejected 'Channel records' 4
Confirm-Field $rejected 'Reported RAM clock' $null
Confirm-Field $rejected 'Reported RAM maximum' '4224 MHz'
Confirm-Field $rejected 'Reported peak bandwidth' '67.584 GB/s'
$mock.GpuMemory.ReportedMemoryHz = 4224000000L
$fixedGpu = Get-ShengFields $mock
Confirm-Field $fixedGpu 'Reported RAM clock' '4224 MHz'
Confirm-Field $fixedGpu 'Reported RAM maximum' '4224 MHz'
Confirm-Field $fixedGpu 'Frequency' $null
if (($fixedGpu | Where-Object Field -eq 'Reported RAM clock').Source -notmatch 'fixed') { throw 'Missing fixed clock label' }
$mock.GpuMemory.ReportedMemoryHz = 8448000000L
$mock.GpuMemory.ReportedMaxMemoryHz = 8448000000L
$effectiveGpu = Get-ShengFields $mock
Confirm-Field $effectiveGpu 'Reported RAM clock' $null
Confirm-Field $effectiveGpu 'Reported RAM maximum' '8448 MT/s'
Confirm-Field $effectiveGpu 'Reported transfer rate' '8448 MT/s'
Confirm-Field $effectiveGpu 'Frequency' $null
Confirm-Field $rejected 'CPPC disabled' '0/0, 0/7'
Confirm-Field $fields 'Perf Level' 'GMU 6'
Confirm-Field $fields 'Memory Size' '0 MiB dedicated'
Confirm-Field $fields 'Memory Vendor' 'SK hynix'
Confirm-Field $fields 'Channel #' 2
Confirm-Field $fields 'Maximum plan frequency' '4224 MHz'
Confirm-Field $fields 'Frequency' $null
Confirm-Field $fields 'Serial Number' $null
Confirm-Field (Get-ShengFields $mock -ShowMemorySerial) 'Serial Number' 'TEST_ONLY'
$sample[2]='DDR: plan kHz max=0 used=0 zero=1 bad=0'
$mock.DdrProbe = Get-ShengDdrInventory $sample
$mock.GpuMemory.DriverNodeHz=123
$mock.Memory[0].Manufacturer='Not Specified'
$fields = Get-ShengFields $mock
Confirm-Field $fields 'Maximum plan frequency' $null
Confirm-Field $fields 'Perf Level' $null
Confirm-Field $fields 'Memory Vendor' $null
if ($null -ne (Get-ShengDdrInventory @('DDR: SMEM 603 unavailable or unsupported (536 bytes)'))) { throw 'Accepted legacy diagnostics as v7' }
# Observed v7 layout: one enabled zero row and a type code that differs
# from the board label. Both sources must remain visible and independent.
$mock.DdrProbe = Get-ShengDdrInventory @(
    'DDR: SMEM 603 v7 MR5=0xFF type=8 ch=4 count=11', 'DDR: MR5 applied to Type 17',
    'DDR: plan kHz max=4224000 used=10 zero=1 bad=0', 'DDR: plan kHz first=200000 last=4224000 flags=0x00')
$mock.Memory[0].Manufacturer='Micron'
$fields = Get-ShengFields $mock
Confirm-Field $fields 'Module Manuf.' 'Micron'
Confirm-Field $fields 'Memory Vendor' 'Micron'
Confirm-Field $fields 'Type' 'LPDDR5X'
Confirm-Field $fields 'Firmware type' 'LPDDR5'
Confirm-Field $fields 'Maximum plan frequency' '4224 MHz'
Confirm-Field $fields 'Configured transfer rate' $null
if ($mock.DdrProbe.Mr5 -ne '0xFF' -or $mock.DdrProbe.UsedRows -ne 10 -or $mock.DdrProbe.ZeroRows -ne 1) { throw 'Incorrect v7 fields' }
$mock.DdrProbe = Get-ShengDdrInventory @('DDR: SMEM 603 v7 MR5=0xFF type=8 ch=4 count=11', 'DDR: Type 17 plan estimate 8448 MT/s')
$mock.MemoryArray = @(@{ Use=3; MemoryDevices=1 })
$mock.Memory[0].Capacity = 12GB
$mock.Memory[0].ConfiguredClockSpeed = 8448
$fields = Get-ShengFields $mock
Confirm-Field $fields 'Devices populated' '1 / 1'
Confirm-Field $fields 'Configured transfer rate' '8448 MT/s'
if (($fields | Where-Object Field -eq 'Configured transfer rate').Source -notlike '*estimate*') { throw 'Estimate not labeled' }
$mock.DdrProbe=$null
Confirm-Field (Get-ShengFields $mock) 'Firmware type' $null
Confirm-Field (Get-ShengFields $mock) 'Channel #' 4
$mock.CpuFrequency.LinkedMemoryChannels = 2
Confirm-Field (Get-ShengFields $mock) 'Channel #' 2
$mock.System.Model='Other'
if (Get-ShengFields $mock) { throw 'Unexpected platform defaults' }
'PASS sheng DDR v7, inventory sources and serial privacy'
