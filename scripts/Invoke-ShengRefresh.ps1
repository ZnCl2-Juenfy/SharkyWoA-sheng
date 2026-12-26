# The default action only enumerates modes. All changes are temporary.
[CmdletBinding()]
param(
    [ValidateSet('Check','Auto','Trial')][string]$Action='Check',
    [ValidateSet(30,48,50,60,90)][int]$IdleHz=60,
    [ValidateRange(5,600)][int]$IdleSeconds=30,
    [ValidateSet(30,48,50,60,90,120,144)][int]$TrialHz=90,
    [ValidateRange(2,10)][int]$TrialSeconds=3
)
$ErrorActionPreference='Stop'
if (-not ('ShengPanelRates' -as [type])) {
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class ShengPanelRates {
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
    [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)] struct GdiName {
        public uint Type, Size; public Luid Adapter; public uint Id;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst=32)] public string Device;
    }
    [StructLayout(LayoutKind.Explicit, Size=220)] struct DevMode {
        [FieldOffset(68)] public ushort Size;
        [FieldOffset(72)] public uint Fields;
        [FieldOffset(84)] public uint Orientation;
        [FieldOffset(168)] public uint Bits;
        [FieldOffset(172)] public uint Width;
        [FieldOffset(176)] public uint Height;
        [FieldOffset(184)] public uint Hz;
    }
    [StructLayout(LayoutKind.Sequential)] struct LastInput { public uint Size, Tick; }
    [DllImport("user32.dll")] static extern int DisplayConfigGetDeviceInfo(ref GdiName name);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern bool EnumDisplaySettingsExW(string name,int mode,ref DevMode data,uint flags);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int ChangeDisplaySettingsExW(string name,ref DevMode data,IntPtr hwnd,uint flags,IntPtr reserved);
    [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LastInput input);
    static string Panel() {
        uint np,nm;
        if(GetDisplayConfigBufferSizes(2,out np,out nm)!=0 || np!=1 || nm==0) throw new InvalidOperationException("Use the internal screen alone.");
        Path[] paths=new Path[np]; Mode[] modes=new Mode[nm];
        if(QueryDisplayConfig(2,ref np,paths,ref nm,modes,IntPtr.Zero)!=0 || np!=1) throw new InvalidOperationException("Display configuration changed.");
        Target t=paths[0].Target;
        Name name=new Name {Type=2, Size=(uint)Marshal.SizeOf(typeof(Name)), Adapter=t.Adapter, Id=t.Id};
        if(t.Id!=0 || DisplayConfigGetDeviceInfo(ref name)!=0 || name.Device==null || name.Device.IndexOf(@"DISPLAY#XMI6500#",StringComparison.OrdinalIgnoreCase)<0) throw new InvalidOperationException("XMI6500 panel not active.");
        Source src=paths[0].Source;
        GdiName gdi=new GdiName { Type=1, Size=(uint)Marshal.SizeOf(typeof(GdiName)), Adapter=src.Adapter, Id=src.Id };
        if(DisplayConfigGetDeviceInfo(ref gdi)!=0 || String.IsNullOrEmpty(gdi.Device)) throw new InvalidOperationException("Cannot identify internal display source.");
        return gdi.Device;
    }
    static DevMode Read(string name) {
        DevMode m = new DevMode {Size=220};
        if(!EnumDisplaySettingsExW(name,-1,ref m,0) || m.Hz<=1) throw new InvalidOperationException("Cannot read current mode.");
        return m;
    }
    public static uint Current() { return Read(Panel()).Hz; }
    public static uint IdleMs() {
        LastInput input=new LastInput{Size=8};
        if(!GetLastInputInfo(ref input)) throw new InvalidOperationException("Input state unavailable.");
        return unchecked((uint)Environment.TickCount-input.Tick);
    }
    public static uint[] Rates() {
        string name=Panel(); DevMode cur=Read(name);
        var rates=new System.Collections.Generic.SortedSet<uint>();
        DevMode m=new DevMode{Size=220};
        for(int i=0;EnumDisplaySettingsExW(name,i,ref m,0);i++)
            if(m.Width==cur.Width && m.Height==cur.Height && m.Bits==cur.Bits && m.Orientation==cur.Orientation && m.Hz>1) rates.Add(m.Hz);
        uint[] result=new uint[rates.Count]; rates.CopyTo(result); return result;
    }
    public static void Switch(uint from,uint to) {
        string name=Panel(); DevMode m=Read(name);
        if(m.Hz!=from || Array.IndexOf(Rates(),to)<0) throw new InvalidOperationException("Mode changed or requested rate unavailable.");
        m.Fields=0x00400000; m.Hz=to;
        if(ChangeDisplaySettingsExW(name,ref m,IntPtr.Zero,2,IntPtr.Zero)!=0) throw new InvalidOperationException("CDS_TEST rejected rate.");
        if(name!=Panel() || Read(name).Hz!=from) throw new InvalidOperationException("Display changed.");
        int result=ChangeDisplaySettingsExW(name,ref m,IntPtr.Zero,0,IntPtr.Zero);
        if(result!=0 || Current()!=to) throw new InvalidOperationException("Mode switch failed: "+result);
    }
}
"@
}
$original=[ShengPanelRates]::Current()
$rates=[ShengPanelRates]::Rates()
Write-Output "XMI6500 active $original Hz, available $($rates -join ', ') Hz"
if($Action -eq 'Check'){ return }
$low=if($Action -eq 'Trial'){$TrialHz}else{$IdleHz}
if($rates -notcontains $low -or $rates -notcontains $original -or $low -eq $original){throw 'Select a different, supported mode.'}
if($Action -eq 'Auto' -and $low -gt $original){throw 'Idle rate must be lower than the initial rate.'}
$lock=[Threading.Mutex]::new($false,'Local\ShengInternalRefresh')
$held=$false
$ours=$false
try {
    try {$held=$lock.WaitOne(0)}catch [Threading.AbandonedMutexException]{$held=$true}
    if(!$held){throw 'A refresh policy is already running.'}
    if($Action -eq 'Trial'){
        $ours=$true
        [ShengPanelRates]::Switch($original,$low)
        Write-Output "Trial active $([ShengPanelRates]::Current()) Hz"
        Start-Sleep -Seconds $TrialSeconds
    }else{
        Write-Output "Idle after $IdleSeconds s at $low Hz. Press Ctrl+C to exit."
        while($true){
            $active=[ShengPanelRates]::Current()
            $expected=if($ours){$low}else{$original}
            if($active -ne $expected){$ours=$false;break}
            $idle=[ShengPanelRates]::IdleMs() -ge ($IdleSeconds*1000)
            if($idle -and !$ours){
                $ours=$true
                [ShengPanelRates]::Switch($original,$low)
            }elseif(!$idle -and $ours){
                [ShengPanelRates]::Switch($low,$original)
                $ours=$false
            }
            if($ours){ Start-Sleep -Milliseconds 250 }else{ Start-Sleep -Milliseconds 1000 }
        }
    }
}finally{
    try {
        if($ours -and [ShengPanelRates]::Current() -eq $low){
            [ShengPanelRates]::Switch($low,$original)
            Write-Output "Restored $original Hz"
        }
    }finally{
        if($held){$lock.ReleaseMutex()}
        $lock.Dispose()
    }
}
