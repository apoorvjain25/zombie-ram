param(
    [switch]$Fix,
    [switch]$Undo,
    [switch]$Find,
    [switch]$AllDrivers,
    [switch]$Yes,
    [int]$Spawns = 200
)

$RawUrl = 'https://raw.githubusercontent.com/apoorvjain25/zombie-ram/main/zombie-ram.ps1'
$Cmd = if (-not $PSCommandPath) { "& ([scriptblock]::Create((irm $RawUrl)))" } elseif ((Split-Path $PSCommandPath) -eq (Get-Location).Path) { '.\zombie-ram.ps1' } else { "& '$PSCommandPath'" }

if (-not ('ZombieProbe' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class ZombieProbe {
  [DllImport("kernel32.dll")] static extern IntPtr OpenProcess(uint access, bool inherit, int pid);
  [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
  [DllImport("kernel32.dll")] static extern bool GetExitCodeProcess(IntPtr h, out uint code);
  public static bool IsDead(int pid) {
    IntPtr h = OpenProcess(0x1000, false, pid);
    if (h == IntPtr.Zero) return false;
    uint code;
    bool dead = GetExitCodeProcess(h, out code) && code != 259;
    CloseHandle(h);
    return dead;
  }
  public static int CountDead(int maxPid) {
    int n = 0;
    for (int pid = 8; pid <= maxPid; pid += 4) if (IsDead(pid)) n++;
    return n;
  }
}
'@
}

function Say([string]$Text, [string]$Color = 'Gray') { Write-Host $Text -ForegroundColor $Color }

function Test-ZombieLeak([int]$Count) {
    $ids = New-Object System.Collections.Generic.List[int]
    for ($i = 0; $i -lt $Count; $i++) {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = "$env:SystemRoot\System32\cmd.exe"
        $psi.Arguments = '/c exit'
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $p = [System.Diagnostics.Process]::Start($psi)
        $ids.Add($p.Id)
        $p.WaitForExit()
        $p.Dispose()
    }
    [GC]::Collect()
    [GC]::WaitForPendingFinalizers()
    Start-Sleep -Seconds 3
    $stuck = @($ids | Where-Object { [ZombieProbe]::IsDead($_) }).Count
    [pscustomobject]@{ Stuck = $stuck; Count = $Count; Pct = [math]::Round(100 * $stuck / $Count) }
}

function Format-Leak($r) { "{0} of {1} closed programs stayed stuck in memory ({2}%)" -f $r.Stuck, $r.Count, $r.Pct }

function Test-IsAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    (New-Object Security.Principal.WindowsPrincipal $id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-GraphicsAdapters {
    $controllers = @(Get-CimInstance Win32_VideoController)
    foreach ($dev in @(Get-PnpDevice -Class Display -PresentOnly -ErrorAction SilentlyContinue)) {
        $svc = (Get-PnpDeviceProperty -InstanceId $dev.InstanceId -KeyName DEVPKEY_Device_Service -ErrorAction SilentlyContinue).Data
        $file = $null
        if ($svc) { $file = (Get-CimInstance Win32_SystemDriver -Filter "Name='$svc'" -ErrorAction SilentlyContinue).PathName }
        $vc = $controllers | Where-Object { $_.PNPDeviceID -eq $dev.InstanceId } | Select-Object -First 1
        $problem = "$($dev.ConfigManagerErrorCode)"
        $amd = ($dev.InstanceId -match 'VEN_1002') -or ($file -match 'amdkmdag')
        [pscustomobject]@{
            Name          = $dev.FriendlyName
            InstanceId    = $dev.InstanceId
            Service       = $svc
            Disabled      = ($problem -eq 'CM_PROB_DISABLED') -or ($problem -eq '22')
            Enabled       = $dev.Status -eq 'OK'
            DrivesDisplay = [bool]($vc -and $vc.CurrentHorizontalResolution -gt 0)
            DriverVersion = $(if ($vc) { $vc.DriverVersion } else { '' })
            DriverFile    = $(if ($file) { Split-Path $file -Leaf } else { '' })
            IsAmd         = $amd
            IsAmdBuiltIn  = $amd -and ($dev.FriendlyName -notmatch '\bRX\b|\bPRO\b|FirePro|Radeon VII|Vega (56|64)|Frontier|Instinct')
        }
    }
}

function Get-IdleGpus($Adapters) {
    if (-not @($Adapters | Where-Object { $_.Enabled -and $_.DrivesDisplay })) { return @() }
    @($Adapters | Where-Object { $_.Enabled -and -not $_.DrivesDisplay })
}

function Show-Adapters($Adapters) {
    foreach ($a in $Adapters) {
        $state = if ($a.Disabled) { 'switched off' } elseif ($a.DrivesDisplay) { 'drives your monitor' } elseif ($a.Enabled) { 'on, no monitor' } else { 'not working' }
        Say ("  {0,-34} {1,-14} {2,-16} {3}" -f $a.Name, $a.DriverFile, $a.DriverVersion, $state)
    }
}

function Get-MemoryPicture {
    $mem = Get-CimInstance Win32_PerfFormattedData_PerfOS_Memory
    $os = Get-CimInstance Win32_OperatingSystem
    $total = [double]$os.TotalVisibleMemorySize * 1KB
    $used = $total - [double]$mem.AvailableBytes
    [pscustomobject]@{
        TotalGB  = [math]::Round($total / 1GB, 1)
        UsedGB   = [math]::Round($used / 1GB, 1)
        KernelGB = [math]::Round(([double]$mem.PoolNonpagedBytes + [double]$mem.PoolPagedBytes) / 1GB, 1)
        UptimeH  = [math]::Max([double]0.1, [math]::Round(((Get-Date) - $os.LastBootUpTime).TotalHours, 1))
    }
}

function Set-Device([string]$Id, [bool]$On) {
    $verb = if ($On) { '/enable-device' } else { '/disable-device' }
    $out = & pnputil.exe $verb $Id 2>&1
    if ($LASTEXITCODE -eq 0) { return $true }
    if ($LASTEXITCODE -eq 3010) { Say "  Windows will finish this change at the next Restart." Yellow; return $true }
    try {
        if ($On) { Enable-PnpDevice -InstanceId $Id -Confirm:$false -ErrorAction Stop } else { Disable-PnpDevice -InstanceId $Id -Confirm:$false -ErrorAction Stop }
        return $true
    } catch {
        Say "  Windows refused: $(($out | Out-String).Trim()) $($_.Exception.Message)" Red
        return $false
    }
}

function Confirm-Step([string]$Question) {
    if ($Yes) { return $true }
    (Read-Host "$Question (y/n)") -match '^(y|yes)$'
}

function Test-Elevated([string]$Switch) {
    if (Test-IsAdmin) { return $true }
    Say ""
    Say "This step changes a device, so it needs an admin window:" Yellow
    Say "  right-click PowerShell, choose 'Run as administrator', then run:" Yellow
    Say "  $Cmd $Switch" White
    return $false
}

function Invoke-Check {
    Say ""
    Say "zombie-ram: is Windows losing your RAM to programs that already closed?" Cyan
    Say ""
    Say "Starting $Spawns tiny programs and checking that each one really goes away..."
    $leak = Test-ZombieLeak $Spawns
    $color = if ($leak.Pct -ge 50) { 'Red' } elseif ($leak.Pct -ge 10) { 'Yellow' } else { 'Green' }
    Say ("  " + (Format-Leak $leak)) $color
    Say ""
    Say "Counting closed programs still stuck in memory (a few seconds)..."
    $dead = [ZombieProbe]::CountDead(16777216)
    $m = Get-MemoryPicture
    Say ("  at least {0:N0} stuck since the last restart {1} h ago (about {2:N0} per hour)" -f $dead, $m.UptimeH, [math]::Round($dead / $m.UptimeH))
    Say ("  RAM in use: {0} of {1} GB, of which Windows' own kernel memory is {2} GB (stuck programs pile up there)" -f $m.UsedGB, $m.TotalGB, $m.KernelGB)
    $tools = Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -match '^(claude|codex|cursor|windsurf|code|node|git|bash)$' } | Group-Object Name | Sort-Object Count -Descending
    if ($tools) { Say ("  Coding tools running now: " + (($tools | ForEach-Object { "$($_.Name) x$($_.Count)" }) -join ', ')) }
    Say ""
    Say "Graphics chips"
    $adapters = @(Get-GraphicsAdapters)
    Show-Adapters $adapters
    Say ""
    $idleBuiltIn = @(Get-IdleGpus $adapters | Where-Object { $_.IsAmdBuiltIn })
    $offAmd = @($adapters | Where-Object { $_.IsAmd -and $_.Disabled })
    $liveAmd = @($adapters | Where-Object { $_.IsAmd -and $_.Enabled })
    if ($leak.Pct -ge 50) {
        Say "Verdict: LEAKING. Every program your AI agent, terminal or editor starts stays in memory after it closes." Red
        if ($idleBuiltIn) {
            Say "Cause: the AMD graphics driver (amdkmdag.sys) on the graphics built into your processor, which your monitor does not even use." Yellow
            Say "Fix (admin PowerShell; undo any time with -Undo):" Yellow
            Say "  $Cmd -Fix" White
        } elseif ($liveAmd) {
            Say "Cause: most likely the AMD graphics driver (amdkmdag.sys). This chip is in use, so do not switch it off." Yellow
            Say "Fix: install the newest driver from amd.com/support (Windows Update often hands out an old one), then Restart." Yellow
            Say "To confirm the cause first (admin PowerShell): $Cmd -Find" Yellow
        } else {
            Say "This is not the known AMD bug. Find the driver responsible (admin PowerShell):" Yellow
            Say "  $Cmd -Find" White
        }
    } elseif ($leak.Pct -ge 10) {
        Say "Verdict: some programs got stuck. Run again with -Spawns 1000; if it repeats, run -Find in an admin PowerShell:" Yellow
        Say "  $Cmd -Spawns 1000" White
    } else {
        $extra = if ($offAmd) { " The AMD graphics chip is switched off, which is what stops it on PCs like this." } else { "" }
        Say ("Verdict: not leaking." + $extra) Green
    }
    if ($dead -ge 5000 -and $leak.Pct -lt 50) {
        Say ("{0:N0} programs from before are still stuck. Restart (not Shut down: Fast Startup keeps them) to get that RAM back." -f $dead) Yellow
    }
    Say ""
}

function Invoke-Fix {
    $adapters = @(Get-GraphicsAdapters)
    $targets = @(Get-IdleGpus $adapters | Where-Object { $_.IsAmdBuiltIn })
    Say ""
    Show-Adapters $adapters
    Say ""
    if (-not $targets) {
        if (@($adapters | Where-Object { $_.IsAmdBuiltIn -and $_.Disabled })) { Say "The AMD graphics built into your processor is already switched off. Nothing to do." Green; return }
        if (@($adapters | Where-Object { $_.IsAmd -and $_.DrivesDisplay })) { Say "Your monitor runs on the AMD chip, so switching it off would black out your screen. Update the AMD driver from amd.com/support instead, then Restart." Yellow; return }
        if (-not @($adapters | Where-Object { $_.Enabled -and $_.DrivesDisplay })) { Say "Could not tell which chip your monitor uses (common over Remote Desktop), so nothing is switched off. Run this on the PC itself." Yellow; return }
        if (@($adapters | Where-Object { $_.IsAmd -and $_.Enabled })) { Say "Your AMD chip is a separate graphics card, not the one built into the processor, so it stays on. Update its driver from amd.com/support, then Restart." Yellow; return }
        Say "No AMD graphics here. If the check shows a leak, find the driver responsible (admin PowerShell):" Yellow
        Say "  $Cmd -Find" White
        return
    }
    foreach ($t in $targets) { Say "Will switch off: $($t.Name), the graphics built into your processor (no monitor on it; your screen stays on the other card)" White }
    if (-not (Test-Elevated '-Fix')) { return }
    Say "Before:"
    $before = Test-ZombieLeak $Spawns
    Say ("  " + (Format-Leak $before))
    if (-not (Confirm-Step "Switch it off now?")) { Say "Nothing changed."; return }
    foreach ($t in $targets) { if (-not (Set-Device $t.InstanceId $false)) { return } }
    Start-Sleep -Seconds 3
    $after = Test-ZombieLeak $Spawns
    Say "After:"
    Say ("  " + (Format-Leak $after)) $(if ($after.Pct -lt 10) { 'Green' } else { 'Yellow' })
    if ($before.Pct -lt 10) {
        Say "Switched off. It was not leaking at this moment, so there is no before and after to show. Undo any time: $Cmd -Undo" Yellow
    } elseif ($after.Pct -lt 10) {
        Say "Fixed. Restart once (not Shut down) to free what already leaked. Undo any time: $Cmd -Undo" Green
    } else {
        Say "The chip is off but the leak is still there, so something else causes it. Undo with $Cmd -Undo, then run $Cmd -Find" Yellow
    }
}

function Invoke-Undo {
    $targets = @(Get-GraphicsAdapters | Where-Object { $_.IsAmd -and $_.Disabled })
    if (-not $targets) { Say "No switched-off AMD graphics chip found. Nothing to undo." Green; return }
    foreach ($t in $targets) { Say "Will switch back on: $($t.Name)" White }
    if (-not (Test-Elevated '-Undo')) { return }
    foreach ($t in $targets) { if (Set-Device $t.InstanceId $true) { Say "Switched back on: $($t.Name)" Green } }
}

function Get-DriverPath([string]$Raw) {
    $p = $Raw -replace '^\\\?\?\\', '' -replace '^\\SystemRoot', $env:SystemRoot
    if ($p -notmatch '^[A-Za-z]:') { $p = Join-Path $env:SystemRoot $p }
    $p
}

function Invoke-Find {
    if (-not (Test-Elevated '-Find')) { return }
    $base = Test-ZombieLeak $Spawns
    Say ""
    Say ("With everything on: " + (Format-Leak $base)) $(if ($base.Pct -ge 10) { 'Red' } else { 'Green' })
    if ($base.Pct -lt 10) { Say "Not leaking right now, so there is nothing to find." Green; return }
    $adapters = @(Get-GraphicsAdapters)
    foreach ($g in @(Get-IdleGpus $adapters)) {
        Say "Testing with $($g.Name) switched off for a moment (it has no monitor)..."
        if (-not (Set-Device $g.InstanceId $false)) { continue }
        Start-Sleep -Seconds 3
        $r = Test-ZombieLeak $Spawns
        $back = Set-Device $g.InstanceId $true
        if (-not $back) { Say "  Could not switch $($g.Name) back on. Turn it on in Device Manager (Display adapters, right-click, Enable device)." Red }
        Start-Sleep -Seconds 3
        Say ("  " + (Format-Leak $r))
        if ($r.Pct -lt 10) {
            Say ("FOUND IT: $($g.Name), driver $($g.DriverFile) $($g.DriverVersion)." + $(if ($back) { " It is back on now." } else { "" })) Red
            if ($g.IsAmdBuiltIn) { Say "Switch it off for good with: $Cmd -Fix" White }
            else { Say "Update that driver, or switch the device off in Device Manager since no monitor uses it." White }
            return
        }
    }
    if (-not $AllDrivers) {
        Say "No unused graphics chip is the cause. To also test other non-Microsoft drivers (each is stopped for a few seconds, then started again):" Yellow
        Say "  $Cmd -Find -AllDrivers" White
        return
    }
    $display = @($adapters | ForEach-Object { $_.Service })
    $drivers = @(Get-CimInstance Win32_SystemDriver -Filter "State='Running' AND AcceptStop=TRUE" | Where-Object { $display -notcontains $_.Name } | Where-Object {
        $sig = Get-AuthenticodeSignature (Get-DriverPath $_.PathName) -ErrorAction SilentlyContinue
        -not ($sig -and $sig.SignerCertificate -and $sig.SignerCertificate.Subject -match 'O=Microsoft Corporation')
    })
    if (-not $drivers) { Say "No non-Microsoft driver on this PC can be stopped while Windows runs. Next step: update graphics, chipset and antivirus drivers, then run the check again." Yellow; return }
    Say ("Will test {0} driver(s) one at a time: {1}" -f $drivers.Count, (($drivers | ForEach-Object { $_.Name }) -join ', '))
    if (-not (Confirm-Step "Go ahead?")) { return }
    foreach ($d in $drivers) {
        sc.exe stop $d.Name | Out-Null
        $deadline = (Get-Date).AddSeconds(8)
        while ((Get-Service $d.Name -ErrorAction SilentlyContinue).Status -ne 'Stopped' -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 300 }
        if ((Get-Service $d.Name -ErrorAction SilentlyContinue).Status -ne 'Stopped') {
            Say "  $($d.Name): would not stop, skipped"
            sc.exe start $d.Name | Out-Null
            continue
        }
        $r = Test-ZombieLeak $Spawns
        sc.exe start $d.Name | Out-Null
        Start-Sleep -Seconds 2
        $running = (Get-Service $d.Name -ErrorAction SilentlyContinue).Status -eq 'Running'
        if (-not $running) { Say "  $($d.Name) did not start again by itself. A Restart brings it back." Yellow }
        Say ("  without {0}: {1}" -f $d.Name, (Format-Leak $r))
        if ($r.Pct -lt 10) { Say ("FOUND IT: $($d.Name) ($(Split-Path (Get-DriverPath $d.PathName) -Leaf))." + $(if ($running) { " It is running again now." } else { "" }) + " Update or uninstall the software it came with.") Red; return }
    }
    Say "None of the stoppable drivers is the cause. The culprit is a driver Windows will not stop live: update graphics, chipset and antivirus drivers, then run the check again." Yellow
}

if ($Undo) { Invoke-Undo }
elseif ($Fix) { Invoke-Fix }
elseif ($Find) { Invoke-Find }
else { Invoke-Check }
