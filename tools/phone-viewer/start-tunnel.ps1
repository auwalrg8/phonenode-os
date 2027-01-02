# PhoneNode OS: open the SSH tunnel to the test VM's umbrelOS UI and app ports.
# Run in PowerShell (right-click -> Run with PowerShell) and keep the window open.
# Uses the "phonenode-server" host alias from ~/.ssh/config (key auth).
# Everything is forwarded to 127.0.0.1 on the server: nothing is exposed publicly.
# Ports come from ports.txt next to this script (local:server per line).

$list = Join-Path $PSScriptRoot 'ports.txt'
$forwards = @()
foreach ($line in Get-Content $list) {
    $l = ($line -replace '#.*$', '').Trim()
    if ($l -match '^(\d+):(\d+)$') { $forwards += '-L'; $forwards += "$($Matches[1]):127.0.0.1:$($Matches[2])" }
}

Write-Host "PhoneNode test VM tunnel ($($forwards.Count / 2) ports)"
Write-Host "  umbrelOS:  http://localhost:8080"
Write-Host "Keep this window open. Close it (or Ctrl+C) to end the tunnel."
Write-Host "If an app doesn't open: close this window and run the script again (ports.txt may have new ports)."
Write-Host ""
Start-Process (Join-Path $PSScriptRoot 'index.html')
ssh -N -o ExitOnForwardFailure=no -o ServerAliveInterval=30 @forwards phonenode-server
Write-Host ""
Write-Host "Tunnel closed. Press Enter to exit."
[void](Read-Host)
