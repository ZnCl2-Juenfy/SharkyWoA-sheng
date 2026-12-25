# Read-only inventory for sheng. Serials are private by default. Never export UUIDs, host names or network addresses.
[CmdletBinding()]
param([switch]$Json, [switch]$FieldsOnly, [switch]$IncludeMemorySerial, [switch]$IncludeCppcBootLog)
$ErrorActionPreference = 'Stop'
function Get-ShengCppcLogLines([string]$Text) {
    # ShengFlushLogs overwrites from offset zero. Ignore any previous tail.
    $started = $false
    foreach ($line in $Text -split '[\r\n]+') {
        if ($line -match '^\[WIN\] 2\. UFS=\d+ SCSI=\d+ BLK=\d+ FS=\d+$') {
            if ($started) { break }
            $started = $true
        }
        if (!$started) { continue }
        if ($line -match '^\[WIN\] CPPC domain [0-2] (nominal/peak \(100 kHz\): \d{1,5}/\d{1,5}|DTB fallback: [a-z ]{1,32} index=\d{1,2} raw=0x[0-9a-f]{8})$') {
            $line
        } elseif ($line -match '^\[WIN\] CPPC SSDT: [a-z ]{1,48}$') {
            $line
            break
        }
    }
}

function Read-ShengCppcLog {
    # Read the bounded firmware log through the existing system volume path.
    # Never mount the ESP or expose unrelated boot messages.
    $paths = @(Get-Partition -ErrorAction Stop | Where-Object IsSystem |
        Select-Object -ExpandProperty AccessPaths | Where-Object { $_.StartsWith('\\?\Volume{') })
    if ($paths.Count -ne 1) { throw 'System volume path unavailable' }
    $file = [IO.File]::OpenRead($paths[0] + 'uefi_ring.log')
    try {
        if ($file.Length -gt 0x6ff0) { throw 'Unexpected ring length' }
        $reader = [IO.StreamReader]::new($file, [Text.Encoding]::ASCII, $false)
        try { Get-ShengCppcLogLines $reader.ReadToEnd() } finally { $reader.Dispose() }
    } finally { $file.Dispose() }
}

function Get-ShengCpuInventory([ref]$Smbios) {
    # Windows power data, firmware rating and requested EPSS votes are distinct.
    $data = [ordered]@{
        SmbiosMaxMHz = $null
        ShengCppcTablePresent = $null; SsdtCount = $null; BootPerformance = @()
        CppcDisabledCpus = @()
        FeedbackDevicePresent = $null; FeedbackProblemCode = $null
        PpmMaxMHz = @(); PpmCurrentMHz = @(); PpmLimitMHz = @()
        PrimeRequestMinMHz = $null; PrimeRequestMaxMHz = $null
        PrimeUserCapMHz = $null; SampleCount = 0; Notes = @()
    }
    try {
        if (-not ('Sheng.CpuReader' -as [type])) {
            Add-Type -ErrorAction Stop -TypeDefinition @"
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
namespace Sheng {
    public static class CpuReader {
        [DllImport("kernel32.dll", SetLastError=true)]
        static extern uint GetSystemFirmwareTable(uint provider, uint id, [Out] byte[] bytes, uint size);
        [DllImport("kernel32.dll")] static extern uint GetActiveProcessorCount(ushort group);
        [DllImport("powrprof.dll")]
        static extern uint CallNtPowerInformation(int level, IntPtr input, uint size, [Out] uint[] output, uint length);
        [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
        static extern SafeFileHandle CreateFile(string path, uint access, uint share, IntPtr attrs, uint mode, uint flags, IntPtr template);
        [DllImport("kernel32.dll", SetLastError=true)]
        static extern bool DeviceIoControl(SafeFileHandle h, uint code, IntPtr input, uint size, [Out] uint[] output, uint length, out uint used, IntPtr ov);

        [DllImport("kernel32.dll", SetLastError=true)]
        static extern uint EnumSystemFirmwareTables(uint provider, [Out] byte[] bytes, uint size);
        public static int CountSsdts() {
            const uint acpi = 0x41435049;
            uint n = EnumSystemFirmwareTables(acpi, null, 0);
            if (n == 0 || n > 65536 || n%4 != 0) throw new InvalidOperationException("ACPI inventory unavailable");
            byte[] tables = new byte[n];
            if (EnumSystemFirmwareTables(acpi, tables, n) != n) throw new InvalidOperationException("ACPI inventory changed");
            int count = 0;
            for (int i = 0; i < n; i += 4) if (BitConverter.ToUInt32(tables, i) == 0x54445353) count++;
            return count;
        }
        public sealed class SmbiosInfo {
            public int MaxMHz, LinkedChannels;
            public int? Ranks, UsbCPorts;
            public string[] OnboardDevices;
        }
        public static SmbiosInfo ReadSmbios() {
            const uint rsmb = 0x52534d42;
            uint n = GetSystemFirmwareTable(rsmb, 0, null, 0);
            if (n < 8 || n > 16777216) throw new InvalidOperationException("Invalid RSMB size");
            byte[] b = new byte[n];
            if (GetSystemFirmwareTable(rsmb, 0, b, n) != n || BitConverter.ToUInt32(b,4) != n-8)
                throw new InvalidOperationException("Incomplete RSMB");
            return DecodeSmbios(b);
        }
        public static SmbiosInfo DecodeSmbios(byte[] b) {
            int device = -1, linked = -1;
            var info = new SmbiosInfo();
            var onboard = new System.Collections.Generic.List<string>();
            for (int i=8; i+4<=b.Length && b[i]!=127;) {
                int len=b[i+1];
                if (len<4 || i+len>b.Length) throw new InvalidOperationException("Invalid SMBIOS record");
                if (b[i]==4 && len>=22 && info.MaxMHz==0) info.MaxMHz = BitConverter.ToUInt16(b,i+20);
                if (b[i]==8 && len>=9 && b[i+7]==0x23 && b[i+8]==0x10)
                    info.UsbCPorts = (info.UsbCPorts ?? 0) + 1;
                if (b[i]==17) {
                    device = device == -1 ? BitConverter.ToUInt16(b,i+2) : -2;
                    // SMBIOS 3.10 expanded the rank field from four to five bits.
                    int mask = b[1]>3 || (b[1]==3 && b[2]>=10) ? 31 : 15;
                    if (len>=28 && BitConverter.ToUInt16(b,i+12)!=0 && (b[i+27] & mask)!=0)
                        info.Ranks = b[i+27] & mask;
                }
                if (b[i]==37 && len==10 && b[i+6]==1) {
                    int handle = BitConverter.ToUInt16(b,i+8);
                    linked = linked == -1 || linked == handle ? handle : -2;
                    info.LinkedChannels++;
                }
                // Use only enabled Type 41 classes. Never export firmware strings or identifiers.
                if (b[i]==41 && len>=11) {
                    switch (b[i+5]) {
                        case 0x83: onboard.Add("Video"); break;
                        case 0x87: onboard.Add("Audio"); break;
                        case 0x8B: onboard.Add("Wi-Fi"); break;
                        case 0x8C: onboard.Add("Bluetooth"); break;
                        case 0x90: onboard.Add("UFS"); break;
                        case 0x92: onboard.Add("GPU"); break;
                    }
                }
                i+=len;
                while (i+1<b.Length && (b[i]!=0 || b[i+1]!=0)) i++;
                if (i+1>=b.Length) throw new InvalidOperationException("Truncated SMBIOS strings");
                i+=2;
            }
            if (device < 0) info.Ranks = null;
            if (device < 0 || device != linked) info.LinkedChannels = 0;
            info.OnboardDevices = onboard.ToArray();
            return info;
        }
        public static uint[] Power() {
            uint n=GetActiveProcessorCount(0xffff);
            if (n==0 || n>4096) throw new InvalidOperationException("Invalid processor count");
            uint[] rows=new uint[n*6]; // PROCESSOR_POWER_INFORMATION, one row per CPU
            uint rc=CallNtPowerInformation(11,IntPtr.Zero,0,rows,n*24);
            if (rc!=0) throw new InvalidOperationException("ProcessorInformation 0x"+rc.ToString("X8"));
            return rows;
        }
        public static SafeFileHandle OpenPerf() {
            SafeFileHandle h=CreateFile(@"\\.\SM8550Perf",0x80000000,3,IntPtr.Zero,3,0,IntPtr.Zero);
            if (h.IsInvalid) throw new Win32Exception(Marshal.GetLastWin32Error());
            return h;
        }
        public static uint ReadPrimeKHz(SafeFileHandle h, bool cap) {
            // GET_PRIME_CAP and GET_STATUS only. Status DWORD 13 is the last Prime request.
            uint[] buf=new uint[cap ? 1 : 14];
            uint used, size=(uint)buf.Length*4;
            if (!DeviceIoControl(h,cap ? 0x8000201cU : 0x80002000U,IntPtr.Zero,0,buf,size,out used,IntPtr.Zero))
                throw new Win32Exception(Marshal.GetLastWin32Error());
            if (used!=size || (!cap && (buf[5]==0 || buf[9]>=buf[5] || buf[13]==0)))
                throw new InvalidOperationException("Invalid SM8550Perf response");
            return buf[buf.Length-1];
        }
    }
}
"@
        }
    } catch { $data.Notes += $_.Exception.GetBaseException().Message; return [pscustomobject]$data }
    try {
        $tables = [Sheng.CpuReader]::ReadSmbios()
        $data.LinkedMemoryChannels = $tables.LinkedChannels
        if ($null -ne $Smbios) { $Smbios.Value = $tables }
        if ($tables.MaxMHz) { $data.SmbiosMaxMHz = $tables.MaxMHz } else { $data.Notes += 'SMBIOS Type 4 maximum unavailable' }
    } catch { $data.Notes += "SMBIOS: $($_.Exception.GetBaseException().Message)" }
    try {
        $rows = [Sheng.CpuReader]::Power()
        for ($i = 0; $i -lt $rows.Length; $i += 6) {
            $data.PpmMaxMHz += $rows[$i+1]
            $data.PpmCurrentMHz += $rows[$i+2]
            $data.PpmLimitMHz += $rows[$i+3]
        }
    } catch { $data.Notes += "PPM: $($_.Exception.GetBaseException().Message)" }
    # EnumSystemFirmwareTables lists duplicate signatures, but the registry
    # and GetSystemFirmwareTable may expose just the first SSDT on ARM64.
    try {
        $data.SsdtCount = [Sheng.CpuReader]::CountSsdts()
        if (Test-Path -LiteralPath 'HKLM:\HARDWARE\ACPI\SSDT\XIAOMI\SHNGCPPC' -ErrorAction Stop) {
            $data.ShengCppcTablePresent = $true
        } elseif ($data.SsdtCount -eq 0 -or ($data.SsdtCount -eq 1 -and
            (Test-Path -LiteralPath 'HKLM:\HARDWARE\ACPI\SSDT\XIAOMI\SHENGWIN'))) {
            $data.ShengCppcTablePresent = $false
        }
    } catch { $data.Notes += 'ACPI SSDT inventory unavailable' }
    # Query the live device independently of duplicate SSDT enumeration.
    try {
        $devices = @(Get-CimInstance Win32_PnPEntity -Filter "Present=TRUE AND DeviceID LIKE 'ACPI\\SHNG0010\\%'" -ErrorAction Stop)
        $data.FeedbackDevicePresent = $devices.Count -gt 0
        if ($devices.Count -eq 1) { $data.FeedbackProblemCode = $devices[0].ConfigManagerErrorCode }
        if ($devices.Count -gt 1) { $data.Notes += 'Multiple SHNG0010 devices present' }
    } catch { $data.Notes += 'SHNG0010 PnP inventory unavailable' }
    # Wall time can jump by minutes during early boot. Bound events by the
    # latest kernel start record in the same System log instead of WMI time.
    $data.PerformanceImplementation = @()
    try {
        $boot = Get-WinEvent -FilterHashtable @{LogName='System'; ProviderName='Microsoft-Windows-Kernel-General'; Id=12} -MaxEvents 1 -ErrorAction Stop
        $query = "*[System[Provider[@Name='Microsoft-Windows-Kernel-Processor-Power'] and (EventID=54 or EventID=55) and EventRecordID > $($boot.RecordId)]]"
        $events = Get-WinEvent -LogName System -FilterXPath $query -MaxEvents 16 -ErrorAction Stop
        $data.BootPerformance = @($events | ForEach-Object {
            $values = @{}
            foreach ($field in ([xml]$_.ToXml()).Event.EventData.Data) {
                $values[$field.Name] = $field.'#text'
            }
            if ($_.Id -eq 54 -and $values.ContainsKey('Number')) {
                $data.CppcDisabledCpus += ('{0}/{1}' -f $values.Group,$values.Number)
            } elseif ($_.Id -eq 55 -and $values.ContainsKey('Number') -and $values.ContainsKey('PerformanceImplementation')) {
                [pscustomobject]@{
                    Group = [int]$values.Group
                    Number = [int]$values.Number
                    NominalMHz = $(if ($values.NominalFrequency) { [int]$values.NominalFrequency })
                    Implementation = [int]$values.PerformanceImplementation
                }
            }
        } | Sort-Object Group,Number)
        $data.CppcDisabledCpus = @($data.CppcDisabledCpus | Sort-Object -Unique)
        $data.PerformanceImplementation = @($data.BootPerformance | Select-Object -ExpandProperty Implementation | Sort-Object -Unique)
    } catch { $data.Notes += 'Kernel-Processor-Power events 54/55 unavailable' }
    $handle = $null
    try {
        $handle = [Sheng.CpuReader]::OpenPerf()
        try { $data.PrimeUserCapMHz = [Sheng.CpuReader]::ReadPrimeKHz($handle, $true) / 1000 }
        catch { $data.Notes += "Prime cap: $($_.Exception.GetBaseException().Message)" }
        for ($i = 0; $i -lt 12; $i++) {
            if ($i) { Start-Sleep -Milliseconds 75 }
            $mhz = [Sheng.CpuReader]::ReadPrimeKHz($handle, $false) / 1000
            if (!$data.SampleCount -or $mhz -lt $data.PrimeRequestMinMHz) { $data.PrimeRequestMinMHz = $mhz }
            if (!$data.SampleCount -or $mhz -gt $data.PrimeRequestMaxMHz) { $data.PrimeRequestMaxMHz = $mhz }
            $data.SampleCount++
        }
    } catch { $data.Notes += "SM8550Perf: $($_.Exception.GetBaseException().Message)" }
    finally { if ($null -ne $handle) { $handle.Dispose() } }
    [pscustomobject]$data
}

function Get-ShengGpuMemory {
    # Query the active primary display through WDDM, without creating a graphics device.
    try {
        if (-not ('Sheng.Inventory.Gpu' -as [type])) {
            Add-Type -ErrorAction Stop -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
namespace Sheng.Inventory {
    public static class Gpu {
        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        struct Display {
            public int Size;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst=32)] public string Name;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst=128)] public string Description;
            public uint Flags;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst=128)] public string Id, Key;
        }
        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        struct Open {
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst=32)] public string Name;
            public uint Handle, LuidLow, LuidHigh, Source;
        }
        [StructLayout(LayoutKind.Sequential)]
        struct Query { public uint Handle, Type; public IntPtr Buffer; public int Size; }
        [DllImport("user32.dll", CharSet=CharSet.Unicode)]
        static extern bool EnumDisplayDevices(string name, uint index, ref Display d, uint flags);
        [DllImport("gdi32.dll")] static extern int D3DKMTOpenAdapterFromGdiDisplayName(ref Open a);
        [DllImport("gdi32.dll")] static extern int D3DKMTQueryAdapterInfo(ref Query q);
        [DllImport("gdi32.dll")] static extern int D3DKMTCloseAdapter(ref uint handle);
        public sealed class Info {
            public string Name, WddmVersion;
            public long DedicatedVideoBytes, DedicatedSystemBytes, SharedSystemBytes;
            public long? DriverNodeHz, DriverNodeMaxHz, ReportedMemoryHz, ReportedMaxMemoryHz, ReportedPeakBytesPerSec;
            public bool? RenderSupported, DisplaySupported, SoftwareDevice;
        }
        public static Info Read() {
            Display d = new Display { Size = Marshal.SizeOf(typeof(Display)) };
            for (uint i = 0; EnumDisplayDevices(null, i, ref d, 0); i++) {
                if ((d.Flags & 5) != 5) continue; // ATTACHED_TO_DESKTOP | PRIMARY_DEVICE
                Open a = new Open { Name = d.Name };
                if (D3DKMTOpenAdapterFromGdiDisplayName(ref a) != 0) return null;
                Query q = new Query { Handle = a.Handle, Type = 3, Size = 24 }; // GETSEGMENTSIZE
                try {
                    q.Buffer = Marshal.AllocHGlobal(64); // Largest query is D3DKMT_ADAPTER_PERFDATA.
                    if (D3DKMTQueryAdapterInfo(ref q) != 0) return null;
                    Info r = new Info { Name = d.Description, DedicatedVideoBytes = Marshal.ReadInt64(q.Buffer),
                        DedicatedSystemBytes = Marshal.ReadInt64(q.Buffer, 8), SharedSystemBytes = Marshal.ReadInt64(q.Buffer, 16) };
                    q.Size = 4;
                    q.Type = 15; // ADAPTERTYPE
                    if (D3DKMTQueryAdapterInfo(ref q) == 0) {
                        int flags = Marshal.ReadInt32(q.Buffer);
                        r.RenderSupported = (flags & 1) != 0;
                        r.DisplaySupported = (flags & 2) != 0;
                        r.SoftwareDevice = (flags & 4) != 0;
                    }
                    q.Type = 13; // DRIVERVERSION
                    if (D3DKMTQueryAdapterInfo(ref q) == 0) {
                        int v = Marshal.ReadInt32(q.Buffer);
                        if (v >= 1000) r.WddmVersion = (v / 1000) + "." + (v % 1000 / 100);
                    }
                    // Node zero, physical adapter zero. sheng's KMD returns its last
                    // requested frequency. Report memory fields separately from live telemetry.
                    if (r.WddmVersion != null && System.Text.RegularExpressions.Regex.IsMatch(d.Description, @"(?i)\bAdreno(?:\(TM\)|\u2122)?\s+740\b")) {
                        q.Type = 61; // KMTQAITYPE_NODEPERFDATA, WDDM 2.4+
                        q.Size = 56;
                        for (int off = 0; off < q.Size; off += 8) Marshal.WriteInt64(q.Buffer, off, 0);
                        if (D3DKMTQueryAdapterInfo(ref q) == 0) {
                            long hz = Marshal.ReadInt64(q.Buffer, 8), max = Marshal.ReadInt64(q.Buffer, 16);
                            if (max > 0) r.DriverNodeMaxHz = max;
                            if (hz > 0 && (max <= 0 || hz <= max)) r.DriverNodeHz = hz;
                        }
                        q.Type = 62; q.Size = 64; // ADAPTERPERFDATA
                        for (int off = 0; off < q.Size; off += 8) Marshal.WriteInt64(q.Buffer, off, 0);
                        if (D3DKMTQueryAdapterInfo(ref q) == 0) {
                            long hz = Marshal.ReadInt64(q.Buffer, 8), max = Marshal.ReadInt64(q.Buffer, 16);
                            if (hz > 0) r.ReportedMemoryHz = hz;
                            if (max > 0) r.ReportedMaxMemoryHz = max;
                        }
                        q.Type = 63; q.Size = 40; // ADAPTERPERFDATA_CAPS
                        for (int off = 0; off < q.Size; off += 8) Marshal.WriteInt64(q.Buffer, off, 0);
                        if (D3DKMTQueryAdapterInfo(ref q) == 0) {
                            long peak = Marshal.ReadInt64(q.Buffer, 8);
                            if (peak > 0) r.ReportedPeakBytesPerSec = peak;
                        }
                    }
                    return r;
                } finally {
                    Marshal.FreeHGlobal(q.Buffer);
                    D3DKMTCloseAdapter(ref a.Handle);
                }
            }
            return null;
        }
    }
}
"@
        }
        [Sheng.Inventory.Gpu]::Read()
    } catch { Write-Verbose 'WDDM memory information unavailable.' }
}

function Get-ShengDdrInventory([string[]]$Lines) {
    # Read only the dedicated test firmware's Type 11 diagnostics. Keep the
    # unmodified Type 17 values in Memory and never convert a plan to MT/s.
    $ddr = [ordered]@{
        Mr5 = $null; DeviceType = $null; ReportedChannels = $null; ReportedRows = $null
        IdentityStatus = $null; EstimatedRateMTs = $null; MaxPlanKHz = $null; UsedRows = $null
        ZeroRows = $null; OutOfRangeRows = $null; PlanNotes = @()
    }
    foreach ($line in $Lines) {
        if ($line -match '^DDR: SMEM 603 v7 MR5=(0x[0-9A-F]{2}) type=([0-9]{1,3}) ch=([0-9]{1,3}) count=([0-9]{1,3})$') {
            $ddr.Mr5 = $Matches[1]; $ddr.DeviceType = [int]$Matches[2]
            $ddr.ReportedChannels = [int]$Matches[3]; $ddr.ReportedRows = [int]$Matches[4]
        } elseif ($line -match '^DDR: (MR5 applied to Type 17|unknown MR5|unsupported memory type|retained platform manufacturer)$') {
            $ddr.IdentityStatus = $Matches[1]
        } elseif ($line -match '^DDR: Type 17 plan estimate ([0-9]{1,5}) MT/s$') {
            $ddr.EstimatedRateMTs = [int]$Matches[1]
        } elseif ($line -match '^DDR: plan kHz max=([0-9]{1,7}) used=([0-9]{1,2}) zero=([0-9]{1,2}) bad=([0-9]{1,2})$') {
            $ddr.UsedRows = [int]$Matches[2]; $ddr.ZeroRows = [int]$Matches[3]; $ddr.OutOfRangeRows = [int]$Matches[4]
            if ($ddr.UsedRows -gt 0 -and [int]$Matches[1] -gt 0) { $ddr.MaxPlanKHz = [int]$Matches[1] }
        } elseif ($line -match '^DDR: plan kHz first=[0-9]{1,7} last=[0-9]{1,7} flags=0x([0-9A-F]{2})$') {
            $flags = [Convert]::ToInt32($Matches[1],16)
            if ($flags -band 1) { $ddr.PlanNotes += 'Enabled slot beyond reported count' }
            if ($flags -band 2) { $ddr.PlanNotes += 'Enable byte greater than one' }
            if ($flags -band 4) { $ddr.PlanNotes += 'Duplicate or descending frequency' }
        }
    }
    if ($null -eq $ddr.Mr5) { return $null }
    [pscustomobject]$ddr
}

function Get-ShengPanel {
    # Only match the built-in sheng panel. Never return an instance path or monitor serial.
    try {
        $monitors = @(Get-CimInstance -Namespace root/wmi -ClassName WmiMonitorID -Property Active,InstanceName,UserFriendlyName -ErrorAction Stop |
            Where-Object Active)
        $panel = @($monitors | Where-Object { $_.InstanceName -like 'DISPLAY\XMI6500\*' })
        if ($panel.Count -ne 1) { return }
        $label = (-join [char[]]$panel[0].UserFriendlyName).Trim([char]0).Trim()
        $rates = @()
        $descriptors = @(Get-CimInstance -Namespace root/wmi -ClassName WmiMonitorListedSupportedSourceModes -ErrorAction SilentlyContinue |
            Where-Object { $_.Active -and $_.InstanceName -eq $panel[0].InstanceName })
        foreach ($mode in $descriptors.MonitorSourceModes) {
            if ($mode.HorizontalActivePixels -ne 3048 -or $mode.VerticalActivePixels -ne 2032 -or $mode.PixelClockRate -le 0) { continue }
            $totals = (3048 + $mode.HorizontalBlankingPixels) * (2032 + $mode.VerticalBlankingPixels)
            $rates += [math]::Round($mode.PixelClockRate / $totals, 2)
        }
        [pscustomobject]@{ Product='XMI6500'; Name=$label; OnlyActiveMonitor=($monitors.Count -eq 1); EdidNativeModesHz=$rates }
    } catch { Write-Verbose 'Internal monitor information unavailable.' }
}

function Get-ShengFields($Inventory, [switch]$ShowMemorySerial) {
    # Do not apply sheng constants to a PC running the inventory script.
    if ($Inventory.System.Manufacturer -ne 'Xiaomi' -or $Inventory.System.Model -ne 'Pad 6S Pro 12.4' -or
        $Inventory.Processor.Name -notmatch 'Snapdragon.*8 Gen 2') { return }
    function New-Field($Group, $Field, $Value, $Source) {
        [pscustomobject][ordered]@{ Component=$Group; Field=$Field; Value=$Value; Source=$Source }
    }
    function Read-Label($Value) {
        $text = ([string]$Value).Trim()
        if ($text -notmatch '^(|0+|F{8,}|Unknown|Not Specified|Default string|N/A|None|To be filled by O\.E\.M\.)$') { return $text }
        return $null
    }
    New-Field CPU 'Architecture' 'Armv9-A / AArch64' 'Kryo core families'
    New-Field CPU 'Fab' 'TSMC' 'Snapdragon 8 Gen 2 specification'
    New-Field CPU 'Technology' '4 nm' 'Xiaomi platform specification'
    New-Field CPU 'Model' 'Qualcomm Snapdragon 8 Gen 2 (SM8550)' 'sheng platform'
    New-Field CPU 'Cores' '1x X3, 2x A715, 2x A710, 3x A510' 'Cortex CPU topology'
    New-Field CPU 'Prime maximum OPP' '3187.2 MHz' 'sheng device tree'
    New-Field CPU 'Windows maximum' $(if ($Inventory.Processor.MaxClockSpeed) { "$($Inventory.Processor.MaxClockSpeed) MHz" }) 'Win32_Processor'
    $freq = $Inventory.CpuFrequency
    if ($freq.SmbiosMaxMHz -gt 0) {
        New-Field CPU 'Firmware maximum' "$($freq.SmbiosMaxMHz) MHz" 'SMBIOS Type 4'
    }
    if ($freq.SampleCount -gt 0 -and $freq.PrimeRequestMaxMHz -gt 0) {
        New-Field CPU 'Highest Prime request' "$($freq.PrimeRequestMaxMHz) MHz" 'SM8550Perf sampled request, not a measurement'
    }
    if ($null -ne $freq.ShengCppcTablePresent) {
        New-Field CPU 'Sheng CPPC table' $freq.ShengCppcTablePresent 'Windows ACPI inventory, SHNGCPPC'
    }
    if ($null -ne $freq.FeedbackDevicePresent) {
        New-Field CPU 'Feedback device present' $freq.FeedbackDevicePresent 'PnP, ACPI\SHNG0010'
    }
    if ($null -ne $freq.FeedbackProblemCode) {
        New-Field CPU 'Feedback problem code' $freq.FeedbackProblemCode 'PnP, 28 = driver not installed'
    }
    if ($null -ne $freq.SsdtCount) {
        New-Field CPU 'SSDT count' $freq.SsdtCount 'ACPI firmware tables, including duplicate signatures'
    }
    if ($freq.CppcDisabledCpus.Count) {
        New-Field CPU 'CPPC disabled' ($freq.CppcDisabledCpus -join ', ') 'Kernel-Processor-Power event 54, group/CPU'
    }
    if ($freq.PpmMaxMHz.Count -eq 8) {
        New-Field CPU 'Prime PPM maximum' "$($freq.PpmMaxMHz[7]) MHz" 'ProcessorInformation, CPU 7'
    }
    if ($freq.PerformanceImplementation.Count) {
        New-Field CPU 'Performance implementation' ($freq.PerformanceImplementation -join ', ') 'Kernel-Processor-Power event 55, 0 = None'
    }
    New-Field CPU 'TDP' $null 'No published per-CPU rating'

    $tables = $Inventory.Smbios
    if ($tables.UsbCPorts -gt 0) {
        New-Field Board 'USB-C ports' $tables.UsbCPorts 'SMBIOS Type 8 external USB Type-C connectors'
    }
    if ($tables.OnboardDevices.Count) {
        New-Field Board 'Onboard devices' ($tables.OnboardDevices -join ', ') 'SMBIOS Type 41 enabled device classes'
    }
    if ($Inventory.Panel.Product -eq 'XMI6500') {
        New-Field Panel 'EDID product' $Inventory.Panel.Product 'WmiMonitorID, internal display'
        New-Field Panel 'EDID name' (Read-Label $Inventory.Panel.Name) 'Driver-generated monitor descriptor'
        if ($Inventory.Panel.EdidNativeModesHz.Count) {
            New-Field Panel 'EDID timings' (($Inventory.Panel.EdidNativeModesHz -join ', ') + ' Hz') '3048 x 2032 descriptor timings, independent of active mode'
        }
        $active = @($Inventory.Display | Where-Object {
            $_.CurrentHorizontalResolution -gt 0 -and $_.CurrentVerticalResolution -gt 0 -and $_.CurrentRefreshRate -gt 1
        })
        if ($Inventory.Panel.OnlyActiveMonitor -and $active.Count -eq 1) {
            $mode = '{0} x {1} @ {2} Hz' -f $active[0].CurrentHorizontalResolution,$active[0].CurrentVerticalResolution,$active[0].CurrentRefreshRate
            New-Field Panel 'Current mode' $mode 'Win32_VideoController, Windows desktop mode'
        }
    }

    $ram = if ($Inventory.Memory.Count -eq 1) { $Inventory.Memory[0] }
    $probe = $Inventory.DdrProbe
    $vendor = Read-Label $ram.Manufacturer
    $part = Read-Label $ram.PartNumber
    $type = Read-Label $ram.BankLabel
    if ($null -ne $freq.LinkedMemoryChannels) {
        New-Field Memory 'Channel records' $freq.LinkedMemoryChannels 'SMBIOS Type 37 linked to the single Type 17 device'
    }
    $channels = $probe.ReportedChannels
    if ($probe.DeviceType -in 8,9 -and $channels -ge 1 -and $channels -le 8) {
        New-Field Memory 'Channel #' $channels 'SMEM 603 v7'
    } elseif ($freq.LinkedMemoryChannels -ge 1 -and $freq.LinkedMemoryChannels -le 8) {
        New-Field Memory 'Channel #' $freq.LinkedMemoryChannels 'SMBIOS Type 37'
    } else {
        New-Field Memory 'Channel #' 4 'Kalama EBI platform configuration'
    }
    # The bank label is supplied by the platform. XBL can record the LPDDR5
    # family even when the product specification lists LPDDR5X.
    $smemType = switch ($probe.DeviceType) { 8 { 'LPDDR5' } 9 { 'LPDDR5X' } default { $null } }
    New-Field Memory 'Device locator' (Read-Label $ram.DeviceLocator) 'SMBIOS Type 17'
    if ($ram -and $tables.Ranks -gt 0) {
        New-Field Memory 'Ranks' $tables.Ranks 'SMBIOS Type 17 attributes'
    }
    New-Field Memory 'Type' $type 'SMBIOS Type 17 platform label'
    New-Field Memory 'Firmware type' $smemType 'SMEM 603 device_type'
    New-Field Memory 'Frequency' $null 'No live DRAM clock counter'
    $plan = if ($probe.DeviceType -in 8,9 -and $probe.MaxPlanKHz -gt 0) { "$($probe.MaxPlanKHz / 1000) MHz" }
    New-Field Memory 'Maximum plan frequency' $plan 'SMEM enabled entries'
    $rate = if ($ram.ConfiguredClockSpeed -gt 0 -and $ram.ConfiguredClockSpeed -lt 65535) { "$($ram.ConfiguredClockSpeed) MT/s" }
    $rateSource = 'SMBIOS Type 17'
    if ($probe.EstimatedRateMTs -gt 0 -and $ram.ConfiguredClockSpeed -eq $probe.EstimatedRateMTs) {
        $rateSource = 'UEFI test estimate from plan, not measured'
    }
    New-Field Memory 'Configured transfer rate' $rate $rateSource
    $arrays = @($Inventory.MemoryArray | Where-Object { $_.Use -eq 3 -and $_.MemoryDevices -gt 0 })
    if ($arrays.Count -eq 1 -and $ram.Capacity -gt 0) {
        New-Field Memory 'Devices populated' "1 / $($arrays[0].MemoryDevices)" 'SMBIOS onboard devices, no removable slots'
    }
    New-Field Memory 'Module Manuf.' $vendor 'SMBIOS Type 17 manufacturer'
    New-Field Memory 'Part Number' $part 'SMBIOS Type 17 part number'
    New-Field Memory 'Week/Year' $null 'Manufacturing date unavailable in SMEM 603'
    if ($ShowMemorySerial) {
        New-Field Memory 'Serial Number' (Read-Label $ram.SerialNumber) 'SMBIOS Type 17 serial number'
    } else {
        New-Field Memory 'Serial Number' $null 'Private, use -IncludeMemorySerial locally'
    }

    $gpu = $Inventory.GpuMemory
    if ($gpu.Name -notmatch '\bAdreno(?:\(TM\)|\u2122)?\s+740\b' -or $gpu.SoftwareDevice -eq $true) { return }
    # hw.c g_Sm8550GpuOppHz / g_Sm8550GpuOppLvl, plus the GMU idle vote.
    $levels = [long[]]@(124800000,220000000,295000000,348000000,401000000,475000000,550000000,615000000,680000000)
    $level = [array]::IndexOf($levels, [long]$gpu.DriverNodeHz) + 1
    $request = if ($gpu.DriverNodeHz -gt 0) { "$($gpu.DriverNodeHz / 1000000) MHz" }
    New-Field GPU 'Model' $gpu.Name 'Primary WDDM adapter'
    New-Field GPU 'Perf Level' $(if ($level -gt 0) { "GMU $level" }) 'Mapped from the driver frequency request'
    New-Field GPU 'Board Manuf.' $Inventory.Board.Manufacturer 'Integrated GPU, system board'
    New-Field GPU 'Code Name' 'C510v2 / A7xx Gen 2' 'Linux Adreno catalog (0x43050A01)'
    New-Field GPU 'Technology' 'TSMC 4 nm' 'Integrated SM8550 process'
    New-Field GPU 'ROPs/TMUs' $null 'No verified unit counts'
    New-Field GPU 'Revision' $null 'No silicon stepping query'
    New-Field GPU 'GMU chip ID' '0x07020100' 'Linux target ID, not a stepping reading'
    New-Field GPU 'TDP' $null 'No published per-GPU rating'
    New-Field GPU 'Cores' '6 SP' 'Mesa FD740 shader processor blocks'
    New-Field GPU 'Shader ALU model' '1536 ALUs' 'Mesa counter model, 6 x 2 x 128'
    New-Field GPU 'Shader/SoC' $null 'No separate shader or SoC clock counter'
    New-Field GPU 'GPU clock request' $request 'WDDM node 0, driver target'
    New-Field GPU 'Memory Size' $(if ($null -ne $gpu.DedicatedVideoBytes) { "$($gpu.DedicatedVideoBytes / 1MB) MiB dedicated" }) 'WDDM dedicated video memory'
    New-Field GPU 'Shared memory limit' $(if ($null -ne $gpu.SharedSystemBytes) { "$([math]::Round($gpu.SharedSystemBytes / 1GB, 2)) GiB" }) 'WDDM shared system memory limit'
    # Current sheng builds encode the effective DDR rate in WDDM frequency fields.
    # Retain the raw WDDM values in GpuMemory for comparison with other drivers.
    $effective = $gpu.ReportedMemoryHz -eq 8448000000L
    $effectiveMax = $gpu.ReportedMaxMemoryHz -eq 8448000000L
    $clock = if ($gpu.ReportedMemoryHz -gt 0 -and -not $effective) { "$($gpu.ReportedMemoryHz / 1000000) MHz" }
    $maximum = if ($gpu.ReportedMaxMemoryHz -gt 0) {
        if ($effectiveMax) { '8448 MT/s' } else { "$($gpu.ReportedMaxMemoryHz / 1000000) MHz" }
    }
    New-Field GPU 'Reported RAM clock' $clock 'WDDM frequency field, may be a fixed driver value'
    New-Field GPU 'Reported RAM maximum' $maximum 'WDDM driver limit'
    if ($effective) {
        New-Field GPU 'Reported transfer rate' '8448 MT/s' 'Fixed sheng WDDM display value from the 4224 MHz plan'
    }
    New-Field GPU 'Reported peak bandwidth' $(if ($gpu.ReportedPeakBytesPerSec) { "$($gpu.ReportedPeakBytesPerSec / 1000000000) GB/s" }) 'WDDM, theoretical'
    New-Field GPU 'Memory Type' $type 'Shared system RAM, platform label'
    New-Field GPU 'Memory Vendor' $vendor 'Shared system RAM manufacturer'
    New-Field GPU 'Memory Bus Width' $(if ($ram.DataWidth -gt 0 -and $ram.DataWidth -lt 65535) { "$($ram.DataWidth) bit" }) 'System RAM data width, SMBIOS Type 17'
}

$system = Get-CimInstance Win32_ComputerSystem
$cpu = Get-CimInstance Win32_Processor | Select-Object Name,MaxClockSpeed,CurrentClockSpeed,NumberOfCores,NumberOfLogicalProcessors,Family,L2CacheSize,L3CacheSize
$memoryProperties = @('Manufacturer','Capacity','Speed','ConfiguredClockSpeed','SMBIOSMemoryType','DataWidth','TotalWidth','DeviceLocator','BankLabel','PartNumber','FormFactor','MemoryType')
if ($IncludeMemorySerial) { $memoryProperties += 'SerialNumber' }
$smbios = $null
$hardware = [ordered]@{
    System = $system | Select-Object Manufacturer,Model,SystemFamily,SystemSKUNumber,SystemType
    Firmware = Get-CimInstance Win32_BIOS | Select-Object Manufacturer,SMBIOSBIOSVersion,SMBIOSMajorVersion,SMBIOSMinorVersion
    Board = Get-CimInstance Win32_BaseBoard | Select-Object Manufacturer,Product,Version
    Processor = $cpu
    CpuFrequency = Get-ShengCpuInventory -Smbios ([ref]$smbios)
    Smbios = $smbios
    Cache = @(Get-CimInstance Win32_CacheMemory | Select-Object Purpose,InstalledSize,MaxCacheSize,Associativity)
    Memory = @(Get-CimInstance Win32_PhysicalMemory | Select-Object -Property $memoryProperties)
    MemoryArray = @(Get-CimInstance Win32_PhysicalMemoryArray -ErrorAction SilentlyContinue | Select-Object MemoryDevices,Use,Location)
    DdrProbe = Get-ShengDdrInventory -Lines $system.OEMStringArray
    Display = @(Get-CimInstance Win32_VideoController | Select-Object Name,DriverVersion,CurrentHorizontalResolution,CurrentVerticalResolution,CurrentRefreshRate,Status,ConfigManagerErrorCode,AdapterRAM)
    Panel = Get-ShengPanel
    GpuMemory = Get-ShengGpuMemory
    Storage = @(Get-CimInstance Win32_DiskDrive | Sort-Object Size -Descending | Select-Object Model,Size,InterfaceType)
    Battery = @(Get-CimInstance Win32_Battery | Select-Object Name,Chemistry,DesignVoltage)
    Network = @(Get-CimInstance Win32_NetworkAdapter -Filter 'PhysicalAdapter=TRUE' | Select-Object Name,Manufacturer)
    Audio = @(Get-CimInstance Win32_SoundDevice | Select-Object Name,Manufacturer,Status)
    DevicesWithErrors = @(Get-CimInstance Win32_PnPEntity -Filter 'ConfigManagerErrorCode <> 0' | Select-Object Name,ConfigManagerErrorCode)
    PlatformInfo = @($system.OEMStringArray | Where-Object { $_ -match '^(Platform|CPU|EPSS maximum OPP \(MHz\)|GPU|Memory|DDR|Panel|Storage interface|Wireless): ' })
}
if ($IncludeCppcBootLog -and $system.Model -eq 'Pad 6S Pro 12.4') {
    try { $hardware.CpuFrequency | Add-Member NoteProperty CppcBootLog @(Read-ShengCppcLog) }
    catch { $hardware.CpuFrequency.Notes += 'CPPC firmware log unavailable. Check ESP access.' }
}
$hardware.HardwareFields = @(Get-ShengFields $hardware -ShowMemorySerial:$IncludeMemorySerial)
if ($FieldsOnly) { $hardware = [ordered]@{ HardwareFields = $hardware.HardwareFields } }
if ($Json) { [pscustomobject]$hardware | ConvertTo-Json -Depth 5; return }
$FormatEnumerationLimit = -1
foreach ($item in $hardware.GetEnumerator()) {
    Write-Output "`n[$($item.Key)]"
    if ($null -eq $item.Value -or @($item.Value).Count -eq 0) { Write-Output '(none)'; continue }
    if ($item.Key -eq 'HardwareFields') {
        $item.Value | Format-Table Component,Field,@{Name='Value';Expression={if ($null -eq $_.Value) {'--'} else {$_.Value}}},Source -AutoSize -Wrap | Out-String -Width 140
        continue
    }
    $item.Value | Format-List * | Out-String -Width 160 | ForEach-Object { $_.Trim() }
}
