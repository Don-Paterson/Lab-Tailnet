<#
.SYNOPSIS
    Install a file-drop script runner on a lab VM (e.g. A-GUI).

.DESCRIPTION
    Run on the lab VM from an elevated PowerShell:

        irm https://raw.githubusercontent.com/Don-Paterson/Lab-Tailnet/main/Install-LabRelay.ps1 | iex

    Creates C:\LabRelay\in, out, done and a scheduled task 'LabRelay' that runs as the
    signed-in user. Any .ps1 file dropped into 'in' (for example over the tailnet from
    \\<lab-vm>\C$\LabRelay\in) is run once, with a time limit; its output goes to
    out\<name>.txt and the script is archived in done\.

    Everything runs on the lab VM. Nothing is ever executed on the machine that drops
    the files. Only accounts that can write to C$ (administrators) can submit scripts.

    Script options, as comment lines anywhere in the first 10 lines of a dropped script:
        # timeout: 900        seconds before the script is stopped (default 300, max 7200)
        # shell: pwsh         run with PowerShell 7 instead of Windows PowerShell 5.1

    Run again to update. To remove: Unregister-ScheduledTask LabRelay -Confirm:$false
#>

$ErrorActionPreference = 'Stop'
$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Run this from an elevated (Administrator) PowerShell.'
}

$root = 'C:\LabRelay'
foreach ($d in 'in', 'out', 'done', 'run') { New-Item -ItemType Directory -Path (Join-Path $root $d) -Force | Out-Null }

$watcher = @'
# LabRelay watcher: runs .ps1 files dropped into C:\LabRelay\in. Installed by Install-LabRelay.ps1.
$ErrorActionPreference = 'Continue'
$root = 'C:\LabRelay'
$in = "$root\in"; $out = "$root\out"; $done = "$root\done"; $run = "$root\run"
$log = "$root\watcher.log"

function Log([string]$m) { Add-Content -Path $log -Value ("{0:yyyy-MM-dd HH:mm:ss}  {1}" -f (Get-Date), $m) }

# one watcher at a time
$created = $false
$mutex = New-Object System.Threading.Mutex($true, 'Global\LabRelayWatcher', [ref]$created)
if (-not $created) { exit 0 }

$ps5 = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
$pwsh = (Get-Command pwsh.exe -ErrorAction SilentlyContinue).Source
$seen = @{}                 # name -> "size|mtime" from the previous poll
$lastBeat = [datetime]::MinValue
Log "watcher started (pid $PID, user $env:USERNAME)"

while ($true) {
    if (((Get-Date) - $lastBeat).TotalSeconds -ge 30) {
        Set-Content -Path "$out\_heartbeat.txt" -Value ("{0:yyyy-MM-dd HH:mm:ss}  watcher alive, pid {1}" -f (Get-Date), $PID)
        $lastBeat = Get-Date
    }

    $files = @(Get-ChildItem -Path $in -Filter *.ps1 -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime)
    $now = @{}
    foreach ($f in $files) {
        $sig = "$($f.Length)|$($f.LastWriteTimeUtc.Ticks)"
        $now[$f.Name] = $sig
        # only take a file that has not changed since the last poll (fully written)
        if ($seen[$f.Name] -ne $sig) { continue }
        try { $s = [IO.File]::Open($f.FullName, 'Open', 'Read', 'None'); $s.Close() } catch { continue }

        $name = $f.BaseName
        $job = Join-Path $run $f.Name
        try { Move-Item -LiteralPath $f.FullName -Destination $job -Force } catch { Log "could not take $($f.Name): $_"; continue }
        $now.Remove($f.Name)

        $head = @(Get-Content -LiteralPath $job -TotalCount 10)
        $timeout = 300
        foreach ($l in $head) { if ($l -match '^\s*#\s*timeout:\s*(\d+)') { $timeout = [Math]::Min([int]$Matches[1], 7200) } }
        $exe = $ps5
        if (($head -match '^\s*#\s*shell:\s*pwsh') -and $pwsh) { $exe = $pwsh }

        $so = "$run\$name.stdout"; $se = "$run\$name.stderr"
        $t0 = Get-Date
        Log "start $($f.Name) (timeout ${timeout}s, $(Split-Path $exe -Leaf))"
        $p = Start-Process -FilePath $exe -ArgumentList '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', "`"$job`"" `
                 -WorkingDirectory $run -RedirectStandardOutput $so -RedirectStandardError $se -WindowStyle Hidden -PassThru
        $null = $p.Handle   # without this, Windows PowerShell never fills in ExitCode
        # wait in 20 s steps, so the heartbeat keeps showing the watcher is alive during long scripts
        $deadline = $t0.AddSeconds($timeout); $timedOut = $false
        while (-not $p.WaitForExit(20000)) {
            Set-Content -Path "$out\_heartbeat.txt" -Value ("{0:yyyy-MM-dd HH:mm:ss}  watcher alive, pid {1}, running {2}" -f (Get-Date), $PID, $f.Name)
            if ((Get-Date) -ge $deadline) { $timedOut = $true; break }
        }
        if ($timedOut) { try { & taskkill.exe /PID $p.Id /T /F | Out-Null } catch { } }
        $code = if ($timedOut) { 'timeout' } else { $p.ExitCode }
        $secs = [int]((Get-Date) - $t0).TotalSeconds

        $report = @(
            "script:   $($f.Name)"
            "started:  {0:yyyy-MM-dd HH:mm:ss}" -f $t0
            "duration: ${secs}s"
            "exit:     $code"
            '----- output -----'
            (Get-Content -LiteralPath $so -Raw -ErrorAction SilentlyContinue)
            '----- errors -----'
            (Get-Content -LiteralPath $se -Raw -ErrorAction SilentlyContinue)
        ) -join "`r`n"
        # write under a temporary name, then rename, so a reader never sees half a result
        $tmp = "$out\$name.txt.partial"
        Set-Content -Path $tmp -Value $report -Encoding UTF8
        Move-Item -LiteralPath $tmp -Destination "$out\$name.txt" -Force

        Move-Item -LiteralPath $job -Destination ("$done\{0:yyyyMMdd-HHmmss}-{1}" -f (Get-Date), $f.Name) -Force
        Remove-Item -LiteralPath $so, $se -Force -ErrorAction SilentlyContinue
        Log "done  $($f.Name) exit $code in ${secs}s"
    }
    $seen = $now
    Start-Sleep -Milliseconds 1500
}
'@
Set-Content -Path (Join-Path $root 'LabRelay-Watcher.ps1') -Value $watcher -Encoding UTF8

# scheduled task: as the signed-in user, at logon and now, restart if it stops
$user = "$env:USERDOMAIN\$env:USERNAME"
$ps5 = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
$action = New-ScheduledTaskAction -Execute $ps5 -Argument "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$root\LabRelay-Watcher.ps1`""
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $user
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero) `
                -RestartCount 99 -RestartInterval (New-TimeSpan -Minutes 1) -MultipleInstances IgnoreNew
$taskPrincipal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Highest
Stop-ScheduledTask -TaskName LabRelay -ErrorAction SilentlyContinue
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object CommandLine -like '*LabRelay-Watcher.ps1*' |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
Register-ScheduledTask -TaskName LabRelay -Action $action -Trigger $trigger -Settings $settings -Principal $taskPrincipal -Force | Out-Null
Start-ScheduledTask -TaskName LabRelay

Start-Sleep 3
$beat = Get-Content "$root\out\_heartbeat.txt" -ErrorAction SilentlyContinue
Write-Host ''
if ($beat) { Write-Host "LabRelay is running as ${user}: $beat" -ForegroundColor Green }
else { Write-Host 'LabRelay task registered, but no heartbeat yet. Check C:\LabRelay\watcher.log' -ForegroundColor Yellow }
Write-Host "Drop .ps1 files into $root\in (or \\$env:COMPUTERNAME\C$\LabRelay\in); results appear in $root\out."

# How to reach the share from your machine (the tailnet name is what resolves there, not the Windows name)
$tsName = $null
try {
    $tsExe = Join-Path $env:ProgramFiles 'Tailscale\tailscale.exe'
    if (Test-Path $tsExe) { $tsName = "$(((& $tsExe status --json) | ConvertFrom-Json).Self.DNSName)".Split('.')[0] }
} catch {}
if ($tsName) {
    Write-Host ''
    Write-Host 'From your machine (not elevated), map the share with this VM''s own account:'
    Write-Host "  net use L: \\$tsName\C$ /user:$env:USERDOMAIN\$env:USERNAME /persistent:yes" -ForegroundColor Yellow
    Write-Host '  or run Connect-LabShare.cmd, which also stores the password for reconnecting.'
}
