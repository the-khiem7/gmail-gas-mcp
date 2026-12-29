# Stops the running bridge: the process listening on 127.0.0.1:3003 and, when it was started through uv, its uv parent.
# It refuses to stop a process it cannot show to be the bridge (server.pid matches, or the command line runs this
# repo's mcp-bridge\server.py) unless -Force is given, so another program that took the port is left alone.
# Run with -DryRun first: it prints what would be stopped and stops nothing.
# After stopping, start the bridge again with the generated start.ps1 (see INSTALL-GUIDE.md).
param(
    [switch]$DryRun,
    [switch]$Force,
    [string]$ConfigDir,
    [int]$Port = 3003
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Common.psm1') -Force

$dir = Get-GasHome $ConfigDir
$mode = Get-ModeLabel -DryRun:$DryRun
$pidFile = Join-Path $dir 'server.pid'
$listener = Get-BridgeListener $Port
if (-not $listener) {
    Write-Host "[$mode] nothing listens on 127.0.0.1:$Port"
    if (Test-Path -LiteralPath $pidFile) {
        Write-Host "[$mode] stale server.pid will be removed"
        if (-not $DryRun) { Remove-Item -LiteralPath $pidFile -Force }
    }
    exit 0
}

$recorded = Get-BridgePidFromFile $dir
$proc = Get-CimInstance Win32_Process -Filter "ProcessId=$($listener.Pid)"
$cmd = if ($proc -and $proc.CommandLine) { [string]$proc.CommandLine } else { '' }
$runsServer = $cmd -match 'server\.py'
$ours = ($recorded -eq $listener.Pid) -or $runsServer
Write-Host ("[{0}] listener: process {1} ({2}); server.pid matches: {3}; runs server.py: {4}" -f $mode, $listener.Pid, $listener.Name, ($recorded -eq $listener.Pid), $runsServer)
if (-not $ours -and -not $Force) {
    Write-Host 'refusing: this process is not shown to be the bridge. Check it yourself, or use -Force to stop it anyway'
    exit 2
}

$targets = New-Object Collections.Generic.List[int]
$targets.Add($listener.Pid)
if ($listener.ParentPid -gt 0) {
    $parent = Get-CimInstance Win32_Process -Filter "ProcessId=$($listener.ParentPid)" -ErrorAction SilentlyContinue
    if ($parent -and $parent.Name -ieq 'uv.exe') { $targets.Add([int]$parent.ProcessId) }
}
Write-Host ("[{0}] will stop process id(s): {1}" -f $mode, ($targets -join ', '))
if ($DryRun) { exit 0 }

# Stop the uv parent first so it cannot restart anything, then the server.
for ($i = $targets.Count - 1; $i -ge 0; $i--) { Stop-Process -Id $targets[$i] -Force -ErrorAction SilentlyContinue }
$deadline = (Get-Date).AddSeconds(10)
while ((Get-BridgeListener $Port) -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 300 }
if (Test-Path -LiteralPath $pidFile) { Remove-Item -LiteralPath $pidFile -Force }
if (Get-BridgeListener $Port) { Write-Host "FAIL: port $Port still has a listener"; exit 1 }
Write-Host "stopped: nothing listens on 127.0.0.1:$Port"
