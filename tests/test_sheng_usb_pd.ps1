$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../scripts/Get-ShengUsbPd.ps1"

if ((Get-ShengInterruptTime) -le 0) { throw 'Missing Windows interrupt clock' }

$data = [byte[]]::new(96)
function Set-Field([int]$Index, [uint32]$Value) {
    [BitConverter]::GetBytes($Value).CopyTo($data, ($Index * 4))
}
function Read-Fixture { ConvertFrom-ShengUsbPdSample $data 12000000 }
function Assert-Rejected([scriptblock]$Read) {
    try { $null = & $Read } catch { return }
    throw 'Invalid PD sample accepted'
}

Set-Field 0 10000000
Set-Field 2 1
Set-Field 3 0x0110
Set-Field 4 0x0300
Set-Field 5 0x0310
Set-Field 6 0x000b0000
Set-Field 7 ((5 -shl 28) -bor (150 -shl 10) -bor 150)
Set-Field 8 7
Set-Field 10 1
Set-Field 11 6
Set-Field 12 7
Set-Field 13 19900
Set-Field 14 900
Set-Field 17 0x1912c
Set-Field 18 ((180 -shl 10) -bor 300)
Set-Field 19 ((240 -shl 10) -bor 300)
Set-Field 20 ((300 -shl 10) -bor 300)
Set-Field 21 ((400 -shl 10) -bor 450)
Set-Field 22 ([Convert]::ToUInt32('C0DC213C',16))
Set-Field 23 ([Convert]::ToUInt32('C1A42164',16))
$v1 = $data.Clone()
$a = Read-Fixture
if ($a.SampleVersion -ne 1 -or $null -ne $a.SourcePdosComplete -or $a.SinkPdos.Count -or
    $a.FixedOverlapEstimate -or $null -ne $a.UsbCurrentMaxMa -or $null -ne $a.UsbInputLimitMa) { throw 'Guessed V2 fields from V1' }
$text = Format-ShengUsbPd $a | Out-String -Width 180
if ($text -notmatch 'USB PD' -or $text -notmatch 'OperatingMa' -or $text -notmatch 'PPS') { throw 'Incomplete PD report' }
if ($a.Protocol -ne 'USB PD' -or $a.UcsiVersion -ne '1.1' -or $a.LocalPdVersion -ne '3.0' -or
    $a.ConnectionPdVersion -or $a.AgeSeconds -ne 0.2) { throw 'Local capability mistaken for connection PD version' }
if ($a.SourcePdos.Count -ne 7 -or $a.SourcePdos[4].MaxWatts -ne 90 -or $a.SourcePdos[5].Type -ne 'PPS' -or
    $a.SourcePdos[5].MinMv -ne 3300 -or $a.SourcePdos[5].MaxMv -ne 11000 -or $a.SourcePdos[5].MaxCurrentMa -ne 3000) { throw 'Bad PDOs' }
if ($a.Request.Position -ne 5 -or $a.Request.VoltageMv -ne 20000 -or $a.Request.OperatingMa -ne 1500 -or
    $a.UsbVoltageMv -ne 19900 -or $a.UsbCurrentMa -ne 900) { throw 'Mixed up request and measurements' }
Set-Field 3 0x0200
Set-Field 7 ((6 -shl 28) -bor (450 -shl 9) -bor 40)
$a = Read-Fixture | ConvertTo-Json -Depth 5 | ConvertFrom-Json
if ($a.Protocol -ne 'USB PD PPS' -or $a.ConnectionPdVersion -ne '3.1' -or $a.Request.VoltageMv -ne 9000 -or $a.RequestedWatts -ne 18 -or
    $a.Request.OperatingMa -ne 2000) { throw 'Bad PPS request' }
Set-Field 8 0
Set-Field 9 1
$a = Read-Fixture
if (!$a.PdoQueryUnsupported -or $a.SourcePdos.Count -or $a.Request.Type -ne 'Unknown' -or $a.Request.VoltageMv) { throw 'Guessed missing PDO' }
Set-Field 6 0x001b0000
$a = Read-Fixture
if ($a.Protocol -ne 'Source' -or $a.Request -or $a.UsbVoltageMv) { throw 'Power source treated as sink' }
Set-Field 6 0
$a = Read-Fixture
if ($a.Protocol -ne 'Disconnected' -or $a.Request -or $a.UsbOnlineReported -or $a.ConnectionPdVersion) { throw 'Stale connection' }
Set-Field 2 0
Set-Field 11 8
$a = Read-Fixture
if ($a.Protocol -ne 'USB PD PPS' -or $a.ConnectionPdVersion) { throw 'Bad battery manager fallback' }
Set-Field 11 2
if ((Read-Fixture).Protocol -ne 'USB DCP') { throw 'Bad DCP fallback' }
Set-Field 11 0
Set-Field 12 5
if ((Read-Fixture).Protocol -ne 'USB Type-C') { throw 'Bad Type-C fallback' }
Assert-Rejected { ConvertFrom-ShengUsbPdSample $data 800000000 }
Assert-Rejected { ConvertFrom-ShengUsbPdSample $data 9999999 }
Assert-Rejected { ConvertFrom-ShengUsbPdSample ([byte[]]::new(95)) 12000000 }
Set-Field 8 8
Assert-Rejected { Read-Fixture }

$data = [byte[]]::new(152)
$v1.CopyTo($data, 0)
Set-Field 24 4
Set-Field 25 1
Set-Field 26 1
Set-Field 27 3
Set-Field 28 3000
Set-Field 29 1100
Set-Field 30 0x50
Set-Field 31 ((100 -shl 10) -bor 300)
Set-Field 32 ((180 -shl 10) -bor 500)
Set-Field 33 ((400 -shl 10) -bor 200)
Set-Field 34 ([Convert]::ToUInt32('C1A42164',16))
$v2 = $data.Clone()
$a = Read-Fixture
$text = Format-ShengUsbPd $a | Out-String -Width 180
if ($text -notmatch 'Local sink PDOs' -or $text -notmatch 'fixed PDO overlap estimate' -or
    $text -notmatch 'Partner source PDOs' -or $text -notmatch 'MeasuredWatts') { throw 'Missing V2 report sections' }
$a = $a | ConvertTo-Json -Depth 5 | ConvertFrom-Json
if ($a.SampleVersion -ne 2 -or !$a.SourcePdosComplete -or $a.SinkPdoQueryState -ne 'Complete' -or
    $a.SinkPdos.Count -ne 4 -or $a.SinkPdos[2].OperatingMa -ne 2000 -or $a.SinkPdos[2].MaxCurrentMa -or
    $a.SinkPdos[3].Type -ne 'PPS' -or $a.SinkPdos[3].MaxCurrentMa -ne 5000 -or
    $a.UcsiFeatures -ne '0x00000050') { throw 'Bad V2 sink profile or feature fields' }
$best = $a.FixedOverlapEstimate
if ($a.MeasuredWatts -ne 17.91 -or $a.RequestedWatts -ne 30 -or $a.UsbCurrentMaxMa -ne 3000 -or
    $a.UsbInputLimitMa -ne 1100 -or $best.Watts -ne 40 -or $best.SourcePosition -ne 5 -or
    $best.SinkPosition -ne 3 -or $best.VoltageMv -ne 20000 -or $best.CurrentMa -ne 2000 -or
    $a.FixedOverlapUnavailableReason) { throw 'Mixed up measurements, request, limits and fixed overlap' }
Set-Field 33 ((400 -shl 10) -bor 100)
if ((Read-Fixture).FixedOverlapEstimate.Watts -ne 27) { throw 'Failed to select source-limited 9V/3A profile' }
Set-Field 27 1
$a = Read-Fixture
if ($a.UsbCurrentMaxMa -ne 3000 -or $null -ne $a.UsbInputLimitMa) { throw 'Invalid input limit leaked' }
Set-Field 27 2
Set-Field 29 0
Set-Field 14 0
$a = Read-Fixture
if ($null -ne $a.UsbCurrentMaxMa -or $a.UsbInputLimitMa -ne 0 -or $null -ne $a.MeasuredWatts) { throw 'Invalid current, valid zero or missing measurement misread' }
Set-Field 10 0
if ($null -ne (Read-Fixture).UsbInputLimitMa) { throw 'Offline input limit leaked' }
foreach ($status in 0,0x001b0000) {
    $data = $v2.Clone()
    Set-Field 6 $status
    $a = Read-Fixture
    if ($a.SinkPdos.Count -or $a.FixedOverlapEstimate -or $a.MeasuredWatts -or $a.RequestedWatts -or
        $a.UsbCurrentMaxMa -or $a.UsbInputLimitMa) { throw 'Old measurements or profiles leaked after detach or role swap' }
}
$data = $v2.Clone()
foreach ($state in 0,2,3,4) {
    Set-Field 25 $state
    $a = Read-Fixture
    if ($a.SinkPdoQueryState -ne @('Unknown','Complete','Unsupported','Failed','Pending')[$state] -or
        $a.FixedOverlapEstimate -or $a.SinkPdos.Count -or !$a.FixedOverlapUnavailableReason) { throw 'Used incomplete sink list' }
}
Set-Field 25 1
Set-Field 26 0
if ((Read-Fixture).FixedOverlapEstimate) { throw 'Used partial source list' }
Set-Field 26 1
Set-Field 9 1
if ((Read-Fixture).FixedOverlapEstimate) { throw 'Used unsupported source list' }
foreach ($index in 18,32) {
    $data = $v2.Clone()
    Set-Field $index ((100 -shl 10) -bor 100)
    if ((Read-Fixture).FixedOverlapEstimate) { throw 'Accepted duplicate voltage' }
}
$data = $v2.Clone()
Set-Field 24 7
[Array]::Copy($data, 68, $data, 124, 28)
$a = Read-Fixture
if ($a.SinkPdos.Count -ne 7 -or $a.FixedOverlapEstimate -or !$a.FixedOverlapUnavailableReason) { throw 'Accepted mirrored lists' }
Set-Field 24 8
Assert-Rejected { Read-Fixture }
Set-Field 24 7
Set-Field 25 5
Assert-Rejected { Read-Fixture }
Set-Field 25 1
Set-Field 27 4
Assert-Rejected { Read-Fixture }

# Mock only reads, leaving the real registry untouched.
function Get-ShengInterruptTime { 12000000 }
function Read-ShengUsbPdValue([string]$Name) { return ,$values[$Name] }
$values = @{ SampleV1 = $v1; SampleV2 = $v2 }
if ((Get-ShengUsbPd).SampleVersion -ne 2) { throw 'V2 not preferred' }
$values.SampleV2 = $v1
Assert-Rejected { Get-ShengUsbPd }
$values.SampleV2 = [byte[]]::new(152)
Assert-Rejected { Get-ShengUsbPd }
$values.Remove('SampleV2')
if ((Get-ShengUsbPd).SampleVersion -ne 1) { throw 'V1 fallback failed' }
$values.Clear()
Assert-Rejected { Get-ShengUsbPd }
Write-Host 'USB PD telemetry decoder tests passed.'
