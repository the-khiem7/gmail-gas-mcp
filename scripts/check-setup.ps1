# Read-only check of everything the setup needs. Prints one line per item: OK, WARN or FAIL, with a hint for each
# problem. It writes nothing and never prints a secret, the web app URL, an account name or a path inside config.json.
# Exit code 1 when any item is FAIL.
param(
    [string]$ConfigDir,
    [string]$ClaudeConfig,
    [string]$KiroConfig,
    [string]$StartupDir,
    [string]$WatchdogTaskName,
    [int]$Port = 3003
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Common.psm1') -Force

$dir = Get-GasHome $ConfigDir
if (-not $ClaudeConfig) { $ClaudeConfig = Join-Path $env:USERPROFILE '.claude.json' }
if (-not $KiroConfig) { $KiroConfig = Join-Path $env:USERPROFILE '.kiro\settings\mcp.json' }
if (-not $StartupDir) { $StartupDir = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\Startup' }
if (-not $WatchdogTaskName) { $WatchdogTaskName = Get-WatchdogTaskName }
Assert-WatchdogTaskName $WatchdogTaskName
$repoRoot = Split-Path -Parent $PSScriptRoot
$script:fail = 0

function Show {
    param([string]$State, [string]$Item, [string]$Detail = '')
    if ($State -eq 'FAIL') { $script:fail++ }
    Write-Host ("[{0,-4}] {1}{2}" -f $State, $Item, $(if ($Detail) { ": $Detail" } else { '' }))
}
function First-Line { param($Out) (@($Out) | Where-Object { $_ } | Select-Object -First 1 | Out-String).Trim() }

# --- tools
Show 'OK' 'Windows PowerShell' $PSVersionTable.PSVersion.ToString()
$uv = Get-Command uv -ErrorAction SilentlyContinue
if ($uv) { Show 'OK' 'uv' (First-Line (& uv --version 2>&1)) }
else { Show 'FAIL' 'uv' 'not on PATH. Install it for your user: winget install --scope user astral-sh.uv, then open a new terminal' }

$gcloud = $null
$g = Get-Command gcloud.cmd -ErrorAction SilentlyContinue
if ($g) { $gcloud = $g.Source }
elseif ($env:GCLOUD_PATH -and (Test-Path $env:GCLOUD_PATH)) { $gcloud = $env:GCLOUD_PATH }
else {
    $default = Join-Path $env:LOCALAPPDATA 'Google\google-cloud-sdk\bin\gcloud.cmd'
    if (Test-Path $default) { $gcloud = $default }
}
if ($gcloud) {
    $sdk = Split-Path -Parent (Split-Path -Parent $gcloud)
    $bundled = Join-Path $sdk 'platform\bundledpython\python.exe'
    if (-not $env:CLOUDSDK_PYTHON -and (Test-Path $bundled)) { $env:CLOUDSDK_PYTHON = $bundled }
    $ver = First-Line (& $gcloud --version 2>&1)
    Show 'OK' 'gcloud' $ver
    $tok = ''
    try { $tok = (& $gcloud auth print-access-token 2>$null | Out-String).Trim() } catch { $tok = '' }
    if ($tok.Length -gt 20) { Show 'OK' 'gcloud login' ("access token available, length {0}" -f $tok.Length) }
    else { Show 'FAIL' 'gcloud login' 'no access token. Run: gcloud auth login --enable-gdrive-access' }
    $tok = $null
} else {
    Show 'FAIL' 'gcloud' 'not found on PATH or in the per-user install folder. Install the Google Cloud SDK or set GCLOUD_PATH'
}

if (Get-Command node -ErrorAction SilentlyContinue) { Show 'OK' 'node' (First-Line (& node --version 2>&1)) }
else { Show 'WARN' 'node' 'not found. It is needed only to install clasp and deploy the Apps Script' }
if (Get-Command clasp -ErrorAction SilentlyContinue) {
    Show 'OK' 'clasp' (First-Line (& clasp --version 2>&1))
    if (Test-Path (Join-Path $env:USERPROFILE '.clasprc.json')) { Show 'OK' 'clasp login' 'credentials file present' }
    else { Show 'WARN' 'clasp login' 'not signed in. Run: clasp login' }
} else { Show 'WARN' 'clasp' 'not found. Install it with: npm i -g @google/clasp' }
if (Test-Path (Join-Path $repoRoot '.clasp.json')) { Show 'OK' 'Apps Script project' '.clasp.json present' }
else { Show 'WARN' 'Apps Script project' 'no .clasp.json yet. Run scripts\deploy-apps-script.ps1' }

# --- config
$cfg = Read-GasConfig $dir
if (-not $cfg.Exists) {
    Show 'FAIL' 'config.json' 'missing. Run scripts\setup-config.ps1 -GasUrl <web app URL>'
} else {
    if (Test-GasUrl $cfg.GasUrl) { Show 'OK' 'config gas_url' ("valid format, length {0}" -f $cfg.GasUrl.Length) }
    else { Show 'FAIL' 'config gas_url' 'missing or not a script.google.com /exec URL. Run scripts\setup-config.ps1 -GasUrl <web app URL>' }
    if ($cfg.Token.Length -ge 24) { Show 'OK' 'config http_token' ("length {0}" -f $cfg.Token.Length) }
    else { Show 'FAIL' 'config http_token' 'missing or shorter than 24 characters. Run scripts\setup-config.ps1' }
    if (Test-OwnerOnlyAcl $cfg.Path) { Show 'OK' 'config.json access' 'restricted to the current user' }
    else { Show 'FAIL' 'config.json access' 'other accounts can read it. Run scripts\setup-config.ps1 to restrict it' }
}

# --- autostart
foreach ($f in 'start.ps1', 'print-auth-header.ps1') {
    if (Test-Path (Join-Path $dir $f)) { Show 'OK' $f 'present' } else { Show 'FAIL' $f 'missing. Run scripts\install-autostart.ps1' }
}
# start.ps1 holds the folder of the bridge it launches. Read only that one assignment; print nothing else from the file.
$startFile = Join-Path $dir 'start.ps1'
if (Test-Path -LiteralPath $startFile) {
    $m = [regex]::Match((Read-GasText $startFile), '(?m)^\$bridgeDir = ''((?:[^'']|'''')*)''')
    if (-not $m.Success) { Show 'FAIL' 'start.ps1 bridge folder' 'no $bridgeDir line found. Run scripts\install-autostart.ps1' }
    else {
        $bridgeFolder = $m.Groups[1].Value.Replace("''", "'")
        if (-not (Test-Path -LiteralPath $bridgeFolder -PathType Container)) { Show 'FAIL' 'start.ps1 bridge folder' "$bridgeFolder does not exist (the repository moved or was deleted). Run scripts\install-autostart.ps1 from the current repository" }
        elseif (-not (Test-Path -LiteralPath (Join-Path $bridgeFolder 'server.py'))) { Show 'FAIL' 'start.ps1 bridge folder' "server.py is missing in $bridgeFolder. Run scripts\install-autostart.ps1 from the current repository" }
        else { Show 'OK' 'start.ps1 bridge folder' "$bridgeFolder (server.py present)" }
    }
}
if (Test-Path (Join-Path $StartupDir 'gmail-gas-mcp.lnk')) { Show 'OK' 'Startup shortcut' 'present' }
else { Show 'WARN' 'Startup shortcut' 'missing: the bridge will not start at logon. Run scripts\install-autostart.ps1' }
$wd = Get-ScheduledTask -TaskName $WatchdogTaskName -TaskPath '\' -ErrorAction SilentlyContinue
if ($wd) { Show 'OK' 'watchdog task' "\$WatchdogTaskName registered, state $($wd.State)" }
else { Show 'WARN' 'watchdog task' "\$WatchdogTaskName is not registered: a bridge that stops is not restarted until the next logon. Run scripts\install-watchdog.ps1" }

# --- bridge
$listener = Get-BridgeListener $Port
if (-not $listener) {
    Show 'FAIL' "bridge on port $Port" "nothing listens. Start it: powershell -NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $dir 'start.ps1')`", then read server.err.log and bridge.log in the config folder"
} else {
    $pidFile = Get-BridgePidFromFile $dir
    if ($pidFile -eq $listener.Pid) { Show 'OK' "bridge on port $Port" ("listening, process {0} ({1})" -f $listener.Pid, $listener.Name) }
    elseif ($pidFile -eq 0) { Show 'WARN' "bridge on port $Port" ("listening, process {0} ({1}), no server.pid: an older bridge or another program. Run scripts\stop-bridge.ps1, then start the bridge again" -f $listener.Pid, $listener.Name) }
    else { Show 'FAIL' "bridge on port $Port" ("listening, but process {0} is not the bridge recorded in server.pid. Another program owns the port" -f $listener.Pid) }
    try {
        Invoke-WebRequest -Uri "http://127.0.0.1:$Port/mcp" -Method Post -Body '{}' -ContentType 'application/json' -UseBasicParsing | Out-Null
        Show 'FAIL' 'bridge authentication' 'answered a request without a token'
    } catch {
        if ($_.Exception.Response -and [int]$_.Exception.Response.StatusCode -eq 401) { Show 'OK' 'bridge authentication' 'rejects a request without the token (401)' }
        else { Show 'FAIL' 'bridge authentication' 'unexpected answer: this is probably not the bridge' }
    }
}

# --- clients
function Get-Registered {
    param([string]$File, [string]$Agent)
    if (-not (Test-Path -LiteralPath $File)) { return $null }
    $t = Get-JsonMemberText (Read-GasText $File) @('mcpServers') 'gmail-gas'
    if (-not $t) { return $null }
    ConvertFrom-GasJson $t
}
try {
    $c = Get-Registered $ClaudeConfig 'claude'
    if ($c) {
        $helperOk = ($c['headersHelper'] -as [string]) -match 'print-auth-header\.ps1'
        if ($c['url'] -ceq "http://127.0.0.1:$Port/mcp" -and $helperOk) { Show 'OK' 'Claude Code entry' 'registered with headersHelper' }
        else { Show 'WARN' 'Claude Code entry' 'present but differs from what register.ps1 writes. Run scripts\register.ps1 -Agents claude' }
    } else { Show 'WARN' 'Claude Code entry' 'not registered. Run scripts\register.ps1 -Agents claude (skip this if you do not use Claude Code)' }
} catch { Show 'WARN' 'Claude Code entry' ('config could not be read (' + $_.Exception.GetType().Name + ')') }
try {
    $k = Get-Registered $KiroConfig 'kiro'
    if ($k) {
        $h = $k['headers']
        $tokenMatch = $false
        if ($h -is [System.Collections.IDictionary] -and $cfg.Token) { $tokenMatch = ($h['Authorization'] -ceq "Bearer $($cfg.Token)") }
        if ($tokenMatch -and $k['url'] -ceq "http://127.0.0.1:$Port/mcp") { Show 'OK' 'Kiro entry' 'registered, token matches config.json' }
        else { Show 'FAIL' 'Kiro entry' 'registered but the token or url does not match config.json. Run scripts\register.ps1 -Agents kiro' }
    } else { Show 'WARN' 'Kiro entry' 'not registered. Run scripts\register.ps1 -Agents kiro (skip this if you do not use Kiro)' }
} catch { Show 'WARN' 'Kiro entry' ('config could not be read (' + $_.Exception.GetType().Name + ')') }

if ($script:fail -gt 0) { Write-Host "$($script:fail) item(s) FAIL"; exit 1 }
Write-Host 'no FAIL items'
