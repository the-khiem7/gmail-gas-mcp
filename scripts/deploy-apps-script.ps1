# Publishes the Apps Script web app from apps-script\ with clasp, and keeps the web app URL out of the console.
#   Without -Update  creates a new standalone script in your Google account (clasp create-script), restores
#                    apps-script\appsscript.json (clasp overwrites it with a default that is not "Only myself"),
#                    pushes the code, deploys it, and stores the web app URL in config.json (owner-only file).
#   With -Update     pushes the current code and redeploys the existing deployment named by gas_url in config.json,
#                    so the web app URL stays the same. Use it after changing anything in apps-script\.
# Needs clasp signed in (clasp login) and the Apps Script API switched on at https://script.google.com/home/usersettings.
# After the first deployment the owner must still run the authorize function once in the editor (see INSTALL-GUIDE.md).
# The URL is printed only with -ShowUrl. Run with -DryRun first: it prints the plan and runs nothing.
param(
    [switch]$Update,
    [switch]$DryRun,
    [switch]$ShowUrl,
    [string]$Description = 'gmail-gas-mcp',
    [string]$Title = 'gmail-gas-mcp',
    [string]$ConfigDir,
    [string]$ClaspCommand = 'clasp'
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Common.psm1') -Force

$repoRoot = Split-Path -Parent $PSScriptRoot
$manifest = Join-Path $repoRoot 'apps-script\appsscript.json'
$claspFile = Join-Path $repoRoot '.clasp.json'
$dir = Get-GasHome $ConfigDir
$cfg = Read-GasConfig $dir
$mode = Get-ModeLabel -DryRun:$DryRun

function Hide-Ids { param([string]$Text) [regex]::Replace($Text, '[A-Za-z0-9_-]{25,}', '<id>') }

function Invoke-Clasp {
    # Runs clasp with the working folder set to the repository, returns its output lines and exit code. Output is not printed.
    param([string[]]$Arguments)
    $old = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    Push-Location $repoRoot
    try {
        $lines = @(& $ClaspCommand @Arguments 2>&1 | ForEach-Object { "$_" })
        $code = $LASTEXITCODE
    } finally {
        Pop-Location
        $ErrorActionPreference = $old
    }
    [pscustomobject]@{ Lines = $lines; Text = ($lines -join "`n"); Code = $code }
}

function Assert-Clasp {
    param($Result, [string]$What)
    Write-Host ("  {0}: exit {1}" -f $What, $Result.Code)
    if ($Result.Code -ne 0) {
        Write-Host (Hide-Ids ($Result.Text))
        throw "$What failed"
    }
}

if (-not (Get-Command $ClaspCommand -ErrorAction SilentlyContinue)) { Write-Host 'clasp not found. Install it: npm i -g @google/clasp'; exit 1 }
if (-not (Test-Path $manifest)) { Write-Host "apps-script\appsscript.json not found under $repoRoot"; exit 1 }
$signedIn = Test-Path (Join-Path $env:USERPROFILE '.clasprc.json')
Write-Host ("[{0}] clasp: found; signed in: {1}" -f $mode, $signedIn)
if (-not $signedIn -and -not $DryRun) { Write-Host 'run clasp login first'; exit 1 }

if ($Update) {
    if (-not (Test-Path $claspFile)) { Write-Host '-Update needs a .clasp.json (a linked Apps Script project) in the repository folder'; exit 1 }
    if (-not (Test-GasUrl $cfg.GasUrl)) { Write-Host '-Update needs a valid gas_url in config.json (run setup-config.ps1 -GasUrl <url>)'; exit 1 }
    $deploymentId = ([regex]::Match($cfg.GasUrl, '/macros/s/([A-Za-z0-9_-]+)/exec$')).Groups[1].Value
    Write-Host "[$mode] plan: clasp push --force; check that the deployment named in config.json exists; clasp deploy -i <that deployment> -d `"$Description`""
    Write-Host "[$mode] the web app URL stays the same"
    if ($DryRun) { exit 0 }
    Assert-Clasp (Invoke-Clasp @('push', '--force')) 'clasp push'
    $list = Invoke-Clasp @('deployments')
    Assert-Clasp $list 'clasp deployments'
    if ($list.Text -notmatch [regex]::Escape($deploymentId)) {
        Write-Host 'the deployment named in config.json is not in this clasp project: .clasp.json and config.json point at different scripts'
        exit 1
    }
    $dep = Invoke-Clasp @('deploy', '-i', $deploymentId, '-d', $Description)
    Assert-Clasp $dep 'clasp deploy'
    $m = [regex]::Match($dep.Text, '(?:Re)?deployed\s+\S+\s+@(\d+)', 'IgnoreCase')
    if (-not $m.Success) { Write-Host 'could not read the new version from the clasp output'; exit 1 }
    Write-Host ("redeployed as version {0}; the web app URL is unchanged" -f $m.Groups[1].Value)
    exit 0
}

if (Test-Path $claspFile) {
    Write-Host 'a project is already linked (.clasp.json exists). Use -Update to publish new code, or delete .clasp.json to create another script'
    exit 1
}
Write-Host "[$mode] plan:"
Write-Host "  1. clasp create-script --title $Title --type standalone --rootDir apps-script"
Write-Host '  2. restore apps-script\appsscript.json (clasp replaces it with a default manifest)'
Write-Host '  3. clasp push --force'
Write-Host "  4. clasp deploy -d `"$Description`""
Write-Host '  5. save the web app URL in config.json (owner-only), keeping the existing token'
if ($DryRun) { exit 0 }

$manifestText = Read-GasText $manifest
Assert-Clasp (Invoke-Clasp @('create-script', '--title', $Title, '--type', 'standalone', '--rootDir', 'apps-script')) 'clasp create-script'
if (-not (Test-Path $claspFile)) { throw 'clasp did not write .clasp.json' }
$r = Write-GasFile -Path $manifest -Text $manifestText
Write-Host ("  appsscript.json: {0}" -f $(if ($r.Action -eq 'unchanged') { 'unchanged by clasp' } else { 'restored' }))
$parsed = ConvertFrom-GasJson (Read-GasText $manifest)
if ($parsed['webapp']['access'] -cne 'MYSELF' -or $parsed['webapp']['executeAs'] -cne 'USER_DEPLOYING') { throw 'the manifest does not say Execute as me, Only myself' }
Assert-Clasp (Invoke-Clasp @('push', '--force')) 'clasp push'
$dep = Invoke-Clasp @('deploy', '-d', $Description)
Assert-Clasp $dep 'clasp deploy'
$m = [regex]::Match($dep.Text, 'deployed\s+([A-Za-z0-9_-]+)\s+@(\d+)', 'IgnoreCase')
if (-not $m.Success) { Write-Host 'could not read the deployment from the clasp output; run clasp deployments and use setup-config.ps1 -GasUrl'; exit 1 }
$url = "https://script.google.com/macros/s/$($m.Groups[1].Value)/exec"
Write-Host ("deployed version {0}; web app URL length {1}" -f $m.Groups[2].Value, $url.Length)
& (Join-Path $PSScriptRoot 'setup-config.ps1') -GasUrl $url -ConfigDir $dir
if ($ShowUrl) { Write-Host "web app URL: $url" }
Write-Host 'next: open the script (clasp open-script), run the authorize function once and allow access'
