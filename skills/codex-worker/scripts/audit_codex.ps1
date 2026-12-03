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

Filters (combine with --recent or --stats):
  --repo [path]             Filter by repository or directory (default: current directory)
  --scene <name>            Filter by scene (plan|backend|review.l1|review.l2|review.l3|imagegen)
  --mode <name>             Filter by mode (exec|resume|review)
  --status <name>           Filter by status (ok|failed|interrupted)
  --caller <name>           Filter by caller (antigravity|manual)
  --conversation <id>       Filter by Antigravity conversation ID
  --session <uuid>          Filter by Codex session_id or resumed_session_id
  --days <N>                Filter to the last N days (with --recent/--stats),
                            or snapshot retention window in days (with --prune)
  --limit <N>               Override max rows displayed in --recent
  --grep <text>             Case-insensitive substring match in prompt_preview,
                            prompt.txt, and output.md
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
if ($script:CallerFilter -and $script:CallerFilter -notin @('antigravity', 'manual')) {
  Fail-Arg "error: unsupported --caller '$($script:CallerFilter)' (expected antigravity|manual)"
}

$userHome = [Environment]::GetFolderPath('UserProfile')
if (-not $userHome) { $userHome = $HOME }

$configFile = ''
if (Test-Path Env:CODEX_WORKER_CONFIG) {
  $configFile = [string]$env:CODEX_WORKER_CONFIG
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
      405 { 'Method Not Allowed' } 431 { 'Request Header Fields Too Large' } default { 'Internal Server Error' }
    }
  }

  function Send-HttpResponse {
    param($Stream, [int]$Code, [string]$ContentType, [byte[]]$Body, [bool]$HeadOnly, [string]$Csp = '')
    if ($null -eq $Body) { $Body = New-Object byte[] 0 }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append("HTTP/1.1 $Code $(Get-ReasonPhrase $Code)`r`n")
    if ($ContentType) { [void]$sb.Append("Content-Type: $ContentType`r`n") }
    [void]$sb.Append("Content-Length: $($Body.Length)`r`n")
    [void]$sb.Append("Cache-Control: no-store`r`n")
    [void]$sb.Append("X-Content-Type-Options: nosniff`r`n")
    [void]$sb.Append("X-Frame-Options: DENY`r`n")
    [void]$sb.Append("Referrer-Policy: no-referrer`r`n")
    if ($Code -eq 405) { [void]$sb.Append("Allow: GET, HEAD`r`n") }
    if ($Csp) { [void]$sb.Append("Content-Security-Policy: $Csp`r`n") }
    [void]$sb.Append("Connection: close`r`n`r`n")
    $hdr = [System.Text.Encoding]::ASCII.GetBytes($sb.ToString())
    $Stream.Write($hdr, 0, $hdr.Length)
    if (-not $HeadOnly -and $Body.Length -gt 0) { $Stream.Write($Body, 0, $Body.Length) }
    $Stream.Flush()
  }

  function Send-JsonResponse {
    param($Stream, [int]$Code, $Obj, [bool]$HeadOnly)
    $json = $Obj | ConvertTo-Json -Depth 5 -Compress
    Send-HttpResponse $Stream $Code 'application/json; charset=utf-8' ($utf8NoBom.GetBytes($json)) $HeadOnly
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
    $head = [System.Text.Encoding]::ASCII.GetString($ms.ToArray(), 0, $headerEnd)
    $lines = $head -split "`r`n"
    $parts = $lines[0].Split(' ')
    if ($parts.Count -lt 3) {
      Send-HttpResponse $stream 400 'text/plain; charset=utf-8' ([System.Text.Encoding]::ASCII.GetBytes('bad request')) $false
      return
    }
    $method = $parts[0]
    $target = $parts[1]
    $headOnly = ($method -ceq 'HEAD')
    $hostCount = 0
    $hostHdr = ''
    for ($h = 1; $h -lt $lines.Count; $h++) {
      $c = $lines[$h].IndexOf(':')
      if ($c -gt 0 -and $lines[$h].Substring(0, $c).Trim().Equals('Host', [System.StringComparison]::OrdinalIgnoreCase)) {
        $hostCount++
        $hostHdr = $lines[$h].Substring($c + 1).Trim()
      }
    }
    # DNS-rebinding guard: require a single loopback Host header for this exact port.
    $okHosts = @("127.0.0.1:$script:BoundPort", "localhost:$script:BoundPort")
    if ($script:BoundPort -eq 80) { $okHosts += @('127.0.0.1', 'localhost') }
    if ($hostCount -ne 1 -or ($okHosts -notcontains $hostHdr.ToLowerInvariant())) {
      Send-JsonResponse $stream 403 ([ordered]@{ error = 'forbidden host' }) $headOnly
      return
    }
    if (-not ($method -ceq 'GET' -or $headOnly)) {
      Send-JsonResponse $stream 405 ([ordered]@{ error = 'method not allowed' }) $false
      return
    }
    $qIdx = $target.IndexOf('?')
    $path = if ($qIdx -ge 0) { $target.Substring(0, $qIdx) } else { $target }
    $query = if ($qIdx -ge 0) { $target.Substring($qIdx + 1) } else { '' }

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
          audit_dir    = $auditDir
          ledger_file  = $auditFile
          exists       = [bool]$exists
          ledger_bytes = $size
          server       = 'audit_codex.ps1'
          runtime      = 'powershell'
          api_version  = 1
        }) $headOnly
        return
      }
      '/api/ledger' {
        $bytes = New-Object byte[] 0
        if (Test-Path -LiteralPath $auditFile -PathType Leaf) { $bytes = (Read-SharedBytes $auditFile 0 $false).Bytes }
        Send-HttpResponse $stream 200 'application/x-ndjson; charset=utf-8' $bytes $headOnly
        return
      }
      '/api/run' {
        $rid = Get-QueryParam $query 'id'
        if (-not $rid -or $rid -notmatch '^[A-Za-z0-9._-]{1,128}$') {
          Send-JsonResponse $stream 400 ([ordered]@{ error = 'invalid run id' }) $headOnly
          return
        }
        $found = $null
        if (Test-Path -LiteralPath $auditFile -PathType Leaf) {
          $ledgerText = $utf8NoBom.GetString((Read-SharedBytes $auditFile 0 $false).Bytes)
          if ($ledgerText.Length -gt 0 -and $ledgerText[0] -eq [char]0xFEFF) { $ledgerText = $ledgerText.Substring(1) }
          foreach ($ln in ($ledgerText -split "`n")) {
            if ($ln.IndexOf($rid, [System.StringComparison]::Ordinal) -lt 0) { continue }
            try { $rec = $ln | ConvertFrom-Json } catch { continue }
            if ((Test-ValidRecordObject $rec) -and ((Get-PropString $rec 'run_id') -ceq $rid)) { $found = $rec }
          }
        }
        if ($null -eq $found) {
          Send-JsonResponse $stream 404 ([ordered]@{ error = "no audit record matched run_id '$rid'" }) $headOnly
          return
        }
        Send-JsonResponse $stream 200 ([ordered]@{
          run_id    = $rid
          max_bytes = $script:SnapshotMaxBytes
          prompt    = (Read-SnapshotText (Get-PropString $found 'prompt_file') $script:SnapshotMaxBytes $false)
          output    = (Read-SnapshotText (Get-PropString $found 'out_file') $script:SnapshotMaxBytes $false)
          log       = (Read-SnapshotText (Get-PropString $found 'log_file') $script:LogTailMaxBytes $true)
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
      manual_runs          = 0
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
  $tj = Get-PropString $r 'antigravity_trajectory_id'
  $pj = Get-PropString $r 'antigravity_project_id'
  $md = Get-PropString $r 'mode'
  $sc = Get-PropString $r 'scene'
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
  if ($tj) { [Console]::Out.WriteLine("trajectory_id  : $tj") }
  if ($pj) { [Console]::Out.WriteLine("project_id     : $pj") }
  [Console]::Out.WriteLine("mode / scene   : $md / $(if ($sc) { $sc } else { '-' })")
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
$manRuns = 0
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
  if ($script:ConvFilter -and (Get-PropString $r 'antigravity_conversation_id') -cne $script:ConvFilter) { continue }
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
    $prevTxt = Get-PropString $r 'prompt_preview'
    $pFile = Get-PropString $r 'prompt_file'
    $oFile = Get-PropString $r 'out_file'
    $hit = ($prevTxt.IndexOf($script:GrepFilter, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) -or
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
    if ((Get-PropString $r 'caller') -eq 'antigravity') { $agyRuns++ } else { $manRuns++ }
    $cv = Get-PropString $r 'antigravity_conversation_id'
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
    $cv = Get-PropString $r 'antigravity_conversation_id'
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
    manual_runs          = $manRuns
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
[Console]::Out.WriteLine("Callers         : antigravity=$agyRuns, manual=$manRuns")
[Console]::Out.WriteLine("Antigravity conv: $($uniqConv.psbase.Count) unique conversation(s)")
[Console]::Out.WriteLine("Total duration  : $(Format-Duration $totDur) (avg: $(Format-Duration $avgDur))")
[Console]::Out.WriteLine("Tokens (deduped): $(Format-Commas $dedupTok) (raw sum: $(Format-Commas $rawTok))")

Write-GroupTable 'By scene' $byScene
Write-GroupTable 'By model' $byModel
Write-GroupTable 'By repo' $byRepo
