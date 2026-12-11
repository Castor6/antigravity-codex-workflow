#Requires -Version 5.1
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Zero-dependency audit viewer, aggregator, and pruner for codex-worker on Windows.
# Compatible with Windows PowerShell 5.1 and PowerShell 7+.

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
try {
  [Console]::InputEncoding = $utf8NoBom
  [Console]::OutputEncoding = $utf8NoBom
} catch {
  # Ignore if no console handle is attached.
}

$script:Action = 'recent'
$script:ActionExplicit = $false
$script:Limit = 20
$script:ShowId = ''
$script:RepoFilter = ''
$script:RepoFilterRoot = ''
$script:SceneFilter = ''
$script:ModeFilter = ''
$script:StatusFilter = ''
$script:CallerFilter = ''
$script:ConvFilter = ''
$script:SessionFilter = ''
$script:DaysFilter = $null
$script:GrepFilter = ''
$script:JsonOut = $false
$script:DryRun = $false
$script:AuditDirCli = ''
$script:ServePort = 47815
$script:ServePortExplicit = $false
$script:NoOpen = $false
$script:NoSessions = $false

function Show-Usage {
  @'
Usage: audit_codex.ps1 [OPTIONS]

Inspect, filter, summarize, and prune codex-worker audit records (~/.codex-worker/audit.jsonl).

Actions (default: --recent 20):
  --recent [N]              List the most recent N matching runs (default: 20)
  --stats                   Show aggregated counts, session-deduplicated tokens,
                            success rate, L3 count, and scene/model/repo breakdowns
  --show <run_id>           Show full metadata, prompt.txt, and output.md for a run
                            (supports unique run_id prefix match)
  --prune                   Delete run snapshot directories under runs/ older than --days
                            (preserves audit.jsonl; requires --days N > 0 or config retention_days > 0)
  --serve                   Start the local read-only web dashboard on http://127.0.0.1
                            (zero dependencies; press Ctrl+C to stop)

Serve options:
  --port <N>                Port for --serve (default: 47815; reuses an existing instance for
                            the same audit dir or auto-advances when --port is not given)
  --no-open                 Do not open the dashboard in the default browser
  --no-sessions             Do not read Codex session rollouts under $CODEX_HOME/sessions
                            (disables the Trace timeline tab; reads only the audit directory)

Filters (combine with --recent or --stats):
  --repo [path]             Filter by repository or directory (default: current directory)
  --scene <name>            Filter by scene (plan|backend|review.l1|review.l2|review.l3|imagegen)
  --mode <name>             Filter by mode (exec|resume|review)
  --status <name>           Filter by status (ok|failed|interrupted)
  --caller <name>           Filter by caller (antigravity|claude-code|other)
  --conversation <id>       Filter by host conversation/session ID
                            (Antigravity conversation or Claude Code session)
  --session <uuid>          Filter by Codex session_id or resumed_session_id
  --days <N>                Filter to the last N days (with --recent/--stats),
                            or snapshot retention window in days (with --prune)
  --limit <N>               Override max rows displayed in --recent
  --grep <text>             Case-insensitive substring match in label, conversation title,
                            prompt_preview, prompt.txt, and output.md
  --json                    Output raw JSONL (with --recent) or JSON summary (with --stats/--show)

General:
  --dir <path>              Override audit directory (default: $CODEX_WORKER_AUDIT_DIR,
                            [audit].dir in config.toml, or ~/.codex-worker)
  --dry-run                 With --prune: preview directories that would be deleted
  -h, --help                Show this help
'@
}

function Fail-Arg {
  param([string]$Message, [int]$Code = 2)
  [Console]::Error.WriteLine($Message)
  exit $Code
}

function Get-EnvString {
  param([string]$Name)
  if (Test-Path "Env:$Name") {
    $v = (Get-Item "Env:$Name" -ErrorAction SilentlyContinue).Value
    if ($null -ne $v) { return [string]$v }
  }
  return ''
}

function Expand-UserHomePath {
  param([string]$PathValue, [string]$UserHomeDir)
  if (-not $PathValue) { return '' }
  if ($PathValue -eq '~') { return $UserHomeDir }
  if ($PathValue.StartsWith('~/') -or $PathValue.StartsWith('~\')) {
    return (Join-Path $UserHomeDir $PathValue.Substring(2))
  }
  return $PathValue
}

function Normalize-PathForCompare {
  param([string]$PathValue)
  if (-not $PathValue) { return '' }
  $norm = $PathValue.Replace('/', '\')
  if ($norm.Length -gt 3) {
    $norm = $norm.TrimEnd('\')
  }
  return $norm
}

function Test-PathEqOrUnder {
  param([string]$Candidate, [string]$Prefix)
  if (-not $Candidate -or -not $Prefix) { return $false }
  $c = Normalize-PathForCompare $Candidate
  $p = Normalize-PathForCompare $Prefix
  if ($c.Equals($p, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
  $withSep = if ($p.EndsWith('\')) { $p } else { $p + '\' }
  return $c.StartsWith($withSep, [System.StringComparison]::OrdinalIgnoreCase)
}

function Resolve-FullDirPath {
  param([string]$PathValue)
  $norm = $PathValue.Replace('/', '\')
  $abs = if ([System.IO.Path]::IsPathRooted($norm)) {
    [System.IO.Path]::GetFullPath($norm)
  } else {
    [System.IO.Path]::GetFullPath((Join-Path (Get-Location).ProviderPath $norm))
  }
  if (Test-Path -LiteralPath $abs -PathType Container) {
    try {
      $abs = (Resolve-Path -LiteralPath $abs).ProviderPath
    } catch {}
  }
  if ($abs.Length -gt 3) { $abs = $abs.TrimEnd('\') }
  return $abs
}

function Invoke-GitTopLevel {
  param([string]$DirPath)
  $gitCmd = Get-Command git -ErrorAction SilentlyContinue
  if (-not $gitCmd -or -not (Test-Path -LiteralPath $DirPath -PathType Container)) { return '' }
  $prevEap = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  try {
    $out = & git -C $DirPath rev-parse --show-toplevel 2>$null
    if ($LASTEXITCODE -eq 0 -and $null -ne $out) {
      $joined = (@($out) -join "`n").Trim()
      if ($joined) { return (Resolve-FullDirPath $joined) }
    }
  } catch {
  } finally {
    $ErrorActionPreference = $prevEap
  }
  return ''
}

function Read-ConfigToml {
  param([string]$Path)
  $table = @{}
  if (-not $Path -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $table }
  $section = 'default'
  $lines = [System.IO.File]::ReadAllLines($Path, $utf8NoBom)
  foreach ($rawLine in $lines) {
    $line = $rawLine.Trim()
    if ($line.Length -eq 0 -or $line.StartsWith('#')) { continue }
    if ($line.StartsWith('[')) {
      $endIdx = $line.IndexOf(']')
      if ($endIdx -gt 1) { $section = $line.Substring(1, $endIdx - 1).Trim() }
      continue
    }
    $eqIdx = $line.IndexOf('=')
    if ($eqIdx -le 0) { continue }
    $key = $line.Substring(0, $eqIdx).Trim()
    $rawVal = $line.Substring($eqIdx + 1).Trim()
    $val = ''
    if ($rawVal.Length -gt 0) {
      $q = $rawVal[0]
      if ($q -eq '"' -or $q -eq "'") {
        $sb = New-Object System.Text.StringBuilder
        $esc = $false
        for ($idx = 1; $idx -lt $rawVal.Length; $idx++) {
          $ch = $rawVal[$idx]
          if ($q -eq '"' -and $esc) {
            if ($ch -eq 'n') { [void]$sb.Append("`n") }
            elseif ($ch -eq 't') { [void]$sb.Append("`t") }
            else { [void]$sb.Append($ch) }
            $esc = $false
          } elseif ($q -eq '"' -and $ch -eq '\') {
            $esc = $true
          } elseif ($ch -eq $q) {
            break
          } else {
            [void]$sb.Append($ch)
          }
        }
        $val = $sb.ToString()
      } else {
        $hashIdx = $rawVal.IndexOf('#')
        if ($hashIdx -ge 0) { $rawVal = $rawVal.Substring(0, $hashIdx) }
        $val = $rawVal.Trim()
      }
    }
    if (-not $table.ContainsKey($section)) { $table[$section] = @{} }
    $table[$section][$key] = $val
  }
  return $table
}

function Get-ConfigValue {
  param($Table, [string]$Section, [string]$Key)
  if ($Table.ContainsKey($Section) -and $Table[$Section].ContainsKey($Key)) {
    return [string]$Table[$Section][$Key]
  }
  return ''
}

function Test-IsReparsePoint {
  param([string]$PathValue)
  $item = Get-Item -LiteralPath $PathValue -Force -ErrorAction SilentlyContinue
  if ($null -eq $item) { return $false }
  return (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)
}

function Test-ValidRecordObject {
  param($Obj)
  if ($null -eq $Obj) { return $false }
  if ($Obj -isnot [System.Management.Automation.PSCustomObject]) { return $false }
  return ($null -ne $Obj.PSObject.Properties['run_id'])
}

function Get-PropString {
  param($Obj, [string]$Name)
  if ($null -eq $Obj) { return '' }
  $prop = $Obj.PSObject.Properties[$Name]
  if ($null -eq $prop -or $null -eq $prop.Value) { return '' }
  if ($prop.Value -is [DateTime]) {
    return ([DateTime]$prop.Value).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)
  }
  if ($prop.Value -is [DateTimeOffset]) {
    return ([DateTimeOffset]$prop.Value).UtcDateTime.ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)
  }
  return [string]$prop.Value
}

# Host conversation id: prefer the Claude Code session when it is the caller
# (it is the innermost host when nested), otherwise the Antigravity conversation.
function Get-HostConversationId {
  param($Rec)
  $ccs = Get-PropString $Rec 'claude_session_id'
  if ((Get-PropString $Rec 'caller') -eq 'claude-code' -and $ccs) { return $ccs }
  $agy = Get-PropString $Rec 'antigravity_conversation_id'
  if ($agy) { return $agy }
  return $ccs
}

function Try-ParseUtcTimestamp {
  param($Obj, [string]$Name, [ref]$OutUtc)
  if ($null -eq $Obj) { return $false }
  $prop = $Obj.PSObject.Properties[$Name]
  if ($null -eq $prop -or $null -eq $prop.Value) { return $false }
  if ($prop.Value -is [DateTime]) {
    $OutUtc.Value = ([DateTime]$prop.Value).ToUniversalTime()
    return $true
  }
  if ($prop.Value -is [DateTimeOffset]) {
    $OutUtc.Value = ([DateTimeOffset]$prop.Value).UtcDateTime
    return $true
  }
  $raw = [string]$prop.Value
  if (-not $raw) { return $false }
  $dto = [DateTimeOffset]::MinValue
  if ([DateTimeOffset]::TryParse($raw, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::AssumeUniversal -bor [System.Globalization.DateTimeStyles]::AdjustToUniversal, [ref]$dto)) {
    $OutUtc.Value = $dto.UtcDateTime
    return $true
  }
  return $false
}

function Validate-PositiveInt {
  param([string]$Raw, [string]$Flag)
  $trimmed = $Raw -replace '^0+', ''
  if ($trimmed -eq '') { $trimmed = '0' }
  $parsed = 0
  if ($trimmed -notmatch '^\d{1,7}$' -or -not [int]::TryParse($trimmed, [ref]$parsed) -or $parsed -le 0) {
    Fail-Arg "error: $Flag requires a positive integer (got '$Raw')"
  }
  return $parsed
}

function Validate-NonNegInt {
  param([string]$Raw, [string]$Flag)
  $trimmed = $Raw -replace '^0+', ''
  if ($trimmed -eq '') { $trimmed = '0' }
  $parsed = 0
  if ($trimmed -notmatch '^\d{1,7}$' -or -not [int]::TryParse($trimmed, [ref]$parsed) -or $parsed -lt 0) {
    Fail-Arg "error: $Flag requires a non-negative integer (got '$Raw')"
  }
  return $parsed
}

function Set-AuditAction {
  param([string]$Next)
  if ($script:ActionExplicit -and $script:Action -ne $Next) {
    Fail-Arg "error: conflicting actions --$($script:Action) and --$Next"
  }
  $script:Action = $Next
  $script:ActionExplicit = $true
}

function Format-Trunc {
  param([string]$Text, [int]$MaxLen)
  if (-not $Text) { return '' }
  if ($Text.Length -le $MaxLen) { return $Text }
  if ($MaxLen -le 3) { return ('...').Substring(0, [Math]::Max(0, $MaxLen)) }
  return ($Text.Substring(0, $MaxLen - 3) + '...')
}

function Get-RepoBaseName {
  param([string]$PathValue)
  if (-not $PathValue) { return '-' }
  $trimmed = $PathValue.Replace('\', '/').TrimEnd('/')
  if (-not $trimmed) { return '/' }
  $idx = $trimmed.LastIndexOf('/')
  if ($idx -ge 0) { return $trimmed.Substring($idx + 1) }
  return $trimmed
}

function Format-Commas {
  param([long]$Num)
  return $Num.ToString('N0', [System.Globalization.CultureInfo]::InvariantCulture)
}

function Format-Duration {
  param([long]$Ms)
  if ($Ms -lt 1000) { return "${Ms}ms" }
  if ($Ms -lt 60000) {
    return (([double]$Ms / 1000.0).ToString('0.0', [System.Globalization.CultureInfo]::InvariantCulture) + 's')
  }
  $sec = [long][Math]::Floor($Ms / 1000)
  $mins = [long][Math]::Floor($sec / 60)
  $rem = $sec % 60
  return ('{0}m{1:D2}s' -f $mins, $rem)
}

function Test-FileContainsCI {
  param([string]$PathValue, [string]$Needle)
  if (-not $PathValue -or -not (Test-Path -LiteralPath $PathValue -PathType Leaf)) { return $false }
  try {
    $text = [System.IO.File]::ReadAllText($PathValue, $utf8NoBom)
    return ($text.IndexOf($Needle, [System.StringComparison]::OrdinalIgnoreCase) -ge 0)
  } catch {
    return $false
  }
}

# Parse CLI arguments manually for exact --flag parity with audit_codex.sh.
$argCount = $args.Count
$i = 0
while ($i -lt $argCount) {
  $opt = [string]$args[$i]
  switch ($opt) {
    '--recent' {
      Set-AuditAction 'recent'
      $i += 1
      if ($i -lt $argCount -and ([string]$args[$i]) -match '^\d+$') {
        $script:Limit = Validate-PositiveInt ([string]$args[$i]) '--recent'
        $i += 1
      }
    }
    '--limit' {
      if ($i + 1 -ge $argCount) { Fail-Arg 'error: missing value for --limit' }
      $script:Limit = Validate-PositiveInt ([string]$args[$i + 1]) '--limit'
      $i += 2
    }
    '--stats' {
      Set-AuditAction 'stats'
      $i += 1
    }
    '--show' {
      Set-AuditAction 'show'
      if ($i + 1 -ge $argCount -or [string]::IsNullOrEmpty([string]$args[$i + 1])) { Fail-Arg 'error: missing value for --show' }
      $script:ShowId = [string]$args[$i + 1]
      $i += 2
    }
    '--prune' {
      Set-AuditAction 'prune'
      $i += 1
    }
    '--serve' {
      Set-AuditAction 'serve'
      $i += 1
    }
    '--port' {
      if ($i + 1 -ge $argCount) { Fail-Arg 'error: missing value for --port' }
      $portVal = Validate-PositiveInt ([string]$args[$i + 1]) '--port'
      if ($portVal -gt 65535) { Fail-Arg "error: --port must be between 1 and 65535 (got '$($args[$i + 1])')" }
      $script:ServePort = $portVal
      $script:ServePortExplicit = $true
      $i += 2
    }
    '--no-open' {
      $script:NoOpen = $true
      $i += 1
    }
    '--no-sessions' {
      $script:NoSessions = $true
      $i += 1
    }
    '--repo' {
      $i += 1
      if ($i -lt $argCount -and -not ([string]$args[$i]).StartsWith('-')) {
        $script:RepoFilter = [string]$args[$i]
        $i += 1
      } else {
        $script:RepoFilter = '.'
      }
    }
    '--scene' {
      if ($i + 1 -ge $argCount -or [string]::IsNullOrEmpty([string]$args[$i + 1])) { Fail-Arg 'error: missing value for --scene' }
      $script:SceneFilter = [string]$args[$i + 1]
      $i += 2
    }
    '--mode' {
      if ($i + 1 -ge $argCount -or [string]::IsNullOrEmpty([string]$args[$i + 1])) { Fail-Arg 'error: missing value for --mode' }
      $script:ModeFilter = [string]$args[$i + 1]
      $i += 2
    }
    '--status' {
      if ($i + 1 -ge $argCount -or [string]::IsNullOrEmpty([string]$args[$i + 1])) { Fail-Arg 'error: missing value for --status' }
      $script:StatusFilter = [string]$args[$i + 1]
      $i += 2
    }
    '--caller' {
      if ($i + 1 -ge $argCount -or [string]::IsNullOrEmpty([string]$args[$i + 1])) { Fail-Arg 'error: missing value for --caller' }
      $script:CallerFilter = [string]$args[$i + 1]
      $i += 2
    }
    '--conversation' {
      if ($i + 1 -ge $argCount -or [string]::IsNullOrEmpty([string]$args[$i + 1])) { Fail-Arg 'error: missing value for --conversation' }
      $script:ConvFilter = [string]$args[$i + 1]
      $i += 2
    }
    '--session' {
      if ($i + 1 -ge $argCount -or [string]::IsNullOrEmpty([string]$args[$i + 1])) { Fail-Arg 'error: missing value for --session' }
      $script:SessionFilter = [string]$args[$i + 1]
      $i += 2
    }
    '--days' {
      if ($i + 1 -ge $argCount) { Fail-Arg 'error: missing value for --days' }
      $script:DaysFilter = Validate-NonNegInt ([string]$args[$i + 1]) '--days'
      $i += 2
    }
    '--grep' {
      if ($i + 1 -ge $argCount -or [string]::IsNullOrEmpty([string]$args[$i + 1])) { Fail-Arg 'error: missing value for --grep' }
      $script:GrepFilter = [string]$args[$i + 1]
      $i += 2
    }
    '--dir' {
      if ($i + 1 -ge $argCount -or [string]::IsNullOrEmpty([string]$args[$i + 1])) { Fail-Arg 'error: missing value for --dir' }
      $script:AuditDirCli = [string]$args[$i + 1]
      $i += 2
    }
    '--json' {
      $script:JsonOut = $true
      $i += 1
    }
    '--dry-run' {
      $script:DryRun = $true
      $i += 1
    }
    { $_ -eq '-h' -or $_ -eq '--help' } {
      Show-Usage
      exit 0
    }
    default {
      Fail-Arg "error: unknown option: $opt (use --help for usage)"
    }
  }
}

if ($script:ModeFilter -and $script:ModeFilter -notin @('exec', 'resume', 'review')) {
  Fail-Arg "error: unsupported --mode '$($script:ModeFilter)' (expected exec|resume|review)"
}
if ($script:StatusFilter -and $script:StatusFilter -notin @('ok', 'failed', 'interrupted')) {
  Fail-Arg "error: unsupported --status '$($script:StatusFilter)' (expected ok|failed|interrupted)"
}
if ($script:CallerFilter -and $script:CallerFilter -notin @('antigravity', 'claude-code', 'other')) {
  Fail-Arg "error: unsupported --caller '$($script:CallerFilter)' (expected antigravity|claude-code|other)"
}

$userHome = [Environment]::GetFolderPath('UserProfile')
if (-not $userHome) { $userHome = $HOME }

$configFile = ''
if (Test-Path Env:CODEX_WORKER_CONFIG) {
  $configFile = ([string]$env:CODEX_WORKER_CONFIG).Trim()
} elseif ($userHome) {
  $configFile = Join-Path $userHome '.codex-worker\config.toml'
}
$cfgTable = Read-ConfigToml $configFile
$cfgAuditDir = Get-ConfigValue $cfgTable 'audit' 'dir'
$cfgRetention = Get-ConfigValue $cfgTable 'audit' 'retention_days'

$rawAuditDir = if ($script:AuditDirCli) { $script:AuditDirCli }
  elseif (Get-EnvString 'CODEX_WORKER_AUDIT_DIR') { Get-EnvString 'CODEX_WORKER_AUDIT_DIR' }
  elseif ($cfgAuditDir) { $cfgAuditDir }
  elseif ($userHome) { Join-Path $userHome '.codex-worker' }
  else { '' }

if (-not $rawAuditDir) {
  Fail-Arg 'error: unable to resolve audit directory (pass --dir <path>)'
}

$auditDir = Resolve-FullDirPath (Expand-UserHomePath $rawAuditDir $userHome)
$auditFile = Join-Path $auditDir 'audit.jsonl'
$runsDir = Join-Path $auditDir 'runs'

if ($script:RepoFilter) {
  $expandedRepo = Expand-UserHomePath $script:RepoFilter $userHome
  $script:RepoFilter = Resolve-FullDirPath $expandedRepo
  if (Test-Path -LiteralPath $script:RepoFilter -PathType Container) {
    $script:RepoFilterRoot = Invoke-GitTopLevel $script:RepoFilter
  }
}

if ($script:Action -eq 'serve') {
  # Local read-only dashboard: loopback-only TCP listener with a tiny HTTP/1.1 responder.
  # TcpListener avoids http.sys URL ACL reservations and works identically on PS 5.1 and PS 7+.
  $viewerPath = Join-Path $PSScriptRoot 'audit_viewer.html'
  if (-not (Test-Path -LiteralPath $viewerPath -PathType Leaf)) {
    Fail-Arg "error: dashboard page not found next to this script: $viewerPath" 1
  }
  $script:SnapshotMaxBytes = 2097152
  $script:LogTailMaxBytes = 262144
  $script:ActiveJsonMaxBytes = 262144
  $script:LogHeadMaxBytes = 8192
  $script:TraceChunkMaxBytes = 8388608
  $script:TraceLineSkipMaxBytes = 33554432
  $script:TraceTextMaxChars = 16384
  $script:TraceMaxEvents = 1500
  $script:ConfigMaxBytes = 262144
  $script:ModelsCacheMaxBytes = 4194304
  $script:ConfigBodyMaxBytes = 16384
  $script:MissingEtag = 'missing'
  $script:MaxConfigChanges = 32
  $script:WorkerConfigScenes = @('default', 'plan', 'backend', 'review.l1', 'review.l2', 'review.l3', 'imagegen')
  $script:BuiltinSceneEffort = [ordered]@{
    plan        = 'xhigh'
    backend     = 'high'
    'review.l1' = 'high'
    'review.l2' = 'xhigh'
    'review.l3' = 'max'
    imagegen    = 'medium'
  }
  $script:AllowedEfforts = @('low', 'medium', 'high', 'xhigh', 'max', 'ultra')
  $script:AuditModes = @('off', 'index', 'full')
  $script:AuditRawLogModes = @('always', 'on-error', 'never')
  $script:ConfigTemplatePath = Join-Path (Split-Path -Path $PSScriptRoot -Parent) 'config.example.toml'
  $rngBytes = New-Object byte[] 32
  $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
  try { $rng.GetBytes($rngBytes) } finally { $rng.Dispose() }
  $script:WriteToken = ([BitConverter]::ToString($rngBytes)).Replace('-', '').ToLowerInvariant()
  $script:ActiveDir = Join-Path $auditDir 'active'
  $script:SessionsDir = ''
  if (-not $script:NoSessions) {
    $codexHomeEnv = Get-EnvString 'CODEX_HOME'
    $rawSess = if ($codexHomeEnv) {
      Join-Path (Expand-UserHomePath $codexHomeEnv $userHome) 'sessions'
    } elseif ($userHome) {
      Join-Path (Join-Path $userHome '.codex') 'sessions'
    } else { '' }
    if ($rawSess) {
      try { $script:SessionsDir = Resolve-FullDirPath $rawSess } catch { $script:SessionsDir = $rawSess }
    }
  }
  $script:SessionsEnabled = (-not $script:NoSessions) -and [bool]$script:SessionsDir
  $script:SessionFileCache = @{}
  $script:SkipTraceLineRe = New-Object System.Text.RegularExpressions.Regex('^\s*\{.{0,180}"type"\s*:\s*"(world_state|session_meta)"', [System.Text.RegularExpressions.RegexOptions]::Singleline)
  $script:UserBoilerplatePrefixes = @(
    '<environment_context>', '<permissions', '<collaboration_mode>',
    '<user_instructions>', '<skill>', '<agents', '# agents.md instructions'
  )
  $script:DirSep = [string][System.IO.Path]::DirectorySeparatorChar

  function Read-SharedBytes {
    param([string]$PathValue, [long]$MaxBytes, [bool]$FromTail)
    $fs = [System.IO.File]::Open($PathValue, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]'ReadWrite, Delete')
    try {
      $len = $fs.Length
      $take = if ($MaxBytes -gt 0 -and $len -gt $MaxBytes) { $MaxBytes } else { $len }
      if ($FromTail -and $take -lt $len) { [void]$fs.Seek($len - $take, [System.IO.SeekOrigin]::Begin) }
      $buf = New-Object byte[] $take
      $read = 0
      while ($read -lt $take) {
        $n = $fs.Read($buf, $read, [int]($take - $read))
        if ($n -le 0) { break }
        $read += $n
      }
      if ($read -lt $take) { [System.Array]::Resize([ref]$buf, [int]$read) }
      return [PSCustomObject]@{ Bytes = $buf; Truncated = ($take -lt $len) }
    } finally {
      $fs.Dispose()
    }
  }

  function Convert-MsysDrivePath {
    param([string]$PathValue)
    # Translate Git Bash drive-rooted paths (/c/Users/...) so records from run_codex.sh stay readable.
    if ($PathValue -and $PathValue -match '^/([A-Za-z])/(.*)$') {
      return ($Matches[1].ToUpperInvariant() + ':\' + $Matches[2].Replace('/', '\'))
    }
    return $PathValue
  }

  function Get-UncShareRoot {
    param([string]$PathValue)
    if (-not $PathValue) { return '' }
    $norm = $PathValue.Replace('/', '\')
    $low = $norm.ToLowerInvariant()
    $rest = ''
    if ($low.StartsWith('\\?\unc\') -or $low.StartsWith('\\.\unc\')) {
      $rest = $norm.Substring(8)
    } elseif ($norm.StartsWith('\\') -and (-not $low.StartsWith('\\?\')) -and (-not $low.StartsWith('\\.\'))) {
      $rest = $norm.Substring(2)
    } else {
      return ''
    }
    $parts = @($rest.Split('\') | Where-Object { $_ })
    if ($parts.Count -lt 2) { return ('\\' + $rest.ToLowerInvariant()) }
    return ('\\' + $parts[0].ToLowerInvariant() + '\' + $parts[1].ToLowerInvariant())
  }

  $script:AuditUncRoot = Get-UncShareRoot $auditDir
  $script:AuditDirNorm = Normalize-PathForCompare $auditDir
  $script:AuditDirPrefixExact = if ($script:AuditDirNorm.EndsWith('\')) { $script:AuditDirNorm } else { $script:AuditDirNorm + '\' }
  $script:SessionsUncRoot = if ($script:SessionsDir) { Get-UncShareRoot $script:SessionsDir } else { '' }

  function Test-ForeignUnc {
    param([string]$PathValue)
    if (-not $PathValue) { return $false }
    $share = Get-UncShareRoot $PathValue
    return ([bool]$share -and ($share -cne $script:AuditUncRoot))
  }

  function Test-SameWin32Dir {
    param([string]$PathA, [string]$PathB)
    if (-not $PathA -or -not $PathB) { return $false }
    if (-not (Test-Path -LiteralPath $PathA -PathType Container) -or -not (Test-Path -LiteralPath $PathB -PathType Container)) {
      return $false
    }
    if (-not ('CodexWorker.Win32DirId' -as [type])) {
      Add-Type -Namespace CodexWorker -Name Win32DirId -MemberDefinition @'
        [System.Runtime.InteropServices.StructLayout(System.Runtime.InteropServices.LayoutKind.Sequential)]
        public struct BY_HANDLE_FILE_INFORMATION {
          public uint FileAttributes;
          public System.Runtime.InteropServices.ComTypes.FILETIME CreationTime;
          public System.Runtime.InteropServices.ComTypes.FILETIME LastAccessTime;
          public System.Runtime.InteropServices.ComTypes.FILETIME LastWriteTime;
          public uint VolumeSerialNumber;
          public uint FileSizeHigh;
          public uint FileSizeLow;
          public uint NumberOfLinks;
          public uint FileIndexHigh;
          public uint FileIndexLow;
        }
        [System.Runtime.InteropServices.DllImport("kernel32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode, SetLastError = true)]
        public static extern Microsoft.Win32.SafeHandles.SafeFileHandle CreateFileW(
          string lpFileName, uint dwDesiredAccess, uint dwShareMode, System.IntPtr lpSecurityAttributes,
          uint dwCreationDisposition, uint dwFlagsAndAttributes, System.IntPtr hTemplateFile);
        [System.Runtime.InteropServices.DllImport("kernel32.dll", SetLastError = true)]
        public static extern bool GetFileInformationByHandle(
          Microsoft.Win32.SafeHandles.SafeFileHandle hFile, out BY_HANDLE_FILE_INFORMATION lpFileInformation);
        public static bool IsSameDir(string pathA, string pathB) {
          const uint SHARE_ALL = 7u;
          const uint OPEN_EXISTING = 3u;
          const uint FILE_FLAG_BACKUP_SEMANTICS = 0x02000000u;
          using (var hA = CreateFileW(pathA, 0u, SHARE_ALL, System.IntPtr.Zero, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, System.IntPtr.Zero))
          using (var hB = CreateFileW(pathB, 0u, SHARE_ALL, System.IntPtr.Zero, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, System.IntPtr.Zero)) {
            if (hA.IsInvalid || hB.IsInvalid) return false;
            BY_HANDLE_FILE_INFORMATION infoA, infoB;
            if (!GetFileInformationByHandle(hA, out infoA)) return false;
            if (!GetFileInformationByHandle(hB, out infoB)) return false;
            return infoA.VolumeSerialNumber == infoB.VolumeSerialNumber &&
                   infoA.FileIndexHigh == infoB.FileIndexHigh &&
                   infoA.FileIndexLow == infoB.FileIndexLow;
          }
        }
'@
    }
    try { return [CodexWorker.Win32DirId]::IsSameDir($PathA, $PathB) } catch { return $false }
  }

  function Test-SameAuditDir {
    param([string]$OtherPath)
    if (-not $OtherPath -or (Test-ForeignUnc $OtherPath)) { return $false }
    $native = Convert-MsysDrivePath $OtherPath
    if (Test-ForeignUnc $native) { return $false }
    try { $otherFull = Normalize-PathForCompare (Resolve-FullDirPath $native) } catch { return $false }
    if ($otherFull.Equals($script:AuditDirNorm, [System.StringComparison]::Ordinal)) { return $true }
    return (Test-SameWin32Dir $otherFull $script:AuditDirNorm)
  }

  function Read-SnapshotText {
    param([string]$PathValue, [long]$MaxBytes, [bool]$FromTail)
    $res = [ordered]@{ text = ''; truncated = $false; exists = $false }
    if (-not $PathValue -or (Test-ForeignUnc $PathValue)) { return $res }
    $nativePath = Convert-MsysDrivePath $PathValue
    if (Test-ForeignUnc $nativePath) { return $res }
    try { $full = [System.IO.Path]::GetFullPath($nativePath) } catch { return $res }
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { return $res }
    if (Test-IsReparsePoint $full) { return $res }
    # Verify containment strictly: exact prefix or NTFS directory identity (safe on case-sensitive NTFS),
    # and reject any symlink/junction ancestor between the file and the audit directory.
    $exactUnder = $full.StartsWith($script:AuditDirPrefixExact, [System.StringComparison]::Ordinal)
    $reachedAudit = $false
    $parent = Split-Path -Path $full -Parent
    while ($parent) {
      $parentNorm = Normalize-PathForCompare $parent
      if ($parentNorm.Equals($script:AuditDirNorm, [System.StringComparison]::Ordinal)) {
        $reachedAudit = $true
        break
      }
      if ((-not $exactUnder) -and (Test-SameWin32Dir $parentNorm $script:AuditDirNorm)) {
        $reachedAudit = $true
        break
      }
      if (Test-IsReparsePoint $parent) { return $res }
      $nextParent = Split-Path -Path $parent -Parent
      if (-not $nextParent -or $nextParent.Equals($parent, [System.StringComparison]::Ordinal)) { break }
      $parent = $nextParent
    }
    if (-not $reachedAudit) { return $res }
    $data = Read-SharedBytes $full $MaxBytes $FromTail
    $text = $utf8NoBom.GetString($data.Bytes)
    if ($text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }
    if ($FromTail -and $data.Truncated) {
      $nl = $text.IndexOf("`n")
      if ($nl -ge 0) { $text = $text.Substring($nl + 1) }
    }
    $res['text'] = $text
    $res['truncated'] = [bool]$data.Truncated
    $res['exists'] = $true
    return $res
  }

  function Get-ReasonPhrase {
    param([int]$Code)
    switch ($Code) {
      200 { 'OK' } 204 { 'No Content' } 400 { 'Bad Request' } 403 { 'Forbidden' } 404 { 'Not Found' }
      405 { 'Method Not Allowed' } 409 { 'Conflict' } 411 { 'Length Required' }
      413 { 'Payload Too Large' } 415 { 'Unsupported Media Type' }
      431 { 'Request Header Fields Too Large' } default { 'Internal Server Error' }
    }
  }

  function Test-ValidRunId {
    param([string]$Value)
    return ([bool]$Value -and ($Value -cmatch '^[A-Za-z0-9._-]{1,128}$'))
  }

  function Test-ValidUuid {
    param([string]$Value)
    if (-not $Value) { return $false }
    return ($Value.Trim() -match '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$')
  }

  function Test-PidAlive {
    param($PidRaw)
    if ($null -eq $PidRaw -or $PidRaw -is [bool]) { return $false }
    $pidNum = 0
    if (-not [int]::TryParse([string]$PidRaw, [ref]$pidNum) -or $pidNum -le 0) { return $false }
    try {
      $proc = [System.Diagnostics.Process]::GetProcessById($pidNum)
      try {
        return (-not $proc.HasExited)
      } catch [System.ComponentModel.Win32Exception] {
        return $true
      } finally {
        $proc.Dispose()
      }
    } catch [System.ArgumentException] {
      return $false
    } catch [System.ComponentModel.Win32Exception] {
      return $true
    } catch {
      return $false
    }
  }

  function Test-RecordAlive {
    param($Rec)
    if ($null -eq $Rec) { return $false }
    $wp = if ($null -ne $Rec.PSObject.Properties['wrapper_pid']) { $Rec.wrapper_pid } else { $null }
    $cp = if ($null -ne $Rec.PSObject.Properties['child_pid']) { $Rec.child_pid } else { $null }
    return ((Test-PidAlive $wp) -or (Test-PidAlive $cp))
  }

  function Test-PathContainedInRoot {
    param([string]$FullPath, [string]$RootNorm, [string]$RootPrefix)
    if (-not $FullPath -or (Test-IsReparsePoint $FullPath)) { return $false }
    $exactUnder = $FullPath.StartsWith($RootPrefix, [System.StringComparison]::Ordinal)
    $parent = Split-Path -Path $FullPath -Parent
    while ($parent) {
      $parentNorm = Normalize-PathForCompare $parent
      if ($parentNorm.Equals($RootNorm, [System.StringComparison]::Ordinal)) { return $true }
      if ((-not $exactUnder) -and (Test-SameWin32Dir $parentNorm $RootNorm)) { return $true }
      if (Test-IsReparsePoint $parent) { return $false }
      $nextParent = Split-Path -Path $parent -Parent
      if (-not $nextParent -or $nextParent.Equals($parent, [System.StringComparison]::Ordinal)) { break }
      $parent = $nextParent
    }
    return $false
  }

  function Get-LedgerRunIdSet {
    $set = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
    if (-not (Test-Path -LiteralPath $auditFile -PathType Leaf)) { return $set }
    try {
      $ledgerText = $utf8NoBom.GetString((Read-SharedBytes $auditFile 0 $false).Bytes)
      if ($ledgerText.Length -gt 0 -and $ledgerText[0] -eq [char]0xFEFF) { $ledgerText = $ledgerText.Substring(1) }
      foreach ($ln in ($ledgerText -split "`n")) {
        if ($ln.IndexOf('"run_id"', [System.StringComparison]::Ordinal) -lt 0) { continue }
        try { $rec = $ln | ConvertFrom-Json } catch { continue }
        if (Test-ValidRecordObject $rec) {
          $rid = Get-PropString $rec 'run_id'
          if ($rid) { [void]$set.Add($rid) }
        }
      }
    } catch {}
    return $set
  }

  function Find-LedgerRecord {
    param([string]$RunId)
    $found = $null
    if (-not (Test-Path -LiteralPath $auditFile -PathType Leaf)) { return $null }
    $ledgerText = $utf8NoBom.GetString((Read-SharedBytes $auditFile 0 $false).Bytes)
    if ($ledgerText.Length -gt 0 -and $ledgerText[0] -eq [char]0xFEFF) { $ledgerText = $ledgerText.Substring(1) }
    foreach ($ln in ($ledgerText -split "`n")) {
      if ($ln.IndexOf($RunId, [System.StringComparison]::Ordinal) -lt 0) { continue }
      try { $rec = $ln | ConvertFrom-Json } catch { continue }
      if ((Test-ValidRecordObject $rec) -and ((Get-PropString $rec 'run_id') -ceq $RunId)) { $found = $rec }
    }
    return $found
  }

  function Read-ActiveManifest {
    param([string]$FilePath, [string]$ExpectedId = '')
    if (-not $FilePath -or -not (Test-Path -LiteralPath $FilePath -PathType Leaf)) { return $null }
    try { $full = [System.IO.Path]::GetFullPath($FilePath) } catch { return $null }
    if (-not (Test-PathContainedInRoot $full $script:AuditDirNorm $script:AuditDirPrefixExact)) { return $null }
    try {
      if ((Get-Item -LiteralPath $full).Length -gt $script:ActiveJsonMaxBytes) { return $null }
      $txt = $utf8NoBom.GetString((Read-SharedBytes $full $script:ActiveJsonMaxBytes $false).Bytes)
      if ($txt.Length -gt 0 -and $txt[0] -eq [char]0xFEFF) { $txt = $txt.Substring(1) }
      $rec = $txt | ConvertFrom-Json
    } catch { return $null }
    if (-not (Test-ValidRecordObject $rec)) { return $null }
    $rid = Get-PropString $rec 'run_id'
    if (-not (Test-ValidRunId $rid)) { return $null }
    if ($ExpectedId -and ($rid -cne $ExpectedId)) { return $null }
    if ($null -eq $rec.PSObject.Properties['status']) {
      $rec | Add-Member -NotePropertyName 'status' -NotePropertyValue 'running'
    } else {
      $rec.status = 'running'
    }
    return $rec
  }

  function Get-ActiveRuns {
    # Intentionally reads only tiny active/*.json manifests (never raw.log or session rollouts).
    $runs = New-Object System.Collections.Generic.List[object]
    $stale = 0
    if (-not (Test-Path -LiteralPath $script:ActiveDir -PathType Container) -or (Test-IsReparsePoint $script:ActiveDir)) {
      return [PSCustomObject]@{ Runs = @(); Stale = 0 }
    }
    $doneIds = Get-LedgerRunIdSet
    $items = @()
    try { $items = @(Get-ChildItem -LiteralPath $script:ActiveDir -File -ErrorAction SilentlyContinue) } catch { $items = @() }
    foreach ($it in $items) {
      if ($it.Name.StartsWith('.') -or (-not $it.Name.EndsWith('.json', [System.StringComparison]::OrdinalIgnoreCase))) { continue }
      $stem = $it.Name.Substring(0, $it.Name.Length - 5)
      if (-not (Test-ValidRunId $stem) -or $doneIds.Contains($stem)) { continue }
      $rec = Read-ActiveManifest $it.FullName $stem
      if ($null -eq $rec) { continue }
      if (-not (Test-RecordAlive $rec)) { $stale++; continue }
      $runs.Add($rec)
    }
    $sorted = @($runs | Sort-Object -Property @{ Expression = { Get-PropString $_ 'started_at' }; Descending = $true }, @{ Expression = { Get-PropString $_ 'run_id' }; Descending = $true })
    return [PSCustomObject]@{ Runs = $sorted; Stale = $stale }
  }

  function Find-ActiveRecord {
    param([string]$RunId)
    if (-not (Test-ValidRunId $RunId)) { return $null }
    if (-not (Test-Path -LiteralPath $script:ActiveDir -PathType Container) -or (Test-IsReparsePoint $script:ActiveDir)) { return $null }
    return (Read-ActiveManifest (Join-Path $script:ActiveDir ($RunId + '.json')) $RunId)
  }

  function Get-LiveLogHeader {
    param($Rec)
    $sidInit = Get-PropString $Rec 'session_id'
    if (-not $sidInit) { $sidInit = Get-PropString $Rec 'resumed_session_id' }
    $effMod = Get-PropString $Rec 'effective_model'
    if (-not $effMod) { $effMod = Get-PropString $Rec 'requested_model' }
    $effEff = Get-PropString $Rec 'effective_effort'
    if (-not $effEff) { $effEff = Get-PropString $Rec 'requested_effort' }
    $effCwd = Get-PropString $Rec 'effective_cwd'
    if (-not $effCwd) { $effCwd = Get-PropString $Rec 'cwd' }
    $meta = [ordered]@{
      session_id       = $sidInit
      effective_model  = $effMod
      effective_effort = $effEff
      effective_cwd    = $effCwd
      sandbox          = (Get-PropString $Rec 'sandbox')
    }
    $seen = @{}
    foreach ($field in @('err_file', 'log_file')) {
      $p = Get-PropString $Rec $field
      if (-not $p) { continue }
      $snap = Read-SnapshotText $p $script:LogHeadMaxBytes $false
      if (-not $snap.exists -or -not $snap.text) { continue }
      foreach ($rawLine in ($snap.text -split "\r?\n")) {
        $ci = $rawLine.IndexOf(':')
        if ($ci -lt 0) { continue }
        $low = $rawLine.Substring(0, $ci).ToLowerInvariant()
        $v = $rawLine.Substring($ci + 1).Trim()
        if (-not $seen.ContainsKey('session_id') -and $low -eq 'session id' -and (Test-ValidUuid $v)) { $meta.session_id = $v; $seen['session_id'] = $true }
        elseif (-not $seen.ContainsKey('effective_cwd') -and $low -eq 'workdir' -and $v) { $meta.effective_cwd = $v; $seen['effective_cwd'] = $true }
        elseif (-not $seen.ContainsKey('effective_model') -and $low -eq 'model' -and $v) { $meta.effective_model = $v; $seen['effective_model'] = $true }
        elseif (-not $seen.ContainsKey('effective_effort') -and $low -eq 'reasoning effort' -and $v) { $meta.effective_effort = $v; $seen['effective_effort'] = $true }
        elseif (-not $seen.ContainsKey('sandbox') -and $low -eq 'sandbox' -and $v) { $meta.sandbox = $v; $seen['sandbox'] = $true }
      }
    }
    return $meta
  }

  function Read-ActiveLogText {
    param($Rec)
    $logSnap = Read-SnapshotText (Get-PropString $Rec 'log_file') $script:LogTailMaxBytes $true
    $errPath = Get-PropString $Rec 'err_file'
    if (-not $errPath) { return $logSnap }
    $errSnap = Read-SnapshotText $errPath $script:LogTailMaxBytes $true
    if (-not $errSnap.exists -or -not $errSnap.text) { return $logSnap }
    if (-not $logSnap.exists -or -not $logSnap.text) { return $errSnap }
    $sep = if ($errSnap.text.EndsWith("`n")) { '' } else { "`n" }
    $combined = $errSnap.text + $sep + $logSnap.text
    $trunc = [bool]($errSnap.truncated -or $logSnap.truncated)
    $bytes = $utf8NoBom.GetBytes($combined)
    if ($bytes.Length -gt $script:LogTailMaxBytes) {
      $combined = $utf8NoBom.GetString($bytes, $bytes.Length - $script:LogTailMaxBytes, $script:LogTailMaxBytes)
      $nl = $combined.IndexOf("`n")
      if ($nl -ge 0) { $combined = $combined.Substring($nl + 1) }
      $trunc = $true
    }
    return [ordered]@{ text = $combined; truncated = $trunc; exists = $true }
  }

  function Resolve-SafeSessionFile {
    param([string]$Candidate, [string]$SessNorm, [string]$SessPrefix)
    if (-not $Candidate) { return '' }
    $share = Get-UncShareRoot $Candidate
    if ($share -and ($share -cne $script:SessionsUncRoot)) { return '' }
    try { $full = [System.IO.Path]::GetFullPath($Candidate) } catch { return '' }
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { return '' }
    if (-not (Test-PathContainedInRoot $full $SessNorm $SessPrefix)) { return '' }
    return $full
  }

  function Find-RolloutInDir {
    param([string]$DirPath, [string]$SuffixLow, [string]$SessNorm, [string]$SessPrefix)
    if (-not (Test-Path -LiteralPath $DirPath -PathType Container) -or (Test-IsReparsePoint $DirPath)) { return '' }
    try {
      $files = @(Get-ChildItem -LiteralPath $DirPath -File -ErrorAction SilentlyContinue | Sort-Object -Property Name -Descending)
    } catch { return '' }
    foreach ($f in $files) {
      $low = $f.Name.ToLowerInvariant()
      if ($low.StartsWith('rollout-') -and $low.EndsWith($SuffixLow)) {
        $ok = Resolve-SafeSessionFile $f.FullName $SessNorm $SessPrefix
        if ($ok) { return $ok }
      }
    }
    return ''
  }

  function Find-SessionRollout {
    param([string]$SessionId, [string]$StartedAt = '')
    if (-not $script:SessionsEnabled -or -not $script:SessionsDir -or -not (Test-ValidUuid $SessionId)) { return '' }
    if ((Test-IsReparsePoint $script:SessionsDir) -or -not (Test-Path -LiteralPath $script:SessionsDir -PathType Container)) { return '' }
    try { $sessReal = Resolve-FullDirPath $script:SessionsDir } catch { return '' }
    $sessNorm = Normalize-PathForCompare $sessReal
    $sessPrefix = if ($sessNorm.EndsWith('\')) { $sessNorm } else { $sessNorm + '\' }
    $key = $SessionId.Trim().ToLowerInvariant()
    if ($script:SessionFileCache.ContainsKey($key)) {
      $ok = Resolve-SafeSessionFile ([string]$script:SessionFileCache[$key]) $sessNorm $sessPrefix
      if ($ok) { return $ok }
      $script:SessionFileCache.Remove($key)
    }
    $suffixLow = '-' + $key + '.jsonl'
    if ($StartedAt -and $StartedAt.Length -ge 10 -and $StartedAt.Substring(0, 10) -match '^(\d{4})-(\d{2})-(\d{2})$') {
      try {
        $baseDay = New-Object DateTime([int]$Matches[1], [int]$Matches[2], [int]$Matches[3], 0, 0, 0, [DateTimeKind]::Utc)
        foreach ($delta in @(0, -1, 1)) {
          $d = $baseDay.AddDays($delta)
          $candDir = Join-Path (Join-Path (Join-Path $sessReal $d.ToString('yyyy')) $d.ToString('MM')) $d.ToString('dd')
          $hit = Find-RolloutInDir $candDir $suffixLow $sessNorm $sessPrefix
          if ($hit) {
            if ($script:SessionFileCache.Count -ge 512) { $script:SessionFileCache.Clear() }
            $script:SessionFileCache[$key] = $hit
            return $hit
          }
        }
      } catch {}
    }
    $hit = Find-RolloutInDir $sessReal $suffixLow $sessNorm $sessPrefix
    if ($hit) { $script:SessionFileCache[$key] = $hit; return $hit }
    $years = @()
    try { $years = @(Get-ChildItem -LiteralPath $sessReal -Directory -ErrorAction SilentlyContinue | Sort-Object -Property Name -Descending) } catch {}
    foreach ($yr in $years) {
      if (Test-IsReparsePoint $yr.FullName) { continue }
      $months = @()
      try { $months = @(Get-ChildItem -LiteralPath $yr.FullName -Directory -ErrorAction SilentlyContinue | Sort-Object -Property Name -Descending) } catch {}
      foreach ($mo in $months) {
        if (Test-IsReparsePoint $mo.FullName) { continue }
        $days = @()
        try { $days = @(Get-ChildItem -LiteralPath $mo.FullName -Directory -ErrorAction SilentlyContinue | Sort-Object -Property Name -Descending) } catch {}
        foreach ($dy in $days) {
          $hit = Find-RolloutInDir $dy.FullName $suffixLow $sessNorm $sessPrefix
          if ($hit) {
            if ($script:SessionFileCache.Count -ge 512) { $script:SessionFileCache.Clear() }
            $script:SessionFileCache[$key] = $hit
            return $hit
          }
        }
      }
    }
    return ''
  }

  function Limit-TraceText {
    param([string]$Text)
    if ($null -eq $Text) { return [PSCustomObject]@{ Text = ''; Trunc = $false } }
    if ($Text.Length -gt $script:TraceTextMaxChars) {
      return [PSCustomObject]@{ Text = $Text.Substring(0, $script:TraceTextMaxChars); Trunc = $true }
    }
    return [PSCustomObject]@{ Text = $Text; Trunc = $false }
  }

  function Flatten-TraceText {
    param($Val)
    if ($null -eq $Val) { return '' }
    if ($Val -is [string]) { return $Val }
    if ($Val -is [System.Collections.IEnumerable]) {
      $parts = New-Object System.Collections.Generic.List[string]
      foreach ($item in $Val) {
        if ($item -is [string]) {
          if ($item) { $parts.Add($item) }
        } elseif ($null -ne $item -and $item -is [System.Management.Automation.PSCustomObject]) {
          $txt = Get-PropString $item 'text'
          if (-not $txt) { $txt = Get-PropString $item 'summary_text' }
          if ($txt) { $parts.Add($txt) }
        }
      }
      return ($parts -join "`n")
    }
    if ($Val -is [System.Management.Automation.PSCustomObject]) {
      $txt = Get-PropString $Val 'text'
      if ($txt) { return $txt }
      try { return ($Val | ConvertTo-Json -Depth 5 -Compress) } catch { return [string]$Val }
    }
    return [string]$Val
  }

  function Get-OptLong {
    param($Obj, [string]$Name)
    if ($null -eq $Obj -or $null -eq $Obj.PSObject.Properties[$Name]) { return $null }
    $v = $Obj.PSObject.Properties[$Name].Value
    if ($null -eq $v -or $v -is [bool]) { return $null }
    $out = [long]0
    if ([long]::TryParse([string]$v, [System.Globalization.NumberStyles]::Integer, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$out)) { return $out }
    return $null
  }

  function Extract-UsageObj {
    param($Obj, $CtxWin = $null)
    if ($null -eq $Obj -or $Obj -isnot [System.Management.Automation.PSCustomObject]) { return $null }
    $cw = $null
    if ($null -ne $CtxWin -and $CtxWin -isnot [bool]) {
      $tmpCw = [long]0
      if ([long]::TryParse([string]$CtxWin, [ref]$tmpCw)) { $cw = $tmpCw }
    }
    $u = [ordered]@{
      input            = (Get-OptLong $Obj 'input_tokens')
      cached_input     = (Get-OptLong $Obj 'cached_input_tokens')
      output           = (Get-OptLong $Obj 'output_tokens')
      reasoning_output = (Get-OptLong $Obj 'reasoning_output_tokens')
      total            = (Get-OptLong $Obj 'total_tokens')
      ctx_window       = $cw
    }
    if ($null -eq $u.input -and $null -eq $u.cached_input -and $null -eq $u.output -and $null -eq $u.reasoning_output -and $null -eq $u.total -and $null -eq $u.ctx_window) {
      return $null
    }
    return $u
  }

  function Get-TraceTurnId {
    param($Payload)
    $tid = Get-PropString $Payload 'turn_id'
    if ($tid) { return $tid }
    if ($null -ne $Payload.PSObject.Properties['internal_chat_message_metadata_passthrough']) {
      $meta = $Payload.internal_chat_message_metadata_passthrough
      if ($meta -is [System.Management.Automation.PSCustomObject]) { return (Get-PropString $meta 'turn_id') }
    }
    return ''
  }

  function Test-UserBoilerplate {
    param([string]$Text)
    $low = $Text.TrimStart().ToLowerInvariant()
    foreach ($pref in $script:UserBoilerplatePrefixes) {
      if ($low.StartsWith($pref, [System.StringComparison]::Ordinal)) { return $true }
    }
    return $false
  }

  function Convert-TraceLine {
    param([byte[]]$Buf, [int]$Start, [int]$Len, [bool]$IsFirst)
    if ($Len -le 0) { return $null }
    $headLen = [Math]::Min($Len, 240)
    $head = $utf8NoBom.GetString($Buf, $Start, $headLen)
    if ($script:SkipTraceLineRe.IsMatch($head)) { return $null }
    $text = $utf8NoBom.GetString($Buf, $Start, $Len)
    if ($IsFirst -and $text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }
    $text = $text.Trim()
    if (-not $text) { return $null }
    try { $obj = $text | ConvertFrom-Json } catch { return $null }
    if ($null -eq $obj -or $obj -isnot [System.Management.Automation.PSCustomObject]) { return $null }
    $otype = Get-PropString $obj 'type'
    $ts = Get-PropString $obj 'timestamp'
    if ($null -eq $obj.PSObject.Properties['payload']) { return $null }
    $p = $obj.payload
    if ($null -eq $p -or $p -isnot [System.Management.Automation.PSCustomObject]) { return $null }

    if ($otype -ceq 'turn_context') {
      $eff = Get-PropString $p 'effort'
      if (-not $eff -and $null -ne $p.PSObject.Properties['collaboration_mode'] -and $p.collaboration_mode -is [System.Management.Automation.PSCustomObject]) {
        $cm = $p.collaboration_mode
        if ($null -ne $cm.PSObject.Properties['settings'] -and $cm.settings -is [System.Management.Automation.PSCustomObject]) {
          $eff = Get-PropString $cm.settings 'reasoning_effort'
        }
      }
      return [PSCustomObject]@{
        Ev    = [ordered]@{ k = 'turn_ctx'; ts = $ts; tid = (Get-TraceTurnId $p); model = (Get-PropString $p 'model'); effort = $eff; cwd = (Get-PropString $p 'cwd') }
        Usage = $null
      }
    }
    if ($otype -ceq 'token_usage_record') {
      $uSrc = if ($null -ne $p.PSObject.Properties['thread_token_usage'] -and $p.thread_token_usage -is [System.Management.Automation.PSCustomObject]) { $p.thread_token_usage } elseif ($null -ne $p.PSObject.Properties['usage']) { $p.usage } else { $null }
      $u = Extract-UsageObj $uSrc $null
      if ($null -ne $u -and $null -ne $p.PSObject.Properties['turn_token_usage'] -and $p.turn_token_usage -is [System.Management.Automation.PSCustomObject]) {
        $u['turn_total'] = Get-OptLong $p.turn_token_usage 'total_tokens'
      }
      return [PSCustomObject]@{ Ev = $null; Usage = $u }
    }
    if ($otype -ceq 'event_msg') {
      $pt = Get-PropString $p 'type'
      $tid = Get-TraceTurnId $p
      switch -CaseSensitive ($pt) {
        'task_started' {
          return [PSCustomObject]@{ Ev = [ordered]@{ k = 'turn_start'; ts = $ts; tid = $tid; ctx_window = (Get-OptLong $p 'model_context_window') }; Usage = $null }
        }
        'task_complete' {
          return [PSCustomObject]@{ Ev = [ordered]@{ k = 'turn_end'; ts = $ts; tid = $tid; dur_ms = (Get-OptLong $p 'duration_ms') }; Usage = $null }
        }
        'turn_aborted' {
          return [PSCustomObject]@{ Ev = [ordered]@{ k = 'turn_abort'; ts = $ts; tid = $tid; reason = (Get-PropString $p 'reason') }; Usage = $null }
        }
        'agent_reasoning' {
          $rt = Limit-TraceText ((Get-PropString $p 'text').Trim())
          if ($rt.Text) {
            return [PSCustomObject]@{ Ev = [ordered]@{ k = 'reasoning'; ts = $ts; tid = $tid; text = $rt.Text; enc = $false; trunc = $rt.Trunc }; Usage = $null }
          }
        }
        'token_count' {
          if ($null -ne $p.PSObject.Properties['info'] -and $p.info -is [System.Management.Automation.PSCustomObject]) {
            $info = $p.info
            $uSrc = if ($null -ne $info.PSObject.Properties['total_token_usage'] -and $info.total_token_usage -is [System.Management.Automation.PSCustomObject]) { $info.total_token_usage } elseif ($null -ne $info.PSObject.Properties['last_token_usage']) { $info.last_token_usage } else { $null }
            $cw = if ($null -ne $info.PSObject.Properties['model_context_window']) { $info.model_context_window } else { $null }
            return [PSCustomObject]@{ Ev = $null; Usage = (Extract-UsageObj $uSrc $cw) }
          }
        }
      }
      return $null
    }
    if ($otype -ceq 'response_item') {
      $pt = Get-PropString $p 'type'
      $tid = Get-TraceTurnId $p
      switch -CaseSensitive ($pt) {
        'reasoning' {
          $rtxt = if ($null -ne $p.PSObject.Properties['summary']) { (Flatten-TraceText $p.summary).Trim() } else { '' }
          if (-not $rtxt -and $null -ne $p.PSObject.Properties['content']) { $rtxt = (Flatten-TraceText $p.content).Trim() }
          $hasEnc = [bool](Get-PropString $p 'encrypted_content')
          if ($rtxt -or $hasEnc) {
            $rt = Limit-TraceText $rtxt
            return [PSCustomObject]@{ Ev = [ordered]@{ k = 'reasoning'; ts = $ts; tid = $tid; text = $rt.Text; enc = ((-not $rt.Text) -and $hasEnc); trunc = $rt.Trunc }; Usage = $null }
          }
        }
        'message' {
          $role = Get-PropString $p 'role'
          if ($role -cne 'assistant' -and $role -cne 'user') { return $null }
          $mtxt = if ($null -ne $p.PSObject.Properties['content']) { (Flatten-TraceText $p.content).Trim() } else { '' }
          if (-not $mtxt) { return $null }
          if ($role -ceq 'user' -and (Test-UserBoilerplate $mtxt)) { return $null }
          $mt = Limit-TraceText $mtxt
          return [PSCustomObject]@{ Ev = [ordered]@{ k = 'msg'; ts = $ts; tid = $tid; role = $role; phase = (Get-PropString $p 'phase'); text = $mt.Text; trunc = $mt.Trunc }; Usage = $null }
        }
        { $_ -ceq 'function_call' -or $_ -ceq 'custom_tool_call' } {
          $keyName = if ($pt -ceq 'function_call') { 'arguments' } else { 'input' }
          $rawIn = if ($null -ne $p.PSObject.Properties[$keyName]) { $p.PSObject.Properties[$keyName].Value } else { '' }
          $inStr = if ($rawIn -is [string]) { $rawIn } elseif ($null -eq $rawIn) { '' } else { ($rawIn | ConvertTo-Json -Depth 5 -Compress) }
          $it = Limit-TraceText $inStr
          $cid = Get-PropString $p 'call_id'
          $idVal = Get-PropString $p 'id'
          if (-not $cid) { $cid = $idVal }
          $nm = Get-PropString $p 'name'
          if (-not $nm) { $nm = 'tool' }
          return [PSCustomObject]@{ Ev = [ordered]@{ k = 'tool_call'; ts = $ts; tid = $tid; cid = $cid; id = $idVal; name = $nm; input = $it.Text; trunc = $it.Trunc }; Usage = $null }
        }
        'local_shell_call' {
          $cmdStr = ''
          if ($null -ne $p.PSObject.Properties['action'] -and $p.action -is [System.Management.Automation.PSCustomObject] -and $null -ne $p.action.PSObject.Properties['command']) {
            $cv = $p.action.command
            $cmdStr = if ($cv -is [System.Array]) { (@($cv | ForEach-Object { [string]$_ }) -join ' ') } else { [string]$cv }
          }
          $it = Limit-TraceText $cmdStr
          $cid = Get-PropString $p 'call_id'
          $idVal = Get-PropString $p 'id'
          if (-not $cid) { $cid = $idVal }
          return [PSCustomObject]@{ Ev = [ordered]@{ k = 'tool_call'; ts = $ts; tid = $tid; cid = $cid; id = $idVal; name = 'shell'; input = $it.Text; trunc = $it.Trunc }; Usage = $null }
        }
        'web_search_call' {
          $q = ''
          if ($null -ne $p.PSObject.Properties['action'] -and $p.action -is [System.Management.Automation.PSCustomObject]) {
            $q = Get-PropString $p.action 'query'
            if (-not $q -and $null -ne $p.action.PSObject.Properties['queries'] -and $p.action.queries -is [System.Array]) {
              $q = (@($p.action.queries | ForEach-Object { [string]$_ }) -join ', ')
            }
          }
          if (-not $q) { $q = Get-PropString $p 'query' }
          $it = Limit-TraceText $q
          $cid = Get-PropString $p 'call_id'
          $idVal = Get-PropString $p 'id'
          if (-not $cid) { $cid = $idVal }
          return [PSCustomObject]@{ Ev = [ordered]@{ k = 'tool_call'; ts = $ts; tid = $tid; cid = $cid; id = $idVal; name = 'web_search'; input = $it.Text; trunc = $it.Trunc }; Usage = $null }
        }
        { $_ -ceq 'function_call_output' -or $_ -ceq 'custom_tool_call_output' } {
          $rawOut = if ($null -ne $p.PSObject.Properties['output']) { Flatten-TraceText $p.output } else { '' }
          $ot = Limit-TraceText $rawOut
          $cid = Get-PropString $p 'call_id'
          $idVal = Get-PropString $p 'id'
          if (-not $cid) { $cid = $idVal }
          return [PSCustomObject]@{ Ev = [ordered]@{ k = 'tool_out'; ts = $ts; tid = $tid; cid = $cid; id = $idVal; name = (Get-PropString $p 'name'); output = $ot.Text; trunc = $ot.Trunc }; Usage = $null }
        }
      }
    }
    return $null
  }

  function Read-TraceChunk {
    param([string]$FilePath, [long]$StartOffset, [bool]$IsActive)
    $size = (Get-Item -LiteralPath $FilePath).Length
    $offset = if ($StartOffset -lt 0) { [long]0 } else { $StartOffset }
    $reset = $false
    if ($offset -gt $size) { $offset = [long]0; $reset = $true }
    if ($offset -eq $size) {
      return [ordered]@{ offset = $size; size = $size; reset = $reset; unchanged = $true; has_more = $false; events = @(); usage = $null }
    }
    $fs = [System.IO.File]::Open($FilePath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]'ReadWrite, Delete')
    try {
      [void]$fs.Seek($offset, [System.IO.SeekOrigin]::Begin)
      $want = [int][Math]::Min([long]$script:TraceChunkMaxBytes, $size - $offset)
      $buf = New-Object byte[] $want
      $got = 0
      while ($got -lt $want) {
        $n = $fs.Read($buf, $got, $want - $got)
        if ($n -le 0) { break }
        $got += $n
      }
      if ($got -le 0) {
        return [ordered]@{ offset = $offset; size = $size; reset = $reset; unchanged = $true; has_more = $false; events = @(); usage = $null }
      }
      $nlLast = [Array]::LastIndexOf($buf, [byte]10, $got - 1, $got)
      $chunkLen = 0
      if ($nlLast -lt 0) {
        if (($offset + $got) -lt $size) {
          $skipped = [long]$got
          $scan = New-Object byte[] 262144
          while ($skipped -lt $script:TraceLineSkipMaxBytes) {
            $n = $fs.Read($scan, 0, $scan.Length)
            if ($n -le 0) { break }
            $pos = [Array]::IndexOf($scan, [byte]10, 0, $n)
            if ($pos -ge 0) {
              $nextOff = $offset + $skipped + $pos + 1
              return [ordered]@{ offset = $nextOff; size = $size; reset = $reset; unchanged = $false; has_more = ($nextOff -lt $size); events = @(); usage = $null }
            }
            $skipped += $n
          }
          $nextOff = [Math]::Min($size, $offset + $skipped)
          return [ordered]@{ offset = $nextOff; size = $size; reset = $reset; unchanged = $false; has_more = ($nextOff -lt $size); events = @(); usage = $null }
        }
        if ($IsActive) {
          return [ordered]@{ offset = $offset; size = $size; reset = $reset; unchanged = $true; has_more = $false; events = @(); usage = $null }
        }
        $chunkLen = $got
      } else {
        $chunkLen = $nlLast + 1
      }
      $events = New-Object System.Collections.Generic.List[object]
      $latestUsage = $null
      $curOff = $offset
      $pos = 0
      while ($pos -lt $chunkLen) {
        $nl = [Array]::IndexOf($buf, [byte]10, $pos, $chunkLen - $pos)
        $lineLen = if ($nl -lt 0) { $chunkLen - $pos } else { $nl - $pos }
        $lineEnd = if ($nl -lt 0) { $chunkLen } else { $nl + 1 }
        $parsed = Convert-TraceLine $buf $pos $lineLen ($curOff -eq 0)
        $curOff = $offset + $lineEnd
        $pos = $lineEnd
        if ($null -ne $parsed) {
          if ($null -ne $parsed.Usage) {
            if ($null -eq $latestUsage) {
              $latestUsage = $parsed.Usage
            } else {
              foreach ($uk in @($parsed.Usage.Keys)) {
                if ($null -ne $parsed.Usage[$uk]) { $latestUsage[$uk] = $parsed.Usage[$uk] }
              }
            }
          }
          if ($null -ne $parsed.Ev) {
            $events.Add($parsed.Ev)
            if ($events.Count -ge $script:TraceMaxEvents) { break }
          }
        }
      }
      # ToArray(), not @($events): PowerShell throws "Argument types do not match" for @() over a List[object] inside a hashtable literal.
      return [ordered]@{ offset = $curOff; size = $size; reset = $reset; unchanged = $false; has_more = ($curOff -lt $size); events = $events.ToArray(); usage = $latestUsage }
    } finally {
      $fs.Dispose()
    }
  }

  function Test-ConstantTimeEquals {
    param([string]$Left, [string]$Right)
    $lb = $utf8NoBom.GetBytes($Left)
    $rb = $utf8NoBom.GetBytes($Right)
    $diff = $lb.Length -bxor $rb.Length
    $maxLen = [Math]::Max($lb.Length, $rb.Length)
    for ($i = 0; $i -lt $maxLen; $i++) {
      $a = if ($i -lt $lb.Length) { $lb[$i] } else { [byte]0 }
      $b = if ($i -lt $rb.Length) { $rb[$i] } else { [byte]0 }
      $diff = $diff -bor ($a -bxor $b)
    }
    return ($diff -eq 0)
  }

  function Get-Sha256Hex {
    param([byte[]]$Data)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
      $hash = $sha.ComputeHash($Data)
      return ([BitConverter]::ToString($hash)).Replace('-', '').ToLowerInvariant()
    } finally {
      $sha.Dispose()
    }
  }

  function Resolve-ServeWorkerConfigPath {
    if (Test-Path Env:CODEX_WORKER_CONFIG) {
      # Trim so whitespace-only values also disable config on Windows, where Win32 drops empty env vars.
      $raw = ([string]$env:CODEX_WORKER_CONFIG).Trim()
      if (-not $raw) {
        return [ordered]@{ Path = ''; Disabled = $true }
      }
      $exp = Expand-UserHomePath $raw $userHome
      return [ordered]@{ Path = [System.IO.Path]::GetFullPath($exp); Disabled = $false }
    }
    $defPath = if ($userHome) { Join-Path $userHome '.codex-worker\config.toml' } else { '' }
    return [ordered]@{ Path = $defPath; Disabled = $false }
  }

  function Resolve-ServeCodexHome {
    $raw = Get-EnvString 'CODEX_HOME'
    if ($raw) {
      return [System.IO.Path]::GetFullPath((Expand-UserHomePath $raw $userHome))
    }
    if ($userHome) {
      return [System.IO.Path]::GetFullPath((Join-Path $userHome '.codex'))
    }
    return ''
  }

  function Read-SmallRegularFile {
    param([string]$FilePath, [long]$MaxBytes)
    if (-not $FilePath) { return $null }
    try {
      if (Test-IsReparsePoint $FilePath) { return $null }
      if (-not (Test-Path -LiteralPath $FilePath -PathType Leaf)) { return $null }
      $fi = Get-Item -LiteralPath $FilePath -Force -ErrorAction Stop
      if ($fi.PSIsContainer -or $fi.Length -gt $MaxBytes) { return $null }
      return ,([System.IO.File]::ReadAllBytes($FilePath))
    } catch {
      return $null
    }
  }

  function Remove-LeadingBom {
    param([string]$Text)
    if ($Text.Length -gt 0 -and $Text[0] -eq [char]0xFEFF) { return $Text.Substring(1) }
    return $Text
  }

  function Split-ConfigText {
    param([string]$Text)
    $bom = ($Text.Length -gt 0 -and $Text[0] -eq [char]0xFEFF)
    $body = if ($bom) { $Text.Substring(1) } else { $Text }
    $eol = if ($body.Contains("`r`n")) { "`r`n" } else { "`n" }
    $trailingNl = ($body.Length -eq 0) -or $body.EndsWith("`n")
    $rawArr = [regex]::Split($body, "`r?`n")
    $lines = New-Object System.Collections.Generic.List[string]
    foreach ($ln in $rawArr) { $lines.Add($ln) }
    if ($trailingNl -and $lines.Count -gt 0 -and $lines[$lines.Count - 1] -eq '') {
      $lines.RemoveAt($lines.Count - 1)
    }
    return [ordered]@{ Lines = $lines; Bom = $bom; Eol = $eol; TrailingNewline = $trailingNl }
  }

  function Join-ConfigText {
    param([System.Collections.Generic.List[string]]$Lines, [bool]$Bom, [string]$Eol, [bool]$TrailingNewline)
    $body = ($Lines.ToArray() -join $Eol)
    if ($TrailingNewline -and $Lines.Count -gt 0) { $body += $Eol }
    if ($Bom) { return ([string][char]0xFEFF) + $body }
    return $body
  }

  function Read-ValueToken {
    param([string]$Raw, [int]$Start)
    $i = $Start
    $len = $Raw.Length
    while ($i -lt $len -and ($Raw[$i] -eq ' ' -or $Raw[$i] -eq "`t")) { $i++ }
    if ($i -ge $len) { return [ordered]@{ Value = ''; End = $i } }
    $q = $Raw[$i]
    if ($q -eq '"' -or $q -eq "'") {
      $sb = New-Object System.Text.StringBuilder
      $esc = $false
      for ($j = $i + 1; $j -lt $len; $j++) {
        $c = $Raw[$j]
        if ($q -eq '"' -and $esc) {
          if ($c -eq 'n') { [void]$sb.Append("`n") }
          elseif ($c -eq 't') { [void]$sb.Append("`t") }
          else { [void]$sb.Append($c) }
          $esc = $false
        } elseif ($q -eq '"' -and $c -eq '\') {
          $esc = $true
        } elseif ($c -eq $q) {
          return [ordered]@{ Value = $sb.ToString(); End = ($j + 1) }
        } else {
          [void]$sb.Append($c)
        }
      }
      return [ordered]@{ Value = $sb.ToString(); End = $len }
    }
    $hash = $Raw.IndexOf('#', $i)
    $end = if ($hash -ge 0) { $hash } else { $len }
    while ($end -gt $i -and ($Raw[$end - 1] -eq ' ' -or $Raw[$end - 1] -eq "`t")) { $end-- }
    return [ordered]@{ Value = $Raw.Substring($i, $end - $i).Trim(); End = $end }
  }

  function Get-AnalyzedConfigLines {
    param([System.Collections.Generic.List[string]]$Lines)
    $infos = New-Object System.Collections.Generic.List[object]
    $values = @{}
    $section = 'default'
    foreach ($raw in $Lines) {
      $line = $raw.Trim()
      if (-not $line) {
        $infos.Add([ordered]@{ Section = $section; Kind = 'blank'; Key = ''; ValueEnd = 0 })
        continue
      }
      if ($line.StartsWith('#')) {
        $infos.Add([ordered]@{ Section = $section; Kind = 'comment'; Key = ''; ValueEnd = 0 })
        continue
      }
      if ($line.StartsWith('[')) {
        $end = $line.IndexOf(']')
        if ($end -gt 0) { $section = $line.Substring(1, $end - 1).Trim() }
        $infos.Add([ordered]@{ Section = $section; Kind = 'header'; Key = ''; ValueEnd = 0 })
        continue
      }
      $eqRaw = $raw.IndexOf('=')
      $eqTrim = $line.IndexOf('=')
      if ($eqTrim -gt 0 -and $eqRaw -ge 0) {
        $key = $raw.Substring(0, $eqRaw).Trim()
        $tok = Read-ValueToken $raw ($eqRaw + 1)
        $infos.Add([ordered]@{ Section = $section; Kind = 'kv'; Key = $key; ValueEnd = $tok.End })
        $values["$section`0$key"] = $tok.Value
        continue
      }
      $infos.Add([ordered]@{ Section = $section; Kind = 'other'; Key = ''; ValueEnd = 0 })
    }
    return [ordered]@{ Infos = $infos; Values = $values }
  }

  function ConvertFrom-WorkerConfigText {
    param([string]$Text)
    $split = Split-ConfigText $Text
    $an = Get-AnalyzedConfigLines $split.Lines
    $vals = $an.Values
    $scenes = [ordered]@{}
    foreach ($sc in $script:WorkerConfigScenes) {
      $mKey = "$sc`0model"
      $eKey = "$sc`0effort"
      $scenes[$sc] = [ordered]@{
        model  = if ($vals.ContainsKey($mKey)) { [string]$vals[$mKey] } else { '' }
        effort = if ($vals.ContainsKey($eKey)) { [string]$vals[$eKey] } else { '' }
      }
    }
    $audit = [ordered]@{
      mode           = if ($vals.ContainsKey("audit`0mode")) { [string]$vals["audit`0mode"] } else { '' }
      raw_log        = if ($vals.ContainsKey("audit`0raw_log")) { [string]$vals["audit`0raw_log"] } else { '' }
      retention_days = if ($vals.ContainsKey("audit`0retention_days")) { [string]$vals["audit`0retention_days"] } else { '' }
      dir            = if ($vals.ContainsKey("audit`0dir")) { [string]$vals["audit`0dir"] } else { '' }
    }
    return [ordered]@{ Scenes = $scenes; Audit = $audit }
  }

  function Read-CodexTopLevel {
    param([string]$Text)
    $split = Split-ConfigText $Text
    $model = ''
    $effort = ''
    foreach ($raw in $split.Lines) {
      $line = $raw.Trim()
      if (-not $line -or $line.StartsWith('#')) { continue }
      if ($line.StartsWith('[')) { break }
      $eq = $raw.IndexOf('=')
      if ($eq -le 0) { continue }
      $key = $raw.Substring(0, $eq).Trim()
      if ($key -cne 'model' -and $key -cne 'model_reasoning_effort') { continue }
      $tok = Read-ValueToken $raw ($eq + 1)
      if ($key -ceq 'model') { $model = $tok.Value } else { $effort = $tok.Value }
    }
    return [ordered]@{ Model = $model; Effort = $effort }
  }

  function Test-ConfigChangeValid {
    param($Change)
    if ($null -eq $Change -or $Change -is [string] -or $Change -is [System.Array] -or $Change.GetType().IsPrimitive) {
      return 'each change must be an object'
    }
    $sp = $Change.PSObject.Properties['section']
    $kp = $Change.PSObject.Properties['key']
    $vp = $Change.PSObject.Properties['value']
    $section = if ($null -ne $sp) { $sp.Value } else { $null }
    $key = if ($null -ne $kp) { $kp.Value } else { $null }
    $value = if ($null -ne $vp) { $vp.Value } else { $null }
    if ($section -isnot [string] -or $key -isnot [string] -or $value -isnot [string]) {
      return "invalid value for $section.$key"
    }
    if ($section -ceq 'audit') {
      if ($key -ceq 'mode') {
        if ($value -ne '' -and ($script:AuditModes -cnotcontains $value)) {
          return ("audit.mode must be one of " + ($script:AuditModes -join '|'))
        }
        return ''
      }
      if ($key -ceq 'raw_log') {
        if ($value -ne '' -and ($script:AuditRawLogModes -cnotcontains $value)) {
          return ("audit.raw_log must be one of " + ($script:AuditRawLogModes -join '|'))
        }
        return ''
      }
      if ($key -ceq 'retention_days') {
        if ($value -ne '' -and ($value -cnotmatch '\A(0|[1-9][0-9]{0,5})\z')) {
          return 'audit.retention_days must be an integer between 0 and 999999'
        }
        return ''
      }
      return "audit.$key cannot be edited here"
    }
    if ($script:WorkerConfigScenes -cnotcontains $section) {
      return "unknown section '$section'"
    }
    if ($key -ceq 'model') {
      if ($value -ne '' -and ($value -cnotmatch '\A[A-Za-z0-9][A-Za-z0-9._:/-]{0,63}\z')) {
        return "$section.model must match ^[A-Za-z0-9][A-Za-z0-9._:/-]{0,63}$"
      }
      return ''
    }
    if ($key -ceq 'effort') {
      if ($value -ne '' -and ($script:AllowedEfforts -cnotcontains $value)) {
        return ("$section.effort must be one of " + ($script:AllowedEfforts -join '|'))
      }
      return ''
    }
    return "$section.$key is not an editable key"
  }

  function Format-ConfigValue {
    param([string]$Key, [string]$Value)
    if ($Key -ceq 'retention_days') {
      if ($Value -eq '') { return '0' }
      return $Value
    }
    return '"' + $Value + '"'
  }

  function Apply-OneConfigChange {
    param([System.Collections.Generic.List[string]]$Lines, [string]$Section, [string]$Key, [string]$Value)
    $an = Get-AnalyzedConfigLines $Lines
    $infos = $an.Infos
    $newVal = Format-ConfigValue $Key $Value
    $lastKv = -1
    for ($i = 0; $i -lt $infos.Count; $i++) {
      $info = $infos[$i]
      if ($info.Kind -ceq 'kv' -and $info.Section -ceq $Section -and $info.Key -ceq $Key) { $lastKv = $i }
    }
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($ln in $Lines) { $out.Add($ln) }
    if ($lastKv -ge 0) {
      $raw = $Lines[$lastKv]
      $indent = if ($raw -match '^(\s*)') { $Matches[1] } else { '' }
      $rest = $raw.Substring($infos[$lastKv].ValueEnd)
      $out[$lastKv] = "${indent}${Key} = ${newVal}${rest}"
      return ,$out
    }
    $lastHeader = -1
    for ($i = 0; $i -lt $infos.Count; $i++) {
      if ($infos[$i].Kind -ceq 'header' -and $infos[$i].Section -ceq $Section) { $lastHeader = $i }
    }
    $newLine = "${Key} = ${newVal}"
    if ($lastHeader -ge 0) {
      $insertAt = $lastHeader + 1
      for ($i = $lastHeader + 1; $i -lt $infos.Count -and $infos[$i].Kind -cne 'header'; $i++) {
        if ($infos[$i].Kind -ceq 'kv') { $insertAt = $i + 1 }
      }
      $out.Insert($insertAt, $newLine)
      return ,$out
    }
    if ($out.Count -gt 0 -and $out[$out.Count - 1].Trim() -ne '') { $out.Add('') }
    $out.Add("[$Section]")
    $out.Add($newLine)
    return ,$out
  }

  function Apply-ConfigChanges {
    param([string]$Text, [object[]]$Changes)
    if ($null -eq $Changes -or $Changes.Length -eq 0) {
      return [ordered]@{ Ok = $false; Error = 'no changes to apply' }
    }
    if ($Changes.Length -gt $script:MaxConfigChanges) {
      return [ordered]@{ Ok = $false; Error = "at most $($script:MaxConfigChanges) changes per save" }
    }
    foreach ($ch in $Changes) {
      $err = Test-ConfigChangeValid $ch
      if ($err) { return [ordered]@{ Ok = $false; Error = $err } }
    }
    $split = Split-ConfigText $Text
    $lines = $split.Lines
    foreach ($ch in $Changes) {
      $lines = Apply-OneConfigChange $lines ([string]$ch.section) ([string]$ch.key) ([string]$ch.value)
    }
    return [ordered]@{ Ok = $true; Text = (Join-ConfigText $lines $split.Bom $split.Eol $true) }
  }

  function Read-ModelsCache {
    param([byte[]]$Bytes)
    $models = New-Object System.Collections.Generic.List[object]
    $fetchedAt = $null
    if ($null -eq $Bytes) { return [ordered]@{ Models = $models.ToArray(); FetchedAt = $null } }
    $obj = $null
    try { $obj = (Remove-LeadingBom ($utf8NoBom.GetString($Bytes))) | ConvertFrom-Json } catch { $obj = $null }
    if ($null -eq $obj -or $obj -is [string] -or $obj -is [System.Array]) {
      return [ordered]@{ Models = $models.ToArray(); FetchedAt = $null }
    }
    $faProp = $obj.PSObject.Properties['fetched_at']
    if ($null -ne $faProp -and $faProp.Value -is [string]) { $fetchedAt = $faProp.Value }
    $mProp = $obj.PSObject.Properties['models']
    $list = @()
    if ($null -ne $mProp -and $mProp.Value -is [System.Array]) { $list = $mProp.Value }
    foreach ($item in $list) {
      if ($null -eq $item -or $item -is [string] -or $item -is [System.Array]) { continue }
      $slugP = $item.PSObject.Properties['slug']
      $slug = if ($null -ne $slugP -and $slugP.Value -is [string]) { $slugP.Value } else { '' }
      $visP = $item.PSObject.Properties['visibility']
      if (-not $slug -or ($null -ne $visP -and $visP.Value -is [string] -and $visP.Value -cne 'list')) { continue }
      $effList = New-Object System.Collections.Generic.List[string]
      $srlP = $item.PSObject.Properties['supported_reasoning_levels']
      if ($null -ne $srlP -and $srlP.Value -is [System.Array]) {
        foreach ($lvl in $srlP.Value) {
          $ev = $null
          if ($lvl -is [string]) { $ev = $lvl }
          elseif ($null -ne $lvl) {
            $ep = $lvl.PSObject.Properties['effort']
            if ($null -ne $ep -and $ep.Value -is [string]) { $ev = $ep.Value }
          }
          if ($ev -is [string] -and ($script:AllowedEfforts -ccontains $ev)) { $effList.Add($ev) }
        }
      }
      $dnP = $item.PSObject.Properties['display_name']
      $descP = $item.PSObject.Properties['description']
      $deP = $item.PSObject.Properties['default_reasoning_level']
      $models.Add([ordered]@{
        slug           = $slug
        display_name   = if ($null -ne $dnP -and $dnP.Value -is [string]) { $dnP.Value } else { $slug }
        description    = if ($null -ne $descP -and $descP.Value -is [string]) { $descP.Value } else { '' }
        default_effort = if ($null -ne $deP -and $deP.Value -is [string]) { $deP.Value } else { '' }
        efforts        = $effList.ToArray()
      })
    }
    return [ordered]@{ Models = $models.ToArray(); FetchedAt = $fetchedAt }
  }

  function Get-WorkerConfigSnapshot {
    $loc = Resolve-ServeWorkerConfigPath
    $buf = $null
    if ($loc.Path) { $buf = Read-SmallRegularFile $loc.Path $script:ConfigMaxBytes }
    $text = if ($null -ne $buf) { Remove-LeadingBom ($utf8NoBom.GetString($buf)) } else { '' }
    $parsed = ConvertFrom-WorkerConfigText $text

    $codexHome = Resolve-ServeCodexHome
    $codexCfgPath = if ($codexHome) { Join-Path $codexHome 'config.toml' } else { '' }
    $codexBuf = $null
    if ($codexCfgPath) { $codexBuf = Read-SmallRegularFile $codexCfgPath $script:ConfigMaxBytes }
    $codexTop = if ($null -ne $codexBuf) { Read-CodexTopLevel (Remove-LeadingBom ($utf8NoBom.GetString($codexBuf))) } else { [ordered]@{ Model = ''; Effort = '' } }

    $modelsPath = if ($codexHome) { Join-Path $codexHome 'models_cache.json' } else { '' }
    $modelsBuf = $null
    if ($modelsPath) { $modelsBuf = Read-SmallRegularFile $modelsPath $script:ModelsCacheMaxBytes }
    $catalog = Read-ModelsCache $modelsBuf

    return [ordered]@{
      path              = $loc.Path
      exists            = ($null -ne $buf)
      disabled          = [bool]$loc.Disabled
      writable          = (-not [bool]$loc.Disabled) -and [bool]$loc.Path
      etag              = if ($null -ne $buf) { Get-Sha256Hex $buf } else { $script:MissingEtag }
      scenes            = $parsed.Scenes
      audit             = $parsed.Audit
      builtin_effort    = $script:BuiltinSceneEffort
      codex_defaults    = [ordered]@{
        model       = $codexTop.Model
        effort      = $codexTop.Effort
        config_path = $codexCfgPath
        found       = ($null -ne $codexBuf)
      }
      models            = $catalog.Models
      models_source     = if ($catalog.Models.Length -gt 0) { $modelsPath } else { '' }
      models_fetched_at = $catalog.FetchedAt
      allowed_efforts   = $script:AllowedEfforts
    }
  }

  function Save-WorkerConfig {
    param($ReqObj)
    $loc = Resolve-ServeWorkerConfigPath
    if ($loc.Disabled -or -not $loc.Path) {
      return [ordered]@{ Ok = $false; Status = 403; Code = 'DISABLED'; Error = 'config file is disabled (CODEX_WORKER_CONFIG is set to an empty value)' }
    }
    if ($null -eq $ReqObj -or $ReqObj -is [string] -or $ReqObj -is [System.Array]) {
      return [ordered]@{ Ok = $false; Status = 400; Code = 'INVALID_ARGUMENT'; Error = 'base_etag and changes are required' }
    }
    $etProp = $ReqObj.PSObject.Properties['base_etag']
    $chProp = $ReqObj.PSObject.Properties['changes']
    $baseEtag = $null
    if ($null -ne $etProp) { $baseEtag = $etProp.Value }
    $changes = $null
    if ($null -ne $chProp) { $changes = $chProp.Value }
    if ($baseEtag -isnot [string] -or $changes -isnot [System.Array]) {
      return [ordered]@{ Ok = $false; Status = 400; Code = 'INVALID_ARGUMENT'; Error = 'base_etag and changes are required' }
    }
    $current = Read-SmallRegularFile $loc.Path $script:ConfigMaxBytes
    if ($null -eq $current -and ((Test-Path -LiteralPath $loc.Path) -or (Test-IsReparsePoint $loc.Path))) {
      return [ordered]@{ Ok = $false; Status = 500; Code = 'IO'; Error = "config path is not a regular file or is too large: $($loc.Path)" }
    }
    $currentEtag = if ($null -ne $current) { Get-Sha256Hex $current } else { $script:MissingEtag }
    if ($currentEtag -cne $baseEtag) {
      return [ordered]@{ Ok = $false; Status = 409; Code = 'CONFLICT'; Error = 'config.toml changed since it was loaded; reload and try again' }
    }
    $baseText = if ($null -ne $current) {
      $utf8NoBom.GetString($current)
    } else {
      $tplBytes = Read-SmallRegularFile $script:ConfigTemplatePath $script:ConfigMaxBytes
      if ($null -ne $tplBytes) { $utf8NoBom.GetString($tplBytes) } else { '' }
    }
    $applied = Apply-ConfigChanges $baseText $changes
    if (-not $applied.Ok) {
      return [ordered]@{ Ok = $false; Status = 400; Code = 'INVALID_ARGUMENT'; Error = $applied.Error }
    }
    $nextBytes = $utf8NoBom.GetBytes($applied.Text)
    $parentDir = Split-Path -Path $loc.Path -Parent
    $suffix = [System.Guid]::NewGuid().ToString('N').Substring(0, 12)
    $tmpPath = Join-Path $parentDir ".config.toml.$PID.$suffix.tmp"
    $fs = $null
    try {
      if ($parentDir -and -not (Test-Path -LiteralPath $parentDir -PathType Container)) {
        [void](New-Item -ItemType Directory -Path $parentDir -Force)
      }
      $fs = [System.IO.File]::Open($tmpPath, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
      $fs.Write($nextBytes, 0, $nextBytes.Length)
      $fs.Flush($true)
      $fs.Dispose()
      $fs = $null
      if (Test-Path -LiteralPath $loc.Path -PathType Leaf) {
        try {
          [System.IO.File]::Replace($tmpPath, $loc.Path, $null)
        } catch {
          Copy-Item -LiteralPath $tmpPath -Destination $loc.Path -Force
          Remove-Item -LiteralPath $tmpPath -Force -ErrorAction SilentlyContinue
        }
      } else {
        Move-Item -LiteralPath $tmpPath -Destination $loc.Path -Force
      }
    } catch {
      if ($null -ne $fs) { try { $fs.Dispose() } catch {} }
      if (Test-Path -LiteralPath $tmpPath -PathType Leaf) {
        try { Remove-Item -LiteralPath $tmpPath -Force -ErrorAction SilentlyContinue } catch {}
      }
      return [ordered]@{ Ok = $false; Status = 500; Code = 'IO'; Error = "failed to write $($loc.Path): $($_.Exception.Message)" }
    }
    return [ordered]@{ Ok = $true; Snapshot = (Get-WorkerConfigSnapshot) }
  }

  function Send-HttpResponse {
    param($Stream, [int]$Code, [string]$ContentType, [byte[]]$Body, [bool]$HeadOnly, [string]$Csp = '', [string]$Allow = 'GET, HEAD')
    if ($null -eq $Body) { $Body = New-Object byte[] 0 }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append("HTTP/1.1 $Code $(Get-ReasonPhrase $Code)`r`n")
    if ($ContentType) { [void]$sb.Append("Content-Type: $ContentType`r`n") }
    [void]$sb.Append("Content-Length: $($Body.Length)`r`n")
    [void]$sb.Append("Cache-Control: no-store`r`n")
    [void]$sb.Append("X-Content-Type-Options: nosniff`r`n")
    [void]$sb.Append("X-Frame-Options: DENY`r`n")
    [void]$sb.Append("Referrer-Policy: no-referrer`r`n")
    if ($Code -eq 405) { [void]$sb.Append("Allow: $Allow`r`n") }
    if ($Csp) { [void]$sb.Append("Content-Security-Policy: $Csp`r`n") }
    [void]$sb.Append("Connection: close`r`n`r`n")
    $hdr = [System.Text.Encoding]::ASCII.GetBytes($sb.ToString())
    $Stream.Write($hdr, 0, $hdr.Length)
    if (-not $HeadOnly -and $Body.Length -gt 0) { $Stream.Write($Body, 0, $Body.Length) }
    $Stream.Flush()
  }

  function Send-JsonResponse {
    param($Stream, [int]$Code, $Obj, [bool]$HeadOnly, [string]$Allow = 'GET, HEAD')
    $json = $Obj | ConvertTo-Json -Depth 6 -Compress
    Send-HttpResponse $Stream $Code 'application/json; charset=utf-8' ($utf8NoBom.GetBytes($json)) $HeadOnly '' $Allow
  }

  function Get-QueryParam {
    param([string]$Query, [string]$Name)
    if (-not $Query) { return $null }
    foreach ($pair in $Query.Split('&')) {
      $kv = $pair.Split([char[]]@('='), 2)
      $k = [System.Uri]::UnescapeDataString($kv[0].Replace('+', ' '))
      if ($k -ceq $Name) {
        if ($kv.Count -lt 2) { return '' }
        return [System.Uri]::UnescapeDataString($kv[1].Replace('+', ' '))
      }
    }
    return $null
  }

  function Invoke-AuditRequest {
    param([System.Net.Sockets.TcpClient]$Client)
    $Client.ReceiveTimeout = 3000
    $Client.SendTimeout = 10000
    $stream = $Client.GetStream()
    $ms = New-Object System.IO.MemoryStream
    $buf = New-Object byte[] 4096
    $headerEnd = -1
    while ($headerEnd -lt 0) {
      $n = 0
      try { $n = $stream.Read($buf, 0, $buf.Length) } catch { return }
      if ($n -le 0) { return }
      $ms.Write($buf, 0, $n)
      $all = $ms.ToArray()
      for ($q = [Math]::Max(0, $all.Length - $n - 3); $q -le $all.Length - 4; $q++) {
        if ($all[$q] -eq 13 -and $all[$q + 1] -eq 10 -and $all[$q + 2] -eq 13 -and $all[$q + 3] -eq 10) { $headerEnd = $q; break }
      }
      if ($headerEnd -lt 0 -and $all.Length -gt 16384) {
        Send-HttpResponse $stream 431 'text/plain; charset=utf-8' ([System.Text.Encoding]::ASCII.GetBytes('header too large')) $false
        return
      }
    }
    $allBytes = $ms.ToArray()
    $head = [System.Text.Encoding]::ASCII.GetString($allBytes, 0, $headerEnd)
    $lines = $head -split "`r`n"
    $parts = $lines[0].Split(' ')
    if ($parts.Count -lt 3) {
      Send-HttpResponse $stream 400 'text/plain; charset=utf-8' ([System.Text.Encoding]::ASCII.GetBytes('bad request')) $false
      return
    }
    $method = $parts[0]
    $target = $parts[1]
    $headOnly = ($method -ceq 'HEAD')
    $hdrMap = @{}
    for ($h = 1; $h -lt $lines.Count; $h++) {
      $c = $lines[$h].IndexOf(':')
      if ($c -gt 0) {
        $hk = $lines[$h].Substring(0, $c).Trim().ToLowerInvariant()
        $hv = $lines[$h].Substring($c + 1).Trim()
        if (-not $hdrMap.ContainsKey($hk)) {
          $hdrMap[$hk] = New-Object System.Collections.Generic.List[string]
        }
        $hdrMap[$hk].Add($hv)
      }
    }
    # DNS-rebinding guard: require a single loopback Host header for this exact port.
    $okHosts = @("127.0.0.1:$script:BoundPort", "localhost:$script:BoundPort")
    if ($script:BoundPort -eq 80) { $okHosts += @('127.0.0.1', 'localhost') }
    $hostList = $null
    if ($hdrMap.ContainsKey('host')) { $hostList = $hdrMap['host'] }
    if ($null -eq $hostList -or $hostList.Count -ne 1 -or ($okHosts -notcontains $hostList[0].ToLowerInvariant())) {
      Send-JsonResponse $stream 403 ([ordered]@{ error = 'forbidden host' }) $headOnly
      return
    }
    $qIdx = $target.IndexOf('?')
    $path = if ($qIdx -ge 0) { $target.Substring(0, $qIdx) } else { $target }
    $query = if ($qIdx -ge 0) { $target.Substring($qIdx + 1) } else { '' }

    if ($method -ceq 'POST' -and $path -ceq '/api/config') {
      $okOrigins = @("http://127.0.0.1:$script:BoundPort", "http://localhost:$script:BoundPort")
      if ($script:BoundPort -eq 80) { $okOrigins += @('http://127.0.0.1', 'http://localhost') }
      $originList = $null
      if ($hdrMap.ContainsKey('origin')) { $originList = $hdrMap['origin'] }
      if ($null -eq $originList -or $originList.Count -ne 1 -or ($okOrigins -notcontains $originList[0].ToLowerInvariant())) {
        Send-JsonResponse $stream 403 ([ordered]@{ error = 'forbidden origin'; code = 'FORBIDDEN' }) $false
        return
      }
      $tokList = $null
      if ($hdrMap.ContainsKey('x-cw-write-token')) { $tokList = $hdrMap['x-cw-write-token'] }
      if ($null -eq $tokList -or $tokList.Count -ne 1 -or -not (Test-ConstantTimeEquals $tokList[0] $script:WriteToken)) {
        Send-JsonResponse $stream 403 ([ordered]@{ error = 'invalid write token'; code = 'FORBIDDEN' }) $false
        return
      }
      $ctList = $null
      if ($hdrMap.ContainsKey('content-type')) { $ctList = $hdrMap['content-type'] }
      $media = if ($null -ne $ctList -and $ctList.Count -eq 1) { ($ctList[0].Split([char[]]@(';'), 2)[0]).Trim().ToLowerInvariant() } else { '' }
      if ($media -cne 'application/json') {
        Send-JsonResponse $stream 415 ([ordered]@{ error = 'content-type must be application/json'; code = 'INVALID_ARGUMENT' }) $false
        return
      }
      if ($hdrMap.ContainsKey('transfer-encoding')) {
        Send-JsonResponse $stream 411 ([ordered]@{ error = 'content-length required'; code = 'INVALID_ARGUMENT' }) $false
        return
      }
      $clList = $null
      if ($hdrMap.ContainsKey('content-length')) { $clList = $hdrMap['content-length'] }
      if ($null -eq $clList -or $clList.Count -ne 1 -or ($clList[0] -cnotmatch '\A[0-9]+\z')) {
        Send-JsonResponse $stream 411 ([ordered]@{ error = 'content-length required'; code = 'INVALID_ARGUMENT' }) $false
        return
      }
      $clen = [long]0
      if (-not [long]::TryParse($clList[0], [ref]$clen) -or $clen -gt $script:ConfigBodyMaxBytes) {
        Send-JsonResponse $stream 413 ([ordered]@{ error = 'request body too large'; code = 'INVALID_ARGUMENT' }) $false
        return
      }
      $bodyLen = [int]$clen
      $bodyBuf = New-Object byte[] $bodyLen
      $bodyStart = $headerEnd + 4
      $already = [Math]::Max(0, $allBytes.Length - $bodyStart)
      $have = [Math]::Min($already, $bodyLen)
      if ($have -gt 0) {
        [System.Buffer]::BlockCopy($allBytes, $bodyStart, $bodyBuf, 0, $have)
      }
      while ($have -lt $bodyLen) {
        $rn = 0
        try { $rn = $stream.Read($bodyBuf, $have, $bodyLen - $have) } catch { $rn = -1 }
        if ($rn -le 0) {
          Send-JsonResponse $stream 400 ([ordered]@{ error = 'incomplete request body'; code = 'INVALID_ARGUMENT' }) $false
          return
        }
        $have += $rn
      }
      $bodyObj = $null
      try {
        $bodyText = $utf8NoBom.GetString($bodyBuf, 0, $bodyLen)
        $bodyObj = $bodyText | ConvertFrom-Json
      } catch {
        Send-JsonResponse $stream 400 ([ordered]@{ error = 'invalid JSON body'; code = 'INVALID_ARGUMENT' }) $false
        return
      }
      $saveRes = Save-WorkerConfig $bodyObj
      if ($saveRes.Ok) {
        Send-JsonResponse $stream 200 $saveRes.Snapshot $false
      } else {
        Send-JsonResponse $stream ([int]$saveRes.Status) ([ordered]@{ error = $saveRes.Error; code = $saveRes.Code }) $false
      }
      return
    }

    if (-not ($method -ceq 'GET' -or $headOnly)) {
      $allowHdr = if ($path -ceq '/api/config') { 'GET, HEAD, POST' } else { 'GET, HEAD' }
      Send-JsonResponse $stream 405 ([ordered]@{ error = 'method not allowed' }) $false $allowHdr
      return
    }

    switch -CaseSensitive ($path) {
      { $_ -eq '/' -or $_ -eq '/index.html' } {
        $csp = "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'self'; img-src 'self' data:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
        Send-HttpResponse $stream 200 'text/html; charset=utf-8' ([System.IO.File]::ReadAllBytes($viewerPath)) $headOnly $csp
        return
      }
      '/api/meta' {
        $exists = Test-Path -LiteralPath $auditFile -PathType Leaf
        $size = [long]0
        if ($exists) { $size = (Get-Item -LiteralPath $auditFile).Length }
        Send-JsonResponse $stream 200 ([ordered]@{
          audit_dir        = $auditDir
          ledger_file      = $auditFile
          exists           = [bool]$exists
          ledger_bytes     = $size
          sessions_enabled = [bool]$script:SessionsEnabled
          active_supported = $true
          config_supported = $true
          write_token      = $script:WriteToken
          server           = 'audit_codex.ps1'
          script_path      = (Join-Path $PSScriptRoot 'audit_codex.ps1')
          runtime          = 'powershell'
          api_version      = 1
        }) $headOnly
        return
      }
      '/api/config' {
        Send-JsonResponse $stream 200 (Get-WorkerConfigSnapshot) $headOnly
        return
      }
      '/api/ledger' {
        $bytes = New-Object byte[] 0
        if (Test-Path -LiteralPath $auditFile -PathType Leaf) { $bytes = (Read-SharedBytes $auditFile 0 $false).Bytes }
        Send-HttpResponse $stream 200 'application/x-ndjson; charset=utf-8' $bytes $headOnly
        return
      }
      '/api/active' {
        $info = Get-ActiveRuns
        Send-JsonResponse $stream 200 ([ordered]@{
          runs        = @($info.Runs)
          stale_count = $info.Stale
          server_time = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ', [System.Globalization.CultureInfo]::InvariantCulture)
        }) $headOnly
        return
      }
      '/api/run' {
        $rid = Get-QueryParam $query 'id'
        if (-not (Test-ValidRunId $rid)) {
          Send-JsonResponse $stream 400 ([ordered]@{ error = 'invalid run id' }) $headOnly
          return
        }
        $found = Find-LedgerRecord $rid
        if ($null -ne $found) {
          Send-JsonResponse $stream 200 ([ordered]@{
            run_id    = $rid
            active    = $false
            alive     = $false
            max_bytes = $script:SnapshotMaxBytes
            record    = $found
            prompt    = (Read-SnapshotText (Get-PropString $found 'prompt_file') $script:SnapshotMaxBytes $false)
            output    = (Read-SnapshotText (Get-PropString $found 'out_file') $script:SnapshotMaxBytes $false)
            log       = (Read-SnapshotText (Get-PropString $found 'log_file') $script:LogTailMaxBytes $true)
          }) $headOnly
          return
        }
        $arec = Find-ActiveRecord $rid
        if ($null -eq $arec) {
          Send-JsonResponse $stream 404 ([ordered]@{ error = "no audit record matched run_id '$rid'" }) $headOnly
          return
        }
        Send-JsonResponse $stream 200 ([ordered]@{
          run_id    = $rid
          active    = $true
          alive     = (Test-RecordAlive $arec)
          max_bytes = $script:SnapshotMaxBytes
          meta      = (Get-LiveLogHeader $arec)
          prompt    = (Read-SnapshotText (Get-PropString $arec 'prompt_file') $script:SnapshotMaxBytes $false)
          output    = [ordered]@{ text = ''; truncated = $false; exists = $false }
          log       = (Read-ActiveLogText $arec)
        }) $headOnly
        return
      }
      '/api/trace' {
        $rid = Get-QueryParam $query 'id'
        if (-not (Test-ValidRunId $rid)) {
          Send-JsonResponse $stream 400 ([ordered]@{ error = 'invalid run id' }) $headOnly
          return
        }
        $offRaw = Get-QueryParam $query 'offset'
        if (-not $offRaw) { $offRaw = '0' }
        if ($offRaw -notmatch '^[0-9]{1,15}$') {
          Send-JsonResponse $stream 400 ([ordered]@{ error = 'invalid offset' }) $headOnly
          return
        }
        $offset = [long]$offRaw
        $rec = Find-LedgerRecord $rid
        $isActive = $false
        $alive = $false
        $liveMeta = $null
        $sid = ''
        if ($null -eq $rec) {
          $rec = Find-ActiveRecord $rid
          if ($null -eq $rec) {
            Send-JsonResponse $stream 404 ([ordered]@{ error = "no audit record matched run_id '$rid'" }) $headOnly
            return
          }
          $isActive = $true
          $alive = Test-RecordAlive $rec
          $liveMeta = Get-LiveLogHeader $rec
          $sid = [string]$liveMeta.session_id
        } else {
          $sid = Get-PropString $rec 'session_id'
          if (-not $sid) { $sid = Get-PropString $rec 'resumed_session_id' }
        }
        $statusStr = if ($isActive) { 'running' } else { Get-PropString $rec 'status' }
        if (-not $script:SessionsEnabled) {
          Send-JsonResponse $stream 200 ([ordered]@{
            run_id = $rid; active = $isActive; alive = $alive; status = $statusStr
            enabled = $false; found = $false; reason = 'disabled'
            session_id = if (Test-ValidUuid $sid) { $sid } else { '' }; meta = $liveMeta
            offset = [long]0; size = [long]0; reset = $false; unchanged = $false; has_more = $false
            events = @(); usage = $null
          }) $headOnly
          return
        }
        if (-not (Test-ValidUuid $sid)) {
          Send-JsonResponse $stream 200 ([ordered]@{
            run_id = $rid; active = $isActive; alive = $alive; status = $statusStr
            enabled = $true; found = $false; reason = if ($isActive) { 'pending_session' } else { 'no_session' }
            session_id = ''; meta = $liveMeta
            offset = [long]0; size = [long]0; reset = $false; unchanged = $false; has_more = $false
            events = @(); usage = $null
          }) $headOnly
          return
        }
        $rollout = Find-SessionRollout $sid (Get-PropString $rec 'started_at')
        if (-not $rollout) {
          Send-JsonResponse $stream 200 ([ordered]@{
            run_id = $rid; active = $isActive; alive = $alive; status = $statusStr
            enabled = $true; found = $false; reason = 'not_found'
            session_id = $sid; meta = $liveMeta
            offset = [long]0; size = [long]0; reset = $false; unchanged = $false; has_more = $false
            events = @(); usage = $null
          }) $headOnly
          return
        }
        try {
          $chunk = Read-TraceChunk $rollout $offset $isActive
        } catch {
          Send-JsonResponse $stream 200 ([ordered]@{
            run_id = $rid; active = $isActive; alive = $alive; status = $statusStr
            enabled = $true; found = $false; reason = 'read_error'
            session_id = $sid; meta = $liveMeta
            offset = $offset; size = [long]0; reset = $false; unchanged = $true; has_more = $false
            events = @(); usage = $null
          }) $headOnly
          return
        }
        Send-JsonResponse $stream 200 ([ordered]@{
          run_id = $rid; active = $isActive; alive = $alive; status = $statusStr
          enabled = $true; found = $true; reason = ''
          session_id = $sid; meta = $liveMeta
          offset = $chunk.offset; size = $chunk.size; reset = $chunk.reset
          unchanged = $chunk.unchanged; has_more = $chunk.has_more
          events = @($chunk.events); usage = $chunk.usage
        }) $headOnly
        return
      }
      '/favicon.ico' {
        Send-HttpResponse $stream 204 '' $null $headOnly
        return
      }
      default {
        Send-JsonResponse $stream 404 ([ordered]@{ error = 'not found' }) $headOnly
        return
      }
    }
  }

  function Open-DashboardBrowser {
    param([string]$TargetUrl)
    if ($script:NoOpen -or (Get-EnvString 'SSH_CONNECTION') -or (Get-EnvString 'SSH_TTY')) { return }
    try { Start-Process $TargetUrl | Out-Null } catch { [Console]::Error.WriteLine("warning: unable to open a browser automatically; visit $TargetUrl") }
  }

  function Test-ExistingDashboard {
    param([int]$Port)
    $probeClient = New-Object System.Net.Sockets.TcpClient
    $deadline = [DateTime]::UtcNow.AddMilliseconds(500)
    try {
      $iar = $probeClient.BeginConnect('127.0.0.1', $Port, $null, $null)
      $rem = [int][Math]::Ceiling(($deadline - [DateTime]::UtcNow).TotalMilliseconds)
      if ($rem -le 0 -or (-not $iar.AsyncWaitHandle.WaitOne($rem, $false))) { return $false }
      $probeClient.EndConnect($iar)
      $rem = [int][Math]::Ceiling(($deadline - [DateTime]::UtcNow).TotalMilliseconds)
      if ($rem -le 0) { return $false }
      $probeClient.SendTimeout = $rem
      $ns = $probeClient.GetStream()
      $req = [System.Text.Encoding]::ASCII.GetBytes("GET /api/meta HTTP/1.1`r`nHost: 127.0.0.1:$Port`r`nConnection: close`r`n`r`n")
      $ns.Write($req, 0, $req.Length)
      $ms = New-Object System.IO.MemoryStream
      $buf = New-Object byte[] 4096
      while ($true) {
        $rem = [int][Math]::Ceiling(($deadline - [DateTime]::UtcNow).TotalMilliseconds)
        if ($rem -le 0) { return $false }
        $probeClient.ReceiveTimeout = $rem
        $n = $ns.Read($buf, 0, $buf.Length)
        if ($n -le 0) { break }
        if (($ms.Length + $n) -gt 65536) { return $false }
        $ms.Write($buf, 0, $n)
      }
      $raw = $utf8NoBom.GetString($ms.ToArray())
      $sep = $raw.IndexOf("`r`n`r`n")
      if ($sep -lt 0) { return $false }
      if ($raw.Substring(0, $sep) -notmatch '^HTTP/1\.[01] 200\b') { return $false }
      $meta = $raw.Substring($sep + 4) | ConvertFrom-Json
      if ($null -eq $meta -or $null -eq $meta.PSObject.Properties['api_version'] -or $meta.api_version -ne 1) { return $false }
      $otherSess = ($null -ne $meta.PSObject.Properties['sessions_enabled'] -and [bool]$meta.sessions_enabled)
      if ($otherSess -ne [bool]$script:SessionsEnabled) { return $false }
      return (Test-SameAuditDir (Get-PropString $meta 'audit_dir'))
    } catch {
      return $false
    } finally {
      try { $probeClient.Close() } catch {}
    }
  }

  $listener = $null
  $attempts = if ($script:ServePortExplicit) { 1 } else { 10 }
  for ($a = 0; $a -lt $attempts; $a++) {
    $candidate = $script:ServePort + $a
    if ($candidate -gt 65535) { break }
    $l = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, $candidate)
    try { $l.ExclusiveAddressUse = $true } catch {}
    try {
      $l.Start()
      $listener = $l
      $script:BoundPort = $candidate
      break
    } catch {
      try { $l.Stop() } catch {}
      if ((-not $script:ServePortExplicit) -and (Test-ExistingDashboard $candidate)) {
        $existingUrl = "http://127.0.0.1:$candidate/"
        [Console]::Out.WriteLine("Codex audit dashboard already running: $existingUrl")
        [Console]::Out.Flush()
        Open-DashboardBrowser $existingUrl
        exit 0
      }
    }
  }
  # Fall back to an ephemeral port if all default candidates sit inside a Hyper-V/WSL excluded block.
  if ($null -eq $listener -and (-not $script:ServePortExplicit)) {
    $l = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
    try { $l.ExclusiveAddressUse = $true } catch {}
    try {
      $l.Start()
      $listener = $l
      $script:BoundPort = ([System.Net.IPEndPoint]$l.LocalEndpoint).Port
    } catch {
      try { $l.Stop() } catch {}
    }
  }
  if ($null -eq $listener) {
    Fail-Arg "error: unable to listen on 127.0.0.1:$($script:ServePort) (port busy? pass --port <N>)" 1
  }

  $url = "http://127.0.0.1:$($script:BoundPort)/"
  [Console]::Out.WriteLine("Codex audit dashboard: $url")
  [Console]::Out.WriteLine("Audit ledger         : $auditFile$(if (-not (Test-Path -LiteralPath $auditFile -PathType Leaf)) { ' (not created yet)' })")
  [Console]::Out.WriteLine('Read-only, bound to 127.0.0.1 only. Press Ctrl+C to stop.')
  [Console]::Out.Flush()
  Open-DashboardBrowser $url

  $pendingClients = New-Object System.Collections.Generic.List[object]
  $readList = New-Object 'System.Collections.Generic.List[System.Net.Sockets.Socket]'
  try {
    while ($true) {
      $readList.Clear()
      $readList.Add($listener.Server)
      for ($k = $pendingClients.Count - 1; $k -ge 0; $k--) {
        $pc = $pendingClients[$k]
        if (([DateTime]::UtcNow - $pc.Since).TotalSeconds -gt 15) {
          $pendingClients.RemoveAt($k)
          try { $pc.Client.Close() } catch {}
          continue
        }
        try {
          $sock = $pc.Client.Client
          if ($null -ne $sock) { $readList.Add($sock) }
        } catch {
          $pendingClients.RemoveAt($k)
          try { $pc.Client.Close() } catch {}
        }
      }
      try {
        [System.Net.Sockets.Socket]::Select($readList, $null, $null, 200000)
      } catch {
        Start-Sleep -Milliseconds 25
      }
      while ($listener.Pending()) {
        $pendingClients.Add([PSCustomObject]@{ Client = $listener.AcceptTcpClient(); Since = [DateTime]::UtcNow })
      }
      # Serve only sockets that already have data, so idle browser preconnects never block the loop.
      for ($k = $pendingClients.Count - 1; $k -ge 0; $k--) {
        $pc = $pendingClients[$k]
        $ready = $true
        try { $ready = $pc.Client.Client.Poll(0, [System.Net.Sockets.SelectMode]::SelectRead) } catch { $ready = $true }
        if ($ready) {
          $pendingClients.RemoveAt($k)
          try {
            Invoke-AuditRequest $pc.Client
          } catch {
            [Console]::Error.WriteLine("warning: request failed: $($_.Exception.Message)")
          } finally {
            try { $pc.Client.Close() } catch {}
          }
        }
      }
    }
  } finally {
    foreach ($pc in $pendingClients) { try { $pc.Client.Close() } catch {} }
    $listener.Stop()
  }
  exit 0
}

if ($script:Action -eq 'prune') {
  $pruneDays = $script:DaysFilter
  if ($null -eq $pruneDays) {
    $envRet = Get-EnvString 'CODEX_WORKER_AUDIT_RETENTION_DAYS'
    if ($envRet) { $pruneDays = Validate-NonNegInt $envRet 'CODEX_WORKER_AUDIT_RETENTION_DAYS' }
    elseif ($cfgRetention) { $pruneDays = Validate-NonNegInt $cfgRetention '[audit].retention_days' }
  }
  if ($null -eq $pruneDays -or $pruneDays -le 0) {
    Fail-Arg 'error: --prune requires --days <N> (N > 0) or retention_days > 0 in config.toml'
  }
  if (Test-IsReparsePoint $runsDir) {
    Fail-Arg "error: refusing to prune through symlink/junction runs directory: $runsDir" 1
  }
  if (-not (Test-Path -LiteralPath $runsDir -PathType Container)) {
    [Console]::Out.WriteLine("No snapshot directory found at $runsDir (0 directories pruned).")
    exit 0
  }

  $runsReal = Resolve-FullDirPath $runsDir
  if (-not $runsReal -or $runsReal.Length -le 3) {
    Fail-Arg "error: unable to resolve runs directory safely: $runsDir" 1
  }
  $runsPrefix = $runsReal.TrimEnd('\') + '\'
  $cutoffStamp = if ($pruneDays -gt 36500) { '00000000T000000Z' } else { [DateTime]::UtcNow.AddDays(-$pruneDays).ToString('yyyyMMddTHHmmssZ') }
  $pruned = 0
  $kept = 0
  $monthDirs = @(Get-ChildItem -LiteralPath $runsReal -Directory -ErrorAction SilentlyContinue)
  foreach ($m in $monthDirs) {
    if (($m.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
    $runDirs = @(Get-ChildItem -LiteralPath $m.FullName -Directory -ErrorAction SilentlyContinue)
    foreach ($rd in $runDirs) {
      if (($rd.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
      $stamp = ($rd.Name -split '_', 2)[0]
      if ($stamp -match '^\d{8}T\d{6}Z$' -and ([string]::CompareOrdinal($stamp, $cutoffStamp) -lt 0)) {
        $rdReal = Resolve-FullDirPath $rd.FullName
        if (-not $rdReal -or -not $rdReal.StartsWith($runsPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
          [Console]::Error.WriteLine("warning: skipping path outside ${runsReal}: $($rd.FullName)")
          continue
        }
        if ($script:DryRun) {
          [Console]::Out.WriteLine("[dry-run] would remove: $rdReal")
        } else {
          Remove-Item -LiteralPath $rdReal -Recurse -Force
        }
        $pruned++
      } else {
        $kept++
      }
    }
    if (-not $script:DryRun) {
      $rem = @(Get-ChildItem -LiteralPath $m.FullName -Force -ErrorAction SilentlyContinue)
      if ($rem.Count -eq 0) {
        try { Remove-Item -LiteralPath $m.FullName -Force -ErrorAction SilentlyContinue } catch {}
      }
    }
  }

  if ($script:DryRun) {
    [Console]::Out.WriteLine("Dry run complete: $pruned snapshot(s) older than $pruneDays day(s) would be removed ($kept kept; audit.jsonl preserved).")
  } else {
    [Console]::Out.WriteLine("Pruned $pruned snapshot(s) older than $pruneDays day(s) ($kept kept; audit.jsonl preserved).")
  }
  exit 0
}

if (-not (Test-Path -LiteralPath $auditFile -PathType Leaf)) {
  if ($script:Action -eq 'show') {
    Fail-Arg "error: no audit ledger found at $auditFile" 1
  } elseif ($script:Action -eq 'stats' -and $script:JsonOut) {
    $emptySummary = [ordered]@{
      audit_dir            = $auditDir
      matching_runs        = 0
      ok_runs              = 0
      failed_runs          = 0
      interrupted_runs     = 0
      unique_sessions      = 0
      resumed_runs         = 0
      l3_runs              = 0
      antigravity_runs     = 0
      claude_code_runs     = 0
      other_runs           = 0
      unique_conversations = 0
      total_duration_ms    = 0
      avg_duration_ms      = 0
      deduped_tokens       = 0
      raw_tokens           = 0
      by_scene             = @{}
      by_model             = @{}
      by_repo              = @{}
    }
    [Console]::Out.WriteLine(($emptySummary | ConvertTo-Json -Depth 4 -Compress))
    exit 0
  } elseif ($script:JsonOut) {
    exit 0
  } else {
    [Console]::Out.WriteLine("No audit records found at $auditFile.")
    exit 0
  }
}

$rawLines = [System.IO.File]::ReadAllLines($auditFile, $utf8NoBom)

if ($script:Action -eq 'show') {
  $exactEntry = $null
  $prefixMatches = New-Object System.Collections.Generic.List[object]
  foreach ($ln in $rawLines) {
    if (-not $ln.Trim()) { continue }
    try { $rec = $ln | ConvertFrom-Json } catch { continue }
    if (-not (Test-ValidRecordObject $rec)) { continue }
    $rid = Get-PropString $rec 'run_id'
    if ($rid -ceq $script:ShowId) {
      $exactEntry = [PSCustomObject]@{ Raw = $ln; Rec = $rec }
    } elseif ($rid.StartsWith($script:ShowId, [System.StringComparison]::Ordinal)) {
      $prefixMatches.Add([PSCustomObject]@{ Raw = $ln; Rec = $rec })
    }
  }

  $chosen = $null
  if ($null -ne $exactEntry) {
    $chosen = $exactEntry
  } elseif ($prefixMatches.Count -eq 1) {
    $chosen = $prefixMatches[0]
  } elseif ($prefixMatches.Count -gt 1) {
    [Console]::Error.WriteLine("error: ambiguous run_id prefix '$($script:ShowId)'; matching runs:")
    $maxShow = [Math]::Min($prefixMatches.Count, 10)
    for ($idx = 0; $idx -lt $maxShow; $idx++) {
      [Console]::Error.WriteLine('  ' + (Get-PropString $prefixMatches[$idx].Rec 'run_id'))
    }
    exit 2
  } else {
    Fail-Arg "error: no audit record matched run_id '$($script:ShowId)'" 1
  }

  if ($script:JsonOut) {
    [Console]::Out.WriteLine($chosen.Raw)
    exit 0
  }

  $r = $chosen.Rec
  $rid = Get-PropString $r 'run_id'
  $st = Get-PropString $r 'status'
  $ec = Get-PropString $r 'exit_code'
  $sa = Get-PropString $r 'started_at'
  $fa = Get-PropString $r 'finished_at'
  $dm = Get-PropString $r 'duration_ms'
  $cl = Get-PropString $r 'caller'
  $cv = Get-PropString $r 'antigravity_conversation_id'
  $cvt = Get-PropString $r 'antigravity_conversation_title'
  $tj = Get-PropString $r 'antigravity_trajectory_id'
  $pj = Get-PropString $r 'antigravity_project_id'
  $ccs = Get-PropString $r 'claude_session_id'
  $cct = Get-PropString $r 'claude_session_title'
  $cce = Get-PropString $r 'claude_entrypoint'
  $md = Get-PropString $r 'mode'
  $sc = Get-PropString $r 'scene'
  $lbl = Get-PropString $r 'label'
  $em = Get-PropString $r 'effective_model'
  $rm = Get-PropString $r 'requested_model'
  $ee = Get-PropString $r 'effective_effort'
  $re = Get-PropString $r 'requested_effort'
  $sb = Get-PropString $r 'sandbox'
  $wt = Get-PropString $r 'worktree'
  $rf = Get-PropString $r 'review_flag'
  $rr = Get-PropString $r 'repo_root'
  $gb = Get-PropString $r 'git_branch'
  $gh = Get-PropString $r 'git_head'
  $ecwd = Get-PropString $r 'effective_cwd'
  $cwd = Get-PropString $r 'cwd'
  $sid = Get-PropString $r 'session_id'
  $rsid = Get-PropString $r 'resumed_session_id'
  $tok = Get-PropString $r 'tokens_used'
  $rdir = Get-PropString $r 'run_dir'
  $pfile = Get-PropString $r 'prompt_file'
  $ofile = Get-PropString $r 'out_file'
  $lfile = Get-PropString $r 'log_file'

  [Console]::Out.WriteLine("run_id         : $rid")
  [Console]::Out.WriteLine("status         : $st (exit $ec)")
  [Console]::Out.WriteLine("time           : $sa -> $fa ($(if ($dm) { $dm } else { '0' })ms)")
  [Console]::Out.WriteLine("caller         : $cl")
  if ($cv) { [Console]::Out.WriteLine("antigravity    : conversation://$cv") }
  if ($cvt) { [Console]::Out.WriteLine("agy_title      : $cvt") }
  if ($tj) { [Console]::Out.WriteLine("trajectory_id  : $tj") }
  if ($pj) { [Console]::Out.WriteLine("project_id     : $pj") }
  if ($ccs) {
    # Claude Code resolves --resume against the project directory it was started in.
    if ($rr) { [Console]::Out.WriteLine("claude-code    : cd `"$rr`" && claude --resume $ccs") }
    else { [Console]::Out.WriteLine("claude-code    : claude --resume $ccs") }
  }
  if ($cct) { [Console]::Out.WriteLine("cc_title       : $cct") }
  if ($ccs -and $cce) { [Console]::Out.WriteLine("cc_entrypoint  : $cce") }
  [Console]::Out.WriteLine("mode / scene   : $md / $(if ($sc) { $sc } else { '-' })")
  if ($lbl) { [Console]::Out.WriteLine("label          : $lbl") }
  [Console]::Out.WriteLine("model / effort : $(if ($em) { $em } else { '-' }) (req: $(if ($rm) { $rm } else { '-' })) / $(if ($ee) { $ee } else { '-' }) (req: $(if ($re) { $re } else { '-' }))")
  [Console]::Out.WriteLine("sandbox        : $(if ($sb) { $sb } else { '-' }) (worktree: $(if ($wt) { $wt.ToLowerInvariant() } else { 'false' }))")
  if ($rf) { [Console]::Out.WriteLine("review_flag    : $rf") }
  if ($rr) { [Console]::Out.WriteLine("repo_root      : $rr ($(if ($gb) { $gb } else { '-' })@$(if ($gh) { $gh } else { '-' }))") }
  [Console]::Out.WriteLine("cwd            : $(if ($ecwd) { $ecwd } elseif ($cwd) { $cwd } else { '-' })")
  if ($sid) { [Console]::Out.WriteLine("session_id     : $sid") }
  if ($rsid) { [Console]::Out.WriteLine("resumed_from   : $rsid") }
  [Console]::Out.WriteLine("tokens_used    : $(if ($tok) { $tok } else { '-' })")
  if ($rdir) { [Console]::Out.WriteLine("run_dir        : $rdir") }
  if ($lfile) { [Console]::Out.WriteLine("log_file       : $lfile") }

  [Console]::Out.WriteLine('')
  [Console]::Out.WriteLine('--- PROMPT ---')
  if ($pfile -and (Test-Path -LiteralPath $pfile -PathType Leaf) -and ((Get-Item -LiteralPath $pfile).Length -gt 0)) {
    [Console]::Out.WriteLine([System.IO.File]::ReadAllText($pfile, $utf8NoBom))
  } else {
    [Console]::Out.WriteLine('(not saved or empty)')
  }

  [Console]::Out.WriteLine('--- FINAL OUTPUT ---')
  if ($ofile -and (Test-Path -LiteralPath $ofile -PathType Leaf) -and ((Get-Item -LiteralPath $ofile).Length -gt 0)) {
    [Console]::Out.WriteLine([System.IO.File]::ReadAllText($ofile, $utf8NoBom))
  } else {
    [Console]::Out.WriteLine('(not saved or empty)')
  }

  if ($lfile -and (Test-Path -LiteralPath $lfile -PathType Leaf) -and $st -ne 'ok') {
    [Console]::Out.WriteLine("--- RAW LOG TAIL ($lfile) ---")
    $tail = @([System.IO.File]::ReadAllLines($lfile, $utf8NoBom) | Select-Object -Last 40)
    foreach ($tl in $tail) { [Console]::Out.WriteLine($tl) }
  }
  exit 0
}

$cutoffUtc = $null
if ($null -ne $script:DaysFilter -and $script:DaysFilter -gt 0 -and $script:DaysFilter -le 36500) {
  $cutoffUtc = [DateTime]::UtcNow.AddDays(-$script:DaysFilter)
}

$totalLedger = 0
$sessPrevTok = @{}
$matched = New-Object System.Collections.Generic.List[object]

$okRuns = 0
$failRuns = 0
$intRuns = 0
$resumedRuns = 0
$l3Runs = 0
$agyRuns = 0
$ccRuns = 0
$otherRuns = 0
$uniqSess = @{}
$uniqConv = @{}
$totDur = [long]0
$dedupTok = [long]0
$rawTok = [long]0
$byScene = @{}
$byModel = @{}
$byRepo = @{}

function Add-GroupMetric {
  param([hashtable]$Map, [string]$Key, [bool]$IsOk, [long]$DeltaTok)
  if (-not $Map.ContainsKey($Key)) {
    $Map[$Key] = [ordered]@{ runs = 0; ok = 0; deduped_tokens = [long]0 }
  }
  $Map[$Key]['runs'] = [int]$Map[$Key]['runs'] + 1
  if ($IsOk) { $Map[$Key]['ok'] = [int]$Map[$Key]['ok'] + 1 }
  $Map[$Key]['deduped_tokens'] = [long]$Map[$Key]['deduped_tokens'] + $DeltaTok
}

foreach ($ln in $rawLines) {
  if (-not $ln.Trim()) { continue }
  try { $r = $ln | ConvertFrom-Json } catch { continue }
  if (-not (Test-ValidRecordObject $r)) { continue }
  $totalLedger++

  $sid = Get-PropString $r 'session_id'
  if (-not $sid) { $sid = Get-PropString $r 'resumed_session_id' }

  $hasTok = $false
  $tval = [long]0
  $tokProp = $r.PSObject.Properties['tokens_used']
  if ($null -ne $tokProp -and $null -ne $tokProp.Value -and [long]::TryParse([string]$tokProp.Value, [ref]$tval)) {
    $hasTok = $true
  }

  $deltaTok = [long]0
  if ($hasTok) {
    if ($sid) {
      $prevT = if ($sessPrevTok.ContainsKey($sid)) { [long]$sessPrevTok[$sid] } else { [long]0 }
      $deltaTok = if ($tval -ge $prevT) { $tval - $prevT } else { $tval }
      $sessPrevTok[$sid] = $tval
    } else {
      $deltaTok = $tval
    }
  }

  if ($null -ne $cutoffUtc) {
    $recUtc = [DateTime]::MinValue
    if (-not (Try-ParseUtcTimestamp $r 'started_at' ([ref]$recUtc)) -or $recUtc -lt $cutoffUtc) { continue }
  }
  if ($script:SceneFilter -and (Get-PropString $r 'scene') -cne $script:SceneFilter) { continue }
  if ($script:ModeFilter -and (Get-PropString $r 'mode') -cne $script:ModeFilter) { continue }
  if ($script:StatusFilter -and (Get-PropString $r 'status') -cne $script:StatusFilter) { continue }
  if ($script:CallerFilter -and (Get-PropString $r 'caller') -cne $script:CallerFilter) { continue }
  if ($script:ConvFilter -and (Get-PropString $r 'antigravity_conversation_id') -cne $script:ConvFilter -and (Get-PropString $r 'claude_session_id') -cne $script:ConvFilter) { continue }
  if ($script:SessionFilter -and (Get-PropString $r 'session_id') -cne $script:SessionFilter -and (Get-PropString $r 'resumed_session_id') -cne $script:SessionFilter) { continue }

  if ($script:RepoFilter) {
    $rr = Get-PropString $r 'repo_root'
    $rcwd = Get-PropString $r 'cwd'
    $recwd = Get-PropString $r 'effective_cwd'
    $repoOk = $false
    if ($script:RepoFilterRoot -and $rr -and (Normalize-PathForCompare $rr).Equals((Normalize-PathForCompare $script:RepoFilterRoot), [System.StringComparison]::OrdinalIgnoreCase)) {
      $repoOk = $true
    } elseif ((Test-PathEqOrUnder $rr $script:RepoFilter) -or (Test-PathEqOrUnder $rcwd $script:RepoFilter) -or (Test-PathEqOrUnder $recwd $script:RepoFilter)) {
      $repoOk = $true
    }
    if (-not $repoOk) { continue }
  }

  if ($script:GrepFilter) {
    $lblTxt = Get-PropString $r 'label'
    $cvtTxt = Get-PropString $r 'antigravity_conversation_title'
    $cctTxt = Get-PropString $r 'claude_session_title'
    $prevTxt = Get-PropString $r 'prompt_preview'
    $pFile = Get-PropString $r 'prompt_file'
    $oFile = Get-PropString $r 'out_file'
    $hit = ($lblTxt.IndexOf($script:GrepFilter, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) -or
           ($cvtTxt.IndexOf($script:GrepFilter, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) -or
           ($cctTxt.IndexOf($script:GrepFilter, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) -or
           ($prevTxt.IndexOf($script:GrepFilter, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) -or
           (Test-FileContainsCI $pFile $script:GrepFilter) -or
           (Test-FileContainsCI $oFile $script:GrepFilter)
    if (-not $hit) { continue }
  }

  $matched.Add([PSCustomObject]@{ Raw = $ln; Rec = $r; HasTok = $hasTok; TokVal = $tval; DeltaTok = $deltaTok })

  if ($script:Action -eq 'stats') {
    $st = Get-PropString $r 'status'
    $isOk = ($st -eq 'ok')
    if ($isOk) { $okRuns++ }
    elseif ($st -eq 'interrupted') { $intRuns++ }
    else { $failRuns++ }

    if ($sid) { $uniqSess[$sid] = $true }
    if ((Get-PropString $r 'mode') -eq 'resume') { $resumedRuns++ }
    if ((Get-PropString $r 'scene') -eq 'review.l3') { $l3Runs++ }
    $cl = Get-PropString $r 'caller'
    if ($cl -eq 'antigravity') { $agyRuns++ } elseif ($cl -eq 'claude-code') { $ccRuns++ } else { $otherRuns++ }
    $cv = Get-HostConversationId $r
    if ($cv) { $uniqConv[$cv] = $true }

    $durVal = [long]0
    $durStr = Get-PropString $r 'duration_ms'
    if ($durStr) { [void][long]::TryParse($durStr, [ref]$durVal) }
    $totDur += $durVal
    $dedupTok += $deltaTok
    if ($hasTok) { $rawTok += $tval }

    $scKey = Get-PropString $r 'scene'
    if (-not $scKey) { $scKey = '(none)' }
    Add-GroupMetric $byScene $scKey $isOk $deltaTok

    $mdKey = Get-PropString $r 'effective_model'
    if (-not $mdKey) { $mdKey = '(default)' }
    Add-GroupMetric $byModel $mdKey $isOk $deltaTok

    $rpSrc = Get-PropString $r 'repo_root'
    if (-not $rpSrc) { $rpSrc = Get-PropString $r 'effective_cwd' }
    if (-not $rpSrc) { $rpSrc = Get-PropString $r 'cwd' }
    Add-GroupMetric $byRepo (Get-RepoBaseName $rpSrc) $isOk $deltaTok
  }
}

if ($script:Action -eq 'recent') {
  if ($matched.Count -eq 0) {
    if (-not $script:JsonOut) {
      [Console]::Out.WriteLine("No matching audit records (total in ledger: $totalLedger).")
    }
    exit 0
  }
  $startIdx = $matched.Count - 1
  $endIdx = [Math]::Max(0, $matched.Count - $script:Limit)
  if ($script:JsonOut) {
    for ($idx = $startIdx; $idx -ge $endIdx; $idx--) {
      [Console]::Out.WriteLine($matched[$idx].Raw)
    }
    exit 0
  }

  $hdr = '{0,-25} {1,-19} {2,-16} {3,-9} {4,-14} {5,-6} {6,-11} {7,7} {8,9} {9,-8} {10}' -f `
    'RUN_ID', 'STARTED_UTC', 'REPO', 'SCENE', 'MODEL', 'EFFORT', 'STATUS', 'DUR', 'TOKENS', 'CONV', 'PREVIEW'
  [Console]::Out.WriteLine($hdr)
  for ($idx = $startIdx; $idx -ge $endIdx; $idx--) {
    $m = $matched[$idx]
    $r = $m.Rec
    $ts = (Get-PropString $r 'started_at').Replace('T', ' ').TrimEnd('Z')
    $rp = Get-PropString $r 'repo_root'
    if (-not $rp) { $rp = Get-PropString $r 'effective_cwd' }
    if (-not $rp) { $rp = Get-PropString $r 'cwd' }
    $sc = Get-PropString $r 'scene'
    if (-not $sc) { $sc = Get-PropString $r 'mode' }
    $em = Get-PropString $r 'effective_model'
    if (-not $em) { $em = '-' }
    $ee = Get-PropString $r 'effective_effort'
    if (-not $ee) { $ee = '-' }
    $durVal = [long]0
    [void][long]::TryParse((Get-PropString $r 'duration_ms'), [ref]$durVal)
    $tokS = if ($m.HasTok) { Format-Commas $m.TokVal } else { '-' }
    $cv = Get-HostConversationId $r
    $cvShort = if ($cv.Length -ge 8) { $cv.Substring(0, 8) } elseif ($cv) { $cv } else { '-' }
    $line = '{0,-25} {1,-19} {2,-16} {3,-9} {4,-14} {5,-6} {6,-11} {7,7} {8,9} {9,-8} {10}' -f `
      (Get-PropString $r 'run_id'), $ts, (Format-Trunc (Get-RepoBaseName $rp) 16), (Format-Trunc $sc 9), `
      (Format-Trunc $em 14), (Format-Trunc $ee 6), (Get-PropString $r 'status'), (Format-Duration $durVal), `
      $tokS, $cvShort, (Format-Trunc (Get-PropString $r 'prompt_preview') 48)
    [Console]::Out.WriteLine($line)
  }
  $shown = $startIdx - $endIdx + 1
  [Console]::Out.WriteLine('')
  [Console]::Out.WriteLine("Showing $shown of $($matched.Count) matching run(s) (total in ledger: $totalLedger). Use --show <run_id> for details.")
  exit 0
}

# --stats output
$avgDur = if ($matched.Count -gt 0) { [long][Math]::Floor($totDur / $matched.Count) } else { [long]0 }
$succPct = if ($matched.Count -gt 0) { ([double]$okRuns * 100.0 / [double]$matched.Count) } else { 0.0 }

function Convert-GroupToOrdered {
  param([hashtable]$Map)
  $ord = [ordered]@{}
  if ($Map.psbase.Count -eq 0) { return $ord }
  foreach ($k in @($Map.psbase.Keys | Sort-Object)) {
    $ord[$k] = $Map[$k]
  }
  return $ord
}

if ($script:JsonOut) {
  $summary = [ordered]@{
    audit_dir            = $auditDir
    matching_runs        = $matched.Count
    ok_runs              = $okRuns
    failed_runs          = $failRuns
    interrupted_runs     = $intRuns
    unique_sessions      = $uniqSess.psbase.Count
    resumed_runs         = $resumedRuns
    l3_runs              = $l3Runs
    antigravity_runs     = $agyRuns
    claude_code_runs     = $ccRuns
    other_runs           = $otherRuns
    unique_conversations = $uniqConv.psbase.Count
    total_duration_ms    = $totDur
    avg_duration_ms      = $avgDur
    deduped_tokens       = $dedupTok
    raw_tokens           = $rawTok
    by_scene             = (Convert-GroupToOrdered $byScene)
    by_model             = (Convert-GroupToOrdered $byModel)
    by_repo              = (Convert-GroupToOrdered $byRepo)
  }
  [Console]::Out.WriteLine(($summary | ConvertTo-Json -Depth 5 -Compress))
  exit 0
}

function Write-GroupTable {
  param([string]$Title, [hashtable]$Map)
  if ($Map.psbase.Count -eq 0) { return }
  [Console]::Out.WriteLine('')
  [Console]::Out.WriteLine("${Title}:")
  $sortedKeys = @($Map.psbase.Keys | Sort-Object @{ Expression = { -[int]$Map[$_]['runs'] } }, @{ Expression = { $_ } })
  foreach ($k in $sortedKeys) {
    $m = $Map[$k]
    $line = '  {0,-28} {1,4} run(s)  (ok {2,4})  {3,12} tokens' -f `
      (Format-Trunc $k 28), $m['runs'], $m['ok'], (Format-Commas ([long]$m['deduped_tokens']))
    [Console]::Out.WriteLine($line)
  }
}

[Console]::Out.WriteLine('Codex Worker Audit Summary')
[Console]::Out.WriteLine('--------------------------')
[Console]::Out.WriteLine("Audit dir       : $auditDir")
[Console]::Out.WriteLine(("Matching runs   : {0} (ok: {1}, failed: {2}, interrupted: {3}; success rate: {4}%)" -f `
  $matched.Count, $okRuns, $failRuns, $intRuns, $succPct.ToString('0.0', [System.Globalization.CultureInfo]::InvariantCulture)))
[Console]::Out.WriteLine("Unique sessions : $($uniqSess.psbase.Count) (resumed runs: $resumedRuns)")
[Console]::Out.WriteLine("Frontier L3 runs: $l3Runs")
[Console]::Out.WriteLine("Callers         : antigravity=$agyRuns, claude-code=$ccRuns, other=$otherRuns")
[Console]::Out.WriteLine("Conversations   : $($uniqConv.psbase.Count) unique host conversation(s)")
[Console]::Out.WriteLine("Total duration  : $(Format-Duration $totDur) (avg: $(Format-Duration $avgDur))")
[Console]::Out.WriteLine("Tokens (deduped): $(Format-Commas $dedupTok) (raw sum: $(Format-Commas $rawTok))")

Write-GroupTable 'By scene' $byScene
Write-GroupTable 'By model' $byModel
Write-GroupTable 'By repo' $byRepo
