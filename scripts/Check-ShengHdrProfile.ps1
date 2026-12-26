# Check the current user's internal HDR override. No automatic changes.
[CmdletBinding(SupportsShouldProcess)]
param([ValidateSet('Check','UseDriver','Restore')][string]$Action='Check')
$ErrorActionPreference='Stop'
if (-not ('ShengHdrProfile' -as [type])) {
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class ShengHdrProfile {
    [StructLayout(LayoutKind.Sequential)] public struct Luid { public uint Low; public int High; }
    [StructLayout(LayoutKind.Sequential)] struct Source { public Luid Adapter; public uint Id, Mode, Flags; }
    [StructLayout(LayoutKind.Sequential)] struct Target {
        public Luid Adapter; public uint Id, Mode, Tech, Rotation, Scaling, Numerator, Denominator, Scan, Available, Flags;
    }
    [StructLayout(LayoutKind.Sequential)] struct Path { public Source Source; public Target Target; public uint Flags; }
    [StructLayout(LayoutKind.Sequential, Size=64)] struct Mode { public uint Type; }
    [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)] struct Name {
        public uint Type, Size; public Luid Adapter; public uint Id, Flags, Tech;
        public ushort Manufacturer, Product; public uint Connector;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst=64)] public string Friendly;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst=128)] public string Device;
    }
    [DllImport("user32.dll")] static extern int GetDisplayConfigBufferSizes(uint flags, out uint np, out uint nm);
    [DllImport("user32.dll")] static extern int QueryDisplayConfig(uint flags, ref uint np, [Out] Path[] paths, ref uint nm, [Out] Mode[] modes, IntPtr topology);
    [DllImport("user32.dll")] static extern int DisplayConfigGetDeviceInfo(ref Name name);
    [DllImport("mscms.dll")] static extern int ColorProfileGetDisplayDefault(uint scope,Luid adapter,uint source,uint type,uint subtype,out IntPtr value);
    [DllImport("mscms.dll",CharSet=CharSet.Unicode,ExactSpelling=true)] static extern int ColorProfileRemoveDisplayAssociation(uint scope,string name,Luid adapter,uint source,bool advanced);
    [DllImport("mscms.dll",CharSet=CharSet.Unicode,ExactSpelling=true)] static extern int ColorProfileAddDisplayAssociation(uint scope,string name,Luid adapter,uint source,bool setDefault,bool advanced);
    [DllImport("kernel32.dll")] static extern IntPtr LocalFree(IntPtr ptr);
    static Source Panel() {
        uint np,nm;
        if(GetDisplayConfigBufferSizes(2,out np,out nm)!=0 || np!=1 || nm==0) throw new InvalidOperationException("Use the internal screen alone.");
        Path[] paths=new Path[np]; Mode[] modes=new Mode[nm];
        if(QueryDisplayConfig(2,ref np,paths,ref nm,modes,IntPtr.Zero)!=0 || np!=1) throw new InvalidOperationException("Display configuration changed.");
        Target t=paths[0].Target;
        Name name=new Name {Type=2, Size=(uint)Marshal.SizeOf(typeof(Name)), Adapter=t.Adapter, Id=t.Id};
        if(t.Id!=0 || DisplayConfigGetDeviceInfo(ref name)!=0 || name.Device==null || name.Device.IndexOf(@"DISPLAY#XMI6500#",StringComparison.OrdinalIgnoreCase)<0) throw new InvalidOperationException("XMI6500 panel not active.");
        return paths[0].Source;
    }
    public static string Current() {
        Source s=Panel(); IntPtr p=IntPtr.Zero;
        int hr=ColorProfileGetDisplayDefault(1,s.Adapter,s.Id,0,8,out p);
        try {
            if(hr==unchecked((int)0x80070490) || hr==unchecked((int)0x80070002) || hr==unchecked((int)0x800707df) || hr==unchecked((int)0x800707e0)) return "";
            Marshal.ThrowExceptionForHR(hr);
            return p==IntPtr.Zero ? "" : Marshal.PtrToStringUni(p);
        } finally { if(p!=IntPtr.Zero) LocalFree(p); }
    }
    public static void Associate(string name,bool restore) {
        Source s=Panel();
        int hr=restore ? ColorProfileAddDisplayAssociation(1,name,s.Adapter,s.Id,true,true) : ColorProfileRemoveDisplayAssociation(1,name,s.Adapter,s.Id,true);
        Marshal.ThrowExceptionForHR(hr);
    }
}
"@
}
$name='Xiaomi Pad 6S Pro.icc'
$file=Join-Path $env:windir "System32\spool\drivers\color\$name"
$state=Join-Path $env:LOCALAPPDATA 'Sheng-XMI6500-HDR-restore.txt'
$current=[IO.Path]::GetFileName([ShengHdrProfile]::Current())
Write-Output "XMI6500 current-user advanced color profile [$current]"
if ($Action -eq 'Check' -and $current -ne $name) {return}
if (-not (Test-Path -LiteralPath $file -PathType Leaf)) {throw 'Expected installed profile missing.'}
$bytes=[IO.File]::ReadAllBytes($file)
function Read-ShengUInt32([int]$offset) {
    if ($offset -lt 0 -or $offset -gt $bytes.Length-4) {throw 'Invalid ICC data.'}
    return [Net.IPAddress]::NetworkToHostOrder([BitConverter]::ToInt32($bytes,$offset))
}
$tags=Read-ShengUInt32 128
if ($tags -lt 1 -or $tags -gt 1024 -or $bytes.Length -lt 132+12*$tags) {throw 'Invalid ICC tags.'}
$matchesPeak=$false
for ($i=0; $i -lt $tags; $i++) {
    $entry=132+12*$i
    if ([Text.Encoding]::ASCII.GetString($bytes,$entry,4) -eq 'MHC2') {
        $offset=Read-ShengUInt32 ($entry+4)
        if ($offset -ge 0 -and $offset -le $bytes.Length-20 -and (Read-ShengUInt32 ($offset+16)) -eq 19660800) {$matchesPeak=$true}
    }
}
if (-not $matchesPeak) {throw 'This is not the 300-nit MHC2 profile. No changes made.'}
Write-Output 'Installed profile contains a 300-nit HDR limit.'
if ($Action -eq 'Check') {return}
$hash=(Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash
if ($Action -eq 'UseDriver') {
    if ($current -ne $name) {throw 'No matching default. No changes made.'}
    if ($PSCmdlet.ShouldProcess($name,'Remove only the current user HDR association')) {
        Set-Content -LiteralPath $state -Value $hash -Encoding Ascii
        [ShengHdrProfile]::Associate($name,$false)
    }
} else {
    if ($current -and $current -ne $name) {throw 'Another profile is selected. No changes made.'}
    if ((Get-Content -LiteralPath $state -TotalCount 1) -ne $hash) {throw 'Profile changed since removal.'}
    if (-not $current -and $PSCmdlet.ShouldProcess($name,'Restore current user HDR association')) {
        [ShengHdrProfile]::Associate($name,$true)
    }
}
