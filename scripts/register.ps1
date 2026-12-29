# Registers the gmail-gas MCP server in the user-level config of one or more agents.
#   claude   ~/.claude.json   type http, url, and a headersHelper that runs print-auth-header.ps1; the token is not stored
#   kiro     ~/.kiro/settings/mcp.json   url and a literal Authorization header (Kiro remote servers have no header helper),
#            so that file is restricted to the current user (inheritance removed) like config.json
#   generic  prints a config template with a token placeholder for any other MCP client; reads and writes nothing
# Only the gmail-gas entry is added or replaced: the rest of each file stays byte for byte as it was. An existing
# file is copied to <name>.bak-gmail-gas-<timestamp> first. The token is read from config.json into memory and never printed.
# Run with -DryRun first: it prints what would change and writes nothing. Running it again changes nothing.
#   register.ps1 -Agents claude,kiro -DryRun
param(
    [Parameter(Mandatory)][string[]]$Agents,
    [switch]$DryRun,
    [string]$ConfigDir,
    [string]$ClaudeConfig,
    [string]$KiroConfig,
    [int]$Port = 3003
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Common.psm1') -Force

# -File passes "claude,kiro" as one string
$wanted = @($Agents | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim().ToLowerInvariant() } | Where-Object { $_ } | Select-Object -Unique)
foreach ($a in $wanted) {
    if (@('claude', 'kiro', 'generic') -cnotcontains $a) { Write-Host "unknown agent '$a': use claude, kiro or generic"; exit 2 }
}
$mode = Get-ModeLabel -DryRun:$DryRun
$dir = Get-GasHome $ConfigDir
$cfg = Read-GasConfig $dir
$url = "http://127.0.0.1:$Port/mcp"
$name = 'gmail-gas'
if (-not $ClaudeConfig) { $ClaudeConfig = Join-Path $env:USERPROFILE '.claude.json' }
if (-not $KiroConfig) { $KiroConfig = Join-Path $env:USERPROFILE '.kiro\settings\mcp.json' }
$failed = $false

function Register-Entry {
    param([string]$Agent, [string]$File, $Value, [switch]$OwnerOnly)
    $label = "[$mode] ${Agent}: $File"
    if (-not (Test-Path -LiteralPath $File)) {
        $text = (Set-JsonMember -Text '{}' -Path @('mcpServers') -Key $name -Value $Value).Text
        $text = $text + "`n"
        Write-Host "$label -> create"
        if ($DryRun) { return }
        $r = Write-GasFile -Path $File -Text $text -OwnerOnly:$OwnerOnly
        Write-Host ("  written ({0}), readback match: {1}{2}" -f $r.Action, $r.Match, $(if ($OwnerOnly) { "; owner-only ACL: $($r.AclOk)" } else { '' }))
        if (-not $r.Match) { $script:failed = $true }
        return
    }
    $original = Read-GasText $File
    $edit = Set-JsonMember -Text $original -Path @('mcpServers') -Key $name -Value $Value
    $aclNote = ''
    $aclFix = $false
    if ($OwnerOnly -and -not (Test-OwnerOnlyAcl $File)) { $aclFix = $true; $aclNote = '; ACL will be restricted to the current user' }
    if ($edit.Action -eq 'unchanged' -and -not $aclFix) {
        Write-Host "$label -> unchanged"
        return
    }
    Write-Host ("$label -> {0}{1}" -f $(if ($edit.Action -eq 'unchanged') { 'acl only' } else { $edit.Action }), $aclNote)
    if ($DryRun) { return }
    $backup = Backup-GasFile $File
    Write-Host "  backup: $backup"
    # Plan again right after the backup so a change made meanwhile by the client is not lost.
    $current = Read-GasText $File
    $edit = Set-JsonMember -Text $current -Path @('mcpServers') -Key $name -Value $Value
    $null = ConvertFrom-GasJson $edit.Text
    $r = Write-GasFile -Path $File -Text $edit.Text -OwnerOnly:$OwnerOnly
    $written = Get-JsonMemberText (Read-GasText $File) @('mcpServers') $name
    $match = $false
    if ($written) { $match = Test-JsonMapEqual (ConvertFrom-GasJson $written) $Value }
    Write-Host ("  written ({0}), readback match: {1}{2}" -f $r.Action, $match, $(if ($OwnerOnly) { "; owner-only ACL: $($r.AclOk)" } else { '' }))
    if (-not $match) { $script:failed = $true }
}

foreach ($agent in $wanted) {
    if ($agent -eq 'generic') {
        Write-Host "[generic] template for any MCP client that supports streamable HTTP with headers. Nothing is written."
        Write-Host "  url: $url"
        Write-Host '  header: Authorization: Bearer <http_token from config.json>'
        Write-Host ("  config.json: {0}" -f $cfg.Path)
        Write-Host @"
  {
    "mcpServers": {
      "gmail-gas": {
        "url": "$url",
        "headers": { "Authorization": "Bearer <http_token from config.json>" }
      }
    }
  }
"@
        continue
    }
    if ($agent -eq 'claude') {
        $helper = ((Join-Path $dir 'print-auth-header.ps1') -replace '\\', '/')
        $value = [ordered]@{
            type          = 'http'
            url           = $url
            headersHelper = "powershell -NoProfile -ExecutionPolicy Bypass -File $helper"
        }
        Register-Entry -Agent 'claude' -File $ClaudeConfig -Value $value
    }
    if ($agent -eq 'kiro') {
        if ($cfg.Token.Length -lt 24) { Write-Host 'kiro: http_token missing or shorter than 24 characters in config.json, run setup-config.ps1 first'; exit 2 }
        Write-Host ("kiro: token length {0}, written as a literal header, not printed" -f $cfg.Token.Length)
        $value = [ordered]@{
            url     = $url
            headers = [ordered]@{ Authorization = "Bearer $($cfg.Token)" }
        }
        Register-Entry -Agent 'kiro' -File $KiroConfig -Value $value -OwnerOnly
    }
}
if ($failed) { exit 1 }
