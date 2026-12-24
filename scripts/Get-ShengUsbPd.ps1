# Read one volatile QcomAudio PD sample. No writes or PD requests.
[CmdletBinding()]
param([switch]$Json)

function Format-ShengBcdVersion([uint32]$Value) {
    $digits = '{0:x4}' -f $Value
    if (!$Value -or $digits -notmatch '^[0-9]{4}$') { return $null }
    $minor = $digits.Substring(2)
    if ($minor.EndsWith('0')) { $minor = $minor.Substring(0, 1) }
    return ('{0}.{1}' -f [int]$digits.Substring(0, 2), $minor)
}

function ConvertFrom-ShengPdo([uint32]$Raw, [int]$Position, [switch]$Sink) {
    $p = [ordered]@{ Position = $Position; Raw = '0x{0:X8}' -f $Raw; Type = 'Unknown' }
    $current = if ($Sink) { 'OperatingMa' } else { 'MaxCurrentMa' }
    $power = if ($Sink) { 'OperatingWatts' } else { 'MaxWatts' }
    switch ($Raw -shr 30) {
        0 {
            $p.Type = 'Fixed'
            $p.VoltageMv = (($Raw -shr 10) -band 1023) * 50
            $p[$current] = ($Raw -band 1023) * 10
            $p[$power] = $p.VoltageMv * $p[$current] / 1000000.0
        }
        { $_ -eq 1 -or $_ -eq 2 } {
            $p.MinMv = (($Raw -shr 10) -band 1023) * 50
            $p.MaxMv = (($Raw -shr 20) -band 1023) * 50
            if ($_ -eq 1) {
                $p.Type = 'Battery'
                $p[$power] = ($Raw -band 1023) * 0.25
            } else {
                $p.Type = 'Variable'
                $p[$current] = ($Raw -band 1023) * 10
            }
        }
        3 {
            $p.Type = 'APDO'
            if ((($Raw -shr 28) -band 3) -eq 0) {
                $p.Type = 'PPS'
                $p.MinMv = (($Raw -shr 8) -band 255) * 100
                $p.MaxMv = (($Raw -shr 17) -band 255) * 100
                $p.MaxCurrentMa = ($Raw -band 127) * 50
                if (!$Sink) { $p.PowerLimited = [bool]($Raw -band 0x08000000) }
            }
        }
    }
    [pscustomobject]$p
}

function Test-ShengSprPdos($Pdos, [string]$CurrentField) {
    if (!$Pdos.Count -or $Pdos[0].Type -ne 'Fixed' -or $Pdos[0].VoltageMv -ne 5000) { return $false }
    $seen = @{}
    $lastMv = 0
    foreach ($p in $Pdos) {
        if ($seen.ContainsKey($p.Raw)) { return $false }
        $seen[$p.Raw] = $true
        # SPR fixed supplies precede the other objects, in increasing voltage order.
        if ($p.Type -ne 'Fixed') { $lastMv = 20000; continue }
        if ($p.VoltageMv -le $lastMv -or $p.VoltageMv -gt 20000 -or
            !$p.$CurrentField -or $p.$CurrentField -gt 5000) { return $false }
        $lastMv = $p.VoltageMv
    }
    return $true
}

function Get-ShengFixedOverlap($SourcePdos, $SinkPdos) {
    if (!(Test-ShengSprPdos $SourcePdos MaxCurrentMa) -or !(Test-ShengSprPdos $SinkPdos OperatingMa)) {
        return [pscustomobject]@{ Reason = 'Invalid or duplicate PDOs'; Estimate = $null }
    }
    $offers = @($SourcePdos | Where-Object Type -eq Fixed)
    $needs = @($SinkPdos | Where-Object Type -eq Fixed)
    $mirrored = $offers.Count -eq $needs.Count
    $best = $null
    foreach ($offer in $offers) {
        foreach ($need in $needs) {
            if ($offer.Position -eq $need.Position -and ($offer.VoltageMv -ne $need.VoltageMv -or
                $offer.MaxCurrentMa -ne $need.OperatingMa)) { $mirrored = $false }
            if ($offer.VoltageMv -ne $need.VoltageMv) { continue }
            $ma = [Math]::Min($offer.MaxCurrentMa, $need.OperatingMa)
            $watts = $offer.VoltageMv * $ma / 1000000.0
            if (!$best -or $watts -gt $best.Watts) {
                $best = [pscustomobject]@{
                    SourcePosition = $offer.Position
                    SinkPosition = $need.Position
                    VoltageMv = $offer.VoltageMv
                    CurrentMa = $ma
                    Watts = $watts
                }
            }
        }
    }
    if ($mirrored) { return [pscustomobject]@{ Reason = 'Identical fixed profiles'; Estimate = $null } }
    return [pscustomobject]@{ Reason = $null; Estimate = $best }
}

function ConvertFrom-ShengUsbPdSample([byte[]]$Sample, [uint64]$Now100ns) {
    if ($Sample.Length -notin 96,152,184,208) { throw 'Invalid QcomAudio PD sample size.' }
    $v2 = $Sample.Length -ge 152
    $v3 = $Sample.Length -ge 184
    $v4 = $Sample.Length -eq 208
    $stamp = [BitConverter]::ToUInt64($Sample, 0)
    if (!$stamp -or $stamp -gt $Now100ns -or ($Now100ns - $stamp) -gt 750000000) {
        throw 'Stale USB PD telemetry. Check the device and try again.'
    }
    $d = for ($i = 0; $i -lt $Sample.Length; $i += 4) { [BitConverter]::ToUInt32($Sample, $i) }
    if ($d[8] -gt 7) { throw 'Invalid source PDO count.' }
    if ($v2 -and ($d[24] -gt 7 -or $d[25] -gt 4 -or $d[26] -gt 1 -or $d[27] -gt 3)) {
        throw 'Invalid QcomAudio SampleV2 count, state or flags.'
    }
    if ($v3 -and $d[38] -gt 63) { throw 'Invalid QcomAudio SampleV3 flags.' }
    if ($v4 -and (($d[46] -gt 255 -and $d[46] -ne [uint32]::MaxValue) -or $d[47] -gt 255 -or
        ($d[48] -gt 65535 -and $d[48] -ne [uint32]::MaxValue) -or $d[49] -gt 7)) {
        throw 'Invalid QcomAudio SampleV4 status, command, error or recovery state.'
    }
    $ready = [bool]$d[2]
    $connected = $ready -and ($d[6] -band 0x80000)
    $source = $connected -and ($d[6] -band 0x100000)
    $sink = $connected -and !$source
    $pd = $sink -and ((($d[6] -shr 16) -band 7) -eq 3)
    $online = [bool]$d[10] -and (!$ready -or $sink)
    $extra = if ($v3 -and $online) { $d[38] } else { 0 }
    # GET_CONNECTOR_STATUS byte 8 has two charging bits and four power budget
    # bits. Bits 6 and 7 can be part of the PD version on UCSI 1.2 and later.
    $haveRecovery = $v4 -and $sink
    $haveStatus = $haveRecovery -and $d[46] -ne [uint32]::MaxValue
    $budget = if ($haveStatus) { ($d[46] -shr 2) -band 15 }
    $command = if ($haveRecovery -and $d[47]) { $d[47] }
    $errorBits = if ($command -and $d[48] -ne [uint32]::MaxValue) { $d[48] }
    $errorNames = @('UnrecognizedCommand','InvalidConnector','InvalidArgument','IncompatiblePartner',
                    'CcCommunicationError','DeadBattery','ContractNegotiationFailure','Overcurrent',
                    'Undefined','PartnerRejectedSwap','HardReset','PpmPolicyConflict','SwapRejected',
                    'ReverseCurrentProtection','SinkPathRejected','ReservedBit15')
    $recoveryStates = @('Idle','Pending','Sent','AcknowledgedAwaitingVoltage','VoltageRecovered',
                        'Rejected','Unconfirmed','Skipped')
    $profiles = @(
        if ($pd) {
            for ($i = 0; $i -lt $d[8]; $i++) { ConvertFrom-ShengPdo $d[17 + $i] ($i + 1) }
        }
    )
    $sourceComplete = $null
    $sinkState = 'Unknown'
    if ($pd -and $v2) {
        $sourceComplete = [bool]$d[26] -and !$d[9] -and $profiles.Count -gt 0
        $sinkState = @('Unknown','Complete','Unsupported','Failed','Pending')[$d[25]]
    }
    $sinkProfiles = @(
        if ($sinkState -eq 'Complete') {
            for ($i = 0; $i -lt $d[24]; $i++) { ConvertFrom-ShengPdo $d[31 + $i] ($i + 1) -Sink }
        }
    )
    $overlap = if ($sourceComplete -and $sinkState -eq 'Complete') {
        Get-ShengFixedOverlap $profiles $sinkProfiles
    } else {
        [pscustomobject]@{ Reason = 'Complete source and sink lists required'; Estimate = $null }
    }
    $request = $null
    $contractWarnings = @()
    if ($pd -and $d[7]) {
        $rdo = $d[7]
        $index = $rdo -shr 28
        $r = [ordered]@{ Raw = '0x{0:X8}' -f $rdo; Position = $index; Type = 'Unknown' }
        # Keep the raw request visible when discovery is incomplete, without
        # assigning it a voltage or power based on an untrusted position.
        $haveSource = !$d[9] -and (!$v2 -or $sourceComplete) -and $profiles.Count
        if ($haveSource -and !(Test-ShengSprPdos $profiles MaxCurrentMa)) {
            $contractWarnings += 'Invalid source PDO list'
        } elseif ($haveSource -and ($index -lt 1 -or $index -gt $profiles.Count)) {
            $contractWarnings += 'RDO position is outside the source PDO list'
        } elseif ($haveSource) {
            $selected = $profiles[$index - 1]
            $r.Type = $selected.Type
            switch ($r.Type) {
                'Fixed' { $r.VoltageMv = $selected.VoltageMv }
                { $_ -in 'Fixed','Variable' } { $r.OperatingMa = (($rdo -shr 10) -band 1023) * 10 }
                'Battery' { $r.OperatingWatts = (($rdo -shr 10) -band 1023) * 0.25 }
                'PPS' {
                    $r.VoltageMv = (($rdo -shr 9) -band 2047) * 20
                    $r.OperatingMa = ($rdo -band 127) * 50
                }
            }
            if ($r.Type -in 'Fixed','PPS') {
                if (!$r.OperatingMa -or $r.OperatingMa -gt $selected.MaxCurrentMa) {
                    $contractWarnings += 'RDO operating current outside source PDO limits'
                } elseif ($r.Type -eq 'PPS' -and (!$selected.MinMv -or $r.VoltageMv -lt $selected.MinMv -or
                    $r.VoltageMv -gt $selected.MaxMv -or ($rdo -band 0x00300180))) {
                    $contractWarnings += 'PPS RDO outside the advertised range or using reserved bits'
                } else {
                    $r.OperatingWatts = $r.VoltageMv * $r.OperatingMa / 1000000.0
                }
            }
        }
        $request = [pscustomobject]$r
    }
    # The RDO reports a request. The battery manager reports input readings
    # independently. A stale request or a fallback charger can otherwise look
    # like high-power PD. A sink PDO list is not proof of a hardware limit.
    $sinkListsRequestedVoltage = $null
    if ($request.Type -eq 'Fixed' -and $sinkProfiles.Count -and (Test-ShengSprPdos $sinkProfiles OperatingMa)) {
        $sinkListsRequestedVoltage = @($sinkProfiles | Where-Object {
            $_.Type -eq 'Fixed' -and $_.VoltageMv -eq $request.VoltageMv
        }).Count -gt 0
    }
    $measuredMatchesRequest = $null
    if ($request -and $request.VoltageMv -and $online -and $d[13]) {
        # This comparison is a diagnostic heuristic, not a PD compliance test.
        # Allow the wider of 0.5 V and 5% for different sampling times and load.
        $tolerance = [Math]::Max(500, [int]($request.VoltageMv * 0.05))
        $measuredMatchesRequest = [Math]::Abs([int64]$d[13] - $request.VoltageMv) -le $tolerance
    }
    # Match the driver's charger classification. RealType takes precedence
    # over AdapterType, which can still show SDP on a PD connection.
    $portType = if ($d[11]) { $d[11] } else { $d[12] }
    # sheng's qti_battery_charger.c also reports HVDCP and floating USB
    # ports as 0x80..0x84. Do not infer the negotiated voltage from them.
    $legacyTypes = @(1,2,3,4,9,0x80,0x81,0x82,0x83,0x84)
    $usbRealType = if ($extra -band 1) { $d[39] }
    $bcTypeConflict = $pd -and $online -and ($portType -in $legacyTypes -or $usbRealType -in $legacyTypes)
    if ($measuredMatchesRequest -eq $false) {
        $contractWarnings += ('Measured voltage {0} mV conflicts with RDO voltage {1} mV' -f $d[13], $request.VoltageMv)
    }
    if ($bcTypeConflict) {
        $contractWarnings += ('Battery manager reports USB types RealType={0}, AdapterType={1}, USB_REAL_TYPE={2} while UCSI reports PD' -f $d[11], $d[12], $(if ($null -eq $usbRealType) { 'unknown' } else { $usbRealType }))
    }
    $contractStatus = if ($contractWarnings.Count) { 'Inconsistent' }
                      elseif ($measuredMatchesRequest -eq $true) { 'Consistent' }
                      else { 'Unknown' }
    if ($overlap.Estimate -and $sinkListsRequestedVoltage -eq $false) {
        $overlap = [pscustomobject]@{ Reason = 'Local sink list omits the requested fixed voltage and cannot establish a limit'; Estimate = $null }
    } elseif ($overlap.Estimate -and $measuredMatchesRequest -eq $false) {
        $overlap = [pscustomobject]@{ Reason = 'Observed voltage conflicts with the RDO'; Estimate = $null }
    } elseif ($overlap.Estimate -and $bcTypeConflict) {
        $overlap = [pscustomobject]@{ Reason = 'BC/charger type conflicts with the PD contract'; Estimate = $null }
    } elseif ($overlap.Estimate -and $contractWarnings.Count) {
        $overlap = [pscustomobject]@{ Reason = $contractWarnings[0]; Estimate = $null }
    }
    $protocol = 'Unknown'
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
        SampleVersion = $(if ($v4) { 4 } elseif ($v3) { 3 } elseif ($v2) { 2 } else { 1 })
        AgeSeconds = [math]::Round(($Now100ns - $stamp) / 1e7, 2)
        Protocol = $protocol
        UcsiReady = $ready
        UcsiVersion = Format-ShengBcdVersion $d[3]
        UcsiFeatures = $(if ($v2 -and $ready) { '0x{0:X8}' -f $d[30] })
        ConnectorStatus = '0x{0:X8}' -f $d[6]
        LocalPdVersion = Format-ShengBcdVersion $d[4]
        ConnectionPdVersion = $(if ($pd -and $d[3] -ge 0x0120) { Format-ShengBcdVersion $d[5] })
        PdoQueryUnsupported = $pd -and [bool]$d[9]
        SourcePdosComplete = $sourceComplete
        SourcePdos = $profiles
        SinkPdoQueryState = $sinkState
        SinkPdos = $sinkProfiles
        FixedOverlapEstimate = $overlap.Estimate
        FixedOverlapUnavailableReason = $overlap.Reason
        Request = $request
        RequestedWatts = $request.OperatingWatts
        SinkListsRequestedVoltage = $sinkListsRequestedVoltage
        MeasuredMatchesRequest = $measuredMatchesRequest
        BcTypeConflict = $bcTypeConflict
        ContractStatus = $contractStatus
        ContractWarnings = $contractWarnings
        UsbOnlineReported = $online
        UsbVoltageMv = $(if ($online -and $d[13]) { $d[13] })
        UsbCurrentMa = $(if ($online -and $d[14]) { $d[14] })
        MeasuredWatts = $(if ($online -and $d[13] -and $d[14]) { $d[13] * $d[14] / 1000000.0 })
        UsbCurrentMaxMa = $(if ($online -and $v2 -and ($d[27] -band 1)) { $d[28] })
        UsbInputLimitMa = $(if ($online -and $v2 -and ($d[27] -band 2)) { $d[29] })
        RealType = $(if ($online) { $d[11] })
        AdapterType = $(if ($online) { $d[12] })
        # The USB property namespace is separate from Xiaomi's RealType.
        UsbRealType = $usbRealType
        UsbVoltageMaxMv = $(if ($extra -band 2) { $d[40] })
        UsbType = $(if ($extra -band 4) { $d[41] })
        TypecCompliant = $(if ($extra -band 8) { $d[42] })
        UsbTempRaw = $(if ($extra -band 16) { $d[43] })
        UsbMoistureRaw = $(if ($extra -band 32) { $d[44] })
        UcsiRechecks = $(if ($v3 -and $pd) { $d[45] })
        UcsiChargingStatus = $(if ($haveStatus) { @('NotCharging','Nominal','Slow','Trickle')[$d[46] -band 3] })
        UcsiPowerBudgetReason = $budget
        UcsiPowerBudgetLowered = $(if ($haveStatus) { [bool]($budget -band 1) })
        UcsiReachingPowerBudgetLimit = $(if ($haveStatus) { [bool]($budget -band 2) })
        UcsiLastFailedCommand = $(if ($command) { '0x{0:X2}' -f $command })
        UcsiLastErrorStatus = $(if ($null -ne $errorBits) { '0x{0:X4}' -f $errorBits })
        UcsiLastErrors = @(
            if ($null -ne $errorBits) {
                for ($i = 0; $i -lt $errorNames.Count; $i++) {
                    if ($errorBits -band (1 -shl $i)) { $errorNames[$i] }
                }
            }
        )
        PdRecoveryState = $(if ($haveRecovery) { $recoveryStates[$d[49]] })
        PdRecoveryAttempts = $(if ($haveRecovery) { $d[50] })
        PdRecoveryOriginalMv = $(if ($haveRecovery -and $d[51]) { $d[51] })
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

function Read-ShengUsbPdValue([string]$Name) {
    $path = 'HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Services\QcomAudio\PdTelemetry'
    return ,([Microsoft.Win32.Registry]::GetValue($path, $Name, $null))
}

function Get-ShengUsbPd {
    $sizes = [ordered]@{ SampleV4 = 208; SampleV3 = 184; SampleV2 = 152; SampleV1 = 96 }
    foreach ($name in $sizes.Keys) {
        $sample = Read-ShengUsbPdValue $name
        if ($null -eq $sample) { continue }
        if ($sample -isnot [byte[]] -or $sample.Length -ne $sizes[$name]) { throw "Invalid QcomAudio $name." }
        return ConvertFrom-ShengUsbPdSample $sample (Get-ShengInterruptTime)
    }
    throw 'No PD sample. Check that QcomAudio 2.4.25.4 or newer is running and restart Windows if the update is pending.'
}

function Format-ShengUsbPd($Report) {
    $Report | Select-Object -Property * -ExcludeProperty SourcePdos,SinkPdos,Request,FixedOverlapEstimate | Format-List
    if ($Report.Request) { 'PD request (compare with measured USB input)'; $Report.Request | Format-List }
    if ($Report.FixedOverlapEstimate) {
        'Highest fixed PDO overlap estimate (excludes PPS and runtime limits)'
        $Report.FixedOverlapEstimate | Format-List
    }
    if ($Report.SourcePdos.Count) {
        'Partner source PDOs'
        $Report.SourcePdos | Format-Table Position,Type,VoltageMv,MinMv,MaxMv,MaxCurrentMa,MaxWatts,Raw -AutoSize
    }
    if ($Report.SinkPdos.Count) {
        'Local sink PDOs'
        $Report.SinkPdos | Format-Table Position,Type,VoltageMv,MinMv,MaxMv,OperatingMa,OperatingWatts,MaxCurrentMa,Raw -AutoSize
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    $ErrorActionPreference = 'Stop'
    $report = Get-ShengUsbPd
    if ($Json) { $report | ConvertTo-Json -Depth 5 }
    else { Format-ShengUsbPd $report }
}
