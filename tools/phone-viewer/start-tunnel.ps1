# PhoneNode OS: open the SSH tunnel to the test VM's umbrelOS UI and app ports.
# Run in PowerShell (right-click -> Run with PowerShell) and keep the window open.
# Uses the "phonenode-server" host alias from ~/.ssh/config (key auth).
# Everything is forwarded to 127.0.0.1 on the server: nothing is exposed publicly.
# Port list: docs/build/02-phone-variant.md (T2.9). Local 8085 maps to the server's 18085 (Gitea).

$ports = 8080,2000,2100,2101,2102,2105,3006,3003,3007,3001,3000,2019,8081,2283,8096,32400,8123,8082,8095,8089,8384,8240,8385,9000,7421,4422,8087,5678,2876,9091,8094,4533,13378,8091,4848,1880,3030,9925,27829,7017,5007,8786,2349,7575,5056,4498,8088,8008,8989,7878,9696
$forwards = @($ports | ForEach-Object { '-L'; "${_}:127.0.0.1:$_" }) + @('-L', '8085:127.0.0.1:18085')

Write-Host "PhoneNode test VM tunnel"
Write-Host "  umbrelOS:  http://localhost:8080"
Write-Host "  launcher:  $PSScriptRoot\index.html"
Write-Host "Keep this window open. Close it (or Ctrl+C) to end the tunnel."
Write-Host ""
Start-Process (Join-Path $PSScriptRoot 'index.html')
ssh -N -o ExitOnForwardFailure=no -o ServerAliveInterval=30 @forwards phonenode-server
Write-Host ""
Write-Host "Tunnel closed. Press Enter to exit."
[void](Read-Host)
