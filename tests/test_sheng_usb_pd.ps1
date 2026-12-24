$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../scripts/Get-ShengUsbPd.ps1"

if ($env:OS -eq 'Windows_NT' -and (Get-ShengInterruptTime) -le 0) { throw 'Missing Windows interrupt clock' }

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
if ($a.ContractStatus -ne 'Consistent' -or $null -ne $a.SinkListsRequestedVoltage -or
    $a.Request.Position -ne 5 -or $a.Request.VoltageMv -ne 20000 -or $a.Request.OperatingMa -ne 1500 -or
    $a.UsbVoltageMv -ne 19900 -or $a.UsbCurrentMa -ne 900) { throw 'Mixed up request and measurements' }
Set-Field 3 0x0200
Set-Field 7 ((6 -shl 28) -bor (450 -shl 9) -bor 40)
$a = Read-Fixture | ConvertTo-Json -Depth 5 | ConvertFrom-Json
if ($a.Protocol -ne 'USB PD PPS' -or $a.ConnectionPdVersion -ne '3.1' -or $a.Request.VoltageMv -ne 9000 -or $a.RequestedWatts -ne 18 -or
    $a.Request.OperatingMa -ne 2000) { throw 'Bad PPS request' }
Set-Field 8 0
Set-Field 9 1
$a = Read-Fixture
if (!$a.PdoQueryUnsupported -or $a.SourcePdos.Count -or $a.Request.Type -ne 'Unknown' -or $a.Request.VoltageMv -or
    $a.ContractStatus -ne 'Unknown' -or $null -ne $a.MeasuredMatchesRequest) { throw 'Guessed missing PDO' }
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
if (!$a.SinkListsRequestedVoltage -or !$a.MeasuredMatchesRequest -or $a.BcTypeConflict -or
    $a.ContractStatus -ne 'Consistent' -or $a.ContractWarnings.Count) { throw 'Valid PD contract was marked inconsistent' }
Set-Field 33 ((400 -shl 10) -bor 100)
if ((Read-Fixture).FixedOverlapEstimate.Watts -ne 27) { throw 'Failed to select source-limited 9V/3A profile' }
$data = $v2.Clone()
# Dock advertises 5/9/15/20 V. A local list containing only 5 V can coexist
# with a 9 V request, so check the request against independent USB readings.
Set-Field 8 4
Set-Field 17 0x0A01912C
Set-Field 19 0x0004B12C
Set-Field 20 0x00064145
Set-Field 24 1
Set-Field 31 0x2601912C
Set-Field 12 1
Set-Field 7 0x230320C8
Set-Field 13 8980
$a = Read-Fixture
if ($a.SinkListsRequestedVoltage -ne $false -or $a.FixedOverlapEstimate -or
    $a.ContractStatus -ne 'Consistent' -or $a.BcTypeConflict -or $a.ContractWarnings.Count) {
    throw 'A 5 V sink list or legacy AdapterType overrode a measured 9 V PD request'
}
Set-Field 11 1
Set-Field 13 4992
Set-Field 14 450
Set-Field 28 500
Set-Field 29 500
$a = Read-Fixture | ConvertTo-Json -Depth 5 | ConvertFrom-Json
if ($a.MeasuredWatts -ne 2.2464 -or $a.RequestedWatts -ne 18 -or $a.SourcePdos[3].MaxWatts -ne 65 -or
    $a.ContractStatus -ne 'Inconsistent' -or $a.ContractWarnings.Count -ne 2 -or $a.FixedOverlapEstimate) {
    throw 'Dock request or capability mistaken for measured input'
}
Set-Field 11 0x80
Set-Field 12 2
if (!(Read-Fixture).BcTypeConflict) { throw 'Missed HVDCP/DCP fallback while UCSI still reported PD' }
Set-Field 11 6
Set-Field 12 6
foreach ($n in 1..4) {
    $mv = @(5000,9000,15000,20000)[$n - 1]
    Set-Field 7 (($n -shl 28) -bor (200 -shl 10) -bor 200)
    Set-Field 13 $mv
    Set-Field 24 $n
    Set-Field (30 + $n) (([int]($mv / 50) -shl 10) -bor 200)
    $a = Read-Fixture
    if ($a.ContractStatus -ne 'Consistent' -or !$a.SinkListsRequestedVoltage -or
        $a.FixedOverlapEstimate.VoltageMv -ne $mv -or $a.RequestedWatts -ne $mv / 500) {
        throw "Unexpected fixed PDO overlap or request for $mv mV"
    }
}
$data = $v2.Clone()
Set-Field 13 5000
$a = Read-Fixture
if ($a.MeasuredMatchesRequest -ne $false -or $a.FixedOverlapEstimate -or
    $a.ContractStatus -ne 'Inconsistent' -or $a.ContractWarnings.Count -ne 1 -or
    $a.ContractWarnings[0] -notmatch 'Measured voltage') { throw 'Measured voltage mismatch was not diagnosed' }
$data = $v2.Clone()
Set-Field 11 1
$a = Read-Fixture
if (!$a.BcTypeConflict -or $a.FixedOverlapEstimate -or $a.ContractStatus -ne 'Inconsistent' -or
    $a.ContractWarnings.Count -ne 1 -or $a.ContractWarnings[0] -notmatch 'Battery manager reports USB types') { throw 'BC type conflict was not diagnosed' }
$data = $v2.Clone()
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
        $a.ContractStatus -ne 'Unknown' -or $a.ContractWarnings.Count -or $a.BcTypeConflict -or
        $null -ne $a.MeasuredMatchesRequest -or $null -ne $a.SinkListsRequestedVoltage -or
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

$data = [byte[]]::new(184)
$v2.CopyTo($data, 0)
Set-Field 38 63
Set-Field 39 7
Set-Field 40 20000
Set-Field 41 1
Set-Field 42 0
Set-Field 43 321
Set-Field 44 0
Set-Field 45 2
$v3 = $data.Clone()
$a = Read-Fixture | ConvertTo-Json -Depth 5 | ConvertFrom-Json
if ($a.SampleVersion -ne 3 -or $a.UsbType -ne 1 -or $a.UsbRealType -ne 7 -or $a.RealType -ne 6 -or
    $a.UsbVoltageMaxMv -ne 20000 -or $a.UsbVoltageMv -ne 19900 -or $a.TypecCompliant -ne 0 -or
    $a.UsbTempRaw -ne 321 -or $a.UsbMoistureRaw -ne 0 -or $a.UcsiRechecks -ne 2 -or
    $a.FixedOverlapEstimate.Watts -ne 40) { throw 'V3 fields or V2 prefix decoded incorrectly' }
Set-Field 39 0x80
if (!(Read-Fixture).BcTypeConflict) { throw 'USB_REAL_TYPE conflict hidden by Xiaomi RealType' }
$data = $v3.Clone()
$names = @('UsbRealType','UsbVoltageMaxMv','UsbType','TypecCompliant','UsbTempRaw','UsbMoistureRaw')
foreach ($i in 0..5) {
    Set-Field 38 (1 -shl $i)
    $a = Read-Fixture
    foreach ($name in $names) {
        if (($null -ne $a.$name) -ne ($name -eq $names[$i])) { throw "Incorrect validity bit for $name" }
    }
}
Set-Field 38 64
Assert-Rejected { Read-Fixture }
foreach ($status in 0,0x001b0000) {
    $data = $v3.Clone()
    Set-Field 6 $status
    $a = Read-Fixture
    foreach ($name in ($names + 'UcsiRechecks')) {
        if ($null -ne $a.$name) { throw "Stale $name after detach or role swap" }
    }
}
$data = $v3.Clone()
Set-Field 10 0
$a = Read-Fixture
foreach ($name in $names) {
    if ($null -ne $a.$name) { throw "Offline $name leaked" }
}
if ($a.UcsiRechecks -ne 2) { throw 'Lost UCSI recheck count on offline battery manager sample' }

# Invalid requests must not be counted as verified power even if voltage matches.
foreach ($rdo in 0x000320C8,0x50000000,0x5007D1F4,0x60070646,0x6007D028) {
    $data = $v3.Clone()
    Set-Field 7 $rdo
    $a = Read-Fixture
    if ($a.ContractStatus -ne 'Inconsistent' -or $null -ne $a.RequestedWatts -or
        $a.FixedOverlapEstimate) { throw "Invalid RDO accepted: $rdo" }
}
$data = $v3.Clone()
Set-Field 26 0
$a = Read-Fixture
if ($a.ContractStatus -ne 'Unknown' -or $a.RequestedWatts -or $a.Request.VoltageMv) {
    throw 'Partial PDO list used to decode RDO'
}

$data = [byte[]]::new(208)
$v3.CopyTo($data, 0)
Set-Field 7 0x230320C8
Set-Field 13 4938
Set-Field 14 1397
Set-Field 46 0xCE # Slow, both budget flags, unrelated high bits set.
Set-Field 47 9
Set-Field 48 0x0A40
Set-Field 49 3
Set-Field 50 1
Set-Field 51 9000
$v4 = $data.Clone()
$a = Read-Fixture | ConvertTo-Json -Depth 5 | ConvertFrom-Json
if ($a.SampleVersion -ne 4 -or $a.UcsiRechecks -ne 2 -or $a.UsbRealType -ne 7 -or
    $a.UcsiChargingStatus -ne 'Slow' -or $a.UcsiPowerBudgetReason -ne 3 -or
    !$a.UcsiPowerBudgetLowered -or !$a.UcsiReachingPowerBudgetLimit -or
    $a.UcsiLastFailedCommand -ne '0x09' -or $a.UcsiLastErrorStatus -ne '0x0A40' -or
    ($a.UcsiLastErrors -join ',') -ne 'ContractNegotiationFailure,PartnerRejectedSwap,PpmPolicyConflict') {
    throw 'Bad UCSI status or command error decoding'
}
if ($a.PdRecoveryState -ne 'AcknowledgedAwaitingVoltage' -or $a.PdRecoveryAttempts -ne 1 -or
    $a.PdRecoveryOriginalMv -ne 9000 -or $a.ContractStatus -ne 'Inconsistent' -or
    $a.RequestedWatts -ne 18 -or $a.MeasuredWatts -ne 6.898386) { throw 'Recovery ACK treated as power delivery' }
Set-Field 46 0
Set-Field 48 0
Set-Field 49 0
Set-Field 50 0
Set-Field 51 0
$a = Read-Fixture
if ($a.UcsiChargingStatus -ne 'NotCharging' -or $a.UcsiPowerBudgetLowered -ne $false -or
    $a.UcsiReachingPowerBudgetLimit -ne $false -or $a.UcsiLastErrorStatus -ne '0x0000' -or
    $a.PdRecoveryState -ne 'Idle' -or $a.PdRecoveryAttempts -ne 0 -or $null -ne $a.PdRecoveryOriginalMv) {
    throw 'Valid zero status mistaken for missing data'
}
Set-Field 46 ([uint32]::MaxValue)
Set-Field 48 ([uint32]::MaxValue)
$a = Read-Fixture
if ($null -ne $a.UcsiChargingStatus -or $null -ne $a.UcsiPowerBudgetReason -or
    $null -ne $a.UcsiPowerBudgetLowered -or $null -ne $a.UcsiReachingPowerBudgetLimit -or
    !$a.UcsiLastFailedCommand -or $null -ne $a.UcsiLastErrorStatus -or $a.UcsiLastErrors.Count) {
    throw 'Missing UCSI payload decoded as a valid status'
}
foreach ($index in 46,47,48,49) {
    $data = $v4.Clone()
    Set-Field $index $(if ($index -eq 49) { 8 } elseif ($index -eq 48) { 65536 } else { 256 })
    Assert-Rejected { Read-Fixture }
}
foreach ($status in 0,0x001b0000) {
    $data = $v4.Clone()
    Set-Field 6 $status
    $a = Read-Fixture
    if ($a.UcsiChargingStatus -or $a.UcsiLastFailedCommand -or $a.UcsiLastErrorStatus -or
        $a.UcsiLastErrors.Count -or $a.PdRecoveryState -or $null -ne $a.PdRecoveryAttempts -or
        $a.PdRecoveryOriginalMv) { throw 'Stale recovery after detach or role swap' }
}

# Mock only reads, leaving the real registry untouched.
function Get-ShengInterruptTime { 12000000 }
function Read-ShengUsbPdValue([string]$Name) { return ,$values[$Name] }
$values = @{ SampleV1 = $v1; SampleV2 = $v2; SampleV3 = $v3 }
$values.SampleV4 = $v4
if ((Get-ShengUsbPd).SampleVersion -ne 4) { throw 'V4 not preferred' }
$values.SampleV4 = $v3
Assert-Rejected { Get-ShengUsbPd }
$values.SampleV4 = [byte[]]::new(208)
Assert-Rejected { Get-ShengUsbPd }
$values.Remove('SampleV4')
if ($null -ne (Get-ShengUsbPd).PdRecoveryState) { throw 'Guessed recovery state on V3' }
if ((Get-ShengUsbPd).SampleVersion -ne 3) { throw 'V3 not preferred' }
$values.SampleV3 = $v2
Assert-Rejected { Get-ShengUsbPd }
$values.SampleV3 = [byte[]]::new(184)
Assert-Rejected { Get-ShengUsbPd }
$values.Remove('SampleV3')
$a = Get-ShengUsbPd
if ($a.SampleVersion -ne 2 -or $null -ne $a.UsbRealType -or $null -ne $a.UcsiRechecks) { throw 'V2 fallback failed' }
$values.SampleV2 = $v1
Assert-Rejected { Get-ShengUsbPd }
$values.SampleV2 = [byte[]]::new(152)
Assert-Rejected { Get-ShengUsbPd }
$values.Remove('SampleV2')
if ((Get-ShengUsbPd).SampleVersion -ne 1) { throw 'V1 fallback failed' }
$values.Clear()
Assert-Rejected { Get-ShengUsbPd }
Write-Host 'USB PD telemetry decoder tests passed.'
