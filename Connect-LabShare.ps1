<#
.SYNOPSIS
    On your machine: map the lab VM's C$ share over the lab tailnet (e.g. as L:), with the password
    stored in Windows Credential Manager so the drive reconnects in later labs too.

.DESCRIPTION
    Run it NOT elevated: a drive mapped from an elevated window does not show in File Explorer.

        .\Connect-LabShare.ps1 -LabHost a-gui-lab -User 'A-GUI\Admin'
        .\Connect-LabShare.ps1 -Disconnect

    Why: without an account, Windows sends your own login (YOURPC\you) to the lab VM, which does not
    know it, and the drive fails with "The user name or password is incorrect". The lab VM's own
    account is stored once for the lab VM's tailnet name; a new lab with the same name and password
    then reconnects by itself.

    Checks first that the lab VM answers on the tailnet and on SMB (TCP 445), then maps the drive and
    shows the LabRelay heartbeat if LabRelay is installed.

    Settings can also come from environment variables: LABHOST, LABUSER, LABDRIVE.
#>
[CmdletBinding()]
param(
    [string]$LabHost = $(if ($env:LABHOST) { $env:LABHOST } else { 'a-gui-lab' }),
    [string]$User = $env:LABUSER,
    [string]$Drive = $(if ($env:LABDRIVE) { $env:LABDRIVE } else { 'L' }),
    [switch]$Disconnect
)

$Drive = $Drive.TrimEnd(':').ToUpper()
$unc = "\\$LabHost\C$"
function Say([string]$t, [string]$c = 'Gray') { Write-Host $t -ForegroundColor $c }

$me = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if ($me.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) -and (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System' -ErrorAction SilentlyContinue).EnableLUA -ne 0) {
    Say 'Note: this window is elevated. A drive mapped here does not show in File Explorer; run it from a normal window.' Yellow
}

if ($Disconnect) {
    & net.exe use "${Drive}:" /delete /y 2>&1 | Out-Null
    & net.exe use $unc /delete /y 2>&1 | Out-Null
    Say "${Drive}: disconnected (the stored password for $LabHost is kept; remove it with: cmdkey /delete:$LabHost)" Green
    return
}

# 1. tailnet
$ts = Get-Command tailscale.exe -ErrorAction SilentlyContinue
if (-not $ts) { $p = Join-Path $env:ProgramFiles 'Tailscale\tailscale.exe'; if (Test-Path $p) { $ts = Get-Item $p } }
if ($ts) {
    $out = & $ts.Source ping -c 1 --timeout 5s $LabHost 2>&1
    if ($LASTEXITCODE -ne 0) {
        Say "$LabHost does not answer on the tailnet:" Red
        Say "  $($out -join ' ')"
        Say '  Is this machine on the lab tailnet (tailscale switch), and has the lab VM joined?' Yellow
        return
    }
    Say "Tailnet: $(@($out)[-1])" Green
}

# 2. SMB
$tcp = New-Object Net.Sockets.TcpClient
try { $ok = $tcp.ConnectAsync($LabHost, 445).Wait(4000) -and $tcp.Connected } catch { $ok = $false } finally { $tcp.Close() }
if (-not $ok) { Say "$LabHost does not answer on TCP 445 (file sharing). Check the lab VM's firewall." Red; return }

# 3. account and password, stored for the tailnet name
$stored = (& cmdkey.exe /list:$LabHost) -match 'User:'
if (-not $User) {
    if ($stored) { $User = (($stored | Select-Object -First 1) -replace '^\s*User:\s*', '').Trim() }
    else { $User = Read-Host "Account on the lab VM (e.g. A-GUI\Admin)" }
}
$sec = Read-Host "Password for $User$(if ($stored) { ' (Enter = keep the stored one)' })" -AsSecureString
if ($sec.Length -gt 0) {
    $b = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec)
    try { $pw = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($b) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($b) }
    & cmdkey.exe /add:$LabHost /user:$User /pass:$pw | Out-Null
    Remove-Variable pw
} elseif (-not $stored) { Say 'No password given and none stored.' Red; return }

# 4. map: drop old connections to this host first (Windows allows only one account per server)
& net.exe use "${Drive}:" /delete /y 2>&1 | Out-Null
& net.exe use $unc /delete /y 2>&1 | Out-Null
$res = & net.exe use "${Drive}:" $unc /persistent:yes 2>&1
if ($LASTEXITCODE -ne 0) {
    Say "Mapping ${Drive}: failed:" Red
    Say "  $(($res | Where-Object { $_ }) -join ' ')"
    Say "  Check the account ($User) and password; for a local account use <VMNAME>\<user>, e.g. A-GUI\Admin." Yellow
    return
}
Say "${Drive}: = $unc (as $User)" Green

# 5. LabRelay
$beat = "${Drive}:\LabRelay\out\_heartbeat.txt"
if (Test-Path $beat) {
    $age = [int]((Get-Date) - (Get-Item $beat).LastWriteTime).TotalSeconds
    Say "LabRelay heartbeat ${age}s ago$(if ($age -gt 90) { ' - the watcher may not be running (it starts at logon)' })" $(if ($age -gt 90) { 'Yellow' } else { 'Green' })
} else { Say 'LabRelay is not installed on the lab VM (no C:\LabRelay\out\_heartbeat.txt).' Yellow }
