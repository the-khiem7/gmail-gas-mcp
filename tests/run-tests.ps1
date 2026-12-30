# Tests for the setup scripts. Everything runs against a temporary folder: no real config, agent file, Startup
# shortcut or Google account is touched, and no secret is printed. A bridge is started on a spare port with a dummy
# web app URL, so the steps that need Google are expected to fail.
#   powershell -NoProfile -ExecutionPolicy Bypass -File tests\run-tests.ps1
param([int]$TestPort = 3913)
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$scripts = Join-Path $repo 'scripts'
Import-Module (Join-Path $scripts 'Common.psm1') -Force

$work = Join-Path ([IO.Path]::GetTempPath()) ('gmail-gas-tests-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force $work | Out-Null
$pass = 0
$fail = 0
$proc = $null
function Check {
    param([string]$Name, [bool]$Condition)
    if ($Condition) { $script:pass++; Write-Host "PASS $Name" } else { $script:fail++; Write-Host "FAIL $Name" }
}
function Run-Script {
    param([string]$Script, [string[]]$Arguments = @())
    $old = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $Script @Arguments 2>&1 | ForEach-Object { "$_" }
    $code = $LASTEXITCODE
    $ErrorActionPreference = $old
    [pscustomobject]@{ Output = ($out -join "`n"); Code = $code }
}
function Hash { param([string]$Path) (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash }

try {
    # ------------------------------------------------------------ JSON member editing
    $v = [ordered]@{ type = 'http'; url = 'http://127.0.0.1:3003/mcp' }
    $docs = @(
        "{}",
        "{`n  `"a`": 1,`n  `"b`": {`"x`": [1, 2, {`"y`": `"z}`"}]}`n}`n",
        "{`r`n  `"mcpServers`": {`r`n    `"other`": {`"url`": `"u`"}`r`n  },`r`n  `"z`": true`r`n}",
        "{`n  `"mcpServers`": {}`n}",
        '{"a":1,"mcpServers":{"o":{"u":"1"}}}',
        "{`n  `"projects`": {`"C:\\x`": 1, `"c:\\x`": 2},`n  `"mcpServers`": {}`n}"
    )
    $i = 0
    foreach ($d in $docs) {
        $i++
        $add = Set-JsonMember -Text $d -Path @('mcpServers') -Key 'gmail-gas' -Value $v
        $valid = $true
        try { $null = ConvertFrom-GasJson $add.Text } catch { $valid = $false }
        $again = Set-JsonMember -Text $add.Text -Path @('mcpServers') -Key 'gmail-gas' -Value $v
        $changed = [ordered]@{ type = 'http'; url = 'http://127.0.0.1:9999/mcp' }
        $upd = Set-JsonMember -Text $add.Text -Path @('mcpServers') -Key 'gmail-gas' -Value $changed
        $rem = Remove-JsonMember -Text $upd.Text -Path @('mcpServers') -Key 'gmail-gas'
        $remValid = $true
        try { $null = ConvertFrom-GasJson $rem.Text } catch { $remValid = $false }
        Check "json doc $i : add gives valid JSON" ($valid -and $add.Action -eq 'add')
        Check "json doc $i : adding again is unchanged" ($again.Action -eq 'unchanged' -and $again.Text -ceq $add.Text)
        Check "json doc $i : update then remove gives valid JSON" ($upd.Action -eq 'update' -and $remValid -and $rem.Action -eq 'remove')
        if ($i -ge 3) { Check "json doc $i : add then remove restores the original text" ($rem.Text -ceq $d) }
    }
    $big = "{`n  `"keep`": `"unicode \u00e9 ' &`",`n  `"mcpServers`": {`n    `"other`": {`"url`": `"u`"}`n  }`n}`n"
    $edited = (Set-JsonMember -Text $big -Path @('mcpServers') -Key 'gmail-gas' -Value $v).Text
    $cut = $big.IndexOf('}', $big.IndexOf('"other"')) + 1
    Check 'json: text up to the end of the previous member is byte for byte unchanged' ($edited.Substring(0, $cut) -ceq $big.Substring(0, $cut))

    # ------------------------------------------------------------ setup-config
    $cfgDir = Join-Path $work 'cfg'
    $url = 'https://script.google.com/macros/s/TESTDEPLOYMENTID0123456789/exec'
    $r = Run-Script "$scripts\setup-config.ps1" @('-DryRun', '-GasUrl', $url, '-ConfigDir', $cfgDir)
    Check 'setup-config -DryRun writes nothing' ($r.Code -eq 0 -and -not (Test-Path (Join-Path $cfgDir 'config.json')) -and $r.Output -match 'DRY RUN')
    $r = Run-Script "$scripts\setup-config.ps1" @('-GasUrl', 'http://evil/exec', '-ConfigDir', $cfgDir)
    Check 'setup-config rejects a malformed URL' ($r.Code -eq 2)
    $r = Run-Script "$scripts\setup-config.ps1" @('-GasUrl', $url, '-ConfigDir', $cfgDir)
    $c1 = Read-GasConfig $cfgDir
    Check 'setup-config creates config.json with a 64 character token' ($r.Code -eq 0 -and $c1.Token.Length -eq 64 -and $c1.GasUrl -ceq $url)
    Check 'setup-config readback matches and ACL is owner-only' ($r.Output -match 'readback match: gas_url True, http_token True' -and (Test-OwnerOnlyAcl $c1.Path))
    Check 'setup-config never prints the token or the URL' (-not $r.Output.Contains($c1.Token) -and -not $r.Output.Contains('TESTDEPLOYMENTID'))
    $h1 = Hash $c1.Path
    $r = Run-Script "$scripts\setup-config.ps1" @('-GasUrl', $url, '-ConfigDir', $cfgDir)
    Check 'setup-config rerun changes nothing' ($r.Code -eq 0 -and $r.Output -match 'nothing to change' -and (Hash $c1.Path) -eq $h1)
    $r = Run-Script "$scripts\setup-config.ps1" @('-Rotate', '-ConfigDir', $cfgDir)
    $c2 = Read-GasConfig $cfgDir
    Check 'setup-config -Rotate replaces only the token' ($c2.Token -cne $c1.Token -and $c2.Token.Length -eq 64 -and $c2.GasUrl -ceq $url -and -not $r.Output.Contains($c2.Token))

    # ------------------------------------------------------------ install-autostart
    $startup = Join-Path $work 'startup'
    $r = Run-Script "$scripts\install-autostart.ps1" @('-DryRun', '-ConfigDir', $cfgDir, '-StartupDir', $startup)
    Check 'install-autostart -DryRun writes nothing' ($r.Code -eq 0 -and -not (Test-Path (Join-Path $cfgDir 'start.ps1')) -and -not (Test-Path $startup))
    $r = Run-Script "$scripts\install-autostart.ps1" @('-ConfigDir', $cfgDir, '-StartupDir', $startup)
    Check 'install-autostart writes the scripts and the shortcut' ($r.Code -eq 0 -and (Test-Path (Join-Path $cfgDir 'start.ps1')) -and (Test-Path (Join-Path $cfgDir 'print-auth-header.ps1')) -and (Test-Path (Join-Path $startup 'gmail-gas-mcp.lnk')))
    $hs = Hash (Join-Path $cfgDir 'start.ps1')
    $r = Run-Script "$scripts\install-autostart.ps1" @('-ConfigDir', $cfgDir, '-StartupDir', $startup)
    Check 'install-autostart rerun changes nothing' ($r.Output -match 'start script: unchanged' -and (Hash (Join-Path $cfgDir 'start.ps1')) -eq $hs)
    $hdr = Run-Script (Join-Path $cfgDir 'print-auth-header.ps1')
    $parsedHdr = $null
    try { $parsedHdr = $hdr.Output | ConvertFrom-Json } catch { }
    Check 'print-auth-header prints the Authorization header JSON' ($parsedHdr -and $parsedHdr.Authorization -ceq "Bearer $($c2.Token)")

    # ------------------------------------------------------------ install-watchdog (dry run only: a test never registers a task)
    $testTask = 'gmail-gas-mcp-watchdog-test'
    $r = Run-Script "$scripts\install-watchdog.ps1" @('-DryRun', '-ConfigDir', $cfgDir, '-TaskName', $testTask)
    Check 'install-watchdog -DryRun prints task, trigger, action and settings' ($r.Code -eq 0 -and $r.Output -match 'DRY RUN' -and $r.Output -match "\\$testTask" -and $r.Output -match 'every 5 minutes' -and $r.Output -match 'start\.ps1' -and $r.Output -match 'IgnoreNew' -and $r.Output -match 'Limited')
    Check 'install-watchdog -DryRun registers nothing' (-not (Get-ScheduledTask -TaskName $testTask -ErrorAction SilentlyContinue))
    Check 'install-watchdog action is conhost --headless with the full powershell.exe path' ($r.Output -match 'action\s+: \S*System32\\conhost\.exe --headless "\S*WindowsPowerShell\\v1\.0\\powershell\.exe" -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "[^"]*start\.ps1"')
    $r = Run-Script "$scripts\install-watchdog.ps1" @('-DryRun', '-ConfigDir', $cfgDir, '-TaskName', $testTask, '-ConhostPath', (Join-Path $cfgDir 'no-such-conhost.exe'))
    Check 'install-watchdog stops clearly when conhost.exe is missing' ($r.Code -ne 0 -and $r.Output -match 'conhost\.exe not found' -and $r.Output -notmatch 'DRY RUN')
    $r = Run-Script "$scripts\install-watchdog.ps1" @('-DryRun', '-TaskName', 'Some Other Task')
    Check 'install-watchdog refuses a task name that is not a watchdog name' ($r.Code -ne 0 -and $r.Output -notmatch 'DRY RUN')
    # task signature: the principal user compares equal as DOMAIN\user and as the bare name, nothing else is loosened
    function New-FakeTask {
        param([string]$User, [string]$Run = 'Limited')
        [pscustomobject]@{
            Triggers  = @([pscustomobject]@{ CimClass = [pscustomobject]@{ CimClassName = 'MSFT_TaskLogonTrigger' }; Repetition = $null })
            Actions   = @([pscustomobject]@{ Execute = 'powershell.exe'; Arguments = '-File x' })
            Settings  = [pscustomobject]@{ MultipleInstances = 'IgnoreNew'; ExecutionTimeLimit = 'PT5M'; DisallowStartIfOnBatteries = $false; StopIfGoingOnBatteries = $false; StartWhenAvailable = $true; RestartCount = 3; RestartInterval = 'PT1M' }
            Principal = [pscustomobject]@{ UserId = $User; LogonType = 'Interactive'; RunLevel = $Run }
        }
    }
    $sigFull = Get-TaskSignature (New-FakeTask 'EXAMPLEPC\alice')
    $sigBare = Get-TaskSignature (New-FakeTask 'alice')
    Check 'task signature: DOMAIN\user equals the bare user name' ($sigFull -ceq $sigBare)
    Check 'task signature: user name case does not matter' ($sigFull -ceq (Get-TaskSignature (New-FakeTask 'ALICE')))
    Check 'task signature: a different user differs' ($sigFull -cne (Get-TaskSignature (New-FakeTask 'EXAMPLEPC\bob')))
    Check 'task signature: a different run level still differs' ($sigFull -cne (Get-TaskSignature (New-FakeTask 'alice' 'Highest')))
    # ------------------------------------------------------------ register
    $claude = Join-Path $work 'claude.json'
    $kiro = Join-Path $work 'kiro\mcp.json'
    New-Item -ItemType Directory -Force (Split-Path $kiro) | Out-Null
    $claudeOrig = "{`n  `"numStartups`": 3,`n  `"projects`": {`"C:\\work`": {`"a`": 1}, `"c:\\work`": {`"a`": 2}},`n  `"mcpServers`": {`n    `"other`": {`"type`": `"http`", `"url`": `"https://example.invalid/mcp`"}`n  }`n}`n"
    $kiroOrig = "{`n  `"mcpServers`": {`n    `"other`": {`"command`": `"npx`", `"args`": [`"-y`", `"x`"]}`n  }`n}`n"
    [IO.File]::WriteAllText($claude, $claudeOrig)
    [IO.File]::WriteAllText($kiro, $kiroOrig)
    $common = @('-ConfigDir', $cfgDir, '-ClaudeConfig', $claude, '-KiroConfig', $kiro, '-Port', "$TestPort")
    $r = Run-Script "$scripts\register.ps1" (@('-Agents', 'claude,kiro', '-DryRun') + $common)
    Check 'register -DryRun changes no file and makes no backup' ($r.Code -eq 0 -and (Read-GasText $claude) -ceq $claudeOrig -and (Read-GasText $kiro) -ceq $kiroOrig -and -not (Get-ChildItem $work -Recurse -Filter '*.bak-gmail-gas-*'))
    $r = Run-Script "$scripts\register.ps1" (@('-Agents', 'claude,kiro') + $common)
    Check 'register adds both entries with readback match' ($r.Code -eq 0 -and ([regex]::Matches($r.Output, 'readback match: True')).Count -eq 2)
    Check 'register never prints the token' (-not $r.Output.Contains($c2.Token))
    $backups = @(Get-ChildItem $work -Recurse -Filter '*.bak-gmail-gas-*')
    Check 'register backs up each existing file first' ($backups.Count -eq 2)
    $backupKiro = $backups | Where-Object { $_.FullName -like '*mcp.json*' }
    Check 'the Kiro backup is owner-only' ($backupKiro -and (Test-OwnerOnlyAcl $backupKiro.FullName))
    Check 'register leaves the rest of the Claude file byte for byte alone' ((Remove-JsonMember (Read-GasText $claude) @('mcpServers') 'gmail-gas').Text -ceq $claudeOrig)
    Check 'register leaves the rest of the Kiro file byte for byte alone' ((Remove-JsonMember (Read-GasText $kiro) @('mcpServers') 'gmail-gas').Text -ceq $kiroOrig)
    Check 'the Kiro file is owner-only' (Test-OwnerOnlyAcl $kiro)
    $claudeEntry = ConvertFrom-GasJson (Get-JsonMemberText (Read-GasText $claude) @('mcpServers') 'gmail-gas')
    Check 'the Claude entry uses headersHelper and holds no token' ($claudeEntry['headersHelper'] -match 'print-auth-header\.ps1' -and -not (Read-GasText $claude).Contains($c2.Token))
    $kiroEntry = ConvertFrom-GasJson (Get-JsonMemberText (Read-GasText $kiro) @('mcpServers') 'gmail-gas')
    Check 'the Kiro entry holds the literal Authorization header' ($kiroEntry['headers']['Authorization'] -ceq "Bearer $($c2.Token)")
    $hc = Hash $claude; $hk = Hash $kiro
    $r = Run-Script "$scripts\register.ps1" (@('-Agents', 'claude,kiro') + $common)
    Check 'register rerun changes nothing and makes no new backup' ($r.Output -match 'unchanged' -and (Hash $claude) -eq $hc -and (Hash $kiro) -eq $hk -and @(Get-ChildItem $work -Recurse -Filter '*.bak-gmail-gas-*').Count -eq 2)
    $r = Run-Script "$scripts\register.ps1" (@('-Agents', 'generic') + $common)
    Check 'register generic prints a template with a placeholder and writes nothing' ($r.Code -eq 0 -and $r.Output -match '<http_token' -and -not $r.Output.Contains($c2.Token) -and (Hash $claude) -eq $hc)
    $r = Run-Script "$scripts\register.ps1" (@('-Agents', 'cursor') + $common)
    Check 'register rejects an unknown agent' ($r.Code -eq 2)

    # ------------------------------------------------------------ bridge, check-setup, verify, stop-bridge
    $bridgeCfg = Join-Path $cfgDir 'config.json'
    $psi = New-Object Diagnostics.ProcessStartInfo
    $uv = (Get-Command uv).Source
    $psi.FileName = $uv
    $psi.Arguments = "run --project `"$repo\mcp-bridge`" python `"$repo\mcp-bridge\server.py`""
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.EnvironmentVariables['GMAIL_GAS_CONFIG'] = $bridgeCfg
    $psi.EnvironmentVariables['GMAIL_MCP_PORT'] = "$TestPort"
    $psi.RedirectStandardError = $true
    $proc = [Diagnostics.Process]::Start($psi)
    $deadline = (Get-Date).AddSeconds(120)
    while (-not (Get-BridgeListener $TestPort) -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 500 }
    $listener = Get-BridgeListener $TestPort
    Check 'the bridge starts on the test port' ([bool]$listener)
    Check 'the bridge writes server.pid with its own process id' ($listener -and (Get-BridgePidFromFile $cfgDir) -eq $listener.Pid)
    Check 'the bridge writes bridge.log' (Test-Path (Join-Path $cfgDir 'bridge.log'))

    $psi2 = New-Object Diagnostics.ProcessStartInfo
    $psi2.FileName = $uv
    $psi2.Arguments = $psi.Arguments
    $psi2.UseShellExecute = $false
    $psi2.CreateNoWindow = $true
    $psi2.EnvironmentVariables['GMAIL_GAS_CONFIG'] = $bridgeCfg
    $psi2.EnvironmentVariables['GMAIL_MCP_PORT'] = "$TestPort"
    $psi2.RedirectStandardError = $true
    $second = [Diagnostics.Process]::Start($psi2)
    $null = $second.WaitForExit(60000)
    $secondErr = $second.StandardError.ReadToEnd()
    Check 'a second bridge on a taken port exits with a clear message' ($second.HasExited -and $second.ExitCode -eq 1 -and $secondErr -match 'already in use')
    Check 'the first bridge is still the one listening' ((Get-BridgeListener $TestPort).Pid -eq $listener.Pid)

    $r = Run-Script "$scripts\check-setup.ps1" (@('-StartupDir', $startup) + $common)
    Check 'check-setup reports the bridge and rejects a request without the token' ($r.Output -match '\[OK  \] bridge on port' -and $r.Output -match '\[OK  \] bridge authentication')
    Check 'check-setup never prints the token' (-not $r.Output.Contains($c2.Token) -and -not $r.Output.Contains('TESTDEPLOYMENTID'))
    Check 'check-setup sees both registered agents' ($r.Output -match '\[OK  \] Claude Code entry' -and $r.Output -match '\[OK  \] Kiro entry')

    $r = Run-Script "$scripts\check-setup.ps1" (@('-StartupDir', $startup) + $common + @('-WatchdogTaskName', $testTask))
    Check 'check-setup finds the bridge folder named in start.ps1' ($r.Output -match '\[OK  \] start\.ps1 bridge folder')
    Check 'check-setup reports a missing watchdog task as WARN, not FAIL' ($r.Output -match '\[WARN\] watchdog task')
    $badDir = Join-Path $work 'badstart'
    New-Item -ItemType Directory -Force $badDir | Out-Null
    [IO.File]::WriteAllText((Join-Path $badDir 'start.ps1'), "`$bridgeDir = '$work\no-such-bridge'`n")
    $r = Run-Script "$scripts\check-setup.ps1" @('-ConfigDir', $badDir, '-StartupDir', $startup, '-Port', "$TestPort", '-WatchdogTaskName', $testTask)
    Check 'check-setup FAILs when the folder named in start.ps1 is missing' ($r.Code -eq 1 -and $r.Output -match '\[FAIL\] start\.ps1 bridge folder')
    [IO.File]::WriteAllText((Join-Path $badDir 'start.ps1'), "`$bridgeDir = '$work'`n")
    $r = Run-Script "$scripts\check-setup.ps1" @('-ConfigDir', $badDir, '-StartupDir', $startup, '-Port', "$TestPort", '-WatchdogTaskName', $testTask)
    Check 'check-setup FAILs when server.py is missing from that folder' ($r.Output -match '\[FAIL\] start\.ps1 bridge folder' -and $r.Output -match 'server\.py')
    $r = Run-Script "$scripts\verify.ps1" @('-Port', "$TestPort", '-ConfigDir', $cfgDir)
    Check 'verify passes the token, initialize and tools/list steps' ($r.Output -match 'PASS bridge refuses' -and $r.Output -match 'PASS initialize' -and $r.Output -match 'PASS tools/list returns the six tools')
    Check 'verify fails the Google step with a dummy web app and exits 1' ($r.Output -match 'FAIL list_mail' -and $r.Code -eq 1)
    Check 'verify never prints the token' (-not $r.Output.Contains($c2.Token))

    $r = Run-Script "$scripts\stop-bridge.ps1" @('-DryRun', '-Port', "$TestPort", '-ConfigDir', $cfgDir)
    Check 'stop-bridge -DryRun stops nothing' ($r.Code -eq 0 -and (Get-BridgeListener $TestPort))
    $r = Run-Script "$scripts\stop-bridge.ps1" @('-Port', "$TestPort", '-ConfigDir', $cfgDir)
    Check 'stop-bridge stops the bridge and removes server.pid' ($r.Code -eq 0 -and -not (Get-BridgeListener $TestPort) -and -not (Test-Path (Join-Path $cfgDir 'server.pid')))
    $r = Run-Script "$scripts\stop-bridge.ps1" @('-Port', "$TestPort", '-ConfigDir', $cfgDir)
    Check 'stop-bridge with nothing running changes nothing' ($r.Code -eq 0 -and $r.Output -match 'nothing listens')

    # a foreign listener must be refused
    $listenerSock = New-Object Net.Sockets.TcpListener ([Net.IPAddress]::Parse('127.0.0.1')), $TestPort
    $listenerSock.Start()
    try {
        $r = Run-Script "$scripts\stop-bridge.ps1" @('-Port', "$TestPort", '-ConfigDir', $cfgDir, '-DryRun')
        Check 'stop-bridge refuses a process that is not shown to be the bridge' ($r.Code -eq 2)
    } finally { $listenerSock.Stop() }

    # ------------------------------------------------------------ uninstall
    $r = Run-Script "$scripts\uninstall.ps1" (@('-DryRun', '-StartupDir', $startup, '-WatchdogTaskName', $testTask) + $common)
    Check 'uninstall -DryRun removes nothing' ($r.Code -eq 0 -and (Test-Path (Join-Path $startup 'gmail-gas-mcp.lnk')) -and (Test-Path $bridgeCfg) -and (Get-JsonMemberText (Read-GasText $claude) @('mcpServers') 'gmail-gas'))
    $r = Run-Script "$scripts\uninstall.ps1" (@('-KeepConfig', '-StartupDir', $startup, '-WatchdogTaskName', $testTask) + $common)
    Check 'uninstall removes the entries, shortcut and generated files' ($r.Code -eq 0 -and -not (Test-Path (Join-Path $startup 'gmail-gas-mcp.lnk')) -and -not (Test-Path (Join-Path $cfgDir 'start.ps1')) -and -not (Get-JsonMemberText (Read-GasText $claude) @('mcpServers') 'gmail-gas') -and -not (Get-JsonMemberText (Read-GasText $kiro) @('mcpServers') 'gmail-gas'))
    Check 'uninstall reports the watchdog task name and touches no other task' ($r.Output -match 'scheduled task \\gmail-gas-mcp-watchdog-test')
    Check 'uninstall -KeepConfig keeps config.json' (Test-Path $bridgeCfg)
    Check 'uninstall leaves the other servers in the agent files' ((Read-GasText $claude) -ceq $claudeOrig -and (Read-GasText $kiro) -ceq $kiroOrig)
    Check 'uninstall never prints the token' (-not $r.Output.Contains($c2.Token))

    # ------------------------------------------------------------ deploy-apps-script with a fake clasp, in a copy of the repo
    $fakeRepo = Join-Path $work 'fakerepo'
    New-Item -ItemType Directory -Force "$fakeRepo\apps-script", "$fakeRepo\scripts" | Out-Null
    Copy-Item "$scripts\*" "$fakeRepo\scripts\" -Recurse
    Copy-Item "$repo\apps-script\appsscript.json", "$repo\apps-script\Code.gs" "$fakeRepo\apps-script\"
    $fakeClasp = Join-Path $work 'fake-clasp.ps1'
    @'
$a = $args
switch ($a[0]) {
    'create-script' { '{"scriptId":"FAKESCRIPTID"}' | Set-Content .clasp.json; '{"timeZone":"UTC"}' | Set-Content apps-script\appsscript.json; 'Created script https://script.google.com/d/FAKESCRIPTID012345678901234567890/edit' }
    'push' { 'Pushed 2 files.' }
    'deployments' { 'Found 2 deployments.'; '- HEADHEADHEADHEADHEADHEADHEAD @HEAD '; '- FAKEDEPLOYMENTID0123456789 @1 - gmail-gas-mcp' }
    'deploy' { if ($a -contains '-i') { 'Created version 2.'; 'Redeployed ' + $a[($a.IndexOf('-i') + 1)] + ' @2' } else { 'Created version 1.'; 'Deployed FAKEDEPLOYMENTID0123456789 @1' } }
}
exit 0
'@ | Set-Content $fakeClasp
    $fakeCfg = Join-Path $work 'fakecfg'
    $fakeHome = $env:USERPROFILE
    $rc = Join-Path $fakeHome '.clasprc.json'
    $claspLoginExists = Test-Path $rc
    $dep = "$fakeRepo\scripts\deploy-apps-script.ps1"
    if ($claspLoginExists) {
        $r = Run-Script $dep @('-DryRun', '-ConfigDir', $fakeCfg, '-ClaspCommand', $fakeClasp)
        Check 'deploy-apps-script -DryRun runs nothing' ($r.Code -eq 0 -and -not (Test-Path "$fakeRepo\.clasp.json"))
        $r = Run-Script $dep @('-ConfigDir', $fakeCfg, '-ClaspCommand', $fakeClasp)
        $fc = Read-GasConfig $fakeCfg
        Check 'deploy-apps-script restores the manifest, deploys and saves the URL' ($r.Code -eq 0 -and (Test-Path "$fakeRepo\.clasp.json") -and ((Read-GasText "$fakeRepo\apps-script\appsscript.json") -ceq (Read-GasText "$repo\apps-script\appsscript.json")) -and $fc.GasUrl -ceq 'https://script.google.com/macros/s/FAKEDEPLOYMENTID0123456789/exec')
        Check 'deploy-apps-script does not print the deployment id or URL' (-not $r.Output.Contains('FAKEDEPLOYMENTID') -and -not $r.Output.Contains('script.google.com/macros'))
        $r = Run-Script $dep @('-ConfigDir', $fakeCfg, '-ClaspCommand', $fakeClasp)
        Check 'deploy-apps-script refuses to create a second script' ($r.Code -eq 1 -and $r.Output -match 'already linked')
        $r = Run-Script $dep @('-Update', '-ConfigDir', $fakeCfg, '-ClaspCommand', $fakeClasp)
        Check 'deploy-apps-script -Update redeploys and keeps the URL' ($r.Code -eq 0 -and $r.Output -match 'version 2' -and (Read-GasConfig $fakeCfg).GasUrl -ceq $fc.GasUrl)
    } else {
        Write-Host 'SKIP deploy-apps-script tests: the script refuses to run without a clasp login file'
    }
} finally {
    Get-Process uv, python -ErrorAction SilentlyContinue | Where-Object { $_.Id -eq $proc.Id } | Stop-Process -Force -ErrorAction SilentlyContinue
    $l = Get-BridgeListener $TestPort
    if ($l -and $proc) { Stop-Process -Id $l.Pid -Force -ErrorAction SilentlyContinue }
    if ($proc -and -not $proc.HasExited) { Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue }
    if (Test-Path $work) { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue }
}
Write-Host ''
Write-Host ("{0} passed, {1} failed" -f $pass, $fail)
if ($fail -gt 0) { exit 1 }
