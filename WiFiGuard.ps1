#Requires -Version 5.1
using namespace System.Windows.Forms
using namespace System.Drawing
using namespace System.Drawing.Drawing2D

<#
  Wi-Fi Guard  -  PART 4 (fixed): new-device popup, voice + bounce animation (includes Parts 1-3)
  Borderless rounded always-on-top widget that never steals focus, drags + snaps to
  screen corners, remembers its corner, Ctrl+Alt+W hotkey, tray icon, single instance.
  Speed tests, DNS Shield, settings window etc. arrive in later parts.
#>

$ErrorActionPreference = 'Stop'

# ------------------------------------------------------------------ paths
$Root = $PSScriptRoot
if (-not $Root) { $Root = Split-Path -Parent $MyInvocation.MyCommand.Path }
$DataDir      = Join-Path $Root 'MonitorData'
$AssetDir     = Join-Path $Root 'assets'
$LogFile      = Join-Path $DataDir 'wifiguard.log'
$SettingsFile = Join-Path $DataDir 'settings.json'
foreach ($d in $DataDir, $AssetDir) {
    if (-not (Test-Path $d)) { New-Item -ItemType Directory -Path $d | Out-Null }
}

function Write-Log {
    param([string]$Msg, [string]$Level = 'INFO')
    try {
        if ((Test-Path $LogFile) -and ((Get-Item $LogFile).Length -gt 262144)) {
            $keep = Get-Content $LogFile -Tail 300
            Set-Content -Path $LogFile -Value $keep
        }
        Add-Content -Path $LogFile -Value ('{0:yyyy-MM-dd HH:mm:ss} [{1}] {2}' -f (Get-Date), $Level, $Msg)
    } catch { }
}

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$script:AudioOk = $true
try { Add-Type -AssemblyName PresentationCore } catch { $script:AudioOk = $false }

# ------------------------------------------------------------------ single instance
$createdNew = $false
$Mutex = New-Object System.Threading.Mutex($true, 'Local\WiFiGuardWidget', [ref]$createdNew)
if (-not $createdNew) {
    [void][MessageBox]::Show("Wi-Fi Guard is already running.`nLook for its icon in the system tray, or press Ctrl+Alt+W.", 'Wi-Fi Guard', 'OK', 'Information')
    exit
}

# ------------------------------------------------------------------ native window class
$cs = @'
using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Windows.Forms;
using System.Runtime.InteropServices;

public static class WgNative {
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] public static extern bool RegisterHotKey(IntPtr hWnd, int id, uint fsModifiers, uint vk);
    [DllImport("user32.dll")] public static extern bool UnregisterHotKey(IntPtr hWnd, int id);
    [DllImport("user32.dll")] public static extern bool DestroyIcon(IntPtr hIcon);
}

public class WgPopup : Form {
    const int WS_EX_NOACTIVATE = 0x08000000;
    const int WS_EX_TOOLWINDOW = 0x00000080;
    const int WM_MOUSEACTIVATE = 0x0021;
    const int MA_NOACTIVATE = 3;

    public WgPopup() {
        SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.UserPaint |
                 ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
        UpdateStyles();
        FormBorderStyle = FormBorderStyle.None;
        ShowInTaskbar = false;
        TopMost = true;
        StartPosition = FormStartPosition.Manual;
    }

    protected override bool ShowWithoutActivation { get { return true; } }

    protected override CreateParams CreateParams {
        get {
            CreateParams cp = base.CreateParams;
            cp.ExStyle |= WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW;
            return cp;
        }
    }

    protected override void WndProc(ref Message m) {
        if (m.Msg == WM_MOUSEACTIVATE) { m.Result = (IntPtr)MA_NOACTIVATE; return; }
        base.WndProc(ref m);
    }
}

public class WgForm : Form {
    const int WS_EX_NOACTIVATE = 0x08000000;
    const int WS_EX_TOOLWINDOW = 0x00000080;
    const int WM_HOTKEY = 0x0312;
    const int WM_MOUSEACTIVATE = 0x0021;
    const int MA_NOACTIVATE = 3;
    const int HOTKEY_ID = 0x5747;

    public event EventHandler HotkeyPressed;
    public bool HotkeyRegistered;
    public int CornerRadius = 16;

    public WgForm() {
        SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.UserPaint |
                 ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
        UpdateStyles();
        FormBorderStyle = FormBorderStyle.None;
        ShowInTaskbar = false;
        TopMost = true;
        StartPosition = FormStartPosition.Manual;
    }

    protected override bool ShowWithoutActivation { get { return true; } }

    protected override CreateParams CreateParams {
        get {
            CreateParams cp = base.CreateParams;
            cp.ExStyle |= WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW;
            return cp;
        }
    }

    protected override void OnHandleCreated(EventArgs e) {
        base.OnHandleCreated(e);
        // Ctrl (2) + Alt (1) + NoRepeat (0x4000), key W (0x57)
        HotkeyRegistered = WgNative.RegisterHotKey(this.Handle, HOTKEY_ID, 0x0001 | 0x0002 | 0x4000, 0x57);
    }

    protected override void OnHandleDestroyed(EventArgs e) {
        WgNative.UnregisterHotKey(this.Handle, HOTKEY_ID);
        base.OnHandleDestroyed(e);
    }

    protected override void OnResize(EventArgs e) {
        base.OnResize(e);
        ApplyRegion();
    }

    public void ApplyRegion() {
        if (Width <= 0 || Height <= 0) return;
        int d = CornerRadius * 2;
        using (GraphicsPath p = new GraphicsPath()) {
            p.AddArc(0, 0, d, d, 180, 90);
            p.AddArc(Width - d, 0, d, d, 270, 90);
            p.AddArc(Width - d, Height - d, d, d, 0, 90);
            p.AddArc(0, Height - d, d, d, 90, 90);
            p.CloseFigure();
            Region old = this.Region;
            this.Region = new Region(p);
            if (old != null) old.Dispose();
        }
    }

    protected override void WndProc(ref Message m) {
        if (m.Msg == WM_MOUSEACTIVATE) { m.Result = (IntPtr)MA_NOACTIVATE; return; }
        if (m.Msg == WM_HOTKEY && m.WParam.ToInt32() == HOTKEY_ID) {
            EventHandler h = HotkeyPressed;
            if (h != null) h(this, EventArgs.Empty);
            return;
        }
        base.WndProc(ref m);
    }
}
'@
Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing -TypeDefinition $cs -Language CSharp

# Crisp text on scaled displays
try { [void][WgNative]::SetProcessDPIAware() } catch { }
try {
    [Application]::EnableVisualStyles()
    [Application]::SetCompatibleTextRenderingDefault($false)
} catch { }
[Application]::SetUnhandledExceptionMode([UnhandledExceptionMode]::CatchException)
[Application]::add_ThreadException({ param($s, $e) Write-Log ('Unhandled UI error: ' + $e.Exception.ToString()) 'ERROR' })
[AppDomain]::CurrentDomain.add_UnhandledException({ param($s, $e) Write-Log ('Unhandled error: ' + $e.ExceptionObject.ToString()) 'ERROR' })

# ------------------------------------------------------------------ settings
$Settings = @{ corner = 'BR'; screen = ''; expanded = $false; character = 'default'; voice = $true }

function Import-Settings {
    try {
        if (Test-Path $SettingsFile) {
            $j = Get-Content $SettingsFile -Raw | ConvertFrom-Json
            if ($j.corner -in 'TL', 'TR', 'BL', 'BR') { $Settings.corner = [string]$j.corner }
            if ($null -ne $j.screen)   { $Settings.screen   = [string]$j.screen }
            if ($null -ne $j.expanded) { $Settings.expanded = [bool]$j.expanded }
            if ($j.character) { $Settings.character = [string]$j.character }
            if ($null -ne $j.voice) { $Settings.voice = [bool]$j.voice }
        }
    } catch { Write-Log "Could not read settings, using defaults: $($_.Exception.Message)" 'WARN' }
}
function Save-Settings {
    try { ($Settings | ConvertTo-Json) | Set-Content -Path $SettingsFile -Encoding UTF8 }
    catch { Write-Log "Could not save settings: $($_.Exception.Message)" 'WARN' }
}
Import-Settings

# ------------------------------------------------------------------ geometry
$W = 340; $H1 = 190; $H2 = 530; $Margin = 14
$g0 = [Graphics]::FromHwnd([IntPtr]::Zero)
$S = [double]($g0.DpiX / 96.0)
$g0.Dispose()
if ($S -lt 1) { $S = 1.0 }

function Get-TargetScreen {
    foreach ($sc in [Screen]::AllScreens) { if ($sc.DeviceName -eq $Settings.screen) { return $sc } }
    return [Screen]::PrimaryScreen
}

function Get-CornerPoint {
    param([string]$Corner, $Screen, [int]$Wpx, [int]$Hpx)
    $wa = $Screen.WorkingArea
    $m  = [int]($Margin * $S)
    if ($Corner[1] -eq 'L') { $x = $wa.Left + $m } else { $x = $wa.Right - $Wpx - $m }
    if ($Corner[0] -eq 'T') { $y = $wa.Top + $m }  else { $y = $wa.Bottom - $Hpx - $m }
    return [Point]::new($x, $y)
}

function Get-SizePx {
    $h = if ($Settings.expanded) { $H2 } else { $H1 }
    return [Size]::new([int][math]::Round($W * $S), [int][math]::Round($h * $S))
}

# ------------------------------------------------------------------ live data (Part 2)
$HistLen = 120                                   # 120 samples x 1 s = 2 minutes
$script:Wifi     = $null                         # latest Wi-Fi info from the background worker
$script:DownHist = New-Object 'System.Collections.Generic.List[double]'
$script:UpHist   = New-Object 'System.Collections.Generic.List[double]'
$script:DownNow  = 0.0
$script:UpNow    = 0.0
$script:PrevRx   = -1L
$script:PrevTx   = -1L
$script:PrevNic  = ''
$script:PrevMs   = 0L
$script:Clock    = [System.Diagnostics.Stopwatch]::StartNew()
$script:LastSig  = ''
$script:LastWorkerErr = ''
$script:WorkerPs = $null
$script:WorkerRs = $null

$Queue  = [System.Collections.Concurrent.ConcurrentQueue[object]]::new()
$Shared = [hashtable]::Synchronized(@{ Stop = $false })

# Runs in a background runspace: reads Wi-Fi details with netsh every 3 seconds.
$workerScript = @'
function Get-WifiInfo {
    $netsh = Join-Path $env:SystemRoot 'System32\netsh.exe'
    $text = (& $netsh wlan show interfaces 2>&1 | Out-String)
    $res = [ordered]@{ State = 'nowifi'; Ssid = ''; Signal = 0; Channel = 0; Band = ''; Radio = ''; RxRate = 0.0; TxRate = 0.0; Adapter = '' }
    $blocks = New-Object System.Collections.ArrayList
    $cur = $null
    foreach ($line in ($text -split "`r?`n")) {
        if ($line -match '^\s+(?<k>[A-Za-z][^:]*?)\s+:\s(?<v>.*?)\s*$') {
            $k = $Matches['k']; $v = $Matches['v']
            if ($k -eq 'Name') { $cur = @{}; [void]$blocks.Add($cur) }
            if ($null -ne $cur) { $cur[$k] = $v }
        }
    }
    if ($blocks.Count -eq 0) {
        if ($text -match '(?i)location') { $res.State = 'location' } else { $res.State = 'nowifi' }
        return [pscustomobject]$res
    }
    $pick = $null
    foreach ($b in $blocks) { if ($b['State'] -eq 'connected') { $pick = $b; break } }
    if ($null -eq $pick) { $pick = $blocks[0] }
    $res.Adapter = [string]$pick['Name']
    if ($pick['State'] -ne 'connected') { $res.State = 'disconnected'; return [pscustomobject]$res }

    $res.State = 'connected'
    $res.Ssid  = [string]$pick['SSID']
    $res.Radio = [string]$pick['Radio type']
    if ($pick['Signal']  -match '(\d+)') { $res.Signal  = [int]$Matches[1] }
    if ($pick['Channel'] -match '(\d+)') { $res.Channel = [int]$Matches[1] }
    $inv = [Globalization.CultureInfo]::InvariantCulture
    if ($pick['Receive rate (Mbps)']  -match '([\d\.]+)') { $res.RxRate = [double]::Parse($Matches[1], $inv) }
    if ($pick['Transmit rate (Mbps)'] -match '([\d\.]+)') { $res.TxRate = [double]::Parse($Matches[1], $inv) }
    if ($pick['Band']) { $res.Band = [string]$pick['Band'] }
    elseif ($res.Channel -gt 0 -and $res.Channel -le 14) { $res.Band = '2.4 GHz' }
    elseif ($res.Channel -ge 36) { $res.Band = '5 GHz' }
    return [pscustomobject]$res
}

while (-not $Shared.Stop) {
    try { $Queue.Enqueue((Get-WifiInfo)) }
    catch { $Queue.Enqueue([pscustomobject]@{ State = 'error'; Error = $_.Exception.Message }) }
    for ($i = 0; $i -lt 15 -and -not $Shared.Stop; $i++) { Start-Sleep -Milliseconds 200 }
}
'@

function Start-Worker {
    $rs = [runspacefactory]::CreateRunspace()
    $rs.ApartmentState = 'MTA'
    $rs.Open()
    $rs.SessionStateProxy.SetVariable('Queue', $Queue)
    $rs.SessionStateProxy.SetVariable('Shared', $Shared)
    $ps = [powershell]::Create()
    $ps.Runspace = $rs
    [void]$ps.AddScript($workerScript)
    $script:WorkerPs = $ps
    $script:WorkerRs = $rs
    [void]$ps.BeginInvoke()
    Write-Log 'Wi-Fi worker started'
}

# This PC's own download/upload speed from the Wi-Fi adapter byte counters.
function Update-Throughput {
    $name = ''
    if ($script:Wifi -and $script:Wifi.Adapter) { $name = [string]$script:Wifi.Adapter }
    $nic = $null
    foreach ($n in [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
        if ($n.NetworkInterfaceType -ne 'Wireless80211' -or $n.OperationalStatus -ne 'Up') { continue }
        if ($name -and $n.Name -eq $name) { $nic = $n; break }
        if ($null -eq $nic) { $nic = $n }
    }
    $now = $script:Clock.ElapsedMilliseconds
    if ($null -eq $nic) { $script:PrevNic = ''; $script:DownNow = 0.0; $script:UpNow = 0.0; return }
    $st = $nic.GetIPv4Statistics()
    $rx = [long]$st.BytesReceived
    $tx = [long]$st.BytesSent
    if ($script:PrevNic -eq $nic.Id -and $rx -ge $script:PrevRx -and $tx -ge $script:PrevTx -and $now -gt $script:PrevMs) {
        $dt = ($now - $script:PrevMs) / 1000.0
        $script:DownNow = ($rx - $script:PrevRx) * 8 / 1e6 / $dt
        $script:UpNow   = ($tx - $script:PrevTx) * 8 / 1e6 / $dt
    } else {
        $script:DownNow = 0.0; $script:UpNow = 0.0
    }
    $script:PrevNic = $nic.Id; $script:PrevRx = $rx; $script:PrevTx = $tx; $script:PrevMs = $now
}

function Format-Mbps {
    param([double]$v)
    if ($v -ge 100) { return ('{0:0}' -f $v) }
    return ('{0:0.0}' -f $v)
}

# ------------------------------------------------------------------ devices (Part 3)
$DevListTop = 366; $DevRowH = 28; $DevRows = 4
$script:Net         = $null      # latest network info (this PC, gateway, subnet)
$script:RouterMs    = $null
$script:InternetMs  = $null
$script:DhcpState   = 'starting'
$script:Devices     = @{}        # mac -> device, for the current network only
$script:DevSorted   = @()
$script:DevScroll   = 0
$script:DevDirty    = $false
$script:DevLastSave = [datetime]::MinValue
$script:NetKey      = ''         # router MAC = identity of the current network
$script:LearnUntil  = [datetime]::MinValue
$script:LastTickAt  = [datetime]::MinValue
$script:LastDevErr  = ''
$script:DevWorkerPs = $null
$script:DevWorkerRs = $null
$DevQueue = [System.Collections.Concurrent.ConcurrentQueue[object]]::new()

# Runs in a background runspace: DHCP listener (UDP 67), ARP/neighbour poll every 3 s,
# ping sweep of the /24 every 20 s, router + internet ping every 3 s.
$devWorkerScript = @'
function Convert-Mac {
    param([string]$m)
    if (-not $m) { return $null }
    $h = ($m -replace '[^0-9A-Fa-f]', '').ToLower()
    if ($h.Length -ne 12) { return $null }
    $parts = New-Object System.Collections.ArrayList
    for ($i = 0; $i -lt 12; $i += 2) { [void]$parts.Add($h.Substring($i, 2)) }
    return ($parts -join ':')
}

function Test-ValidMac {
    param([string]$m)
    if (-not $m) { return $false }
    if ($m -eq 'ff:ff:ff:ff:ff:ff' -or $m -eq '00:00:00:00:00:00') { return $false }
    $b = [Convert]::ToInt32($m.Substring(0, 2), 16)
    if (($b -band 1) -ne 0) { return $false }      # multicast
    return $true
}

function Get-NetInfo {
    foreach ($n in [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
        if ($n.NetworkInterfaceType -ne 'Wireless80211' -or $n.OperationalStatus -ne 'Up') { continue }
        $props = $n.GetIPProperties()
        $v4 = $null
        foreach ($u in $props.UnicastAddresses) {
            if ($u.Address.AddressFamily -eq 'InterNetwork' -and -not $u.Address.ToString().StartsWith('169.254')) { $v4 = $u; break }
        }
        if ($null -eq $v4) { continue }
        $gw = $null
        foreach ($g in $props.GatewayAddresses) {
            if ($g.Address.AddressFamily -eq 'InterNetwork') { $gw = $g.Address.ToString(); break }
        }
        if (-not $gw) { continue }
        return [pscustomobject]@{
            Name = $n.Name; Ip = $v4.Address.ToString(); Mask = $v4.IPv4Mask.ToString(); Gateway = $gw
            Mac = (Convert-Mac $n.GetPhysicalAddress().ToString()); IfIndex = [int]$props.GetIPv4Properties().Index
        }
    }
    return $null
}

function Ping-Ms {
    param([string]$Ip, [int]$Timeout = 1000)
    $p = New-Object System.Net.NetworkInformation.Ping
    try {
        $r = $p.Send($Ip, $Timeout)
        if ($r.Status -eq 'Success') { return [int]$r.RoundtripTime } else { return -1 }
    } catch { return -1 } finally { $p.Dispose() }
}

function Get-Neighbors {
    param([int]$IfIndex, [string]$Prefix)
    $out = New-Object System.Collections.ArrayList
    try {
        $rows = Get-NetNeighbor -InterfaceIndex $IfIndex -AddressFamily IPv4 -ErrorAction Stop
        foreach ($r in $rows) {
            $mac = Convert-Mac ([string]$r.LinkLayerAddress)
            if (-not (Test-ValidMac $mac)) { continue }
            $ip = [string]$r.IPAddress
            if ($ip -match '\.255$') { continue }
            if ([int]$ip.Split('.')[0] -ge 224) { continue }
            [void]$out.Add([pscustomobject]@{ Ip = $ip; Mac = $mac; State = [string]$r.State })
        }
    } catch {
        $txt = & arp.exe -a 2>$null
        foreach ($line in $txt) {
            if ($line -match '^\s*(\d+\.\d+\.\d+\.\d+)\s+([0-9a-fA-F]{2}(-[0-9a-fA-F]{2}){5})\s+dynamic') {
                $ip = $Matches[1]; $m2 = $Matches[2]
                if (-not $ip.StartsWith($Prefix)) { continue }
                $mac = Convert-Mac $m2
                if (-not (Test-ValidMac $mac)) { continue }
                [void]$out.Add([pscustomobject]@{ Ip = $ip; Mac = $mac; State = 'Unknown' })
            }
        }
    }
    return ,$out.ToArray()
}

function Get-SweepList {
    param([string]$Ip, [string]$Mask, [string]$Gateway)
    $ipb = [System.Net.IPAddress]::Parse($Ip).GetAddressBytes()
    $mb  = [System.Net.IPAddress]::Parse($Mask).GetAddressBytes()
    $ipn = [double]$ipb[0] * 16777216 + [double]$ipb[1] * 65536 + [double]$ipb[2] * 256 + [double]$ipb[3]
    $bits = 0
    foreach ($b in $mb) { for ($k = 0; $k -lt 8; $k++) { if (($b -band (1 -shl $k)) -ne 0) { $bits++ } } }
    $size = 256.0
    if ($bits -ge 24) { $size = [math]::Pow(2, 32 - $bits) }
    if ($size -lt 4) { return ,@() }
    $netNum = $ipn - ($ipn % $size)
    $list = New-Object System.Collections.ArrayList
    for ($n = $netNum + 1; $n -le $netNum + $size - 2; $n++) {
        $a = [math]::Floor($n / 16777216); $r = $n - $a * 16777216
        $b2 = [math]::Floor($r / 65536);   $r = $r - $b2 * 65536
        $c = [math]::Floor($r / 256);      $d = $r - $c * 256
        $s = '{0}.{1}.{2}.{3}' -f [int]$a, [int]$b2, [int]$c, [int]$d
        if ($s -ne $Ip -and $s -ne $Gateway) { [void]$list.Add($s) }
    }
    return ,$list.ToArray()
}

function Invoke-Sweep {
    param([string[]]$Ips)
    $answered = @{}
    $pings = New-Object System.Collections.ArrayList
    $tasks = New-Object System.Collections.ArrayList
    foreach ($ip in $Ips) {
        $p = New-Object System.Net.NetworkInformation.Ping
        [void]$pings.Add($p)
        [void]$tasks.Add([pscustomobject]@{ Ip = $ip; Task = $p.SendPingAsync($ip, 700) })
    }
    try {
        $arr = [System.Threading.Tasks.Task[]]@($tasks | ForEach-Object { $_.Task })
        [void][System.Threading.Tasks.Task]::WaitAll($arr, 4000)
    } catch { }
    foreach ($t in $tasks) {
        try { if ($t.Task.Status -eq 'RanToCompletion' -and $t.Task.Result.Status -eq 'Success') { $answered[$t.Ip] = $true } } catch { }
    }
    foreach ($p in $pings) { try { $p.Dispose() } catch { } }
    return $answered
}

function Read-DhcpPacket {
    param([byte[]]$Buf, [int]$Len)
    if ($Len -lt 241 -or $Buf[0] -ne 1) { return $null }                       # BOOTREQUEST only
    if ($Buf[236] -ne 99 -or $Buf[237] -ne 130 -or $Buf[238] -ne 83 -or $Buf[239] -ne 99) { return $null }
    $hlen = [int]$Buf[2]; if ($hlen -lt 1 -or $hlen -gt 16) { $hlen = 6 }
    $hex = ''
    for ($k = 0; $k -lt $hlen; $k++) { $hex += ('{0:x2}' -f $Buf[28 + $k]) }
    $mac = Convert-Mac $hex
    $ci = '{0}.{1}.{2}.{3}' -f $Buf[12], $Buf[13], $Buf[14], $Buf[15]
    $res = [ordered]@{ Mac = $mac; Ciaddr = $ci; Type = 0; Host = ''; ReqIp = ''; Vendor = '' }
    $i = 240
    while ($i -lt $Len) {
        $code = [int]$Buf[$i]
        if ($code -eq 255) { break }
        if ($code -eq 0) { $i++; continue }
        if ($i + 1 -ge $Len) { break }
        $l = [int]$Buf[$i + 1]
        if ($i + 2 + $l -gt $Len) { break }
        if ($code -eq 53 -and $l -ge 1) { $res.Type = [int]$Buf[$i + 2] }
        elseif ($code -eq 12) { $res.Host = ([System.Text.Encoding]::UTF8.GetString($Buf, $i + 2, $l) -replace '[\x00-\x1f]', '').Trim() }
        elseif ($code -eq 50 -and $l -eq 4) { $res.ReqIp = '{0}.{1}.{2}.{3}' -f $Buf[$i + 2], $Buf[$i + 3], $Buf[$i + 4], $Buf[$i + 5] }
        elseif ($code -eq 60) { $res.Vendor = ([System.Text.Encoding]::UTF8.GetString($Buf, $i + 2, $l) -replace '[\x00-\x1f]', '').Trim() }
        $i += 2 + $l
    }
    return [pscustomobject]$res
}

function Send-Seen {
    param($Neighbors, $Answered, [string]$GwMac)
    foreach ($x in $Neighbors) {
        if ($x.State -eq 'Reachable' -or $Answered.ContainsKey($x.Ip)) {
            $Dev.Enqueue([pscustomobject]@{ Type = 'seen'; GwMac = $GwMac; Mac = $x.Mac; Ip = $x.Ip })
        }
    }
}

# ---------------- main loop
$sw = [System.Diagnostics.Stopwatch]::StartNew()
$net = $null
$answered = @{}
$lastNet = -100000
$lastSweep = -100000
$sock = $null
try {
    $sock = New-Object System.Net.Sockets.Socket('InterNetwork', 'Dgram', 'Udp')
    $sock.SetSocketOption('Socket', 'ReuseAddress', $true)
    $sock.Bind((New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, 67)))
    $Dev.Enqueue([pscustomobject]@{ Type = 'status'; Dhcp = $true; Msg = 'DHCP listener on UDP 67' })
} catch {
    $sock = $null
    $Dev.Enqueue([pscustomobject]@{ Type = 'status'; Dhcp = $false; Msg = $_.Exception.Message })
}
$buf = New-Object byte[] 2048

while (-not $Shared.Stop) {
    try {
        # --- DHCP packets
        if ($null -ne $sock) {
            $count = 0
            while ($count -lt 50 -and $sock.Poll(0, 'SelectRead')) {
                $len = $sock.Receive($buf)
                $count++
                $p = Read-DhcpPacket $buf $len
                if ($null -ne $p -and $null -ne $net -and ($p.Type -eq 1 -or $p.Type -eq 3 -or $p.Type -eq 8) -and (Test-ValidMac $p.Mac)) {
                    $ip = ''
                    if ($p.ReqIp) { $ip = $p.ReqIp } elseif ($p.Ciaddr -ne '0.0.0.0') { $ip = $p.Ciaddr }
                    $Dev.Enqueue([pscustomobject]@{ Type = 'dhcp'; GwMac = $net.GwMac; Mac = $p.Mac; Ip = $ip; Host = $p.Host; Vendor = $p.Vendor; MsgType = $p.Type })
                }
            }
        }

        $t = $sw.ElapsedMilliseconds

        # --- every 3 s: network info, router + internet ping, neighbour table
        if (($t - $lastNet) -ge 3000) {
            $lastNet = $t
            $ni = Get-NetInfo
            if ($null -eq $ni) {
                if ($null -ne $net) { $net = $null; $Dev.Enqueue([pscustomobject]@{ Type = 'net'; Net = $null }) }
                $Dev.Enqueue([pscustomobject]@{ Type = 'ping'; Router = $null; Internet = $null })
            } else {
                $rm = Ping-Ms $ni.Gateway 1000
                $im = Ping-Ms '1.1.1.1' 1000
                $Dev.Enqueue([pscustomobject]@{ Type = 'ping'; Router = $rm; Internet = $im })
                $prefix = ($ni.Ip.Split('.')[0..2] -join '.') + '.'
                $nb = Get-Neighbors $ni.IfIndex $prefix
                $gwMac = $null
                foreach ($x in $nb) { if ($x.Ip -eq $ni.Gateway) { $gwMac = $x.Mac; break } }
                if ($gwMac) {
                    Add-Member -InputObject $ni -NotePropertyName GwMac -NotePropertyValue $gwMac -Force
                    Add-Member -InputObject $ni -NotePropertyName Host -NotePropertyValue $env:COMPUTERNAME -Force
                    $net = $ni
                    $Dev.Enqueue([pscustomobject]@{ Type = 'net'; Net = $ni })
                    Send-Seen $nb $answered $gwMac
                    $answered = @{}
                }
            }
        }

        # --- every 20 s: ping sweep of the subnet, then read the neighbour table straight away
        if ($null -ne $net -and ($t - $lastSweep) -ge 20000) {
            $lastSweep = $t
            $ips = Get-SweepList $net.Ip $net.Mask $net.Gateway
            $answered = Invoke-Sweep $ips
            $prefix = ($net.Ip.Split('.')[0..2] -join '.') + '.'
            $nb = Get-Neighbors $net.IfIndex $prefix
            Send-Seen $nb $answered $net.GwMac
            $answered = @{}
        }
    } catch {
        $Dev.Enqueue([pscustomobject]@{ Type = 'error'; Msg = $_.Exception.Message })
    }
    Start-Sleep -Milliseconds 100
}
if ($null -ne $sock) { try { $sock.Close() } catch { } }
'@

function Start-DevWorker {
    $rs = [runspacefactory]::CreateRunspace()
    $rs.ApartmentState = 'MTA'
    $rs.Open()
    $rs.SessionStateProxy.SetVariable('Dev', $DevQueue)
    $rs.SessionStateProxy.SetVariable('Shared', $Shared)
    $ps = [powershell]::Create()
    $ps.Runspace = $rs
    [void]$ps.AddScript($devWorkerScript)
    $script:DevWorkerPs = $ps
    $script:DevWorkerRs = $rs
    [void]$ps.BeginInvoke()
    Write-Log 'Device worker started'
}

# ---------------- device model (UI side)
function Test-PrivateMac {
    param([string]$Mac)
    return ((([Convert]::ToInt32($Mac.Substring(0, 2), 16)) -band 2) -ne 0)
}

function New-Device {
    param([string]$Mac)
    return [pscustomobject]@{
        Mac = $Mac; Ip = ''; Host = ''; Vendor = ''; Name = ''
        FirstSeen = (Get-Date); LastSeen = $null; Private = (Test-PrivateMac $Mac)
        Online = $false; IsSelf = $false; IsRouter = $false
    }
}

function Convert-Iso {
    param([string]$s)
    if (-not $s) { return $null }
    try { return [datetime]::Parse($s, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind) }
    catch { return $null }
}

function Get-DevFile {
    param([string]$Key)
    return (Join-Path $DataDir ('devices-' + ($Key -replace ':', '') + '.json'))
}

function Import-Devices {
    param([string]$Key)
    $script:Devices = @{}
    $f = Get-DevFile $Key
    try {
        if (Test-Path $f) {
            $arr = @(Get-Content $f -Raw | ConvertFrom-Json)
            foreach ($j in $arr) {
                if (-not $j.mac) { continue }
                $d = New-Device ([string]$j.mac)
                $d.Name = [string]$j.name; $d.Host = [string]$j.host; $d.Vendor = [string]$j.vendor; $d.Ip = [string]$j.ip
                $fs = Convert-Iso ([string]$j.first); if ($fs) { $d.FirstSeen = $fs }
                $d.LastSeen = Convert-Iso ([string]$j.last)
                $script:Devices[$d.Mac] = $d
            }
        }
    } catch { Write-Log "Could not read device list: $($_.Exception.Message)" 'WARN' }
}

function Save-Devices {
    param([switch]$Force)
    if (-not $script:NetKey) { return }
    if (-not $Force -and -not $script:DevDirty) { return }
    try {
        $rows = @(foreach ($d in $script:Devices.Values) {
            [ordered]@{
                mac = $d.Mac; name = $d.Name; host = $d.Host; vendor = $d.Vendor; ip = $d.Ip
                first = $d.FirstSeen.ToString('o'); last = $(if ($d.LastSeen) { $d.LastSeen.ToString('o') } else { '' })
            }
        })
        ConvertTo-Json -InputObject $rows -Depth 4 | Set-Content -Path (Get-DevFile $script:NetKey) -Encoding UTF8
        $script:DevDirty = $false
        $script:DevLastSave = Get-Date
    } catch { Write-Log "Could not save device list: $($_.Exception.Message)" 'WARN' }
}

function Switch-Network {
    param([string]$Key)
    Save-Devices -Force                      # save the old network first
    $script:NetKey = $Key
    Import-Devices $Key
    $script:DevScroll = 0
    $script:LearnUntil = (Get-Date).AddSeconds(45)   # devices found in the first 45 s count as already known
    Write-Log "Network: router $Key, known devices: $($script:Devices.Count)"
}

function Send-DeviceAlert {
    param($d, [string]$Kind)
    $label = if ($d.Host) { $d.Host } elseif ($d.Ip) { $d.Ip } else { $d.Mac }
    Write-Log ("Device alert ({0}): mac={1} ip={2} host='{3}'" -f $Kind, $d.Mac, $d.Ip, $d.Host)
    $script:LastAlert = [pscustomobject]@{ Mac = $d.Mac; Kind = $Kind; Ip = $d.Ip; Host = $d.Host; At = (Get-Date) }
    [void](Show-AlertPopup $d $Kind)
}

function Register-Seen {
    param([string]$Mac, [string]$Ip = '', [string]$HostName = '', [string]$Vendor = '')
    if (-not $Mac) { return }
    $now = Get-Date
    $d = $script:Devices[$Mac]
    $isNew = $false; $returned = $false
    if ($null -eq $d) { $d = New-Device $Mac; $script:Devices[$Mac] = $d; $isNew = $true; $script:DevDirty = $true }
    elseif ($d.LastSeen -and (($now - $d.LastSeen).TotalMinutes -ge 5)) { $returned = $true }
    if ($Ip -and $d.Ip -ne $Ip)               { $d.Ip = $Ip; $script:DevDirty = $true }
    if ($HostName -and $d.Host -ne $HostName) { $d.Host = $HostName; $script:DevDirty = $true }
    if ($Vendor -and $d.Vendor -ne $Vendor)   { $d.Vendor = $Vendor; $script:DevDirty = $true }
    $d.LastSeen = $now
    $self   = ($null -ne $script:Net -and $Mac -eq $script:Net.Mac)
    $router = ($null -ne $script:Net -and $d.Ip -eq $script:Net.Gateway)
    if (($isNew -or $returned) -and -not $d.Name -and -not $self -and -not $router -and $now -gt $script:LearnUntil) {
        Send-DeviceAlert $d $(if ($isNew) { 'new' } else { 'back' })
    }
}

function Invoke-DevEvents {
    $ev = $null
    while ($DevQueue.TryDequeue([ref]$ev)) {
        $type = [string]$ev.Type
        if ($type -eq 'net') {
            if ($null -eq $ev.Net) { $script:Net = $null }
            else {
                $n = $ev.Net
                if ($n.GwMac -ne $script:NetKey) { Switch-Network $n.GwMac }
                elseif ($null -eq $script:Net) {
                    $script:LearnUntil = (Get-Date).AddSeconds(45)
                    Write-Log 'Wi-Fi reconnected: relearning quietly for 45 s'
                }
                $script:Net = $n
                Register-Seen $n.Mac $n.Ip $n.Host ''
            }
        }
        elseif ($type -eq 'seen') {
            if ($null -ne $script:Net -and $ev.GwMac -eq $script:NetKey) { Register-Seen $ev.Mac $ev.Ip '' '' }
        }
        elseif ($type -eq 'dhcp') {
            Write-Log ("DHCP type={0} mac={1} ip={2} host='{3}' vendor='{4}'" -f $ev.MsgType, $ev.Mac, $ev.Ip, $ev.Host, $ev.Vendor)
            if ($null -ne $script:Net -and $ev.GwMac -eq $script:NetKey) { Register-Seen $ev.Mac $ev.Ip $ev.Host $ev.Vendor }
        }
        elseif ($type -eq 'ping') { $script:RouterMs = $ev.Router; $script:InternetMs = $ev.Internet }
        elseif ($type -eq 'status') {
            $script:DhcpState = if ($ev.Dhcp) { 'on' } else { 'off' }
            if ($ev.Dhcp) { Write-Log $ev.Msg } else { Write-Log ("DHCP listener unavailable (ARP + ping sweep still work): " + $ev.Msg) 'WARN' }
        }
        elseif ($type -eq 'error') {
            if ($ev.Msg -ne $script:LastDevErr) { $script:LastDevErr = $ev.Msg; Write-Log "Device worker: $($ev.Msg)" 'WARN' }
        }
    }
}

function Get-IpNum {
    param([string]$Ip)
    $p = $Ip.Split('.')
    if ($p.Count -ne 4) { return 9e9 }
    try { return ([double]$p[0] * 16777216 + [double]$p[1] * 65536 + [double]$p[2] * 256 + [double]$p[3]) } catch { return 9e9 }
}

function Update-DevSorted {
    $now = Get-Date
    $list = New-Object System.Collections.ArrayList
    foreach ($d in $script:Devices.Values) {
        $d.IsSelf   = [bool]($null -ne $script:Net -and $d.Mac -eq $script:Net.Mac)
        $d.IsRouter = [bool]($null -ne $script:Net -and $d.Ip -eq $script:Net.Gateway)
        $d.Online   = [bool]($d.LastSeen -and (($now - $d.LastSeen).TotalSeconds -le 50))
        $grp = if ($d.IsSelf) { 0 } elseif ($d.IsRouter) { 1 } elseif ($d.Online) { 2 } else { 3 }
        if ($grp -le 2) { $key = Get-IpNum $d.Ip }
        elseif ($d.LastSeen) { $key = -($d.LastSeen.Ticks / 1e9) }
        else { $key = 0.0 }
        [void]$list.Add([pscustomobject]@{ Dev = $d; Grp = $grp; Key = [double]$key })
    }
    $script:DevSorted = @($list | Sort-Object Grp, Key | ForEach-Object { $_.Dev })
    $max = [math]::Max(0, $script:DevSorted.Count - $DevRows)
    if ($script:DevScroll -gt $max) { $script:DevScroll = $max }
}

function Invoke-DevTick {
    $nowT = Get-Date
    if ($script:LastTickAt -ne [datetime]::MinValue -and (($nowT - $script:LastTickAt).TotalSeconds -gt 60)) {
        $script:LearnUntil = $nowT.AddSeconds(45)
        Write-Log 'Long gap (sleep/resume?): relearning quietly for 45 s'
    }
    $script:LastTickAt = $nowT
    Invoke-DevEvents
    Update-DevSorted
    if ($script:DevDirty -and (((Get-Date) - $script:DevLastSave).TotalSeconds -ge 10)) { Save-Devices }
    elseif ($script:NetKey -and (((Get-Date) - $script:DevLastSave).TotalMinutes -ge 5)) { Save-Devices -Force }
}

function Get-UnnamedOnlineCount {
    $c = 0
    foreach ($d in $script:DevSorted) { if ($d.Online -and -not $d.Name -and -not $d.IsSelf -and -not $d.IsRouter) { $c++ } }
    return $c
}

function Get-DevDisplayName {
    param($d)
    if ($d.Name) { return [string]$d.Name }
    if ($d.IsSelf) { return 'This PC' }
    if ($d.IsRouter) { return 'Router' }
    return ''
}

function Format-Ago {
    param([datetime]$t)
    $s = ((Get-Date) - $t).TotalSeconds
    if ($s -lt 60)    { return 'just now' }
    if ($s -lt 3600)  { return ('{0} min ago' -f [int]($s / 60)) }
    if ($s -lt 86400) { return ('{0} h ago' -f [int]($s / 3600)) }
    return ('{0} d ago' -f [int]($s / 86400))
}

function Format-Ping {
    param($ms)
    if ($null -eq $ms) { return [string][char]0x2014 }
    if ($ms -lt 0) { return 'timeout' }
    return ('{0} ms' -f $ms)
}

function Px { param([double]$v) return [int][math]::Round($v * $S) }

function Edit-DeviceName {
    param([string]$Mac)
    $d = $script:Devices[$Mac]
    if ($null -eq $d) { return }
    $dlg = [Form]::new()
    try {
        $dlg.Text = 'Name this device'
        $dlg.FormBorderStyle = 'FixedDialog'; $dlg.MaximizeBox = $false; $dlg.MinimizeBox = $false
        $dlg.StartPosition = 'CenterScreen'; $dlg.TopMost = $true; $dlg.ShowInTaskbar = $false
        $dlg.BackColor = $cBg; $dlg.ForeColor = $cText
        $dlg.Font = [Font]::new('Segoe UI', 9)
        $dlg.ClientSize = [Size]::new((Px 340), (Px 190))

        $lines = @()
        $ipTxt = if ($d.Ip) { $d.Ip } else { 'IP not known yet' }
        $lines += ($ipTxt + '     ' + $d.Mac)
        if ($d.Host)   { $lines += ('Calls itself: ' + $d.Host) }
        elseif ($d.Vendor) { $lines += ('Reports: ' + $d.Vendor) }
        if ($d.Private) { $lines += 'Private MAC (this phone/PC hides its real address)' }
        $info = [Label]::new()
        $info.Location = [Point]::new((Px 16), (Px 14)); $info.Size = [Size]::new((Px 308), (Px 56))
        $info.Text = ($lines -join "`r`n"); $info.ForeColor = $cMuted
        $dlg.Controls.Add($info)

        $tb = [TextBox]::new()
        $tb.Location = [Point]::new((Px 16), (Px 78)); $tb.Size = [Size]::new((Px 308), (Px 26))
        $tb.BackColor = $cCard; $tb.ForeColor = $cText; $tb.BorderStyle = 'FixedSingle'
        $tb.MaxLength = 40; $tb.Text = [string]$d.Name
        $dlg.Controls.Add($tb)

        $hint = [Label]::new()
        $hint.Location = [Point]::new((Px 16), (Px 108)); $hint.Size = [Size]::new((Px 308), (Px 18))
        $hint.Text = 'e.g. Mom''s phone.  Leave empty to remove the name.'; $hint.ForeColor = $cMuted
        $dlg.Controls.Add($hint)

        $ok = [Button]::new()
        $ok.Text = 'Save'; $ok.Location = [Point]::new((Px 16), (Px 140)); $ok.Size = [Size]::new((Px 100), (Px 30))
        $ok.FlatStyle = 'Flat'; $ok.FlatAppearance.BorderSize = 0; $ok.BackColor = $cAccent; $ok.ForeColor = $cBg
        $ok.DialogResult = 'OK'
        $dlg.Controls.Add($ok)
        $cancel = [Button]::new()
        $cancel.Text = 'Cancel'; $cancel.Location = [Point]::new((Px 124), (Px 140)); $cancel.Size = [Size]::new((Px 100), (Px 30))
        $cancel.FlatStyle = 'Flat'; $cancel.FlatAppearance.BorderColor = $cLine; $cancel.BackColor = $cCard; $cancel.ForeColor = $cText
        $cancel.DialogResult = 'Cancel'
        $dlg.Controls.Add($cancel)
        $dlg.AcceptButton = $ok; $dlg.CancelButton = $cancel
        $dlg.Add_Shown({ $dlg.Activate(); $tb.Focus(); $tb.SelectAll() })

        if ($dlg.ShowDialog() -eq [DialogResult]::OK) {
            $d.Name = $tb.Text.Trim()
            $script:DevDirty = $true
            Save-Devices -Force
            Update-DevSorted
            Write-Log ("Device named: mac={0} name='{1}'" -f $d.Mac, $d.Name)
            $form.Invalidate()
        }
    } catch { Write-Log "Name dialog: $($_.Exception.Message)" 'ERROR' }
    finally { $dlg.Dispose() }
}

# ------------------------------------------------------------------ drawing resources
$cBg     = [Color]::FromArgb(18, 22, 29)
$cCard   = [Color]::FromArgb(27, 33, 43)
$cLine   = [Color]::FromArgb(42, 49, 60)
$cText   = [Color]::FromArgb(232, 236, 242)
$cMuted  = [Color]::FromArgb(139, 150, 168)
$cAccent = [Color]::FromArgb(61, 219, 176)
$cRed    = [Color]::FromArgb(229, 72, 77)

$bCard   = [SolidBrush]::new($cCard)
$bLine   = [SolidBrush]::new($cLine)
$bText   = [SolidBrush]::new($cText)
$bMuted  = [SolidBrush]::new($cMuted)
$bAccent = [SolidBrush]::new($cAccent)
$bRed    = [SolidBrush]::new($cRed)
$bDark   = [SolidBrush]::new($cBg)

$pBorder = [Pen]::new($cLine, 1)
$pGrid   = [Pen]::new([Color]::FromArgb(34, 41, 52), 1)
$pArcBg  = [Pen]::new($cLine, 6);    $pArcBg.StartCap = 'Round'; $pArcBg.EndCap = 'Round'
$pArc    = [Pen]::new($cAccent, 6);  $pArc.StartCap = 'Round'; $pArc.EndCap = 'Round'
$pIcon   = [Pen]::new($cMuted, 1.6); $pIcon.StartCap = 'Round'; $pIcon.EndCap = 'Round'; $pIcon.LineJoin = 'Round'
$pIconHi = [Pen]::new($cText, 1.6);  $pIconHi.StartCap = 'Round'; $pIconHi.EndCap = 'Round'; $pIconHi.LineJoin = 'Round'

$fTitle = [Font]::new('Segoe UI', 10, [FontStyle]::Bold)
$fBig   = [Font]::new('Segoe UI', 13, [FontStyle]::Bold)
$fVal   = [Font]::new('Segoe UI', 10, [FontStyle]::Bold)
$fSmall = [Font]::new('Segoe UI', 8.5)
$fTiny  = [Font]::new('Segoe UI', 7.5)
$sfC = [StringFormat]::new(); $sfC.Alignment = 'Center'; $sfC.LineAlignment = 'Center'
$sfL = [StringFormat]::new(); $sfL.Trimming = 'EllipsisCharacter'; $sfL.FormatFlags = 'NoWrap'
$sfR = [StringFormat]::new(); $sfR.Alignment = 'Far'

$cAmber  = [Color]::FromArgb(255, 184, 77)
$bWarn   = [SolidBrush]::new($cAmber)
$bFill   = [SolidBrush]::new([Color]::FromArgb(45, 61, 219, 176))
$pArcWarn = [Pen]::new($cAmber, 6); $pArcWarn.StartCap = 'Round'; $pArcWarn.EndCap = 'Round'
$pArcBad  = [Pen]::new($cRed, 6);   $pArcBad.StartCap = 'Round';  $pArcBad.EndCap = 'Round'
$pDown    = [Pen]::new($cAccent, 1.6); $pDown.LineJoin = 'Round'
$pUp      = [Pen]::new($cAmber, 1.3);  $pUp.LineJoin = 'Round'
$fSmallB = [Font]::new('Segoe UI', 8.5, [FontStyle]::Bold)
$bOff    = [SolidBrush]::new([Color]::FromArgb(90, 100, 115))
$cKey     = [Color]::FromArgb(18, 22, 30)     # popup see-through colour (1 step off the card colour)
$bAccentHi = [SolidBrush]::new([Color]::FromArgb(110, 235, 205))
$fHead   = [Font]::new('Segoe UI', 11, [FontStyle]::Bold)
$fHuge   = [Font]::new('Segoe UI', 26, [FontStyle]::Bold)
$bDogCream = [SolidBrush]::new([Color]::FromArgb(246, 240, 226))
$bDogBrown = [SolidBrush]::new([Color]::FromArgb(152, 100, 62))
$bDogDark  = [SolidBrush]::new([Color]::FromArgb(40, 31, 29))
$bDogMouth = [SolidBrush]::new([Color]::FromArgb(140, 48, 58))
$bWhite    = [SolidBrush]::new([Color]::White)
$pDogLine  = [Pen]::new([Color]::FromArgb(92, 70, 56), 1.3)

function New-RoundPath {
    param([single]$x, [single]$y, [single]$w, [single]$h, [single]$r)
    $p = [GraphicsPath]::new()
    $d = $r * 2
    $p.AddArc($x, $y, $d, $d, 180, 90)
    $p.AddArc($x + $w - $d, $y, $d, $d, 270, 90)
    $p.AddArc($x + $w - $d, $y + $h - $d, $d, $d, 0, 90)
    $p.AddArc($x, $y + $h - $d, $d, $d, 90, 90)
    $p.CloseFigure()
    return $p
}
function Fill-Round {
    param($g, $brush, $x, $y, $w, $h, $r)
    $p = New-RoundPath $x $y $w $h $r
    $g.FillPath($brush, $p)
    $p.Dispose()
}
function Draw-Text {
    param($g, [string]$t, $font, $brush, $x, $y)
    $g.DrawString($t, $font, $brush, [single]$x, [single]$y)
}
function Draw-Card {
    param($g, $x, $y, $w, $h, [string]$title, [string]$hint)
    Fill-Round $g $bCard $x $y $w $h 8
    Draw-Text $g $title $fTiny $bMuted ($x + 10) ($y + 6)
    if ($hint) {
        $r = [RectangleF]::new([single]$x, [single]($y + 14), [single]$w, [single]($h - 14))
        $g.DrawString($hint, $fTiny, $bLine, $r, $sfC)
    }
}
function Draw-Icon {
    param($g, [string]$name, $cx, $cy, $pen, $brush)
    switch ($name) {
        'gear' {
            $g.DrawEllipse($pen, [single]($cx - 4), [single]($cy - 4), 8, 8)
            for ($a = 0; $a -lt 360; $a += 45) {
                $r = [math]::PI * $a / 180
                $g.DrawLine($pen, [single]($cx + 5.5 * [math]::Cos($r)), [single]($cy + 5.5 * [math]::Sin($r)),
                                  [single]($cx + 8 * [math]::Cos($r)),   [single]($cy + 8 * [math]::Sin($r)))
            }
        }
        'speed' {
            $pts = [PointF[]]@(
                [PointF]::new($cx + 1, $cy - 8), [PointF]::new($cx - 5, $cy + 1), [PointF]::new($cx - 1, $cy + 1),
                [PointF]::new($cx - 2, $cy + 8), [PointF]::new($cx + 5, $cy - 2), [PointF]::new($cx + 1, $cy - 2))
            $g.FillPolygon($brush, $pts)
        }
        'expand' {
            if ($Settings.expanded) {
                $pts = [PointF[]]@([PointF]::new($cx - 5, $cy + 2), [PointF]::new($cx, $cy - 3), [PointF]::new($cx + 5, $cy + 2))
            } else {
                $pts = [PointF[]]@([PointF]::new($cx - 5, $cy - 2), [PointF]::new($cx, $cy + 3), [PointF]::new($cx + 5, $cy - 2))
            }
            $g.DrawLines($pen, $pts)
        }
        'close' {
            $g.DrawLine($pen, [single]($cx - 5), [single]($cy - 5), [single]($cx + 5), [single]($cy + 5))
            $g.DrawLine($pen, [single]($cx + 5), [single]($cy - 5), [single]($cx - 5), [single]($cy + 5))
        }
    }
}

function Get-NiceMax {
    param([double]$v)
    foreach ($step in 1, 2, 5, 10, 20, 50, 100, 200, 500, 1000, 2000, 5000) {
        if ($v * 1.15 -le $step) { return [double]$step }
    }
    return [double]([math]::Ceiling($v * 1.15 / 1000) * 1000)
}

function Draw-Graph {
    param($g, $x, $y, $w, $h)
    Draw-Card $g $x $y $w $h 'TRAFFIC  last 2 minutes' ''
    $legend = [string][char]0x2193 + ' ' + (Format-Mbps $script:DownNow) + '   ' + [char]0x2191 + ' ' + (Format-Mbps $script:UpNow) + '  Mbps'
    $g.DrawString($legend, $fTiny, $bMuted, [RectangleF]::new([single]$x, [single]($y + 5), [single]($w - 10), 12), $sfR)

    $px = $x + 10; $pw = $w - 20; $py = $y + 26; $ph = $h - 34
    $n = $script:DownHist.Count
    $mx = 1.0
    for ($i = 0; $i -lt $n; $i++) {
        if ($script:DownHist[$i] -gt $mx) { $mx = $script:DownHist[$i] }
        if ($script:UpHist[$i]   -gt $mx) { $mx = $script:UpHist[$i] }
    }
    $scale = Get-NiceMax $mx
    foreach ($f in 0.0, 0.5, 1.0) {
        $gy = $py + $ph - $ph * $f
        $g.DrawLine($pGrid, [single]$px, [single]$gy, [single]($px + $pw), [single]$gy)
    }
    Draw-Text $g ('{0} Mbps' -f $scale) $fTiny $bLine ($px + 2) ($py + 1)
    if ($n -lt 2) { return }

    $step = $pw / ($HistLen - 1)
    $x0 = $px + $pw - ($n - 1) * $step
    $base = $py + $ph
    $dpts = New-Object 'System.Collections.Generic.List[System.Drawing.PointF]'
    $upts = New-Object 'System.Collections.Generic.List[System.Drawing.PointF]'
    for ($i = 0; $i -lt $n; $i++) {
        $xx = $x0 + $i * $step
        $dpts.Add([PointF]::new([single]$xx, [single]($base - $ph * [math]::Min(1.0, $script:DownHist[$i] / $scale))))
        $upts.Add([PointF]::new([single]$xx, [single]($base - $ph * [math]::Min(1.0, $script:UpHist[$i]   / $scale))))
    }
    $poly = New-Object 'System.Collections.Generic.List[System.Drawing.PointF]'
    $poly.AddRange($dpts)
    $poly.Add([PointF]::new($dpts[$n - 1].X, [single]$base))
    $poly.Add([PointF]::new($dpts[0].X, [single]$base))
    $g.FillPolygon($bFill, $poly.ToArray())
    $g.DrawLines($pDown, $dpts.ToArray())
    $g.DrawLines($pUp, $upts.ToArray())
}

function Draw-DeviceList {
    param($g, $x, $y, $w, $h)
    Draw-Card $g $x $y $w $h 'DEVICES ON YOUR WI-FI' ''
    $items = $script:DevSorted
    $on = 0
    foreach ($d in $items) { if ($d.Online) { $on++ } }
    $hdr = '{0} online' -f $on
    if ($script:DhcpState -eq 'off') { $hdr += '   (DHCP listener off)' }
    $g.DrawString($hdr, $fTiny, $bMuted, [RectangleF]::new([single]$x, [single]($y + 5), [single]($w - 10), 12), $sfR)
    if ($items.Count -eq 0) {
        $g.DrawString('Looking for devices...', $fSmall, $bMuted, [RectangleF]::new([single]$x, [single]($y + 20), [single]$w, [single]($h - 20)), $sfC)
        return
    }
    for ($r = 0; $r -lt $DevRows; $r++) {
        $idx = $script:DevScroll + $r
        if ($idx -ge $items.Count) { break }
        $d = $items[$idx]
        $ry = $DevListTop + $r * $DevRowH
        if ($script:Hover -eq ('dev:' + $d.Mac)) { Fill-Round $g $bLine 16 $ry 296 ($DevRowH - 2) 6 }
        $dotBr = if ($d.Online) { $bAccent } else { $bOff }
        $g.FillEllipse($dotBr, 22, $ry + 9, 8, 8)
        $nm = Get-DevDisplayName $d
        if ($nm) { $g.DrawString($nm, $fSmallB, $bText, [RectangleF]::new(36, $ry + 1, 170, 14), $sfL) }
        else     { $g.DrawString('Unnamed device', $fSmallB, $bWarn, [RectangleF]::new(36, $ry + 1, 170, 14), $sfL) }
        $g.DrawString([string]$d.Ip, $fSmall, $bMuted, [RectangleF]::new(200, $ry + 1, 108, 14), $sfR)
        $sub = @()
        if ($d.Host) { $sub += ('calls itself: ' + $d.Host) } elseif ($d.Vendor) { $sub += $d.Vendor }
        if ($d.Private) { $sub += 'private MAC' }
        if (-not $d.Online -and $d.LastSeen) { $sub += ('last seen ' + (Format-Ago $d.LastSeen)) }
        $g.DrawString(($sub -join '  |  '), $fTiny, $bMuted, [RectangleF]::new(36, $ry + 14, 272, 12), $sfL)
    }
    if ($items.Count -gt $DevRows) {
        $trackH = $DevRows * $DevRowH - 4
        $thumbH = [math]::Max(12, $trackH * $DevRows / $items.Count)
        $maxScroll = $items.Count - $DevRows
        $thumbY = $DevListTop + ($trackH - $thumbH) * ($script:DevScroll / $maxScroll)
        Fill-Round $g $bLine 319 $DevListTop 3 $trackH 1.5
        Fill-Round $g $bMuted 319 $thumbY 3 $thumbH 1.5
    }
}

# ------------------------------------------------------------------ the widget window
$form = New-Object WgForm
$form.BackColor = $cBg
$form.Text = 'Wi-Fi Guard'

$script:Hits      = @()
$script:Hover     = $null
$script:DownHit   = $null
$script:Dragging  = $false
$script:Moved     = $false
$script:DragStart = [Point]::Empty
$script:FormStart = [Point]::Empty
$script:SnapTarget = $null
$script:Toast     = $null

function Build-Hits {
    $h = if ($Settings.expanded) { $H2 } else { $H1 }
    $list = New-Object System.Collections.ArrayList
    $x = $W - 12 - 28
    foreach ($n in 'close', 'expand', 'speed', 'gear') {
        [void]$list.Add([pscustomobject]@{ Name = $n; Rect = [RectangleF]::new([single]$x, 6, 28, 28) })
        $x -= 32
    }
    $bw = ($W - 24 - 16) / 3
    $by = $h - 34
    $i = 0
    foreach ($n in 'ft_speed', 'ft_full', 'ft_dash') {
        [void]$list.Add([pscustomobject]@{ Name = $n; Rect = [RectangleF]::new([single](12 + $i * ($bw + 8)), [single]$by, [single]$bw, 26) })
        $i++
    }
    $script:Hits = $list.ToArray()
}

function Get-Hit {
    param($px, $py)
    $pt = [PointF]::new([single]($px / $S), [single]($py / $S))
    foreach ($h in $script:Hits) { if ($h.Rect.Contains($pt)) { return $h } }
    if ($Settings.expanded -and $pt.X -ge 14 -and $pt.X -le 316 -and $pt.Y -ge $DevListTop -and $pt.Y -lt ($DevListTop + $DevRows * $DevRowH)) {
        $idx = $script:DevScroll + [int][math]::Floor(($pt.Y - $DevListTop) / $DevRowH)
        if ($idx -lt $script:DevSorted.Count) { return [pscustomobject]@{ Name = ('dev:' + $script:DevSorted[$idx].Mac); Rect = $null } }
    }
    return $null
}

function Show-Toast {
    param([string]$Text)
    $script:Toast = $Text
    $toastTimer.Stop(); $toastTimer.Start()
    $form.Invalidate()
}

function Set-Expanded {
    param([bool]$Value)
    $Settings.expanded = $Value
    Save-Settings
    $sz = Get-SizePx
    $pt = Get-CornerPoint $Settings.corner (Get-TargetScreen) $sz.Width $sz.Height
    $script:SnapTarget = $null
    $form.SetBounds($pt.X, $pt.Y, $sz.Width, $sz.Height)
    Build-Hits
    $form.Invalidate()
}

function Start-SnapToNearestCorner {
    $c  = [Point]::new($form.Left + [int]($form.Width / 2), $form.Top + [int]($form.Height / 2))
    $sc = [Screen]::FromPoint($c)
    $wa = $sc.WorkingArea
    $v = if ($c.Y -lt ($wa.Top + $wa.Height / 2)) { 'T' } else { 'B' }
    $h = if ($c.X -lt ($wa.Left + $wa.Width / 2)) { 'L' } else { 'R' }
    $Settings.corner = $v + $h
    $Settings.screen = $sc.DeviceName
    Save-Settings
    $script:SnapTarget = Get-CornerPoint $Settings.corner $sc $form.Width $form.Height
    $animTimer.Start()
    Write-Log "Snapped to corner $($Settings.corner) on $($sc.DeviceName)"
}

function Toggle-Widget {
    if ($form.Visible) { $form.Hide() }
    else { $form.Show(); $form.TopMost = $true }
}

function Exit-App {
    Write-Log 'Exit requested'
    $form.Close()
}

function Invoke-Action {
    param([string]$Name)
    switch ($Name) {
        'close'    { Exit-App }
        'expand'   { Set-Expanded (-not $Settings.expanded) }
        'gear'     { Show-Toast 'Settings window arrives in Part 7' }
        'speed'    { Show-Toast 'Speed test arrives in Part 5' }
        'ft_speed' { Show-Toast 'Speed test arrives in Part 5' }
        'ft_full'  { Show-Toast 'Full test arrives in Part 8' }
        'ft_dash'  { Show-Toast 'Dashboard arrives in Part 8' }
        default    { if ($Name -like 'dev:*') { Edit-DeviceName $Name.Substring(4) } }
    }
}

# ------------------------------------------------------------------ timers
$animTimer = [Timer]::new(); $animTimer.Interval = 15
$animTimer.Add_Tick({
    try {
        if ($null -eq $script:SnapTarget) { $animTimer.Stop(); return }
        $dx = $script:SnapTarget.X - $form.Left
        $dy = $script:SnapTarget.Y - $form.Top
        if ([math]::Abs($dx) -le 1 -and [math]::Abs($dy) -le 1) {
            $form.Location = $script:SnapTarget
            $script:SnapTarget = $null
            $animTimer.Stop()
            return
        }
        $form.Location = [Point]::new($form.Left + [int][math]::Round($dx * 0.3), $form.Top + [int][math]::Round($dy * 0.3))
    } catch { Write-Log "Snap animation: $($_.Exception.Message)" 'ERROR'; $animTimer.Stop() }
})

$toastTimer = [Timer]::new(); $toastTimer.Interval = 2600
$toastTimer.Add_Tick({
    $toastTimer.Stop()
    $script:Toast = $null
    $form.Invalidate()
})

$dataTimer = [Timer]::new(); $dataTimer.Interval = 1000
$dataTimer.Add_Tick({
    try {
        $item = $null
        while ($Queue.TryDequeue([ref]$item)) {
            if ($item.State -eq 'error') {
                if ($item.Error -ne $script:LastWorkerErr) { $script:LastWorkerErr = $item.Error; Write-Log "Wi-Fi worker: $($item.Error)" 'WARN' }
            } else { $script:Wifi = $item }
        }
        Invoke-DevTick
        Update-Throughput
        $script:DownHist.Add([double]$script:DownNow); if ($script:DownHist.Count -gt $HistLen) { $script:DownHist.RemoveAt(0) }
        $script:UpHist.Add([double]$script:UpNow);     if ($script:UpHist.Count   -gt $HistLen) { $script:UpHist.RemoveAt(0) }

        $wf = $script:Wifi
        $sig = if ($wf) { '{0}|{1}|{2}|ch{3}|{4}%' -f $wf.State, $wf.Ssid, $wf.Band, $wf.Channel, $wf.Signal } else { '' }
        if ($sig -ne $script:LastSig) {
            # log only meaningful changes (not every signal wobble)
            $key = if ($wf) { '{0}|{1}|{2}|ch{3}' -f $wf.State, $wf.Ssid, $wf.Band, $wf.Channel } else { '' }
            if ($key -ne $script:LastKey) { $script:LastKey = $key; Write-Log "Wi-Fi: $key" }
            $script:LastSig = $sig
        }
        $tip = 'Wi-Fi Guard'
        if ($wf -and $wf.State -eq 'connected') { $tip = 'Wi-Fi Guard - {0} {1}%' -f $wf.Ssid, $wf.Signal }
        if ($tip.Length -gt 63) { $tip = $tip.Substring(0, 63) }
        $tray.Text = $tip
        if ($form.Visible) { $form.Invalidate() }
    } catch { Write-Log "Data tick: $($_.Exception.Message)" 'ERROR' }
})
$script:LastKey = ''

# ------------------------------------------------------------------ painting
$form.Add_Paint({
    param($sender, $e)
    try {
        $g = $e.Graphics
        $g.Clear($cBg)
        $g.SmoothingMode = [SmoothingMode]::AntiAlias
        $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::AntiAliasGridFit
        $g.ScaleTransform([single]$S, [single]$S)
        $h = if ($Settings.expanded) { $H2 } else { $H1 }

        # border
        $bp = New-RoundPath 0.5 0.5 ($W - 1) ($h - 1) 16
        $g.DrawPath($pBorder, $bp); $bp.Dispose()

        # header: status dot + title
        $wf = $script:Wifi
        $conn = ($null -ne $wf -and $wf.State -eq 'connected')
        $dotB = if ($conn) { $bAccent } elseif ($null -eq $wf) { $bWarn } else { $bRed }
        $g.FillEllipse($dotB, 14, 15, 8, 8)
        Draw-Text $g 'Wi-Fi Guard' $fTitle $bText 28 10

        # header buttons + footer buttons
        foreach ($hit in $script:Hits) {
            $r = $hit.Rect
            $isHover = ($script:Hover -eq $hit.Name)
            if ($hit.Name -like 'ft_*') {
                $br = if ($isHover) { $bLine } else { $bCard }
                Fill-Round $g $br $r.X $r.Y $r.Width $r.Height 8
                $label = switch ($hit.Name) { 'ft_speed' { 'Speed test' } 'ft_full' { 'Full test' } default { 'Dashboard' } }
                $g.DrawString($label, $fSmall, $bText, $r, $sfC)
            } else {
                if ($isHover) {
                    $br = if ($hit.Name -eq 'close') { $bRed } else { $bLine }
                    Fill-Round $g $br $r.X $r.Y $r.Width $r.Height 8
                }
                $pen = if ($isHover) { $pIconHi } else { $pIcon }
                $brs = if ($isHover) { $bText } else { $bMuted }
                Draw-Icon $g $hit.Name ($r.X + 14) ($r.Y + 14) $pen $brs
            }
        }

        # ---- compact body
        $dash = [string][char]0x2014
        $mid  = ' ' + [char]0x00B7 + ' '
        $pct  = if ($conn) { [int]$wf.Signal } else { 0 }
        $arcPen = if ($pct -ge 60) { $pArc } elseif ($pct -ge 30) { $pArcWarn } else { $pArcBad }
        $g.DrawArc($pArcBg, 28, 54, 52, 52, 135, 270)
        if ($pct -gt 0) { $g.DrawArc($arcPen, 28, 54, 52, 52, 135, [single](270 * $pct / 100)) }
        $gTxt = if ($conn) { "$pct%" } else { $dash }
        $g.DrawString($gTxt, $fBig, $bText, [RectangleF]::new(28, 54, 52, 52), $sfC)

        $subTxt = ''
        if ($null -eq $wf) { $ssidTxt = 'Checking...' }
        elseif ($wf.State -eq 'connected') {
            $ssidTxt = if ($wf.Ssid) { $wf.Ssid } else { '(hidden name)' }
            $parts = @()
            if ($wf.Band) { $parts += $wf.Band }
            if ($wf.Channel -gt 0) { $parts += ('ch ' + $wf.Channel) }
            $subTxt = $parts -join $mid
        }
        elseif ($wf.State -eq 'location')     { $ssidTxt = 'Location is off'; $subTxt = 'Settings > Privacy > Location' }
        elseif ($wf.State -eq 'disconnected') { $ssidTxt = 'Not connected';   $subTxt = 'Join a Wi-Fi network' }
        else                                  { $ssidTxt = 'No Wi-Fi adapter'; $subTxt = 'Turn Wi-Fi on' }

        Draw-Text $g 'Wi-Fi' $fTiny $bMuted 100 46
        $g.DrawString($ssidTxt, $fVal, $bText, [RectangleF]::new(100, 57, 226, 18), $sfL)
        $g.DrawString($subTxt, $fSmall, $bMuted, [RectangleF]::new(100, 76, 226, 16), $sfL)
        if ($conn) {
            Draw-Text $g ([string][char]0x2193 + ' ' + (Format-Mbps $script:DownNow)) $fVal $bAccent 100 94
            Draw-Text $g ([string][char]0x2191 + ' ' + (Format-Mbps $script:UpNow) + '  Mbps') $fVal $bWarn 178 94
        } else {
            Draw-Text $g ([string][char]0x2193 + ' ' + $dash) $fVal $bAccent 100 94
            Draw-Text $g ([string][char]0x2191 + ' ' + $dash) $fVal $bWarn 178 94
        }
        $routerTxt = if ($null -eq $script:RouterMs) { 'Router ' + $dash } elseif ($script:RouterMs -lt 0) { 'Router timeout' } else { 'Router ' + $script:RouterMs + ' ms' }
        $unn = Get-UnnamedOnlineCount
        $devTxt = if ($null -eq $script:Net) { 'Devices ' + $dash } elseif ($unn -gt 0) { "$unn unnamed" } else { 'All named' }
        $chips = $routerTxt, $devTxt, ('DNS ' + $dash)
        $routerB = if ($null -ne $script:RouterMs -and $script:RouterMs -lt 0) { $bRed } else { $bMuted }
        $devB = if ($unn -gt 0) { $bWarn } else { $bMuted }
        $chipB = @($routerB, $devB, $bMuted)
        for ($i = 0; $i -lt 3; $i++) {
            $cx = 14 + $i * 104
            Fill-Round $g $bCard $cx 120 96 22 11
            $g.DrawString([string]$chips[$i], $fSmall, $chipB[$i], [RectangleF]::new($cx, 120, 96, 22), $sfC)
        }

        # ---- expanded body (placeholder cards)
        if ($Settings.expanded) {
            Draw-Graph $g 12 156 316 80
            $tiles = 'ROUTER PING', 'INTERNET PING', 'LAST SPEED TEST'
            $tileVals = @((Format-Ping $script:RouterMs), (Format-Ping $script:InternetMs), ([string][char]0x2014))
            for ($i = 0; $i -lt 3; $i++) {
                $tx = 12 + $i * 108
                Fill-Round $g $bCard $tx 244 100 48 8
                Draw-Text $g $tiles[$i] $fTiny $bMuted ($tx + 10) 250
                Draw-Text $g $tileVals[$i] $fVal $bText ($tx + 10) 266
            }
            Draw-Card $g 12 300 316 38 'DNS SHIELD' ''
            Draw-Text $g ([string][char]0x2014 + '   arrives in Part 6') $fSmall $bMuted 22 316
            Draw-DeviceList $g 12 346 316 140
        }

        # ---- toast
        if ($script:Toast) {
            $tw = $g.MeasureString($script:Toast, $fSmall).Width + 24
            $tx = ($W - $tw) / 2
            $ty = $h - 34 - 34
            Fill-Round $g $bLine $tx $ty $tw 24 12
            $g.DrawString($script:Toast, $fSmall, $bAccent, [RectangleF]::new([single]$tx, [single]$ty, [single]$tw, 24), $sfC)
        }
    } catch { Write-Log "Paint: $($_.Exception.Message)" 'ERROR' }
})

# ------------------------------------------------------------------ mouse
$form.Add_MouseDown({
    param($sender, $e)
    try {
        if ($e.Button -ne [MouseButtons]::Left) { return }
        $script:SnapTarget = $null; $animTimer.Stop()
        $hit = Get-Hit $e.X $e.Y
        $script:DownHit = $hit
        if (-not $hit) {
            $script:Dragging  = $true
            $script:Moved     = $false
            $script:DragStart = [Cursor]::Position
            $script:FormStart = $form.Location
        }
    } catch { Write-Log "MouseDown: $($_.Exception.Message)" 'ERROR' }
})

$form.Add_MouseMove({
    param($sender, $e)
    try {
        if ($script:Dragging) {
            $cur = [Cursor]::Position
            $dx = $cur.X - $script:DragStart.X
            $dy = $cur.Y - $script:DragStart.Y
            if ($script:Moved -or [math]::Abs($dx) -gt 3 -or [math]::Abs($dy) -gt 3) {
                $script:Moved = $true
                $form.Location = [Point]::new($script:FormStart.X + $dx, $script:FormStart.Y + $dy)
            }
            return
        }
        $hit = Get-Hit $e.X $e.Y
        $name = if ($hit) { $hit.Name } else { $null }
        if ($name -ne $script:Hover) {
            $script:Hover = $name
            $form.Cursor = if ($name) { [Cursors]::Hand } else { [Cursors]::Default }
            $form.Invalidate()
        }
    } catch { Write-Log "MouseMove: $($_.Exception.Message)" 'ERROR' }
})

$form.Add_MouseUp({
    param($sender, $e)
    try {
        if ($e.Button -ne [MouseButtons]::Left) { return }
        if ($script:Dragging) {
            $script:Dragging = $false
            if ($script:Moved) { Start-SnapToNearestCorner }
            $script:DownHit = $null
            return
        }
        $hit = Get-Hit $e.X $e.Y
        if ($hit -and $script:DownHit -and $hit.Name -eq $script:DownHit.Name) { Invoke-Action $hit.Name }
        $script:DownHit = $null
    } catch { Write-Log "MouseUp: $($_.Exception.Message)" 'ERROR' }
})

$form.Add_MouseLeave({
    if ($null -ne $script:Hover) { $script:Hover = $null; $form.Cursor = [Cursors]::Default; $form.Invalidate() }
})

# ------------------------------------------------------------------ alert popup + voice (Part 4)
$PopW = 300; $PopCharH = 120; $PopCardH = 130; $PopH = 250
$script:Popup       = $null
$script:PopAnim     = $null
$script:PopHide     = $null
$script:PopupSpec   = $null
$script:PopHover    = $null
$script:LastPopupAt = [datetime]::MinValue
$script:PopClock    = [System.Diagnostics.Stopwatch]::StartNew()
$script:Player      = $null
$script:Env         = $null
$script:VoicePlaying = $false
$script:VoiceLen    = 3500
$script:VoiceClock  = [System.Diagnostics.Stopwatch]::StartNew()
$script:Level       = 0.0
$script:CharName    = ''
$script:CharOpaque  = $false
$script:CharImg     = $null
$script:CharStream  = $null
$script:CharDim     = $null
$script:CharFrames  = 0
$script:CharDelays  = @()
$script:CharFrame   = -1

# ---------------- sound files and loudness envelopes
function Get-SoundPath {
    param([string]$Kind)
    $names = @()
    $ch = [string]$Settings.character
    if ($ch -and $ch -ne 'default') { $names += ($ch + '-' + $Kind) }
    $names += $Kind
    foreach ($n in $names) {
        foreach ($ext in 'mp3', 'wav') {
            $p = Join-Path $AssetDir ($n + '.' + $ext)
            if (Test-Path $p) { return $p }
        }
    }
    return $null
}

function Get-EnvelopeFromSamples {
    param([int16[]]$Samples, [int]$Rate, [int]$Channels = 1)
    $win = [int]($Rate * 0.04)                       # one value every 40 ms
    if ($win -lt 1) { return ,@() }
    $stride = [math]::Max(1, $Channels)
    $n = [int][math]::Floor($Samples.Length / $stride)
    $vals = New-Object 'System.Collections.Generic.List[double]'
    for ($st = 0; $st + $win -le $n; $st += $win) {
        $sum = 0.0
        for ($i = 0; $i -lt $win; $i++) { $v = [double]$Samples[($st + $i) * $stride]; $sum += $v * $v }
        $vals.Add([math]::Sqrt($sum / $win))
    }
    $max = 0.0
    foreach ($v in $vals) { if ($v -gt $max) { $max = $v } }
    if ($max -le 0) { return ,@() }
    $out = New-Object double[] $vals.Count
    for ($i = 0; $i -lt $vals.Count; $i++) { $out[$i] = [math]::Round([math]::Pow($vals[$i] / $max, 0.8), 3) }
    return ,$out
}

function Save-Envelope {
    param([string]$SoundPath, [double[]]$Values)
    $f = Join-Path (Split-Path $SoundPath) ([IO.Path]::GetFileNameWithoutExtension($SoundPath) + '.env.json')
    ConvertTo-Json -InputObject ([ordered]@{ stepMs = 40; values = $Values }) -Compress | Set-Content -Path $f -Encoding UTF8
}

function Get-Envelope {
    param([string]$SoundPath)
    $f = Join-Path (Split-Path $SoundPath) ([IO.Path]::GetFileNameWithoutExtension($SoundPath) + '.env.json')
    if (-not (Test-Path $f)) { return $null }
    try {
        $j = Get-Content $f -Raw | ConvertFrom-Json
        $arr = [double[]]@($j.values)
        if ($arr.Count -eq 0) { return $null }
        return ,$arr
    } catch { return $null }
}

# Simple synthesized "yip" sounds, used only when you have not put your own clips in assets.
function New-PlaceholderWav {
    param([string]$Path, $Notes)
    $rate = 16000
    $samples = New-Object 'System.Collections.Generic.List[int16]'
    foreach ($n in $Notes) {
        $cnt = [int]($rate * $n[2] / 1000.0)
        $phase = 0.0
        for ($i = 0; $i -lt $cnt; $i++) {
            if ($n[0] -le 0) { $samples.Add([int16]0); continue }
            $p = $i / [double]$cnt
            $f = $n[0] + ($n[1] - $n[0]) * $p
            $phase += 2 * [math]::PI * $f / $rate
            $amp = [math]::Sin([math]::PI * $p)
            $v = ([math]::Sin($phase) * 0.7 + [math]::Sin(2 * $phase) * 0.25) * $amp * 0.55
            $samples.Add([int16][math]::Round($v * 32000))
        }
    }
    $fs = [IO.File]::Create($Path)
    $bw = New-Object System.IO.BinaryWriter($fs)
    try {
        $dataLen = $samples.Count * 2
        $bw.Write([Text.Encoding]::ASCII.GetBytes('RIFF')); $bw.Write([int](36 + $dataLen))
        $bw.Write([Text.Encoding]::ASCII.GetBytes('WAVEfmt ')); $bw.Write([int]16)
        $bw.Write([int16]1); $bw.Write([int16]1); $bw.Write([int]$rate); $bw.Write([int]($rate * 2))
        $bw.Write([int16]2); $bw.Write([int16]16)
        $bw.Write([Text.Encoding]::ASCII.GetBytes('data')); $bw.Write([int]$dataLen)
        foreach ($v in $samples) { $bw.Write([int16]$v) }
    } finally { $bw.Close(); $fs.Close() }
    $env = Get-EnvelopeFromSamples $samples.ToArray() $rate 1
    if ($env.Count -gt 0) { Save-Envelope $Path $env }
}

function Find-Ffmpeg {
    $c = Get-Command ffmpeg.exe -ErrorAction SilentlyContinue
    if ($c) { return [string]$c.Source }
    foreach ($p in (Join-Path $Root 'ffmpeg.exe'), (Join-Path $AssetDir 'ffmpeg.exe'), (Join-Path $Root 'tools\ffmpeg.exe')) {
        if (Test-Path $p) { return $p }
    }
    return ''
}

# Background job: builds <name>.env.json for your own mp3/wav clips (ffmpeg for mp3; wav can be read without it).
$envBuilderScript = @'
foreach ($f in @(Get-ChildItem -Path $AssetDir -File)) {
    if ($f.Extension -ne '.mp3' -and $f.Extension -ne '.wav') { continue }
    $envf = Join-Path $AssetDir ($f.BaseName + '.env.json')
    if ((Test-Path $envf) -and ((Get-Item $envf).LastWriteTime -ge $f.LastWriteTime)) { continue }
    try {
        $arr = $null; $rate = 8000; $ch = 1
        if ($Ffmpeg) {
            $psi = New-Object System.Diagnostics.ProcessStartInfo
            $psi.FileName = $Ffmpeg
            $psi.Arguments = '-v quiet -i "' + $f.FullName + '" -f s16le -ac 1 -ar 8000 -'
            $psi.RedirectStandardOutput = $true; $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
            $p = [System.Diagnostics.Process]::Start($psi)
            $ms = New-Object System.IO.MemoryStream
            $p.StandardOutput.BaseStream.CopyTo($ms)
            [void]$p.WaitForExit(20000)
            $bytes = $ms.ToArray()
            $arr = New-Object int16[] ([int]($bytes.Length / 2))
            [Buffer]::BlockCopy($bytes, 0, $arr, 0, $arr.Length * 2)
        } elseif ($f.Extension -eq '.wav') {
            $bytes = [IO.File]::ReadAllBytes($f.FullName)
            $pos = 12; $bits = 0; $dataPos = -1; $dataLen = 0
            while ($pos + 8 -le $bytes.Length) {
                $id = [Text.Encoding]::ASCII.GetString($bytes, $pos, 4)
                $size = [BitConverter]::ToInt32($bytes, $pos + 4)
                if ($id -eq 'fmt ') { $ch = [int][BitConverter]::ToInt16($bytes, $pos + 10); $rate = [BitConverter]::ToInt32($bytes, $pos + 12); $bits = [int][BitConverter]::ToInt16($bytes, $pos + 22) }
                if ($id -eq 'data') { $dataPos = $pos + 8; $dataLen = [math]::Min($size, $bytes.Length - $dataPos); break }
                $pos += 8 + $size + ($size % 2)
            }
            if ($bits -eq 16 -and $dataPos -ge 0) {
                $arr = New-Object int16[] ([int]($dataLen / 2))
                [Buffer]::BlockCopy($bytes, $dataPos, $arr, 0, $arr.Length * 2)
            }
        }
        if ($arr -and $arr.Length -gt 0) {
            $vals = Get-EnvelopeFromSamples $arr $rate $ch
            if ($vals.Count -gt 0) {
                ConvertTo-Json -InputObject ([ordered]@{ stepMs = 40; values = $vals }) -Compress | Set-Content -Path $envf -Encoding UTF8
            }
        }
    } catch { }
}
'@

function Initialize-Assets {
    try {
        $recipes = [ordered]@{
            'new-device' = @(@(600, 900, 140), @(0, 0, 70), @(600, 900, 140), @(0, 0, 70), @(500, 1100, 260))
            'slow-wifi'  = @(@(500, 300, 500), @(0, 0, 100), @(400, 220, 700))
            'fast-wifi'  = @(@(700, 1000, 120), @(0, 0, 50), @(900, 1300, 120), @(0, 0, 50), @(1000, 1500, 220))
        }
        foreach ($k in $recipes.Keys) {
            $has = (Test-Path (Join-Path $AssetDir "$k.mp3")) -or (Test-Path (Join-Path $AssetDir "$k.wav"))
            if (-not $has) { New-PlaceholderWav (Join-Path $AssetDir "$k.wav") $recipes[$k]; Write-Log "Created placeholder sound $k.wav" }
        }
    } catch { Write-Log "Placeholder sounds: $($_.Exception.Message)" 'WARN' }
    try {
        $ff = Find-Ffmpeg
        Write-Log ('ffmpeg: ' + $(if ($ff) { $ff } else { 'not found (wav clips still animate; mp3 clips use a simulated bounce)' }))
        $rs = [runspacefactory]::CreateRunspace(); $rs.Open()
        $rs.SessionStateProxy.SetVariable('AssetDir', $AssetDir)
        $rs.SessionStateProxy.SetVariable('Ffmpeg', $ff)
        $ps = [powershell]::Create(); $ps.Runspace = $rs
        $fn = 'function Get-EnvelopeFromSamples {' + ${function:Get-EnvelopeFromSamples}.ToString() + '}' + "`r`n"
        [void]$ps.AddScript($fn + $envBuilderScript)
        [void]$ps.BeginInvoke()
    } catch { Write-Log "Envelope builder: $($_.Exception.Message)" 'WARN' }
}

# ---------------- voice playback
function Start-Voice {
    param([string]$Kind)
    $script:VoicePlaying = $false
    $script:Env = $null
    $script:Level = 0.0
    if (-not $Kind -or -not $Settings.voice -or -not $script:AudioOk) { return }
    $path = Get-SoundPath $Kind
    if (-not $path) { Write-Log "No sound file found for '$Kind'" 'WARN'; return }
    try {
        if ($null -eq $script:Player) { $script:Player = New-Object System.Windows.Media.MediaPlayer }
        $script:Player.Stop()
        $script:Player.Open([Uri]::new($path))
        $script:Player.Volume = 1.0
        $script:Player.Play()
        $script:Env = Get-Envelope $path
        $script:VoiceLen = if ($script:Env) { $script:Env.Count * 40 } else { 3500 }
        $script:VoiceClock = [System.Diagnostics.Stopwatch]::StartNew()
        $script:VoicePlaying = $true
    } catch { Write-Log "Voice: $($_.Exception.Message)" 'WARN' }
}

function Stop-Voice {
    $script:VoicePlaying = $false
    $script:Level = 0.0
    try { if ($script:Player) { $script:Player.Stop() } } catch { }
}

function Update-VoiceLevel {
    $target = 0.0
    if ($script:VoicePlaying) {
        try { if ($script:Player.NaturalDuration.HasTimeSpan) { $script:VoiceLen = $script:Player.NaturalDuration.TimeSpan.TotalMilliseconds } } catch { }
        $pos = $script:VoiceClock.ElapsedMilliseconds - 80
        if ($pos -gt $script:VoiceLen + 250) { $script:VoicePlaying = $false }
        elseif ($pos -ge 0) {
            if ($script:Env) {
                $idx = [int][math]::Floor($pos / 40)
                if ($idx -lt $script:Env.Count) { $target = [double]$script:Env[$idx] }
            } else {
                $target = 0.35 + 0.65 * [math]::Abs([math]::Sin($pos / 110.0)) * (0.6 + 0.4 * [math]::Sin($pos / 37.0))
            }
        }
    }
    $script:Level = $script:Level + ($target - $script:Level) * 0.55
}

# ---------------- character: your GIF (assets\<name>.gif) or the built-in dog
# Finds the GIF for a character + alert kind:  <name>-<kind>.gif, then <name>.gif, then any <name>*.gif.
function Resolve-CharacterGif {
    param([string]$Name, [string]$Kind)
    if (-not $Name -or $Name -eq 'default') { return $null }
    $cands = @()
    if ($Kind) { $cands += (Join-Path $AssetDir ($Name + '-' + $Kind + '.gif')) }
    $cands += (Join-Path $AssetDir ($Name + '.gif'))
    foreach ($c in $cands) { if (Test-Path $c) { return $c } }
    $alt = @(Get-ChildItem -Path $AssetDir -Filter ($Name + '*.gif') -File -ErrorAction SilentlyContinue |
             Where-Object { $_.BaseName -notmatch '-(new-device|slow-wifi|fast-wifi)$' } | Select-Object -First 1)
    if ($alt.Count -gt 0) { return $alt[0].FullName }
    return $null
}

function Update-Character {
    param([string]$Kind = '')
    $name = [string]$Settings.character
    if (-not $name) { $name = 'default' }
    $path = Resolve-CharacterGif $name $Kind
    $key = $name + '|' + [string]$path
    if ($script:CharName -eq $key) { return }
    $script:CharName = $key
    if ($script:CharImg) { try { $script:CharImg.Dispose() } catch { }; $script:CharImg = $null }
    if ($script:CharStream) { try { $script:CharStream.Dispose() } catch { }; $script:CharStream = $null }
    $script:CharFrames = 0; $script:CharFrame = -1; $script:CharOpaque = $false
    if (-not $path) { Write-Log "Character '$name': no gif found, using the built-in dog"; return }
    try {
        $bytes = [IO.File]::ReadAllBytes($path)
        $script:CharStream = New-Object System.IO.MemoryStream (, $bytes)
        $img = [Image]::FromStream($script:CharStream)
        $dim = [System.Drawing.Imaging.FrameDimension]::new([guid]$img.FrameDimensionsList[0])
        $cnt = $img.GetFrameCount($dim)
        $delays = New-Object 'System.Collections.Generic.List[int]'
        try {
            $b = $img.GetPropertyItem(0x5100).Value
            for ($i = 0; $i -lt $cnt; $i++) { $d = [BitConverter]::ToInt32($b, 4 * $i) * 10; if ($d -lt 20) { $d = 100 }; $delays.Add($d) }
        } catch { for ($i = 0; $i -lt $cnt; $i++) { $delays.Add(100) } }
        try { $script:CharOpaque = ([Bitmap]$img).GetPixel(0, 0).A -gt 200 } catch { $script:CharOpaque = $false }
        $script:CharImg = $img; $script:CharDim = $dim; $script:CharFrames = $cnt; $script:CharDelays = $delays.ToArray()
        Write-Log ("Character gif: {0} ({1} frames, {2})" -f (Split-Path $path -Leaf), $cnt, $(if ($script:CharOpaque) { 'solid background, framed' } else { 'transparent' }))
    } catch { Write-Log "Character gif: $($_.Exception.Message)" 'WARN'; $script:CharImg = $null }
}

# Thought-bubble captions (Snoopy does not talk). Override with assets\<character>-captions.json
function Get-Caption {
    param([string]$Key)
    $defaults = @{
        'new-device' = 'Who is THAT on our Wi-Fi?'
        'back'       = 'Hmm... you again?'
        'slow-wifi'  = 'The Wi-Fi is crawling...'
        'fast-wifi'  = 'Zoom! Nice speed!'
    }
    $ch = [string]$Settings.character
    if ($ch -and $ch -ne 'default') {
        $f = Join-Path $AssetDir ($ch + '-captions.json')
        if (Test-Path $f) {
            try {
                $j = Get-Content $f -Raw | ConvertFrom-Json
                if ($j.$Key) { return [string]$j.$Key }
            } catch { Write-Log "Captions file: $($_.Exception.Message)" 'WARN' }
        }
    }
    return [string]$defaults[$Key]
}

# Built-in original dog. Origin = bottom centre (feet). $level = how loud the voice is (0..1).
function Draw-Dog {
    param($g, [double]$level)
    # ears (behind head)
    $g.FillEllipse($bDogBrown, -42, -96, 20, 42); $g.DrawEllipse($pDogLine, -42, -96, 20, 42)
    $g.FillEllipse($bDogBrown, 22, -96, 20, 42);  $g.DrawEllipse($pDogLine, 22, -96, 20, 42)
    # body + paws
    $g.FillEllipse($bDogCream, -26, -48, 52, 48); $g.DrawEllipse($pDogLine, -26, -48, 52, 48)
    $g.FillEllipse($bDogCream, -22, -9, 18, 10);  $g.DrawEllipse($pDogLine, -22, -9, 18, 10)
    $g.FillEllipse($bDogCream, 4, -9, 18, 10);    $g.DrawEllipse($pDogLine, 4, -9, 18, 10)
    # collar + tag
    $g.FillEllipse($bAccent, -19, -56, 38, 10)
    $g.FillEllipse($bWarn, -5, -50, 10, 10); $g.DrawEllipse($pDogLine, -5, -50, 10, 10)
    # head
    $g.FillEllipse($bDogCream, -27, -100, 54, 52); $g.DrawEllipse($pDogLine, -27, -100, 54, 52)
    $g.FillEllipse($bDogBrown, -22, -100, 44, 24)
    $g.FillEllipse($bDogCream, -6, -98, 12, 30)
    # eyes
    $g.FillEllipse($bDogDark, -16, -79, 8, 10); $g.FillEllipse($bDogDark, 8, -79, 8, 10)
    $g.FillEllipse($bWhite, -14, -78, 3, 3);    $g.FillEllipse($bWhite, 10, -78, 3, 3)
    # muzzle + nose
    $g.FillEllipse($bDogCream, -14, -70, 28, 20); $g.DrawEllipse($pDogLine, -14, -70, 28, 20)
    $g.FillEllipse($bDogDark, -6, -71, 12, 8)
    # mouth opens with the voice
    if ($level -gt 0.06) {
        $mh = 2 + $level * 10
        $g.FillEllipse($bDogMouth, -7, -61, 14, $mh)
    } else {
        $g.DrawArc($pDogLine, -6, -64, 12, 7, 20, 140)
    }
}

function Draw-Character {
    param($g, [double]$cx, [double]$bottom, [double]$level)
    $t = $script:PopClock.ElapsedMilliseconds
    $lift  = -($level * 9) - [math]::Sin($t / 420.0) * 1.2
    $shake = [math]::Sin($t / 17.0) * 2.5 * $level
    $rot   = [math]::Sin($t / 41.0) * 3.0 * $level
    $sy = 1 + 0.10 * $level
    $sx = 1 + 0.04 * $level
    $state = $g.Save()
    $g.TranslateTransform([single]($cx + $shake), [single]($bottom + $lift))
    $g.RotateTransform([single]$rot)
    $g.ScaleTransform([single]$sx, [single]$sy)
    if ($null -ne $script:CharImg) {
        if ($script:CharFrames -gt 1) {
            $total = 0; foreach ($d in $script:CharDelays) { $total += $d }
            $tt = $t % [math]::Max(1, $total); $acc = 0; $idx = 0
            for ($i = 0; $i -lt $script:CharFrames; $i++) { $acc += $script:CharDelays[$i]; if ($tt -lt $acc) { $idx = $i; break } }
            if ($idx -ne $script:CharFrame) { $script:CharImg.SelectActiveFrame($script:CharDim, $idx); $script:CharFrame = $idx }
        }
        $h = 112.0; $w = $h * $script:CharImg.Width / [double]$script:CharImg.Height
        if ($w -gt 120) { $w = 120.0; $h = $w * $script:CharImg.Height / [double]$script:CharImg.Width }
        $g.InterpolationMode = [InterpolationMode]::HighQualityBicubic
        $dest = [RectangleF]::new([single](-$w / 2), [single](-$h), [single]$w, [single]$h)
        if ($script:CharOpaque) {
            $cp = New-RoundPath $dest.X $dest.Y $dest.Width $dest.Height 10
            $g.SetClip($cp)
            $g.DrawImage($script:CharImg, $dest)
            $g.ResetClip()
            $g.DrawPath($pBorder, $cp)
            $cp.Dispose()
        } else {
            $g.DrawImage($script:CharImg, $dest)
        }
    } else {
        Draw-Dog $g $level
    }
    $g.Restore($state)
}

# ---------------- popup window
function Get-PopupButtons {
    $spec = $script:PopupSpec
    $list = New-Object System.Collections.ArrayList
    if ($null -eq $spec) { return @() }
    $n = @($spec.Buttons).Count
    if ($n -eq 0) { return @() }
    $bw = ($PopW - 28 - ($n - 1) * 8) / $n
    $i = 0
    foreach ($b in $spec.Buttons) {
        [void]$list.Add([pscustomobject]@{ Id = [string]$b.Id; Text = [string]$b.Text; Primary = [bool]$b.Primary
            Rect = [RectangleF]::new([single](14 + $i * ($bw + 8)), [single]($PopCharH + $PopCardH - 40), [single]$bw, 30) })
        $i++
    }
    return $list.ToArray()
}

function Draw-Bubble {
    param($g, [string]$Text)
    $bx = 202; $by = 4; $bw = 94; $bh = 46
    $g.FillEllipse($bWhite, $bx, $by, $bw, $bh); $g.DrawEllipse($pDogLine, $bx, $by, $bw, $bh)
    $g.FillEllipse($bWhite, 190, 52, 12, 9);  $g.DrawEllipse($pDogLine, 190, 52, 12, 9)
    $g.FillEllipse($bWhite, 181, 63, 7, 6);   $g.DrawEllipse($pDogLine, 181, 63, 7, 6)
    $r = [RectangleF]::new([single]($bx + 9), [single]($by + 5), [single]($bw - 18), [single]($bh - 10))
    $g.DrawString($Text, $fTiny, $bDogDark, $r, $sfC)
}

function Draw-PopupContent {
    param($g)
    $spec = $script:PopupSpec
    $g.Clear($cKey)
    if ($null -eq $spec) { return }
    $g.SmoothingMode = [SmoothingMode]::AntiAlias
    $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::AntiAliasGridFit
    $g.ScaleTransform([single]$S, [single]$S)

    # card
    $path = New-RoundPath 0.5 ($PopCharH + 0.5) ($PopW - 1) ($PopCardH - 1) 14
    $g.FillPath($bDark, $path); $g.DrawPath($pBorder, $path); $path.Dispose()

    # character standing on the card
    Draw-Character $g ($PopW / 2) ($PopCharH + 10) $script:Level
    if ($spec.Caption) { Draw-Bubble $g ([string]$spec.Caption) }

    # title
    $tb = switch ([string]$spec.TitleKind) { 'warn' { $bWarn } 'good' { $bAccent } 'bad' { $bRed } default { $bText } }
    $g.DrawString([string]$spec.Title, $fHead, $tb, [RectangleF]::new(0, $PopCharH + 12, $PopW, 22), $sfC)

    $lines = @($spec.Lines)
    if ($spec.Big) {
        $bb = switch ([string]$spec.BigKind) { 'warn' { $bWarn } 'good' { $bAccent } 'bad' { $bRed } default { $bText } }
        $g.DrawString([string]$spec.Big, $fHuge, $bb, [RectangleF]::new(0, $PopCharH + 34, $PopW, 46), $sfC)
        if ($lines.Count -gt 0) { $g.DrawString([string]$lines[0], $fSmall, $bMuted, [RectangleF]::new(0, $PopCharH + 78, $PopW, 16), $sfC) }
    } else {
        if ($lines.Count -gt 0) { $g.DrawString([string]$lines[0], $fVal,   $bText,  [RectangleF]::new(10, $PopCharH + 38, $PopW - 20, 18), $sfC) }
        if ($lines.Count -gt 1) { $g.DrawString([string]$lines[1], $fSmall, $bMuted, [RectangleF]::new(10, $PopCharH + 56, $PopW - 20, 16), $sfC) }
        if ($lines.Count -gt 2 -and $lines[2]) { $g.DrawString([string]$lines[2], $fTiny, $bMuted, [RectangleF]::new(10, $PopCharH + 73, $PopW - 20, 14), $sfC) }
    }

    # buttons
    foreach ($b in (Get-PopupButtons)) {
        $r = $b.Rect
        $hov = ($script:PopHover -eq $b.Id)
        if ($b.Primary) {
            $br = if ($hov) { $bAccentHi } else { $bAccent }
            Fill-Round $g $br $r.X $r.Y $r.Width $r.Height 8
            $g.DrawString($b.Text, $fVal, $bDark, $r, $sfC)
        } else {
            $br = if ($hov) { $bLine } else { $bCard }
            Fill-Round $g $br $r.X $r.Y $r.Width $r.Height 8
            $g.DrawString($b.Text, $fVal, $bText, $r, $sfC)
        }
    }
}

function Get-PopupPoint {
    $pw = Px $PopW; $ph = Px $PopH; $gap = Px 8
    if ($form.Visible) { $r = $form.Bounds }
    else {
        $sz = Get-SizePx
        $p0 = Get-CornerPoint $Settings.corner (Get-TargetScreen) $sz.Width $sz.Height
        $r = [Rectangle]::new($p0.X, $p0.Y, $sz.Width, $sz.Height)
    }
    $wa = [Screen]::FromRectangle($r).WorkingArea
    $x = if ($Settings.corner[1] -eq 'R') { $r.Right - $pw } else { $r.Left }
    $x = [math]::Max($wa.Left, [math]::Min($x, $wa.Right - $pw))
    if ($Settings.corner[0] -eq 'B') { $y = $r.Top - $ph - $gap; if ($y -lt $wa.Top) { $y = $wa.Top } }
    else { $y = $r.Bottom + $gap; if ($y + $ph -gt $wa.Bottom) { $y = $wa.Bottom - $ph } }
    return [Point]::new([int]$x, [int]$y)
}

function Initialize-Popup {
    if ($null -ne $script:Popup) { return }
    $p = New-Object WgPopup
    $p.BackColor = $cKey
    $p.TransparencyKey = $cKey
    $p.Size = [Size]::new((Px $PopW), (Px $PopH))
    $p.Add_Paint({
        param($sender, $e)
        try { Draw-PopupContent $e.Graphics } catch { Write-Log "Popup paint: $($_.Exception.Message)" 'ERROR' }
    })
    $p.Add_MouseMove({
        param($sender, $e)
        try {
            $pt = [PointF]::new([single]($e.X / $S), [single]($e.Y / $S))
            $id = $null
            foreach ($b in (Get-PopupButtons)) { if ($b.Rect.Contains($pt)) { $id = $b.Id; break } }
            if ($id -ne $script:PopHover) {
                $script:PopHover = $id
                $script:Popup.Cursor = if ($id) { [Cursors]::Hand } else { [Cursors]::Default }
                $script:Popup.Invalidate()
            }
        } catch { Write-Log "Popup move: $($_.Exception.Message)" 'ERROR' }
    })
    $p.Add_MouseLeave({ if ($null -ne $script:PopHover) { $script:PopHover = $null; $script:Popup.Invalidate() } })
    $p.Add_MouseUp({
        param($sender, $e)
        try {
            if ($e.Button -ne [MouseButtons]::Left) { return }
            $pt = [PointF]::new([single]($e.X / $S), [single]($e.Y / $S))
            foreach ($b in (Get-PopupButtons)) { if ($b.Rect.Contains($pt)) { Invoke-PopupAction $script:PopupSpec $b.Id; break } }
        } catch { Write-Log "Popup click: $($_.Exception.Message)" 'ERROR' }
    })
    $script:Popup = $p

    $script:PopAnim = [Timer]::new(); $script:PopAnim.Interval = 33
    $script:PopAnim.Add_Tick({
        try {
            if ($script:Popup -and $script:Popup.Visible) { Update-VoiceLevel; $script:Popup.Invalidate() }
            else { $script:PopAnim.Stop() }
        } catch { Write-Log "Popup anim: $($_.Exception.Message)" 'ERROR' }
    })
    $script:PopHide = [Timer]::new(); $script:PopHide.Interval = 20000
    $script:PopHide.Add_Tick({ Hide-Popup })
}

function Hide-Popup {
    try {
        if ($script:PopHide) { $script:PopHide.Stop() }
        if ($script:PopAnim) { $script:PopAnim.Stop() }
        Stop-Voice
        $script:PopHover = $null
        if ($script:Popup -and $script:Popup.Visible) { $script:Popup.Hide() }
    } catch { Write-Log "Hide popup: $($_.Exception.Message)" 'ERROR' }
}

function Show-PopupSpec {
    param($Spec, [switch]$IgnoreCooldown)
    try {
        $now = Get-Date
        if (-not $IgnoreCooldown -and (($now - $script:LastPopupAt).TotalSeconds -lt 10)) {
            Write-Log ('Popup skipped (10 s cooldown): ' + $Spec.Title)
            return $false
        }
        $script:LastPopupAt = $now
        Initialize-Popup
        Update-Character ([string]$Spec.Sound)
        $script:PopupSpec = $Spec
        $script:PopHover = $null
        $pt = Get-PopupPoint
        $script:Popup.SetBounds($pt.X, $pt.Y, (Px $PopW), (Px $PopH))
        if (-not $script:Popup.Visible) { $script:Popup.Show() }
        $script:Popup.TopMost = $true
        $ttl = if ($Spec.Ttl) { [int]$Spec.Ttl } else { 20 }
        $script:PopHide.Stop(); $script:PopHide.Interval = $ttl * 1000; $script:PopHide.Start()
        Start-Voice ([string]$Spec.Sound)
        $script:PopAnim.Start()
        $script:Popup.Invalidate()
        return $true
    } catch {
        Write-Log "Show popup: $($_.Exception.Message)" 'ERROR'
        try { Show-Toast ([string]$Spec.Title) } catch { }
        return $false
    }
}

function Show-BlockHelp {
    param($d)
    try { [Clipboard]::SetText([string]$d.Mac) } catch { Write-Log "Clipboard: $($_.Exception.Message)" 'WARN' }
    $gw = if ($script:Net -and $script:Net.Gateway) { ' (probably http://' + $script:Net.Gateway + ')' } else { '' }
    $ipTxt = if ($d.Ip) { ' or the IP ' + $d.Ip } else { '' }
    $txt = "This device's MAC address is copied to your clipboard:`r`n" + $d.Mac + "`r`n`r`n" +
           "A PC cannot remove a device from your Wi-Fi. Only your router can.`r`n`r`n" +
           "1. Open your router's app, or its admin page" + $gw + ".`r`n" +
           "2. Find the list of connected devices and look for this MAC address" + $ipTxt + ".`r`n" +
           "3. Choose Block, Pause or Deny.`r`n`r`n"
    if ($d.Private) { $txt += "This device uses a private MAC, so the router may show it by name or as 'Unknown'.`r`n`r`n" }
    $txt += "Tip: changing your Wi-Fi password removes every unknown device at once."
    $dlg = [Form]::new()
    try {
        $dlg.Text = 'Block this device'
        $dlg.FormBorderStyle = 'FixedDialog'; $dlg.MaximizeBox = $false; $dlg.MinimizeBox = $false
        $dlg.StartPosition = 'CenterScreen'; $dlg.TopMost = $true; $dlg.ShowInTaskbar = $false
        $dlg.BackColor = $cBg; $dlg.ForeColor = $cText; $dlg.Font = [Font]::new('Segoe UI', 9)
        $dlg.ClientSize = [Size]::new((Px 400), (Px 300))
        $lb = [Label]::new()
        $lb.Location = [Point]::new((Px 16), (Px 14)); $lb.Size = [Size]::new((Px 368), (Px 230)); $lb.Text = $txt
        $dlg.Controls.Add($lb)
        $ok = [Button]::new()
        $ok.Text = 'OK'; $ok.Location = [Point]::new((Px 16), (Px 254)); $ok.Size = [Size]::new((Px 100), (Px 30))
        $ok.FlatStyle = 'Flat'; $ok.FlatAppearance.BorderSize = 0; $ok.BackColor = $cAccent; $ok.ForeColor = $cBg
        $ok.DialogResult = 'OK'
        $dlg.Controls.Add($ok); $dlg.AcceptButton = $ok; $dlg.CancelButton = $ok
        [void]$dlg.ShowDialog()
    } catch { Write-Log "Block dialog: $($_.Exception.Message)" 'ERROR' }
    finally { $dlg.Dispose() }
}

function Invoke-PopupAction {
    param($Spec, [string]$Id)
    Hide-Popup
    if ($Spec.Action -eq 'device') {
        $d = $Spec.Data
        if ($Id -eq 'mine') {
            if ($d.Fake) { Show-Toast 'That was a test alert' } else { Edit-DeviceName ([string]$d.Mac) }
        }
        elseif ($Id -eq 'block') { Show-BlockHelp $d }
    }
}

function Show-AlertPopup {
    param($d, [string]$Kind, [switch]$IgnoreCooldown)
    $title = if ($Kind -eq 'new') { 'New device on your Wi-Fi!' } else { 'Unknown device is back!' }
    $line1 = if ($d.Ip) { [string]$d.Ip } else { 'IP not known yet' }
    $line2 = if ($d.Host) { 'calls itself: ' + $d.Host } elseif ($d.Vendor) { 'reports: ' + $d.Vendor } else { 'did not announce a name' }
    $line3 = if ($d.Private) { 'private MAC address' } else { '' }
    $spec = @{
        Action = 'device'; Data = $d; Sound = 'new-device'; Ttl = 20
        Title = $title; TitleKind = 'warn'; Big = $null; Lines = @($line1, $line2, $line3)
        Caption = (Get-Caption $(if ($Kind -eq 'new') { 'new-device' } else { 'back' }))
        Buttons = @(@{ Id = 'mine'; Text = "It's mine"; Primary = $true }, @{ Id = 'block'; Text = 'Block...'; Primary = $false })
    }
    if ($IgnoreCooldown) { return (Show-PopupSpec $spec -IgnoreCooldown) }
    return (Show-PopupSpec $spec)
}

# ------------------------------------------------------------------ device list scrolling
$form.Add_MouseWheel({
    param($sender, $e)
    try {
        if (-not $Settings.expanded) { return }
        if (($e.Y / $S) -lt 346) { return }
        $max = [math]::Max(0, $script:DevSorted.Count - $DevRows)
        if ($max -eq 0) { return }
        $dir = if ($e.Delta -gt 0) { -1 } else { 1 }
        $script:DevScroll = [math]::Min($max, [math]::Max(0, $script:DevScroll + $dir))
        $form.Invalidate()
    } catch { Write-Log "MouseWheel: $($_.Exception.Message)" 'ERROR' }
})

# ------------------------------------------------------------------ hotkey
$form.Add_HotkeyPressed({
    try { Toggle-Widget } catch { Write-Log "Hotkey: $($_.Exception.Message)" 'ERROR' }
})

# ------------------------------------------------------------------ tray icon + menu
$bmp = [Bitmap]::new(32, 32)
$gi = [Graphics]::FromImage($bmp)
$gi.SmoothingMode = 'AntiAlias'
$gi.FillEllipse($bAccent, 1, 1, 30, 30)
$penW = [Pen]::new([Color]::FromArgb(18, 22, 29), 2.6); $penW.StartCap = 'Round'; $penW.EndCap = 'Round'
foreach ($r in 5, 9, 13) { $gi.DrawArc($penW, 16 - $r, 23 - $r, 2 * $r, 2 * $r, 225, 90) }
$gi.FillEllipse([SolidBrush]::new([Color]::FromArgb(18, 22, 29)), 14, 21, 4, 4)
$gi.Dispose()
$hIcon = $bmp.GetHicon()
$trayIcon = [Icon]::FromHandle($hIcon)

$tray = [NotifyIcon]::new()
$tray.Icon = $trayIcon
$tray.Text = 'Wi-Fi Guard'
$menu = [ContextMenuStrip]::new()
$miToggle = [ToolStripMenuItem]::new('Show / hide    Ctrl+Alt+W')
$miToggle.Add_Click({ try { Toggle-Widget } catch { Write-Log "Tray toggle: $($_.Exception.Message)" 'ERROR' } })
$miExpand = [ToolStripMenuItem]::new('Expand / collapse')
$miExpand.Add_Click({ try { if (-not $form.Visible) { $form.Show() }; Set-Expanded (-not $Settings.expanded) } catch { Write-Log "Tray expand: $($_.Exception.Message)" 'ERROR' } })
$miTest = [ToolStripMenuItem]::new('Test new-device alert')
$miTest.Add_Click({
    try {
        $fake = [pscustomobject]@{ Mac = 'da:a1:19:12:34:56'; Ip = '192.168.1.57'; Host = 'iPhone'; Vendor = ''; Private = $true; Fake = $true }
        [void](Show-AlertPopup $fake 'new' -IgnoreCooldown)
    } catch { Write-Log "Test alert: $($_.Exception.Message)" 'ERROR' }
})
$miSettings = [ToolStripMenuItem]::new('Settings...  (Part 7)')
$miSettings.Enabled = $false
$miExit = [ToolStripMenuItem]::new('Exit')
$miExit.Add_Click({ Exit-App })
[void]$menu.Items.Add($miToggle)
[void]$menu.Items.Add($miExpand)
[void]$menu.Items.Add($miTest)
[void]$menu.Items.Add($miSettings)
[void]$menu.Items.Add([ToolStripSeparator]::new())
[void]$menu.Items.Add($miExit)
$tray.ContextMenuStrip = $menu
$tray.Add_MouseUp({
    param($sender, $e)
    try { if ($e.Button -eq [MouseButtons]::Left) { Toggle-Widget } }
    catch { Write-Log "Tray click: $($_.Exception.Message)" 'ERROR' }
})
$tray.Visible = $true

# ------------------------------------------------------------------ start up / shut down
$form.Add_Shown({
    Write-Log ("Widget shown. corner={0} dpiScale={1:N2} hotkey={2}" -f $Settings.corner, $S, $form.HotkeyRegistered)
    if (-not $form.HotkeyRegistered) {
        $tray.ShowBalloonTip(5000, 'Wi-Fi Guard', 'Ctrl+Alt+W is already used by another app. Use the tray icon instead.', 'Warning')
        Write-Log 'Hotkey Ctrl+Alt+W could not be registered' 'WARN'
    }
})

$form.Add_FormClosing({
    try {
        $animTimer.Stop(); $toastTimer.Stop(); $dataTimer.Stop()
        $Shared.Stop = $true
        try { [void]$script:WorkerPs.BeginStop($null, $null) } catch { }
        try { [void]$script:DevWorkerPs.BeginStop($null, $null) } catch { }
        try { Hide-Popup; if ($script:Popup) { $script:Popup.Dispose() } } catch { }
        Save-Devices -Force
        $tray.Visible = $false
        $tray.Dispose()
        [void][WgNative]::DestroyIcon($hIcon)
    } catch { }
})

try {
    $sz = Get-SizePx
    $pt = Get-CornerPoint $Settings.corner (Get-TargetScreen) $sz.Width $sz.Height
    $form.SetBounds($pt.X, $pt.Y, $sz.Width, $sz.Height)
    Build-Hits
    Write-Log '--- Wi-Fi Guard starting (Part 4) ---'
    Initialize-Assets
    Update-Throughput
    Start-Worker
    Start-DevWorker
    $dataTimer.Start()
    [Application]::Run($form)
} catch {
    Write-Log ('Fatal: ' + $_.Exception.ToString()) 'ERROR'
    try { [void][MessageBox]::Show("Wi-Fi Guard hit a problem and has to close.`nDetails are in MonitorData\wifiguard.log", 'Wi-Fi Guard', 'OK', 'Error') } catch { }
} finally {
    try { $Shared.Stop = $true; $script:WorkerPs.Dispose(); $script:WorkerRs.Dispose() } catch { }
    try { $script:DevWorkerPs.Dispose(); $script:DevWorkerRs.Dispose() } catch { }
    try { $Mutex.ReleaseMutex() } catch { }
    $Mutex.Dispose()
    Write-Log '--- Wi-Fi Guard stopped ---'
}
