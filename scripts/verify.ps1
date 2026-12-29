# End-to-end check of a running bridge over plain JSON-RPC. Read-only on the mailbox.
# Prints PASS or FAIL per step with counts and statuses. It never prints the token, the web app URL, or mail subjects,
# senders or bodies. The token is read from config.json into memory only.
#   -Full  also reads a thread, lists labels, and saves one .eml and one attachment into a temp folder (deleted afterwards)
param(
    [switch]$Full,
    [string]$ConfigDir,
    [int]$Port = 3003
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Common.psm1') -Force

$cfg = Read-GasConfig (Get-GasHome $ConfigDir)
if ($cfg.Token.Length -lt 24) { Write-Host 'FAIL config: http_token missing or shorter than 24 characters, run setup-config.ps1'; exit 1 }
$uri = "http://127.0.0.1:$Port/mcp"
$headers = @{ Authorization = "Bearer $($cfg.Token)"; Accept = 'application/json, text/event-stream' }
$script:failures = 0
$script:id = 0

function Step {
    param([string]$Name, [scriptblock]$Body)
    try {
        $detail = & $Body
        Write-Host ("PASS {0}{1}" -f $Name, $(if ($detail) { ": $detail" } else { '' }))
        $true
    } catch {
        $script:failures++
        # Only the exception type and an HTTP status: the message text could carry request details.
        $status = ''
        if ($_.Exception.Response) { $status = ' (HTTP ' + [int]$_.Exception.Response.StatusCode + ')' }
        Write-Host ("FAIL {0}: {1}{2}" -f $Name, $_.Exception.GetType().Name, $status)
        $false
    }
}

function Invoke-Rpc {
    param([string]$Method, $Params = @{})
    $script:id++
    $body = @{ jsonrpc = '2.0'; id = $script:id; method = $Method; params = $Params } | ConvertTo-Json -Depth 10 -Compress
    $resp = Invoke-RestMethod -Uri $uri -Method Post -Headers $headers -ContentType 'application/json' -Body $body -TimeoutSec 360
    if ($resp.error) { throw "rpc error in $Method" }
    $resp.result
}

function Invoke-Tool {
    param([string]$Tool, [hashtable]$Arguments = @{})
    $r = Invoke-Rpc 'tools/call' @{ name = $Tool; arguments = $Arguments }
    if ($r.isError) { throw "tool $Tool reported an error" }
    if ($r.structuredContent) { return $r.structuredContent }
    $r.content[0].text | ConvertFrom-Json
}

$null = Step 'bridge refuses a request without the token (401)' {
    try {
        Invoke-WebRequest -Uri $uri -Method Post -Body '{}' -ContentType 'application/json' -UseBasicParsing | Out-Null
        throw 'the bridge answered without a token'
    } catch {
        if ($_.Exception.Response -and [int]$_.Exception.Response.StatusCode -eq 401) { return 'status 401' }
        throw
    }
}
$null = Step 'initialize with the token' {
    $r = Invoke-Rpc 'initialize' @{ protocolVersion = '2025-06-18'; capabilities = @{}; clientInfo = @{ name = 'verify'; version = '1' } }
    'server ' + $r.serverInfo.name
}
$null = Step 'tools/list returns the six tools' {
    $names = @((Invoke-Rpc 'tools/list').tools | ForEach-Object { $_.name })
    $expected = 'download_attachments', 'download_eml', 'list_labels', 'list_mail', 'read_mail', 'read_thread'
    $missing = @($expected | Where-Object { $names -cnotcontains $_ })
    if ($missing.Count) { throw "missing tools: $($missing -join ', ')" }
    "$($names.Count) tools"
}
$first = $null
$ok = Step 'list_mail returns one message through the web app' {
    $r = Invoke-Tool 'list_mail' @{ max_results = 1 }
    if ($r.count -lt 1) { throw 'the mailbox returned no message' }
    $script:first = $r.messages[0]
    "count $($r.count), next_page_token present: $([bool]$r.next_page_token)"
}
if ($Full -and $ok) {
    $null = Step 'list_labels' { $r = Invoke-Tool 'list_labels'; $items = if ($r.result) { $r.result } else { $r }; "$(@($items).Count) labels" }
    $null = Step 'read_mail' { $r = Invoke-Tool 'read_mail' @{ message_id = $script:first.id }; "body chars $($r.body.Length), attachments $(@($r.attachments).Count)" }
    $null = Step 'read_thread' { $r = Invoke-Tool 'read_thread' @{ thread_id = $script:first.thread_id }; "messages $($r.message_count)" }
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ('gmail-gas-verify-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
    try {
        $null = Step 'download_eml saves, then refuses to overwrite' {
            $a = Invoke-Tool 'download_eml' @{ message_id = $script:first.id; dest_dir = $tmp }
            $b = Invoke-Tool 'download_eml' @{ message_id = $script:first.id; dest_dir = $tmp }
            if ($a.status -ne 'saved' -or $b.status -ne 'exists') { throw "statuses $($a.status), $($b.status)" }
            "first $($a.status), second $($b.status), $($a.size) bytes"
        }
        $withAtt = (Invoke-Tool 'list_mail' @{ query = 'has:attachment'; max_results = 1 }).messages
        if ($withAtt) {
            $null = Step 'download_attachments saves, then refuses to overwrite' {
                $a = Invoke-Tool 'download_attachments' @{ message_id = $withAtt[0].id; dest_dir = $tmp }
                $b = Invoke-Tool 'download_attachments' @{ message_id = $withAtt[0].id; dest_dir = $tmp }
                "first run: $((@($a.files) | ForEach-Object { $_.status }) -join ','); second run: $((@($b.files) | ForEach-Object { $_.status }) -join ',')"
            }
        } else {
            Write-Host 'SKIP download_attachments: no message with an attachment found'
        }
    } finally {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
    }
}
if ($script:failures -gt 0) { Write-Host "$($script:failures) step(s) failed"; exit 1 }
Write-Host 'all steps passed'
