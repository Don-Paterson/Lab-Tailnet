<#
.SYNOPSIS
    Join a lab VM (e.g. A-GUI) to the lab tailnet and enable RDP.

.DESCRIPTION
    Run on the lab VM from an elevated PowerShell (Windows PowerShell 5.1 or 7):

        irm https://raw.githubusercontent.com/Don-Paterson/Lab-Tailnet/main/Join-LabTailnet.ps1 | iex

    It prompts for the auth key without showing it (or set $env:TSKEY first to skip
    the prompt). The auth key is NEVER stored in this repo or on the VM.

    Steps:
      1. Installs Tailscale (latest MSI) if missing, and puts it on the system PATH
      2. Joins the tailnet as $env:TSHOST (default a-gui-lab), unattended, no accepted routes
      3. Advertises the lab subnet(s) in $env:TSROUTES (default 10.1.1.0/24) so your own
         devices can reach the other lab machines through this VM. 'none' turns it off.
      4. Enables Remote Desktop and its firewall rules (locale-independent)

    Use a Reusable + Ephemeral auth key tagged tag:lab, so the VM joins as a lab
    machine and drops out of the tailnet when the lab is destroyed. With the
    autoApprovers block from the README in the tailnet policy, the routes are
    approved automatically; otherwise approve them once in the admin console.

    Optional settings (set before running):
      $env:TSKEY    = 'tskey-auth-...'                 skip the key prompt
      $env:TSHOST   = 'a-gui-lab2'                     name for a second lab
      $env:TSROUTES = '10.1.1.0/24,192.168.11.0/24'    subnets to advertise, or 'none'
#>

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

function Write-Step([string]$Msg) { Write-Host "==> $Msg" -ForegroundColor Cyan }

$principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Run this from an elevated (Administrator) PowerShell.'
}

# ---------------------------------------------------------------- inputs
$authKey = $env:TSKEY
if (-not $authKey) {
    # Read without echo, so the key never appears on screen (or in a shared/recorded RDP session)
    $sec = Read-Host 'Tailscale auth key (tskey-auth-..., not shown)' -AsSecureString
    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec)
    try { $authKey = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
}
$authKey = "$authKey".Trim()
if ($authKey -notmatch '^tskey-auth-\S+-\S+$') {
    throw 'That does not look like a full auth key. It should be tskey-auth-<id>-<secret>, not just the key ID.'
}
$tsHost = if ($env:TSHOST) { $env:TSHOST } else { 'a-gui-lab' }

# Subnets to advertise: default is the lab management network. 'none' (or '') turns routing off.
$routeSpec = if ($null -ne $env:TSROUTES) { $env:TSROUTES } else { '10.1.1.0/24' }
$routes = @($routeSpec -split '[,; ]+' | Where-Object { $_ -and $_ -ne 'none' })
foreach ($r in $routes) {
    if ($r -notmatch '^\d{1,3}(\.\d{1,3}){3}/\d{1,2}$') { throw "TSROUTES: '$r' is not a subnet like 10.1.1.0/24" }
}

# ---------------------------------------------------------------- install Tailscale
$tsExe = Join-Path $env:ProgramFiles 'Tailscale\tailscale.exe'
if (Test-Path $tsExe) {
    Write-Step 'Tailscale already installed'
} else {
    $arch = @{ AMD64 = 'amd64'; ARM64 = 'arm64' }[$env:PROCESSOR_ARCHITECTURE]
    if (-not $arch) { $arch = 'x86' }
    $msi = Join-Path $env:TEMP 'tailscale.msi'
    Write-Step "Downloading Tailscale ($arch)"
    Invoke-WebRequest "https://pkgs.tailscale.com/stable/tailscale-setup-latest-$arch.msi" -OutFile $msi -UseBasicParsing
    Write-Step 'Installing Tailscale'
    $p = Start-Process msiexec.exe -ArgumentList "/i `"$msi`" /qn" -Wait -PassThru
    if ($p.ExitCode -notin 0, 3010) { throw "msiexec failed with exit code $($p.ExitCode)" }
}

# put tailscale.exe on the system PATH (new windows), and on this session's PATH
$tsDir = Split-Path $tsExe
$machinePath = [Environment]::GetEnvironmentVariable('Path', 'Machine')
if (($machinePath -split ';') -notcontains $tsDir) {
    [Environment]::SetEnvironmentVariable('Path', ($machinePath.TrimEnd(';') + ";$tsDir"), 'Machine')
    Write-Step 'Added Tailscale to the system PATH'
}
if (($env:Path -split ';') -notcontains $tsDir) { $env:Path = $env:Path.TrimEnd(';') + ";$tsDir" }

# wait for the service before talking to it
for ($i = 0; $i -lt 30; $i++) {
    $svc = Get-Service Tailscale -ErrorAction SilentlyContinue
    if ($svc -and $svc.Status -eq 'Running') { break }
    Start-Sleep 1
}

# ---------------------------------------------------------------- join
Write-Step "Joining tailnet as '$tsHost'"
$upArgs = @('up', '--reset', "--authkey=$authKey", "--hostname=$tsHost", '--unattended', '--accept-routes=false')
if ($routes) { $upArgs += "--advertise-routes=$($routes -join ',')" }
& $tsExe @upArgs
$upExit = $LASTEXITCODE
Remove-Variable authKey, upArgs; $env:TSKEY = $null
if ($upExit -ne 0) { throw "tailscale up failed (exit $upExit)" }

# ---------------------------------------------------------------- RDP
Write-Step 'Enabling Remote Desktop'
Set-ItemProperty 'HKLM:\System\CurrentControlSet\Control\Terminal Server' -Name fDenyTSConnections -Value 0
# '@FirewallAPI.dll,-28752' is the Remote Desktop rule group on any Windows language
Enable-NetFirewallRule -Group '@FirewallAPI.dll,-28752'

# ---------------------------------------------------------------- summary
$ip = (& $tsExe ip -4) | Select-Object -First 1
Write-Host ''
Write-Host "Joined the lab tailnet as $tsHost ($ip)" -ForegroundColor Green
Write-Host "From your machine:  tailscale ping $tsHost   /   mstsc /v:$tsHost"
if ($routes) {
    Write-Host "Advertising subnet routes: $($routes -join ', ')"
    Write-Host 'If they are not auto-approved by the tailnet policy, approve them once in the admin console:'
    Write-Host "  Machines > $tsHost > Edit route settings" -ForegroundColor Yellow
}
