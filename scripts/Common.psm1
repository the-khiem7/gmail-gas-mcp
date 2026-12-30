# Shared helpers for the gmail-gas-mcp scripts (Windows PowerShell 5.1, no admin rights).
# Every script imports this module and writes through it, so the same safety properties hold everywhere:
#   - secrets never reach the console, a log or a command line (only lengths and match flags are printed)
#   - a file holding a secret is written to a temp file, restricted to the current user (inheritance removed),
#     then moved into place, then read back and compared
#   - an existing file is copied to <name>.bak-gmail-gas-<timestamp> before it is edited
#   - an entry is added to or removed from a client JSON file by editing only that member's text; the rest of
#     the file stays byte for byte as it was (ConvertFrom-Json cannot even read a ~/.claude.json whose keys differ
#     only by case, and re-serializing would reformat the file)
#   - writing an identical state changes nothing
$ErrorActionPreference = 'Stop'

function Get-GasHome {
    param([string]$ConfigDir)
    if ($ConfigDir) { return [IO.Path]::GetFullPath($ConfigDir) }
    Join-Path $env:LOCALAPPDATA 'gmail-gas-mcp'
}

function Get-ModeLabel {
    param([switch]$DryRun)
    if ($DryRun) { 'DRY RUN' } else { 'WRITE' }
}

# The one scheduled task this repo may register or remove. Every script refuses any other name (a test suffix is
# allowed), so a typo or a parameter can never point it at somebody else's task.
function Get-WatchdogTaskName { 'gmail-gas-mcp-watchdog' }

function Assert-WatchdogTaskName {
    param([Parameter(Mandatory)][string]$Name)
    if ($Name -cnotmatch '^gmail-gas-mcp-watchdog[A-Za-z0-9-]*$') { throw "task name '$Name' is not a gmail-gas-mcp watchdog task name" }
}

function Get-TaskSignature {
    # Only the properties the watchdog installer sets; the start boundary of the repeating trigger is left out on purpose.
    param($T)
    $trig = @($T.Triggers | ForEach-Object {
        $rep = ''
        if ($_.Repetition -and $_.Repetition.Interval) { $rep = [string]$_.Repetition.Interval }
        '{0}/{1}' -f $_.CimClass.CimClassName, $rep
    } | Sort-Object) -join ','
    $a = @($T.Actions)[0]
    $s = $T.Settings
    $p = $T.Principal
    # Windows stores the registered principal as the bare user name (alice) while the desired task carries
    # DOMAIN\user, so compare only the part after the last backslash.
    $user = ([string]$p.UserId -replace '^.*\\', '')
    (@(
        "exe=$($a.Execute)", "args=$($a.Arguments)", "triggers=$trig",
        "multi=$($s.MultipleInstances)", "limit=$($s.ExecutionTimeLimit)", "noBattery=$($s.DisallowStartIfOnBatteries)",
        "stopBattery=$($s.StopIfGoingOnBatteries)", "whenAvail=$($s.StartWhenAvailable)",
        "restartCount=$($s.RestartCount)", "restartInt=$($s.RestartInterval)",
        "user=$user", "logon=$($p.LogonType)", "run=$($p.RunLevel)"
    ) -join '|').ToLowerInvariant()
}

function Get-UserSid {
    [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
}

# ---------------------------------------------------------------- files and ACL

function Set-OwnerOnlyAcl {
    param([Parameter(Mandatory)][string]$Path)
    # The SID form works for local, domain and Microsoft accounts and for user names with spaces.
    $sid = Get-UserSid
    $null = & icacls.exe $Path /inheritance:r /grant:r "*${sid}:(F)" 2>&1
    if ($LASTEXITCODE -ne 0) { throw "icacls failed with exit code $LASTEXITCODE" }
}

function Test-OwnerOnlyAcl {
    param([Parameter(Mandatory)][string]$Path)
    $acl = Get-Acl -LiteralPath $Path
    if (-not $acl.AreAccessRulesProtected) { return $false }
    $sid = Get-UserSid
    $others = @($acl.Access | Where-Object {
        $_.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value -ne $sid
    })
    return ($others.Count -eq 0)
}

function Read-GasText {
    param([Parameter(Mandatory)][string]$Path)
    [IO.File]::ReadAllText($Path, (New-Object Text.UTF8Encoding $false))
}

function Write-GasFile {
    # Returns Action (created, updated, unchanged, acl-fixed), Match (readback equals), AclOk (null when not requested).
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Text,
        [switch]$OwnerOnly,
        [switch]$Bom
    )
    # A generated .ps1 needs the byte order mark: Windows PowerShell 5.1 reads a BOM-less file as ANSI, which breaks non-ASCII paths.
    $enc = New-Object Text.UTF8Encoding ([bool]$Bom)
    $dir = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force $dir | Out-Null }
    $exists = Test-Path -LiteralPath $Path
    if ($exists -and ((Read-GasText $Path) -ceq $Text)) {
        if ($OwnerOnly -and -not (Test-OwnerOnlyAcl $Path)) {
            Set-OwnerOnlyAcl $Path
            return [pscustomobject]@{ Action = 'acl-fixed'; Match = $true; AclOk = (Test-OwnerOnlyAcl $Path) }
        }
        $acl = $null
        if ($OwnerOnly) { $acl = $true }
        return [pscustomobject]@{ Action = 'unchanged'; Match = $true; AclOk = $acl }
    }
    $tmp = "$Path.tmp-gmail-gas"
    [IO.File]::WriteAllText($tmp, $Text, $enc)
    if ($OwnerOnly) { Set-OwnerOnlyAcl $tmp }
    Move-Item -LiteralPath $tmp -Destination $Path -Force
    $acl = $null
    if ($OwnerOnly) { $acl = Test-OwnerOnlyAcl $Path }
    $action = if ($exists) { 'updated' } else { 'created' }
    [pscustomobject]@{ Action = $action; Match = ((Read-GasText $Path) -ceq $Text); AclOk = $acl }
}

function Backup-GasFile {
    # The copy is owner-only: it can hold the same secrets as the original.
    param([Parameter(Mandatory)][string]$Path)
    $backup = "$Path.bak-gmail-gas-" + (Get-Date -Format 'yyyyMMdd-HHmmss')
    Copy-Item -LiteralPath $Path -Destination $backup -Force
    Set-OwnerOnlyAcl $backup
    $backup
}

function New-GasToken {
    $bytes = New-Object byte[] 48
    $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
    [Convert]::ToBase64String($bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
}

function Read-GasConfig {
    param([Parameter(Mandatory)][string]$Dir)
    $path = Join-Path $Dir 'config.json'
    $r = [pscustomobject]@{ Path = $path; Exists = $false; GasUrl = ''; Token = '' }
    if (Test-Path -LiteralPath $path) {
        $r.Exists = $true
        $j = (Read-GasText $path) | ConvertFrom-Json
        if ($j.gas_url) { $r.GasUrl = [string]$j.gas_url }
        if ($j.http_token) { $r.Token = [string]$j.http_token }
    }
    $r
}

function Test-GasUrl {
    param([string]$Url)
    $Url -cmatch '^https://script\.google\.com/macros/s/[A-Za-z0-9_-]+/exec$'
}

# ---------------------------------------------------------------- process helpers

function Get-BridgeListener {
    param([int]$Port = 3003)
    $c = Get-NetTCPConnection -LocalAddress 127.0.0.1 -LocalPort $Port -State Listen -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $c) { return $null }
    $proc = Get-CimInstance Win32_Process -Filter "ProcessId=$($c.OwningProcess)" -ErrorAction SilentlyContinue
    $name = ''
    $parent = 0
    if ($proc) { $name = [string]$proc.Name; $parent = [int]$proc.ParentProcessId }
    [pscustomobject]@{ Pid = [int]$c.OwningProcess; Name = $name; ParentPid = $parent }
}

function Get-BridgePidFromFile {
    param([Parameter(Mandatory)][string]$Dir)
    $p = Join-Path $Dir 'server.pid'
    if (-not (Test-Path -LiteralPath $p)) { return 0 }
    $v = 0
    if ([int]::TryParse((Get-Content -LiteralPath $p -Raw).Trim(), [ref]$v)) { return $v }
    0
}

# ---------------------------------------------------------------- JSON member editing

Add-Type -AssemblyName System.Web.Extensions
$script:RxString = New-Object Text.RegularExpressions.Regex('\G"[^"\\]*(?:\\.[^"\\]*)*"')
$script:RxKey = New-Object Text.RegularExpressions.Regex('\G"([^"\\]*(?:\\.[^"\\]*)*)"')
$script:RxAtom = New-Object Text.RegularExpressions.Regex('\G[^\s,\}\]\[\{"]+')
$script:RxWs = New-Object Text.RegularExpressions.Regex('\G\s*')
$script:RxStruct = New-Object Text.RegularExpressions.Regex('"[^"\\]*(?:\\.[^"\\]*)*"|[{}\[\]]')

function ConvertFrom-GasJson {
    # Parser that accepts keys differing only by case (ConvertFrom-Json in 5.1 rejects them). Returns dictionaries.
    param([Parameter(Mandatory)][string]$Text)
    $ser = New-Object System.Web.Script.Serialization.JavaScriptSerializer
    $ser.MaxJsonLength = [int]::MaxValue
    $ser.RecursionLimit = 1000
    $ser.DeserializeObject($Text)
}

function Skip-JsonWs {
    param([string]$Text, [int]$Pos)
    $m = $script:RxWs.Match($Text, $Pos)
    $Pos + $m.Length
}

function Skip-JsonValue {
    # Returns the index just after the JSON value that starts at $Start.
    param([string]$Text, [int]$Start)
    $c = $Text[$Start]
    if ($c -eq '"') {
        $m = $script:RxString.Match($Text, $Start)
        if (-not $m.Success) { throw 'JSON: unterminated string' }
        return $m.Index + $m.Length
    }
    if ($c -eq '{' -or $c -eq '[') {
        $depth = 0
        $pos = $Start
        while ($true) {
            $m = $script:RxStruct.Match($Text, $pos)
            if (-not $m.Success) { throw 'JSON: unbalanced brackets' }
            $v = $m.Value
            if ($v -eq '{' -or $v -eq '[') { $depth++ }
            elseif ($v -eq '}' -or $v -eq ']') { $depth--; if ($depth -eq 0) { return $m.Index + 1 } }
            $pos = $m.Index + $m.Length
        }
    }
    $m = $script:RxAtom.Match($Text, $Start)
    if (-not $m.Success) { throw 'JSON: unexpected character' }
    $m.Index + $m.Length
}

function Get-JsonObjectMembers {
    # Lists the members of the object whose '{' is at $ObjStart: Key, KeyStart, ValueStart, ValueEnd, and the index of the closing brace.
    param([string]$Text, [int]$ObjStart)
    if ($Text[$ObjStart] -ne '{') { throw 'JSON: object expected' }
    $members = New-Object Collections.Generic.List[object]
    $pos = $ObjStart + 1
    $close = -1
    while ($true) {
        $pos = Skip-JsonWs $Text $pos
        if ($Text[$pos] -eq '}') { $close = $pos; break }
        $km = $script:RxKey.Match($Text, $pos)
        if (-not $km.Success) { throw 'JSON: key expected' }
        $keyStart = $pos
        $pos = $km.Index + $km.Length
        $pos = Skip-JsonWs $Text $pos
        if ($Text[$pos] -ne ':') { throw 'JSON: colon expected' }
        $pos = Skip-JsonWs $Text ($pos + 1)
        $valueStart = $pos
        $valueEnd = Skip-JsonValue $Text $valueStart
        $members.Add([pscustomobject]@{ Key = $km.Groups[1].Value; KeyStart = $keyStart; ValueStart = $valueStart; ValueEnd = $valueEnd })
        $pos = Skip-JsonWs $Text $valueEnd
        if ($Text[$pos] -eq ',') { $pos++ }
        elseif ($Text[$pos] -eq '}') { $close = $pos; break }
        else { throw 'JSON: comma or closing brace expected' }
    }
    [pscustomobject]@{ Members = $members; Close = $close }
}

function Get-JsonRootStart {
    param([string]$Text)
    $i = Skip-JsonWs $Text 0
    if ($i -ge $Text.Length -or $Text[$i] -ne '{') { throw 'JSON: the file root is not an object' }
    $i
}

function Find-JsonTarget {
    # Walks $Path (keys of nested objects) from the root. Returns the deepest object reached and how many path keys were found.
    param([string]$Text, [string[]]$Path)
    $objStart = Get-JsonRootStart $Text
    $info = Get-JsonObjectMembers $Text $objStart
    $found = 0
    foreach ($key in $Path) {
        $m = $info.Members | Where-Object { $_.Key -ceq $key } | Select-Object -First 1
        if (-not $m) { break }
        if ($Text[$m.ValueStart] -ne '{') { throw "JSON: '$key' is not an object" }
        $objStart = $m.ValueStart
        $info = Get-JsonObjectMembers $Text $objStart
        $found++
    }
    [pscustomobject]@{ ObjStart = $objStart; Info = $info; Found = $found }
}

function ConvertTo-JsonString {
    param([string]$Value)
    ConvertTo-Json -InputObject $Value -Compress
}

function Format-JsonMap {
    # Formats an ordered map of strings and nested maps. $Nl empty means a single line.
    param($Map, [string]$Indent, [string]$Nl)
    $parts = New-Object Collections.Generic.List[string]
    $inner = $Indent + '  '
    foreach ($k in $Map.Keys) {
        $v = $Map[$k]
        if ($v -is [System.Collections.IDictionary]) { $vt = Format-JsonMap $v $inner $Nl } else { $vt = ConvertTo-JsonString ([string]$v) }
        $parts.Add((ConvertTo-JsonString ([string]$k)) + ': ' + $vt)
    }
    if ($Nl -eq '') { return '{' + ($parts -join ', ') + '}' }
    '{' + $Nl + ($inner + ($parts -join (',' + $Nl + $inner))) + $Nl + $Indent + '}'
}

function Get-LineIndent {
    param([string]$Text, [int]$Pos)
    $ls = $Text.LastIndexOf("`n", [Math]::Max($Pos - 1, 0))
    if ($Pos -eq 0) { $ls = -1 }
    $line = $Text.Substring($ls + 1, $Pos - $ls - 1)
    if ($line.Trim().Length -eq 0) { return $line }
    $m = [regex]::Match($Text.Substring($ls + 1), '^[ \t]*')
    $m.Value
}

function Get-TextNewline {
    param([string]$Text)
    if ($Text.Contains("`r`n")) { return "`r`n" }
    if ($Text.Contains("`n")) { return "`n" }
    ''
}

function Test-JsonMapEqual {
    param($Parsed, $Map)
    if ($Parsed -isnot [System.Collections.IDictionary]) { return $false }
    if ($Parsed.Count -ne $Map.Count) { return $false }
    foreach ($k in $Map.Keys) {
        if (-not $Parsed.ContainsKey($k)) { return $false }
        $a = $Parsed[$k]
        $b = $Map[$k]
        if ($b -is [System.Collections.IDictionary]) {
            if (-not (Test-JsonMapEqual $a $b)) { return $false }
        } elseif (-not ([string]$a -ceq [string]$b)) { return $false }
    }
    $true
}

function Get-JsonMemberText {
    # Text of the value of $Key inside the object at $Path, or $null.
    param([string]$Text, [string[]]$Path, [string]$Key)
    $t = Find-JsonTarget $Text $Path
    if ($t.Found -ne $Path.Count) { return $null }
    $m = $t.Info.Members | Where-Object { $_.Key -ceq $Key } | Select-Object -First 1
    if (-not $m) { return $null }
    $Text.Substring($m.ValueStart, $m.ValueEnd - $m.ValueStart)
}

function Set-JsonMember {
    # Adds or replaces one member and leaves every other byte of the text alone. Returns Action (add, update, unchanged) and Text.
    param([string]$Text, [string[]]$Path, [string]$Key, $Value)
    $nl = Get-TextNewline $Text
    $t = Find-JsonTarget $Text $Path
    $keyJson = ConvertTo-JsonString $Key
    if ($t.Found -eq $Path.Count) {
        $m = $t.Info.Members | Where-Object { $_.Key -ceq $Key } | Select-Object -First 1
        if ($m) {
            $existing = ConvertFrom-GasJson ($Text.Substring($m.ValueStart, $m.ValueEnd - $m.ValueStart))
            if (Test-JsonMapEqual $existing $Value) { return [pscustomobject]@{ Action = 'unchanged'; Text = $Text } }
            $indent = Get-LineIndent $Text $m.KeyStart
            $new = $Text.Substring(0, $m.ValueStart) + (Format-JsonMap $Value $indent $nl) + $Text.Substring($m.ValueEnd)
            return [pscustomobject]@{ Action = 'update'; Text = $new }
        }
        $memberBuilder = { param($indent) $keyJson + ': ' + (Format-JsonMap $Value $indent $nl) }
    } else {
        # Missing intermediate objects: build them around the value.
        $missing = @($Path[$t.Found..($Path.Count - 1)])
        $memberKey = ConvertTo-JsonString $missing[0]
        $memberBuilder = {
            param($indent)
            $wrapped = [ordered]@{}
            $wrapped[$Key] = $Value
            for ($i = $missing.Count - 1; $i -ge 1; $i--) {
                $outer = [ordered]@{}
                $outer[$missing[$i]] = $wrapped
                $wrapped = $outer
            }
            $memberKey + ': ' + (Format-JsonMap $wrapped $indent $nl)
        }
    }
    $info = $t.Info
    if ($nl -eq '') {
        $member = & $memberBuilder ''
        if ($info.Members.Count -gt 0) {
            $at = $info.Members[$info.Members.Count - 1].ValueEnd
            $new = $Text.Substring(0, $at) + ', ' + $member + $Text.Substring($at)
        } else {
            $new = $Text.Substring(0, $t.ObjStart + 1) + $member + $Text.Substring($info.Close)
        }
        return [pscustomobject]@{ Action = 'add'; Text = $new }
    }
    if ($info.Members.Count -gt 0) {
        $first = $info.Members[0]
        $childIndent = Get-LineIndent $Text $first.KeyStart
        $member = & $memberBuilder $childIndent
        $at = $info.Members[$info.Members.Count - 1].ValueEnd
        $new = $Text.Substring(0, $at) + ',' + $nl + $childIndent + $member + $Text.Substring($at)
    } else {
        $objIndent = Get-LineIndent $Text $t.ObjStart
        $childIndent = $objIndent + '  '
        $member = & $memberBuilder $childIndent
        $new = $Text.Substring(0, $t.ObjStart + 1) + $nl + $childIndent + $member + $nl + $objIndent + $Text.Substring($info.Close)
    }
    [pscustomobject]@{ Action = 'add'; Text = $new }
}

function Remove-JsonMember {
    # Removes one member (and its comma). Returns Action (remove, absent) and Text.
    param([string]$Text, [string[]]$Path, [string]$Key)
    $t = Find-JsonTarget $Text $Path
    if ($t.Found -ne $Path.Count) { return [pscustomobject]@{ Action = 'absent'; Text = $Text } }
    $members = $t.Info.Members
    $idx = -1
    for ($i = 0; $i -lt $members.Count; $i++) { if ($members[$i].Key -ceq $Key) { $idx = $i; break } }
    if ($idx -lt 0) { return [pscustomobject]@{ Action = 'absent'; Text = $Text } }
    $m = $members[$idx]
    if ($idx -lt $members.Count - 1) {
        $from = $m.KeyStart
        $to = $members[$idx + 1].KeyStart
    } elseif ($idx -gt 0) {
        $from = $members[$idx - 1].ValueEnd
        $to = $m.ValueEnd
    } else {
        $from = $t.ObjStart + 1
        $to = $t.Info.Close
    }
    [pscustomobject]@{ Action = 'remove'; Text = $Text.Substring(0, $from) + $Text.Substring($to) }
}

Export-ModuleMember -Function *-*
