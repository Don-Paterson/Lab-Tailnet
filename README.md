# Lab-Tailnet

RDP to lab VMs (A-GUI), and reach the other lab machines through them, over a dedicated,
locked-down Tailscale tailnet.

Lab VMs only need outbound internet, and this works behind CGNAT.
Tailscale dials out from both ends and relays through DERP when there is no direct path.

## How it is locked down

- Separate tailnet, not my main one.
- Lab VMs join with a **Reusable + Ephemeral** auth key tagged `tag:lab`; ephemeral nodes
  disappear when the lab is destroyed.
- The policy only lets *my devices* start connections: to `tag:lab` machines and to the
  lab subnets they advertise. Nothing allows `tag:lab` (or the lab subnets) to start a
  connection to my devices, so the lab can answer but never reach in.
- Traffic to the lab subnets is source-NATed by the lab VM, so lab machines only ever see
  the lab VM's own address.

```jsonc
{
  "tagOwners": { "tag:lab": ["autogroup:admin"] },

  // Lab VMs may advertise exactly these subnets; they are approved automatically.
  // Only list the lab's own ranges here.
  "autoApprovers": {
    "routes": { "10.1.1.0/24": ["tag:lab"] }
  },

  "grants": [
    // my devices -> lab VMs and the lab subnets they route
    { "src": ["autogroup:member"], "dst": ["tag:lab", "10.1.1.0/24"], "ip": ["*"] }
  ]
}
```

To route more lab subnets, add each one to `autoApprovers.routes`, to the grant's `dst`,
and to `TSROUTES` (below). Check first that none of them is already used on your own
machine (`ipconfig`): an overlapping range sends traffic to the wrong place.

## Use

**Lab VM (A-GUI)**: elevated PowerShell, then paste the auth key when prompted (it is not shown):

```powershell
irm https://raw.githubusercontent.com/Don-Paterson/Lab-Tailnet/main/Join-LabTailnet.ps1 | iex
```

Or double-click `Join-LabTailnet.cmd` (it asks for elevation itself).

The script installs Tailscale if needed, puts it on the PATH, joins the tailnet,
advertises the lab subnet and enables RDP. Optional settings, set before running:

| Setting | Effect |
|---|---|
| `$env:TSKEY='tskey-auth-...'` | skip the key prompt |
| `$env:TSHOST='a-gui-lab2'` | name for a second lab |
| `$env:TSROUTES='10.1.1.0/24,192.168.11.0/24'` | subnets to advertise (default `10.1.1.0/24`) |
| `$env:TSROUTES='none'` | do not advertise any subnet |
| `$env:TSRELAY='yes'` / `'no'` | install LabRelay afterwards without asking (by default it asks) |

**Your machine**: switch to the lab tailnet and connect:

```powershell
tailscale switch <lab-account>
tailscale ping a-gui-lab
mstsc /v:a-gui-lab
```

Machines on the advertised subnets are then reachable directly from your machine
(browser, SSH, management clients). On Windows, "Use Tailscale subnets" in the tray menu
must be ticked (it is by default).

## LabRelay (optional): run scripts on the lab VM from a shared folder

`Install-LabRelay.ps1` installs a small watcher on the lab VM. Any `.ps1` dropped into
`C:\LabRelay\in` (for example from your machine over the tailnet, via
`\\a-gui-lab\C$\LabRelay\in`) runs once; the result appears in `out\<name>.txt` and the
script is archived in `done`. Everything runs on the lab VM, never on the machine that
drops the files.

```powershell
irm https://raw.githubusercontent.com/Don-Paterson/Lab-Tailnet/main/Install-LabRelay.ps1 | iex
```

Or double-click `Install-LabRelay.cmd`. Per-script options, as comment lines near the top:
`# timeout: 900` (seconds, default 300) and `# shell: pwsh` (PowerShell 7 instead of 5.1).
Remove with `Unregister-ScheduledTask LabRelay -Confirm:$false`.

### Map the share on your machine

Run `Connect-LabShare.cmd` on your machine (a normal window, not elevated, or the drive won't show
in File Explorer). It checks the tailnet and TCP 445, stores the lab VM's own account in Credential
Manager for the lab VM's tailnet name, and maps `\\a-gui-lab\C$` as `L:`.

```powershell
.\Connect-LabShare.ps1 -LabHost a-gui-lab -User 'A-GUI\Admin'   # first time
.\Connect-LabShare.ps1                                         # later: uses the stored account
.\Connect-LabShare.ps1 -Disconnect
```

Use the lab VM's account (`<VMNAME>\<user>`). Without one, Windows sends your own login, and the
drive fails with *The user name or password is incorrect*. A new lab with the same tailnet name and
password reconnects by itself.

## RDP: local resources

The tailnet policy stops the lab starting connections to you, but an RDP session you open
can still carry data back: a shared clipboard or redirected local drives are readable from
the lab VM while you are connected. In the Remote Desktop client, under
*Show Options > Local Resources*, share only what you need, and don't redirect drives.

## Never commit the auth key

The key is passed at run time only. Generate it in the admin console:
Settings > Keys > Reusable, Ephemeral, tag `tag:lab`, max 90 days.
