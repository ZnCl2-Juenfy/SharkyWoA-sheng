# Read QcomAudio's volatile BM_PD_SAMPLE. No writes or PD requests.
[CmdletBinding()]
param([switch]$Json)

function Format-ShengBcdVersion([uint32]$Value) {
    $digits = '{0:x4}' -f $Value
    if (!$Value -or $digits -notmatch '^[0-9]{4}$') { return $null }
    $minor = $digits.Substring(2)
    if ($minor.EndsWith('0')) { $minor = $minor.Substring(0, 1) }
    return ('{0}.{1}' -f [int]$digits.Substring(0, 2), $minor)
}

function ConvertFrom-ShengSourcePdo([uint32]$Raw, [int]$Position) {
    $p = [ordered]@{ Position = $Position; Raw = '0x{0:X8}' -f $Raw; Type = 'Unknown' }
    switch ($Raw -shr 30) {
        0 {
            $p.Type = 'Fixed'
            $p.VoltageMv = (($Raw -shr 10) -band 1023) * 50
            $p.MaxCurrentMa = ($Raw -band 1023) * 10
            $p.MaxWatts = $p.VoltageMv * $p.MaxCurrentMa / 1000000.0
        }
        { $_ -eq 1 -or $_ -eq 2 } {
            $p.MinMv = (($Raw -shr 10) -band 1023) * 50
            $p.MaxMv = (($Raw -shr 20) -band 1023) * 50
            if ($_ -eq 1) {
                $p.Type = 'Battery'
                $p.MaxWatts = ($Raw -band 1023) * 0.25
            } else {
                $p.Type = 'Variable'
                $p.MaxCurrentMa = ($Raw -band 1023) * 10
            }
        }
        3 {
            $p.Type = 'APDO'
            if ((($Raw -shr 28) -band 3) -eq 0) {
                $p.Type = 'PPS'
                $p.MinMv = (($Raw -shr 8) -band 255) * 100
                $p.MaxMv = (($Raw -shr 17) -band 255) * 100
                $p.MaxCurrentMa = ($Raw -band 127) * 50
                $p.PowerLimited = [bool]($Raw -band 0x08000000)
            }
        }
    }
    [pscustomobject]$p
}

function ConvertFrom-ShengUsbPdSample([byte[]]$Sample, [uint64]$Now100ns) {
    if ($Sample.Length -ne 96) { throw 'Invalid QcomAudio SampleV1 size.' }
    $stamp = [BitConverter]::ToUInt64($Sample, 0)
    if (!$stamp -or $stamp -gt $Now100ns -or ($Now100ns - $stamp) -gt 750000000) {
        throw 'Stale USB PD telemetry. Check the device and try again.'
    }
    $d = for ($i = 0; $i -lt 96; $i += 4) { [BitConverter]::ToUInt32($Sample, $i) }
    if ($d[8] -gt 7) { throw 'Invalid source PDO count.' }
    $ready = [bool]$d[2]
    $connected = $ready -and ($d[6] -band 0x80000)
    $source = $connected -and ($d[6] -band 0x100000)
    $sink = $connected -and !$source
    $pd = $sink -and ((($d[6] -shr 16) -band 7) -eq 3)
    $online = [bool]$d[10] -and (!$ready -or $sink)
    $profiles = @(
        if ($pd) {
            for ($i = 0; $i -lt $d[8]; $i++) { ConvertFrom-ShengSourcePdo $d[17 + $i] ($i + 1) }
        }
    )
    $request = $null
    if ($pd -and $d[7]) {
        $rdo = $d[7]
        $index = $rdo -shr 28
        $r = [ordered]@{ Raw = '0x{0:X8}' -f $rdo; Position = $index; Type = 'Unknown' }
        if ($index -ge 1 -and $index -le $profiles.Count) {
            $selected = $profiles[$index - 1]
            $r.Type = $selected.Type
            switch ($r.Type) {
                'Fixed' { $r.VoltageMv = $selected.VoltageMv }
                { $_ -in 'Fixed','Variable' } { $r.OperatingMa = (($rdo -shr 10) -band 1023) * 10 }
                'Battery' { $r.OperatingWatts = (($rdo -shr 10) -band 1023) * 0.25 }
                'PPS' {
                    $r.VoltageMv = (($rdo -shr 9) -band 4095) * 20
                    $r.OperatingMa = ($rdo -band 127) * 50
                }
            }
        }
        $request = [pscustomobject]$r
    }
    $protocol = 'Unknown'
    $portType = if ($d[11]) { $d[11] } else { $d[12] }
    if ($ready -and !$connected) { $protocol = 'Disconnected' }
    elseif ($source) { $protocol = 'Source' }
    elseif ($pd -or ($online -and $portType -in 6,7,8)) {
        $protocol = 'USB PD'
        if ($request.Type -eq 'PPS' -or (($null -eq $request -or $request.Type -eq 'Unknown') -and
            $online -and $portType -eq 8)) { $protocol = 'USB PD PPS' }
    } elseif ($online -and $portType -in 1,2,3,4,5,9) {
        $protocol = @('Unknown','USB SDP','USB DCP','USB CDP','USB ACA','USB Type-C','PD','PD DRP','PPS','Apple Brick')[$portType]
    }
    [pscustomobject]@{
        AgeSeconds = [math]::Round(($Now100ns - $stamp) / 1e7, 2)
        Protocol = $protocol
        UcsiReady = $ready
        UcsiVersion = Format-ShengBcdVersion $d[3]
        ConnectorStatus = '0x{0:X8}' -f $d[6]
        LocalPdVersion = Format-ShengBcdVersion $d[4]
        ConnectionPdVersion = $(if ($pd -and $d[3] -ge 0x0120) { Format-ShengBcdVersion $d[5] })
        PdoQueryUnsupported = $pd -and [bool]$d[9]
        SourcePdos = $profiles
        Request = $request
        UsbOnlineReported = $online
        UsbVoltageMv = $(if ($online -and $d[13]) { $d[13] })
        UsbCurrentMa = $(if ($online -and $d[14]) { $d[14] })
        RealType = $(if ($online) { $d[11] })
        AdapterType = $(if ($online) { $d[12] })
        XiaomiPdo2Raw = $(if ($online -and $d[15]) { '0x{0:X8}' -f $d[15] })
        XiaomiApdoMaxRaw = $(if ($online -and $d[16]) { '0x{0:X8}' -f $d[16] })
    }
}

function Get-ShengInterruptTime {
    if (!('Sheng.PdClock' -as [type])) {
        Add-Type -Namespace Sheng -Name PdClock -MemberDefinition '[System.Runtime.InteropServices.DllImport("api-ms-win-core-realtime-l1-1-1.dll")] public static extern void QueryInterruptTime(out ulong time);'
    }
    [uint64]$now = 0
    [Sheng.PdClock]::QueryInterruptTime([ref]$now)
    return $now
}

function Get-ShengUsbPd {
    $path = 'HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Services\QcomAudio\PdTelemetry'
    $sample = [Microsoft.Win32.Registry]::GetValue($path, 'SampleV1', $null)
    if ($sample -isnot [byte[]]) { throw 'No PD sample. Check that QcomAudio 2.4.25.4 or newer is running and restart Windows if the update is pending.' }
    ConvertFrom-ShengUsbPdSample $sample (Get-ShengInterruptTime)
}

function Format-ShengUsbPd($Report) {
    $Report | Select-Object -Property * -ExcludeProperty SourcePdos,Request | Format-List
    if ($Report.Request) { $Report.Request | Format-List }
    $Report.SourcePdos | Format-Table Position,Type,VoltageMv,MinMv,MaxMv,MaxCurrentMa,MaxWatts,Raw -AutoSize
}

if ($MyInvocation.InvocationName -ne '.') {
    $ErrorActionPreference = 'Stop'
    $report = Get-ShengUsbPd
    if ($Json) { $report | ConvertTo-Json -Depth 5 }
    else { Format-ShengUsbPd $report }
}
