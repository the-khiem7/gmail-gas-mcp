# Registers ONE per-user scheduled task, gmail-gas-mcp-watchdog (task path \), that restarts the bridge when it died.
#   Trigger : at logon of the current user, and every 5 minutes without end
#   Action  : powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File <install folder>\start.ps1
# start.ps1 exits at once when port 3003 already listens, so a run while the bridge is up does nothing.
# The task runs as the current user, interactive logon, limited rights: no admin rights and no UAC prompt are needed.
# When Windows refuses to register it for a standard user, the script says so and stops; it never tries to elevate.
# Run with -DryRun first: it prints the exact task and writes nothing. Running it again changes nothing when the
# registered task already matches. Remove the task with scripts\uninstall.ps1 or
#   Unregister-ScheduledTask -TaskName gmail-gas-mcp-watchdog -Confirm:$false
param(
    [switch]$DryRun,
    [string]$ConfigDir,
    [string]$TaskName
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Common.psm1') -Force
if (-not $TaskName) { $TaskName = Get-WatchdogTaskName }
Assert-WatchdogTaskName $TaskName

$taskPath = '\'
$installDir = Get-GasHome $ConfigDir
$startPs1 = Join-Path $installDir 'start.ps1'
$mode = Get-ModeLabel -DryRun:$DryRun
$user = [Security.Principal.WindowsIdentity]::GetCurrent().Name
$psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$psArgs = "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$startPs1`""
$description = 'Restarts the gmail-gas-mcp bridge on 127.0.0.1:3003 when it is not running. start.ps1 does nothing while the port listens.'

$action = New-ScheduledTaskAction -Execute $psExe -Argument $psArgs
$tLogon = New-ScheduledTaskTrigger -AtLogOn -User $user
$tRepeat = New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Minutes 5)
$principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
$settings = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 5) `
    -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)
$desired = New-ScheduledTask -Action $action -Trigger @($tLogon, $tRepeat) -Principal $principal -Settings $settings -Description $description

function Get-TaskSignature {
    # Only the properties this script sets; the start boundary of the repeating trigger is left out on purpose.
    param($T)
    $trig = @($T.Triggers | ForEach-Object {
        $rep = ''
        if ($_.Repetition -and $_.Repetition.Interval) { $rep = [string]$_.Repetition.Interval }
        '{0}/{1}' -f $_.CimClass.CimClassName, $rep
    } | Sort-Object) -join ','
    $a = @($T.Actions)[0]
    $s = $T.Settings
    $p = $T.Principal
    (@(
        "exe=$($a.Execute)", "args=$($a.Arguments)", "triggers=$trig",
        "multi=$($s.MultipleInstances)", "limit=$($s.ExecutionTimeLimit)", "noBattery=$($s.DisallowStartIfOnBatteries)",
        "stopBattery=$($s.StopIfGoingOnBatteries)", "whenAvail=$($s.StartWhenAvailable)",
        "restartCount=$($s.RestartCount)", "restartInt=$($s.RestartInterval)",
        "user=$($p.UserId)", "logon=$($p.LogonType)", "run=$($p.RunLevel)"
    ) -join '|').ToLowerInvariant()
}

$existing = Get-ScheduledTask -TaskName $TaskName -TaskPath $taskPath -ErrorAction SilentlyContinue
$same = $existing -and ((Get-TaskSignature $existing) -ceq (Get-TaskSignature $desired))
$state = if ($same) { 'unchanged' } elseif ($existing) { 'will be updated' } else { 'will be created' }

Write-Host ("[{0}] scheduled task      : {1}{2} ({3})" -f $mode, $taskPath, $TaskName, $state)
Write-Host "  runs as          : $user, interactive logon, run level Limited (no admin rights)"
Write-Host "  trigger 1        : at logon of $user"
Write-Host "  trigger 2        : every 5 minutes, repeating without end"
Write-Host "  action           : $psExe $psArgs"
Write-Host '  settings         : multiple instances IgnoreNew, time limit 5 minutes, runs on battery and keeps running on battery,'
Write-Host '                     start when available after a missed run, restart 3 times at 1 minute intervals'
if (-not (Test-Path -LiteralPath $startPs1)) { Write-Host "  note             : $startPs1 does not exist yet. Run scripts\install-autostart.ps1 first" }
if ($DryRun) { exit 0 }
if ($same) { Write-Host 'nothing to change'; exit 0 }
if (-not (Test-Path -LiteralPath $startPs1)) { Write-Host "refusing to register a task for a missing $startPs1"; exit 1 }

try {
    $null = Register-ScheduledTask -TaskName $TaskName -TaskPath $taskPath -InputObject $desired -Force -ErrorAction Stop
} catch {
    Write-Host ("could not register the task ({0}). It needs no admin rights; if this account is barred from scheduling tasks, ask IT. Nothing was changed and no elevation was tried." -f $_.Exception.GetType().Name)
    exit 1
}
$check = Get-ScheduledTask -TaskName $TaskName -TaskPath $taskPath -ErrorAction SilentlyContinue
$match = [bool]$check -and ((Get-TaskSignature $check) -ceq (Get-TaskSignature $desired))
Write-Host ("task registered, readback match: {0}" -f $match)
if (-not $match) { exit 1 }
