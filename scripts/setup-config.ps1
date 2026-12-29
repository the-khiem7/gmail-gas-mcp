# Creates or updates the bridge config file %LOCALAPPDATA%\gmail-gas-mcp\config.json:
#   gas_url     web app /exec URL (set when -GasUrl is given, kept otherwise)
#   http_token  bearer token for /mcp; generated when missing, replaced with -Rotate
# The file is restricted to the current user (inheritance removed). Values are never printed, only lengths and flags.
# Run with -DryRun first: it reads the current state, prints what would change and writes nothing.
# Running it again with the same arguments changes nothing.
param(
    [string]$GasUrl,
    [switch]$Rotate,
    [switch]$DryRun,
    [string]$ConfigDir
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Common.psm1') -Force

$dir = Get-GasHome $ConfigDir
$mode = Get-ModeLabel -DryRun:$DryRun
$cfg = Read-GasConfig $dir
Write-Host "[$mode] target: $($cfg.Path)"
if ($cfg.Exists) {
    Write-Host ("existing file: gas_url length {0}, http_token length {1}" -f $cfg.GasUrl.Length, $cfg.Token.Length)
} else {
    Write-Host 'existing file: none'
}

$newUrl = $cfg.GasUrl
if ($GasUrl) {
    if (-not (Test-GasUrl $GasUrl)) {
        Write-Host 'gas_url: rejected, expected https://script.google.com/macros/s/<deploymentId>/exec'
        exit 2
    }
    $newUrl = $GasUrl
}
$token = $cfg.Token
$tokenState = 'kept'
if (-not $token -or $Rotate) {
    $token = New-GasToken
    $tokenState = 'new'
}
Write-Host ("gas_url: length {0}{1}" -f $newUrl.Length, $(if ($newUrl -ceq $cfg.GasUrl) { ' (unchanged)' } else { ' (will change)' }))
Write-Host ("http_token: {0}, length {1}" -f $(if ($tokenState -eq 'new') { 'will be generated' } else { 'kept' }), $token.Length)
if (-not $newUrl) { Write-Host 'gas_url: still empty, pass -GasUrl <web app URL>' }

$same = $cfg.Exists -and ($newUrl -ceq $cfg.GasUrl) -and ($token -ceq $cfg.Token)
if ($same -and (Test-OwnerOnlyAcl $cfg.Path)) {
    Write-Host 'nothing to change: values and owner-only ACL already match'
    exit 0
}
Write-Host 'ACL: inheritance removed, full control for the current user only'
if ($DryRun) { exit 0 }

$text = ([ordered]@{ gas_url = $newUrl; http_token = $token } | ConvertTo-Json)
$r = Write-GasFile -Path $cfg.Path -Text $text -OwnerOnly
$back = Read-GasConfig $dir
Write-Host ("{0}. readback match: gas_url {1}, http_token {2}; owner-only ACL: {3}" -f $r.Action, ($back.GasUrl -ceq $newUrl), ($back.Token -ceq $token), $r.AclOk)
if (-not ($r.Match -and $r.AclOk)) { exit 1 }
if ($Rotate) { Write-Host 'token rotated: run stop-bridge.ps1, start the bridge again, then register.ps1 -Agents kiro (Claude Code reads the new token on its own)' }
