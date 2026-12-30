# Removes what the setup scripts installed on this machine:
#   the watchdog scheduled task (gmail-gas-mcp-watchdog, by exact name only), the running bridge, the Startup shortcut, the generated start.ps1 and print-auth-header.ps1, the logs,
#   config.json (unless -KeepConfig), and the gmail-gas entry of each agent named in -Agents (default claude,kiro).
# An agent config file is copied to <name>.bak-gmail-gas-<timestamp> first and only its gmail-gas entry is removed.
# It does not delete the backups, sign you out of gcloud or clasp, or touch Google: the closing lines list those steps.
# Run with -DryRun first: it prints what would be removed and removes nothing.
param(
    [string[]]$Agents = @('claude', 'kiro'),
    [switch]$KeepConfig,
    [switch]$DryRun,
    [string]$ConfigDir,
    [string]$ClaudeConfig,
    [string]$KiroConfig,
    [string]$StartupDir,
    [string]$WatchdogTaskName,
    [int]$Port = 3003
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Common.psm1') -Force

$wanted = @($Agents | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim().ToLowerInvariant() } | Where-Object { $_ } | Select-Object -Unique)
foreach ($a in $wanted) { if (@('claude', 'kiro') -cnotcontains $a) { Write-Host "unknown agent '$a': use claude or kiro"; exit 2 } }
$mode = Get-ModeLabel -DryRun:$DryRun
$dir = Get-GasHome $ConfigDir
if (-not $ClaudeConfig) { $ClaudeConfig = Join-Path $env:USERPROFILE '.claude.json' }
if (-not $KiroConfig) { $KiroConfig = Join-Path $env:USERPROFILE '.kiro\settings\mcp.json' }
if (-not $StartupDir) { $StartupDir = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\Startup' }
$backups = New-Object Collections.Generic.List[string]

# 0. the watchdog task, first: while it exists it would start the bridge again within 5 minutes.
# Only the task with this exact name is touched, never any other scheduled task.
if (-not $WatchdogTaskName) { $WatchdogTaskName = Get-WatchdogTaskName }
Assert-WatchdogTaskName $WatchdogTaskName
$watchdog = Get-ScheduledTask -TaskName $WatchdogTaskName -TaskPath '\' -ErrorAction SilentlyContinue
if ($watchdog) {
    Write-Host "[$mode] remove scheduled task: \$WatchdogTaskName"
    if (-not $DryRun) {
        Unregister-ScheduledTask -TaskName $WatchdogTaskName -TaskPath '\' -Confirm:$false
        $still = Get-ScheduledTask -TaskName $WatchdogTaskName -TaskPath '\' -ErrorAction SilentlyContinue
        Write-Host ("  task gone: {0}" -f (-not $still))
    }
} else { Write-Host "[$mode] scheduled task \${WatchdogTaskName}: not present" }

# 1. the bridge
$stopArgs = @{ ConfigDir = $dir; Port = $Port }
if ($DryRun) { $stopArgs.DryRun = $true }
& (Join-Path $PSScriptRoot 'stop-bridge.ps1') @stopArgs
if ($LASTEXITCODE -eq 2) { Write-Host 'the bridge was not stopped (see above); the files below are still removed' }

# 2. the Startup shortcut
$lnk = Join-Path $StartupDir 'gmail-gas-mcp.lnk'
if (Test-Path -LiteralPath $lnk) {
    Write-Host "[$mode] remove Startup shortcut: $lnk"
    if (-not $DryRun) { Remove-Item -LiteralPath $lnk -Force }
} else { Write-Host "[$mode] Startup shortcut: not present" }

# 3. the agent entries
function Remove-Entry {
    param([string]$Agent, [string]$File)
    if (-not (Test-Path -LiteralPath $File)) { Write-Host "[$mode] ${Agent}: $File not present"; return }
    $text = Read-GasText $File
    $edit = Remove-JsonMember -Text $text -Path @('mcpServers') -Key 'gmail-gas'
    if ($edit.Action -eq 'absent') { Write-Host "[$mode] ${Agent}: no gmail-gas entry in $File"; return }
    Write-Host "[$mode] ${Agent}: remove the gmail-gas entry from $File"
    if ($DryRun) { return }
    $b = Backup-GasFile $File
    $script:backups.Add($b)
    Write-Host "  backup: $b"
    $current = Read-GasText $File
    $edit = Remove-JsonMember -Text $current -Path @('mcpServers') -Key 'gmail-gas'
    $null = ConvertFrom-GasJson $edit.Text
    $r = Write-GasFile -Path $File -Text $edit.Text -OwnerOnly:($Agent -eq 'kiro')
    $gone = -not (Get-JsonMemberText (Read-GasText $File) @('mcpServers') 'gmail-gas')
    Write-Host ("  written ({0}), entry gone: {1}" -f $r.Action, $gone)
}
if ($wanted -ccontains 'claude') { Remove-Entry 'claude' $ClaudeConfig }
if ($wanted -ccontains 'kiro') { Remove-Entry 'kiro' $KiroConfig }

# 4. the install folder
$generated = @('start.ps1', 'print-auth-header.ps1', 'server.pid', 'server.log', 'server.out.log', 'server.err.log', 'bridge.log', 'bridge.log.1', 'bridge.log.2')
if (-not $KeepConfig) { $generated += 'config.json' }
foreach ($f in $generated) {
    $p = Join-Path $dir $f
    if (Test-Path -LiteralPath $p) {
        Write-Host "[$mode] remove $p"
        if (-not $DryRun) { Remove-Item -LiteralPath $p -Force }
    }
}
if ($KeepConfig) { Write-Host "[$mode] config.json kept" }
if (-not $DryRun -and (Test-Path -LiteralPath $dir) -and -not (Get-ChildItem -LiteralPath $dir -Force)) { Remove-Item -LiteralPath $dir -Force; Write-Host "removed empty folder $dir" }

# 5. what is left for you
Write-Host ''
Write-Host 'Left for you to do by hand:'
$leftover = @()
foreach ($f in @($ClaudeConfig, $KiroConfig)) {
    $parent = Split-Path -Parent $f
    if (Test-Path -LiteralPath $parent) { $leftover += @(Get-ChildItem -LiteralPath $parent -Filter ((Split-Path -Leaf $f) + '.bak-gmail-gas-*') -File -ErrorAction SilentlyContinue) }
}
Write-Host ("  - {0} backup file(s) named *.bak-gmail-gas-* next to the agent configs; the Kiro ones can hold the old token. Delete them when you no longer need them." -f $leftover.Count)
Write-Host '  - Apps Script: delete the deployment (Deploy > Manage deployments) or the whole script at script.google.com.'
Write-Host '  - Google access: gcloud auth revoke, and remove "Google Cloud SDK" and the script at https://myaccount.google.com/permissions.'
Write-Host '  - clasp: clasp logout; delete .clasp.json in the repository folder.'
Write-Host '  - Tools you installed for this (uv, Node.js, clasp, the Google Cloud SDK) are left in place.'
