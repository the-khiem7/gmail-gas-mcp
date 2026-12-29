# Installs the per-user autostart of the shared bridge. Writes three things:
#   %LOCALAPPDATA%\gmail-gas-mcp\start.ps1               starts the bridge on 127.0.0.1:3003 (does nothing when the port already listens)
#   %LOCALAPPDATA%\gmail-gas-mcp\print-auth-header.ps1   prints the Authorization header JSON for the Claude Code headersHelper
#   <Startup folder>\gmail-gas-mcp.lnk                   runs start.ps1 hidden at logon
# Run with -DryRun first: it prints the targets and writes nothing. No admin rights are needed.
# Running it again changes nothing when the files and the shortcut already match.
param(
    [switch]$DryRun,
    [string]$ConfigDir,
    [string]$StartupDir
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Common.psm1') -Force

$bridgeDir = Join-Path (Split-Path -Parent $PSScriptRoot) 'mcp-bridge'
if (-not (Test-Path (Join-Path $bridgeDir 'server.py'))) { throw "mcp-bridge\server.py not found under $bridgeDir" }
$installDir = Get-GasHome $ConfigDir
$startPs1 = Join-Path $installDir 'start.ps1'
$headerPs1 = Join-Path $installDir 'print-auth-header.ps1'
if (-not $StartupDir) { $StartupDir = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\Startup' }
$lnk = Join-Path $StartupDir 'gmail-gas-mcp.lnk'
$mode = Get-ModeLabel -DryRun:$DryRun

$launcher = @'
# Starts one shared Gmail MCP bridge (streamable HTTP) on 127.0.0.1:3003 for every agent session on this machine.
# One long-lived process replaces a process chain per session, which Windows Defender had to scan at every start.
# The bridge reads its secrets from config.json next to this script; nothing is printed or logged.
$ErrorActionPreference = 'Stop'
$port = 3003
$bridgeDir = '@@BRIDGE_DIR@@'
$log = Join-Path $PSScriptRoot 'server.log'
$stamp = Get-Date -Format s

if (Get-NetTCPConnection -LocalAddress 127.0.0.1 -LocalPort $port -State Listen -ErrorAction SilentlyContinue) {
    Add-Content $log "$stamp port $port already listening, not started"
    exit 0
}
$configFile = Join-Path $PSScriptRoot 'config.json'
if (-not (Test-Path $configFile)) { Add-Content $log "$stamp config.json missing, not started"; exit 1 }
$env:GMAIL_GAS_CONFIG = $configFile
$env:GMAIL_MCP_PORT = "$port"

$uv = (Get-Command uv -ErrorAction SilentlyContinue).Source
if (-not $uv) { Add-Content $log "$stamp uv not found, not started"; exit 1 }

Add-Content $log "$stamp starting on 127.0.0.1:$port"
# Start-Process with redirects: in Windows PowerShell 5.1 a native command's stderr under ErrorActionPreference=Stop aborts the script.
Start-Process -FilePath $uv -ArgumentList @('run', '--project', "`"$bridgeDir`"", 'python', "`"$bridgeDir\server.py`"") -WindowStyle Hidden `
    -RedirectStandardOutput (Join-Path $PSScriptRoot 'server.out.log') -RedirectStandardError (Join-Path $PSScriptRoot 'server.err.log')
'@.Replace('@@BRIDGE_DIR@@', $bridgeDir.Replace("'", "''"))

$header = @'
# Prints {"Authorization":"Bearer <token>"} for the Claude Code headersHelper. Reads config.json; prints nothing else.
$cfg = Get-Content (Join-Path $PSScriptRoot 'config.json') -Raw | ConvertFrom-Json
@{ Authorization = "Bearer $($cfg.http_token)" } | ConvertTo-Json -Compress
'@

$shortcutArgs = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$startPs1`""
$shortcutTarget = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

function Test-Same {
    param([string]$Path, [string]$Text)
    (Test-Path -LiteralPath $Path) -and ((Read-GasText $Path) -ceq $Text)
}
$startSame = Test-Same $startPs1 $launcher
$headerSame = Test-Same $headerPs1 $header
$lnkSame = $false
if (Test-Path -LiteralPath $lnk) {
    $existing = (New-Object -ComObject WScript.Shell).CreateShortcut($lnk)
    $lnkSame = ($existing.TargetPath -ieq $shortcutTarget) -and ($existing.Arguments -ceq $shortcutArgs)
}

Write-Host ("[{0}] start script        : {1} ({2})" -f $mode, $startPs1, $(if ($startSame) { 'unchanged' } else { 'will be written' }))
Write-Host ("[{0}] auth header helper  : {1} ({2})" -f $mode, $headerPs1, $(if ($headerSame) { 'unchanged' } else { 'will be written' }))
Write-Host ("[{0}] startup shortcut    : {1} ({2})" -f $mode, $lnk, $(if ($lnkSame) { 'unchanged' } else { 'will be written' }))
Write-Host "bridge folder: $bridgeDir"
if ($DryRun) { exit 0 }

$r1 = Write-GasFile -Path $startPs1 -Text $launcher -Bom
$r2 = Write-GasFile -Path $headerPs1 -Text $header -Bom
if (-not $lnkSame) {
    New-Item -ItemType Directory -Force $StartupDir | Out-Null
    $s = (New-Object -ComObject WScript.Shell).CreateShortcut($lnk)
    $s.TargetPath = $shortcutTarget
    $s.Arguments = $shortcutArgs
    $s.WindowStyle = 7
    $s.Save()
}
$check = (New-Object -ComObject WScript.Shell).CreateShortcut($lnk)
$lnkOk = ($check.TargetPath -ieq $shortcutTarget) -and ($check.Arguments -ceq $shortcutArgs)
Write-Host ("start script: {0}, match {1}; auth header helper: {2}, match {3}; shortcut match: {4}" -f $r1.Action, $r1.Match, $r2.Action, $r2.Match, $lnkOk)
if (-not ($r1.Match -and $r2.Match -and $lnkOk)) { exit 1 }
