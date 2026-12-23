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
$a = Read-Fixture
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
if ($a.Protocol -ne 'USB PD PPS' -or $a.ConnectionPdVersion -ne '3.1' -or $a.Request.VoltageMv -ne 9000 -or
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
Write-Host 'USB PD telemetry decoder tests passed.'
