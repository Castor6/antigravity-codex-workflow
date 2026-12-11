#Requires -Version 5.1
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Ensure UTF-8 console streams without BOM so Process.Start() never prepends a BOM to child stdin.
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
try {
  [Console]::InputEncoding = $utf8NoBom
  [Console]::OutputEncoding = $utf8NoBom
} catch {
  # Ignore if no console handle is attached.
}

if ($env:CODEX_WORKER_ACTIVE -eq '1') {
  [Console]::Error.WriteLine('error: nested run_codex.ps1 invocation is not allowed (CODEX_WORKER_ACTIVE=1)')
  exit 2
}

$script:Mode = 'exec'
$script:Scene = ''
$script:Label = ''
$script:Cwd = ''
$script:CwdSet = $false
$script:Model = ''
$script:ModelCliSet = $false
$script:Effort = ''
$script:EffortCliSet = $false
$script:Sandbox = 'workspace-write'
$script:SandboxSet = $false
$script:Worktree = $false
$script:SkipGitCheck = $true
$script:SessionId = ''
$script:ReviewSelector = New-Object System.Collections.Generic.List[string]
$script:OutFile = ''
$script:OutUserSet = $false
$script:OutWritten = $false
$script:RunOutFile = ''
$script:LogFile = ''
$script:LogUserSet = $false
$script:ReportOutFile = ''
$script:ReportLogFile = ''
$script:Prompt = ''
$script:PromptSet = $false
$script:PromptFile = ''
$script:HasPrompt = $false
$script:AddDirs = New-Object System.Collections.Generic.List[string]
$script:CleanupFiles = New-Object System.Collections.Generic.List[string]
$script:LogReady = $false

$script:AuditMode = 'full'
$script:AuditRawLog = 'on-error'
$script:AuditRetentionDays = 0
$script:AuditDir = ''
$script:ActiveBase = ''
$script:ActiveRecordFile = ''
$script:ActiveTmpFile = ''
$script:ActivePromptFile = ''
$script:ActiveLogFile = ''
$script:ActiveErrFile = ''

$script:RunId = ''
$script:StartedAt = ''
$script:FinishedAt = ''
$script:Stopwatch = $null
$script:DurationMs = [long]0

$script:ExtractedSession = ''
$script:ExtractedWorkdir = ''
$script:ExtractedModel = ''
$script:ExtractedEffort = ''
$script:ExtractedSandbox = ''
$script:TokensUsed = ''
$script:TokensUsedInt = $null
$script:EffectiveModel = ''
$script:EffectiveEffort = ''
$script:EffectiveSandbox = ''
$script:AgyConvTitle = ''
$script:AgyConvTitleFinal = $false
$script:CcSessionTitle = ''
$script:Finalized = $false

function Show-Usage {
  @'
Usage: run_codex.ps1 [OPTIONS]

Zero-noise Windows PowerShell wrapper around `codex exec` that isolates MCP/hook
logs to a file, extracts session_id and token usage, and prints only the clean
final report (-o).

Options:
  --mode <exec|resume|review>   Execution mode (default: exec)
  --scene <name>                Optional workflow scene for config.toml lookup and default effort:
                                plan | backend | review.l1 | review.l2 | review.l3 | imagegen
  --label <text>                Optional short task label for audit records and monitor panels
  --cwd <dir>                   Working directory (default: current directory;
                                in resume mode, omit to keep the session's original cwd)
  --model <name>                Optional model override (overrides ~/.codex-worker/config.toml,
                                $CODEX_WORKER_MODEL, and ~/.codex/config.toml; in review mode
                                also overrides review_model)
  --effort <level>              Reasoning effort: low | medium | high | xhigh | max | ultra
                                (overrides ~/.codex-worker/config.toml, $CODEX_WORKER_EFFORT,
                                and built-in scene defaults)
  --sandbox <mode>              exec / resume: read-only | workspace-write | danger-full-access
                                (review mode always enforces read-only)
  --worktree                    exec only: run in a new managed Git worktree
  --add-dir <dir>               exec only: extra writable directory (repeatable)
  --session <id>                resume only (required): session UUID to resume
  --review-flag <flag>          review only (mutually exclusive with --prompt/stdin):
                                --uncommitted | --base <branch> | --commit <sha>
  --out <file>                  Save final message to this file (default: temp file)
  --log <file>                  Save full raw output to this file (default: temp file)
  --prompt <text>               Prompt string (if omitted, reads stdin when available;
                                optional for scoped review mode)
  --require-git-repo            Do not pass --skip-git-repo-check
  -h, --help                    Show this help
'@
}

function Clear-ActiveRun {
  foreach ($af in @($script:ActiveTmpFile, $script:ActiveRecordFile, $script:ActivePromptFile)) {
    if ($af -and (Test-Path -LiteralPath $af -PathType Leaf)) {
      try { Remove-Item -LiteralPath $af -Force -ErrorAction SilentlyContinue } catch {}
    }
  }
  $script:ActiveTmpFile = ''
  $script:ActiveRecordFile = ''
  $script:ActivePromptFile = ''
}

function Invoke-Cleanup {
  Clear-ActiveRun
  foreach ($f in $script:CleanupFiles) {
    if ($f -and (Test-Path -LiteralPath $f -PathType Leaf)) {
      try { Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue } catch {}
    }
  }
}

function Fail-Arg {
  param([string]$Message, [int]$Code = 2)
  [Console]::Error.WriteLine($Message)
  Invoke-Cleanup
  exit $Code
}

function Resolve-ReparseOnce {
  param([string]$Path)
  $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
  if ($null -eq $item) { return $null }
  $isReparse = ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0
  if (-not $isReparse) { return $null }
  $linkTarget = $null
  if ($item.PSObject.Properties.Match('LinkTarget').Count -gt 0 -and $item.LinkTarget) {
    $linkTarget = [string]$item.LinkTarget
  } elseif ($item.PSObject.Properties.Match('Target').Count -gt 0 -and $item.Target) {
    $t = $item.Target
    if ($t -is [System.Array]) { $linkTarget = [string]$t[0] } else { $linkTarget = [string]$t }
  }
  if (-not $linkTarget) { return $null }
  if ($linkTarget.StartsWith('\??\')) {
    $linkTarget = $linkTarget.Substring(4)
  }
  if ([System.IO.Path]::IsPathRooted($linkTarget)) {
    return $linkTarget
  }
  $parent = Split-Path -Path $Path -Parent
  return (Join-Path $parent $linkTarget)
}

function Resolve-PhysicalPath {
  param([string]$Target)
  # Walk path segments physically so symlink/.. resolves against the link target (like cd -P).
  $normalized = $Target.Replace('/', '\')
  if ([System.IO.Path]::IsPathRooted($normalized)) {
    $root = [System.IO.Path]::GetPathRoot($normalized)
    $rest = $normalized.Substring($root.Length)
    $current = $root
  } else {
    $current = (Get-Location).ProviderPath
    $rest = $normalized
  }

  $segments = $rest.Split([char[]]@('\'), [System.StringSplitOptions]::RemoveEmptyEntries)
  $hops = 0
  foreach ($seg in $segments) {
    if ($seg -eq '.') {
      continue
    } elseif ($seg -eq '..') {
      $parent = Split-Path -Path $current -Parent
      if ($parent) { $current = $parent }
    } else {
      $current = Join-Path $current $seg
      while ($hops -lt 16) {
        $next = Resolve-ReparseOnce $current
        if (-not $next) { break }
        $hops++
        $current = Resolve-PhysicalPath $next
      }
    }
  }
  return [System.IO.Path]::GetFullPath($current)
}

function Resolve-ExistingDir {
  param([string]$Dir)
  $phys = Resolve-PhysicalPath $Dir
  if (-not (Test-Path -LiteralPath $phys -PathType Container)) {
    return $null
  }
  return $phys.TrimEnd('\')
}

function Resolve-TargetFilePath {
  param([string]$Path)
  $normalized = $Path.Replace('/', '\')
  $abs = if ([System.IO.Path]::IsPathRooted($normalized)) {
    [System.IO.Path]::GetFullPath($normalized)
  } else {
    [System.IO.Path]::GetFullPath((Join-Path (Get-Location).ProviderPath $normalized))
  }
  $parent = Split-Path -Path $abs -Parent
  $leaf = Split-Path -Path $abs -Leaf
  if ($parent -and (Test-Path -LiteralPath $parent -PathType Container)) {
    $resolvedParent = Resolve-ExistingDir $parent
    if ($resolvedParent) {
      return (Join-Path $resolvedParent $leaf)
    }
  }
  return $abs
}

function Test-SameFileId {
  param([string]$PathA, [string]$PathB)
  if (-not (Test-Path -LiteralPath $PathA -PathType Leaf) -or -not (Test-Path -LiteralPath $PathB -PathType Leaf)) {
    return $false
  }
  if (-not ('CodexWorker.Win32FileId' -as [type])) {
    Add-Type -Namespace CodexWorker -Name Win32FileId -MemberDefinition @'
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
      [System.Runtime.InteropServices.DllImport("kernel32.dll", SetLastError = true)]
      public static extern bool GetFileInformationByHandle(
        Microsoft.Win32.SafeHandles.SafeFileHandle hFile,
        out BY_HANDLE_FILE_INFORMATION lpFileInformation);

      public static bool IsSameFile(string pathA, string pathB) {
        using (var fsA = new System.IO.FileStream(pathA, System.IO.FileMode.Open, System.IO.FileAccess.Read, System.IO.FileShare.ReadWrite | System.IO.FileShare.Delete))
        using (var fsB = new System.IO.FileStream(pathB, System.IO.FileMode.Open, System.IO.FileAccess.Read, System.IO.FileShare.ReadWrite | System.IO.FileShare.Delete)) {
          BY_HANDLE_FILE_INFORMATION infoA;
          BY_HANDLE_FILE_INFORMATION infoB;
          if (!GetFileInformationByHandle(fsA.SafeFileHandle, out infoA)) return false;
          if (!GetFileInformationByHandle(fsB.SafeFileHandle, out infoB)) return false;
          return infoA.VolumeSerialNumber == infoB.VolumeSerialNumber &&
                 infoA.FileIndexHigh == infoB.FileIndexHigh &&
                 infoA.FileIndexLow == infoB.FileIndexLow;
        }
      }
'@
  }
  try {
    return [CodexWorker.Win32FileId]::IsSameFile($PathA, $PathB)
  } catch {
    return $false
  }
}

function ConvertTo-TomlEscapedString {
  param([string]$Raw)
  return $Raw.Replace('\', '\\').Replace('"', '\"')
}

function Read-ConfigToml {
  param([string]$Path)
  $table = @{}
  if (-not $Path -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) {
    return $table
  }
  $section = 'default'
  $lines = [System.IO.File]::ReadAllLines($Path, $utf8NoBom)
  foreach ($rawLine in $lines) {
    $line = $rawLine.Trim()
    if ($line.Length -eq 0 -or $line.StartsWith('#')) { continue }
    if ($line.StartsWith('[')) {
      $endIdx = $line.IndexOf(']')
      if ($endIdx -gt 1) {
        $section = $line.Substring(1, $endIdx - 1).Trim()
      }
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
        if ($hashIdx -ge 0) {
          $rawVal = $rawVal.Substring(0, $hashIdx)
        }
        $val = $rawVal.Trim()
      }
    }
    if (-not $table.ContainsKey($section)) {
      $table[$section] = @{}
    }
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

function New-TempFilePath {
  param([string]$BaseDir, [string]$Prefix)
  $name = '{0}.{1}' -f $Prefix, ([System.Guid]::NewGuid().ToString('N').Substring(0, 10))
  $path = Join-Path $BaseDir $name
  [System.IO.File]::WriteAllBytes($path, [byte[]]@())
  return $path
}

function Quote-Win32Arg {
  param([string]$Arg)
  if ($Arg.Length -eq 0) { return '""' }
  if ($Arg -notmatch '[\s"]') { return $Arg }
  $sb = New-Object System.Text.StringBuilder
  [void]$sb.Append('"')
  $bsCount = 0
  for ($k = 0; $k -lt $Arg.Length; $k++) {
    $c = $Arg[$k]
    if ($c -eq '\') {
      $bsCount++
    } elseif ($c -eq '"') {
      if ($bsCount -gt 0) { [void]$sb.Append('\', $bsCount * 2) }
      [void]$sb.Append('\"')
      $bsCount = 0
    } else {
      if ($bsCount -gt 0) { [void]$sb.Append('\', $bsCount) }
      [void]$sb.Append($c)
      $bsCount = 0
    }
  }
  if ($bsCount -gt 0) { [void]$sb.Append('\', $bsCount * 2) }
  [void]$sb.Append('"')
  return $sb.ToString()
}

function Quote-CmdArg {
  param([string]$Arg)
  # Escape arguments for cmd.exe /d /s /c when invoking .cmd/.bat shims.
  if ($Arg.Length -eq 0) { return '""' }
  # Caret-escape cmd metacharacters while keeping embedded double quotes escaped for CommandLineToArgvW.
  if ($Arg -match '[\s&|<>()^%!"]') {
    $winQuoted = Quote-Win32Arg $Arg
    return $winQuoted.Replace('%', '%%')
  }
  return $Arg
}

function Resolve-CodexCommand {
  $cmds = @(Get-Command -Name 'codex' -All -ErrorAction SilentlyContinue | Where-Object { $_.Source })
  if ($cmds.Count -eq 0) { return $null }
  # Preserve PATH directory precedence first; break ties by extension only within the first matching directory.
  $firstDir = Split-Path -Path $cmds[0].Source -Parent
  $sameDirCmds = @($cmds | Where-Object { (Split-Path -Path $_.Source -Parent).Equals($firstDir, [System.StringComparison]::OrdinalIgnoreCase) })
  foreach ($ext in @('.exe', '.com', '.ps1', '.cmd', '.bat')) {
    foreach ($c in $sameDirCmds) {
      if ([System.IO.Path]::GetExtension($c.Source).Equals($ext, [System.StringComparison]::OrdinalIgnoreCase)) {
        return $c
      }
    }
  }
  return $sameDirCmds[0]
}

function Stop-ProcessTree {
  param([int]$ProcessId, [int]$GraceMs)
  if ($ProcessId -le 0) { return }
  if ($GraceMs -gt 0) {
    try {
      $null = & taskkill.exe /PID $ProcessId /T 2>&1
    } catch {}
    $deadline = [DateTime]::UtcNow.AddMilliseconds($GraceMs)
    while ([DateTime]::UtcNow -lt $deadline) {
      $p = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
      if ($null -eq $p) { return }
      Start-Sleep -Milliseconds 50
    }
  }
  try {
    $null = & taskkill.exe /PID $ProcessId /T /F 2>&1
  } catch {}
  try {
    Stop-Process -Id $ProcessId -Force -ErrorAction SilentlyContinue
  } catch {}
}

function Get-EnvString {
  param([string]$Name)
  if (Test-Path "Env:$Name") {
    $v = (Get-Item "Env:$Name" -ErrorAction SilentlyContinue).Value
    if ($null -ne $v) { return [string]$v }
  }
  return ''
}

# Identify the coordinating host agent from the inherited environment.
# Claude Code is checked first: when hosts nest, it is the innermost caller.
function Get-CallerKind {
  if ((Get-EnvString 'CLAUDECODE') -eq '1' -or (Get-EnvString 'CLAUDE_CODE_SESSION_ID')) { return 'claude-code' }
  if ((Get-EnvString 'ANTIGRAVITY_AGENT') -eq '1' -or (Get-EnvString 'ANTIGRAVITY_CONVERSATION_ID')) { return 'antigravity' }
  return 'other'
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

function Invoke-GitQuery {
  param([string]$RepoDir, [string[]]$GitArgs)
  if (-not $RepoDir -or -not (Test-Path -LiteralPath $RepoDir -PathType Container)) { return '' }
  $gitCmd = Get-Command git -ErrorAction SilentlyContinue
  if (-not $gitCmd) { return '' }
  $prevEap = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  try {
    $out = & git -C $RepoDir @GitArgs 2>$null
    if ($LASTEXITCODE -eq 0 -and $null -ne $out) {
      $joined = (@($out) -join "`n").Trim()
      return $joined
    }
  } catch {
  } finally {
    $ErrorActionPreference = $prevEap
  }
  return ''
}

function Extract-LogMetadata {
  $script:ExtractedSession = ''
  $script:ExtractedWorkdir = ''
  $script:ExtractedModel = ''
  $script:ExtractedEffort = ''
  $script:ExtractedSandbox = ''
  $script:TokensUsed = ''
  $script:TokensUsedInt = $null

  if ($script:LogReady -and $script:LogFile -and (Test-Path -LiteralPath $script:LogFile -PathType Leaf)) {
    $logLines = [System.IO.File]::ReadAllLines($script:LogFile, $utf8NoBom)
    $prev = ''
    foreach ($rawLn in $logLines) {
      $ln = $rawLn.TrimEnd("`r")
      if (-not $script:ExtractedSession -and $ln -match '^session id:\s*(.+)$') {
        $script:ExtractedSession = $Matches[1].Trim()
      }
      if (-not $script:ExtractedWorkdir -and $ln -match '^workdir:\s*(.+)$') {
        $script:ExtractedWorkdir = $Matches[1].Trim()
      }
      if (-not $script:ExtractedModel -and $ln -match '^model:\s*(.+)$') {
        $script:ExtractedModel = $Matches[1].Trim()
      }
      if (-not $script:ExtractedEffort -and $ln -match '^reasoning effort:\s*(.+)$') {
        $script:ExtractedEffort = $Matches[1].Trim()
      }
      if (-not $script:ExtractedSandbox -and $ln -match '^sandbox:\s*(.+)$') {
        $script:ExtractedSandbox = $Matches[1].Trim()
      }
      if ($prev -eq 'tokens used' -and $ln -match '^\s*([0-9][0-9,]*)\s*$') {
        $script:TokensUsed = $Matches[1].Trim()
      }
      $prev = $ln
    }
  }

  if ($script:TokensUsed) {
    $digits = $script:TokensUsed.Replace(',', '')
    $parsedTok = [long]0
    if ([long]::TryParse($digits, [ref]$parsedTok)) {
      $script:TokensUsedInt = $parsedTok
    }
  }

  $script:EffectiveModel = if ($script:ExtractedModel) { $script:ExtractedModel } else { $script:Model }
  $script:EffectiveEffort = if ($script:ExtractedEffort) { $script:ExtractedEffort } else { $script:Effort }
  if ($script:Mode -eq 'review') {
    $script:EffectiveSandbox = 'read-only'
  } elseif ($script:Mode -eq 'resume' -and -not $script:SandboxSet) {
    $script:EffectiveSandbox = $script:ExtractedSandbox
  } else {
    $script:EffectiveSandbox = if ($script:ExtractedSandbox) { $script:ExtractedSandbox } else { $script:Sandbox }
  }
}

function Format-SingleLineText {
  param([string]$RawText, [int]$MaxLen = 120)
  if ([string]::IsNullOrEmpty($RawText)) { return '' }
  if ($MaxLen -lt 1) { $MaxLen = 120 }
  $clean = [regex]::Replace($RawText, '[\x00-\x1F\x7F]+', ' ')
  $clean = [regex]::Replace($clean, '\s+', ' ').Trim()
  if ($clean.Length -le $MaxLen) { return $clean }
  if ($MaxLen -le 3) { return $clean.Substring(0, $MaxLen) }
  $cut = $MaxLen - 3
  if ($cut -gt 0 -and [char]::IsHighSurrogate($clean[$cut - 1])) {
    $cut--
  }
  return ($clean.Substring(0, $cut).TrimEnd() + '...')
}

function Get-JsonProp {
  param([object]$Obj, [string]$Name)
  if ($null -eq $Obj) { return $null }
  if ($Obj -is [System.Collections.IDictionary]) {
    if ($Obj.Contains($Name)) { return $Obj[$Name] }
    return $null
  }
  $prop = $Obj.PSObject.Properties[$Name]
  if ($null -eq $prop) { return $null }
  return $prop.Value
}

function Update-AntigravityConversationTitle {
  # Fetch the Antigravity conversation title via loopback ConversationService (fail-open).
  if ($script:AgyConvTitleFinal) { return }
  $convId = Get-EnvString 'ANTIGRAVITY_CONVERSATION_ID'
  $lsAddr = Get-EnvString 'ANTIGRAVITY_LS_ADDRESS'
  $csrf = Get-EnvString 'ANTIGRAVITY_CSRF_TOKEN'
  if (-not $convId -or -not $lsAddr -or -not $csrf) { return }
  if ($convId -match '[\x00-\x1F\x7F]' -or $csrf -match '[\x00-\x1F\x7F]') { return }
  # Only allow loopback addresses so CSRF tokens are never sent off-machine.
  if ($lsAddr -notmatch '^(localhost|127\.0\.0\.1|\[::1\]):([0-9]{1,5})$') { return }
  $lsPort = 0
  if (-not [int]::TryParse($Matches[2], [ref]$lsPort) -or $lsPort -lt 1 -or $lsPort -gt 65535) { return }

  $resp = $null
  try {
    $uri = "http://$lsAddr/product.v1.ConversationService/GetConversation"
    $req = [System.Net.HttpWebRequest][System.Net.WebRequest]::Create($uri)
    $req.Method = 'POST'
    $req.Proxy = $null
    $req.KeepAlive = $false
    $req.Timeout = 1000
    $req.ReadWriteTimeout = 1000
    $req.ContentType = 'application/json'
    $req.Headers.Add('Connect-Protocol-Version', '1')
    $req.Headers.Add('x-antigravity-csrf-token', $csrf)

    $bodyJson = ([ordered]@{ conversationId = $convId } | ConvertTo-Json -Compress)
    $bodyBytes = $utf8NoBom.GetBytes($bodyJson)
    $req.ContentLength = $bodyBytes.Length
    $reqStream = $req.GetRequestStream()
    try {
      $reqStream.Write($bodyBytes, 0, $bodyBytes.Length)
    } finally {
      $reqStream.Dispose()
    }

    $resp = [System.Net.HttpWebResponse]$req.GetResponse()
    $respStream = $resp.GetResponseStream()
    $respText = ''
    if ($null -ne $respStream) {
      $reader = New-Object System.IO.StreamReader($respStream, $utf8NoBom)
      try {
        $respText = $reader.ReadToEnd()
      } finally {
        $reader.Dispose()
      }
    }
    if (-not $respText) { return }

    $parsed = $respText | ConvertFrom-Json
    $conv = Get-JsonProp $parsed 'conversation'
    if ($null -eq $conv) { $conv = $parsed }
    $annotations = Get-JsonProp $conv 'annotations'
    $state = Get-JsonProp $conv 'state'
    $rawTitle = Get-JsonProp $annotations 'title'
    $rawSummary = Get-JsonProp $state 'summary'

    $cleanTitle = if ($rawTitle -is [string]) { Format-SingleLineText $rawTitle 120 } else { '' }
    if ($cleanTitle) {
      $script:AgyConvTitle = $cleanTitle
      $script:AgyConvTitleFinal = $true
      return
    }
    $cleanSummary = if ($rawSummary -is [string]) { Format-SingleLineText $rawSummary 120 } else { '' }
    if ($cleanSummary -and -not $script:AgyConvTitleFinal) {
      $script:AgyConvTitle = $cleanSummary
    }
  } catch {
    # Fail-open silently so conversation title lookup never blocks or fails Codex execution.
  } finally {
    if ($null -ne $resp) {
      try { $resp.Dispose() } catch {}
    }
  }
}

function Update-ClaudeSessionTitle {
  # Look up the Claude Code session title from local project transcripts (fail-open).
  $ccSession = Get-EnvString 'CLAUDE_CODE_SESSION_ID'
  if ($ccSession -notmatch '^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$') { return }

  try {
    $userHome = [Environment]::GetFolderPath('UserProfile')
    if (-not $userHome) { $userHome = $HOME }
    $cfgDir = Get-EnvString 'CLAUDE_CONFIG_DIR'
    if ($cfgDir) {
      $cfgDir = Expand-UserHomePath $cfgDir $userHome
    } elseif ($userHome) {
      $cfgDir = Join-Path $userHome '.claude'
    }
    if (-not $cfgDir) { return }
    $projectsDir = Join-Path $cfgDir 'projects'
    $projectsPhys = Resolve-ExistingDir $projectsDir
    if (-not $projectsPhys) { return }
    $projectsPrefix = $projectsPhys.TrimEnd('\') + '\'

    $bestPath = ''
    $bestTicks = [long]-1
    $subdirs = @(Get-ChildItem -LiteralPath $projectsPhys -Directory -ErrorAction SilentlyContinue)
    foreach ($sub in $subdirs) {
      if ((Test-IsReparsePoint $sub.FullName) -and -not (Resolve-ReparseOnce $sub.FullName)) { continue }
      $subPhys = Resolve-ExistingDir $sub.FullName
      if (-not $subPhys -or -not $subPhys.StartsWith($projectsPrefix, [System.StringComparison]::OrdinalIgnoreCase)) { continue }

      $cand = Join-Path $subPhys ($ccSession + '.jsonl')
      if (-not (Test-Path -LiteralPath $cand -PathType Leaf)) { continue }
      if ((Test-IsReparsePoint $cand) -and -not (Resolve-ReparseOnce $cand)) { continue }
      $candPhys = Resolve-PhysicalPath $cand
      if (-not $candPhys.StartsWith($projectsPrefix, [System.StringComparison]::OrdinalIgnoreCase)) { continue }
      if (-not (Test-Path -LiteralPath $candPhys -PathType Leaf)) { continue }
      $fi = Get-Item -LiteralPath $candPhys -Force -ErrorAction SilentlyContinue
      if ($null -eq $fi -or $fi.PSIsContainer) { continue }
      $ticks = $fi.LastWriteTimeUtc.Ticks
      if ($ticks -gt $bestTicks) {
        $bestTicks = $ticks
        $bestPath = $candPhys
      }
    }
    if (-not $bestPath) { return }

    $maxBytes = 2 * 1024 * 1024
    $text = ''
    $fs = [System.IO.File]::Open(
      $bestPath,
      [System.IO.FileMode]::Open,
      [System.IO.FileAccess]::Read,
      ([System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete)
    )
    try {
      $len = $fs.Length
      if ($len -le 0) { return }
      $start = if ($len -gt $maxBytes) { $len - $maxBytes } else { [long]0 }
      if ($start -gt 0) { [void]$fs.Seek($start, [System.IO.SeekOrigin]::Begin) }
      $toRead = [int]($len - $start)
      $buf = New-Object byte[] $toRead
      $off = 0
      while ($off -lt $toRead) {
        $n = $fs.Read($buf, $off, $toRead - $off)
        if ($n -le 0) { break }
        $off += $n
      }
      $text = $utf8NoBom.GetString($buf, 0, $off)
      if ($start -gt 0) {
        $nl = $text.IndexOf("`n")
        if ($nl -ge 0) { $text = $text.Substring($nl + 1) }
      }
    } finally {
      $fs.Dispose()
    }

    $lines = $text -split "`r?`n"
    $customTitle = ''
    $aiTitle = ''
    for ($i = $lines.Length - 1; $i -ge 0; $i--) {
      $ln = $lines[$i]
      if (-not $ln -or (($ln.IndexOf('custom-title', [System.StringComparison]::Ordinal) -lt 0) -and ($ln.IndexOf('ai-title', [System.StringComparison]::Ordinal) -lt 0))) {
        continue
      }
      $obj = $null
      try { $obj = $ln | ConvertFrom-Json } catch { continue }
      if ($null -eq $obj) { continue }
      $entrySid = Get-JsonProp $obj 'sessionId'
      if ($null -ne $entrySid -and [string]$entrySid -cne $ccSession) { continue }
      $entryType = Get-JsonProp $obj 'type'
      if ($entryType -ceq 'custom-title') {
        $raw = Get-JsonProp $obj 'customTitle'
        if ($raw -is [string]) {
          $clean = Format-SingleLineText $raw 120
          if ($clean) {
            $customTitle = $clean
            break
          }
        }
      } elseif (-not $aiTitle -and $entryType -ceq 'ai-title') {
        $raw = Get-JsonProp $obj 'aiTitle'
        if ($raw -is [string]) {
          $clean = Format-SingleLineText $raw 120
          if ($clean) { $aiTitle = $clean }
        }
      }
    }
    $chosen = if ($customTitle) { $customTitle } else { $aiTitle }
    if ($chosen) { $script:CcSessionTitle = $chosen }
  } catch {
    # Fail-open silently so transcript lookup never blocks or fails Codex execution.
  }
}

function Get-PromptPreview {
  param([string]$FilePath)
  if (-not $FilePath -or -not (Test-Path -LiteralPath $FilePath -PathType Leaf)) { return '' }
  $text = [System.IO.File]::ReadAllText($FilePath, $utf8NoBom)
  if (-not $text) { return '' }
  $collapsed = ([regex]::Replace($text, '[\r\n\t]+', ' '))
  $collapsed = ([regex]::Replace($collapsed, ' {2,}', ' ')).Trim()
  if ($collapsed.Length -gt 160) {
    return ($collapsed.Substring(0, 157) + '...')
  }
  return $collapsed
}

function Test-IsReparsePoint {
  param([string]$PathValue)
  $item = Get-Item -LiteralPath $PathValue -Force -ErrorAction SilentlyContinue
  if ($null -eq $item) { return $false }
  return (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)
}

function Prune-ExpiredRuns {
  param([string]$RunsRoot, [int]$Days)
  if ($Days -le 0 -or $Days -gt 36500 -or -not $RunsRoot -or -not (Test-Path -LiteralPath $RunsRoot -PathType Container)) { return }
  if (Test-IsReparsePoint $RunsRoot) { return }
  $runsReal = Resolve-ExistingDir $RunsRoot
  if (-not $runsReal) { return }
  $runsPrefix = $runsReal.TrimEnd('\') + '\'
  $cutoff = [DateTime]::UtcNow.AddDays(-$Days).ToString('yyyyMMddTHHmmssZ')
  $monthDirs = @(Get-ChildItem -LiteralPath $runsReal -Directory -ErrorAction SilentlyContinue)
  foreach ($m in $monthDirs) {
    if (($m.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
    $runDirs = @(Get-ChildItem -LiteralPath $m.FullName -Directory -ErrorAction SilentlyContinue)
    foreach ($rd in $runDirs) {
      if (($rd.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
      $stamp = ($rd.Name -split '_', 2)[0]
      if ($stamp -match '^\d{8}T\d{6}Z$' -and ([string]::CompareOrdinal($stamp, $cutoff) -lt 0)) {
        $rdReal = Resolve-ExistingDir $rd.FullName
        if ($rdReal -and $rdReal.StartsWith($runsPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
          try { Remove-Item -LiteralPath $rdReal -Recurse -Force -ErrorAction SilentlyContinue } catch {}
        }
      }
    }
    $remaining = @(Get-ChildItem -LiteralPath $m.FullName -Force -ErrorAction SilentlyContinue)
    if ($remaining.Count -eq 0) {
      try { Remove-Item -LiteralPath $m.FullName -Force -ErrorAction SilentlyContinue } catch {}
    }
  }
}

function Append-AuditLine {
  param([string]$AuditFile, [string]$JsonLine)
  $bytes = $utf8NoBom.GetBytes($JsonLine + "`n")
  for ($attempt = 0; $attempt -lt 100; $attempt++) {
    try {
      $fs = New-Object System.IO.FileStream(
        $AuditFile,
        [System.IO.FileMode]::Append,
        [System.IO.FileAccess]::Write,
        [System.IO.FileShare]::Read
      )
      try {
        $fs.Write($bytes, 0, $bytes.Length)
        $fs.Flush()
      } finally {
        $fs.Dispose()
      }
      return $true
    } catch [System.IO.IOException] {
      Start-Sleep -Milliseconds 20
    }
  }
  return $false
}

function Initialize-ActiveFiles {
  # Fail-open: never block or abort Codex execution if the audit directory is unavailable.
  if ($script:AuditMode -eq 'off' -or -not $script:AuditDir) {
    return
  }
  try {
    if (-not (Test-Path -LiteralPath $script:AuditDir -PathType Container)) {
      [void](New-Item -ItemType Directory -Path $script:AuditDir -Force)
    }
    $activeBase = Join-Path $script:AuditDir 'active'
    if (Test-IsReparsePoint $activeBase) {
      return
    }
    if (-not (Test-Path -LiteralPath $activeBase -PathType Container)) {
      [void](New-Item -ItemType Directory -Path $activeBase -Force)
    }
    $script:ActiveBase = $activeBase
    if ($script:AuditMode -eq 'full') {
      if ($script:HasPrompt -and $script:PromptFile -and (Test-Path -LiteralPath $script:PromptFile -PathType Leaf) -and ((Get-Item -LiteralPath $script:PromptFile).Length -gt 0)) {
        $activePrompt = Join-Path $activeBase ($script:RunId + '.prompt.txt')
        Copy-Item -LiteralPath $script:PromptFile -Destination $activePrompt -Force
        $script:ActivePromptFile = $activePrompt
      }
      if (-not $script:LogUserSet) {
        $oldLog = $script:LogFile
        $activeLog = Join-Path $activeBase ($script:RunId + '.log')
        [System.IO.File]::WriteAllBytes($activeLog, [byte[]]@())
        $script:LogFile = $activeLog
        $script:ActiveLogFile = $activeLog
        if ($oldLog -and (Test-Path -LiteralPath $oldLog -PathType Leaf)) {
          try { Remove-Item -LiteralPath $oldLog -Force -ErrorAction SilentlyContinue } catch {}
        }
      }
      $activeErr = Join-Path $activeBase ($script:RunId + '.err.log')
      [System.IO.File]::WriteAllBytes($activeErr, [byte[]]@())
      $script:ActiveErrFile = $activeErr
    }
  } catch {
    # Fail-open silently; Record-Audit emits a single warning on finalization if AuditDir remains unusable.
  }
}

function Write-ActiveRecord {
  param([int]$ChildPid)
  if (-not $script:ActiveBase -or (Test-IsReparsePoint $script:ActiveBase) -or $script:Finalized) {
    return
  }
  try {
    $agyConv = Get-EnvString 'ANTIGRAVITY_CONVERSATION_ID'
    $agyTraj = Get-EnvString 'ANTIGRAVITY_TRAJECTORY_ID'
    $agyProj = Get-EnvString 'ANTIGRAVITY_PROJECT_ID'
    $ccSession = Get-EnvString 'CLAUDE_CODE_SESSION_ID'
    $ccEntry = Get-EnvString 'CLAUDE_CODE_ENTRYPOINT'
    $caller = Get-CallerKind
    Update-AntigravityConversationTitle
    Update-ClaudeSessionTitle
    $callerCwd = if ($script:Mode -eq 'resume' -and -not $script:CwdSet) { '' } else { $script:Cwd }
    $repoRoot = ''
    $gitBranch = ''
    $gitHead = ''
    if ($callerCwd -and (Test-Path -LiteralPath $callerCwd -PathType Container)) {
      $rawRoot = Invoke-GitQuery $callerCwd @('rev-parse', '--show-toplevel')
      if ($rawRoot) {
        $resolvedRoot = Resolve-ExistingDir $rawRoot
        $repoRoot = if ($resolvedRoot) { $resolvedRoot } else { $rawRoot }
      }
      $gitBranch = Invoke-GitQuery $callerCwd @('rev-parse', '--abbrev-ref', 'HEAD')
      $gitHead = Invoke-GitQuery $callerCwd @('rev-parse', '--short', 'HEAD')
    }
    $reviewFlagStr = if ($script:ReviewSelector.Count -gt 0) { ($script:ReviewSelector -join ' ') } else { '' }
    $recordSession = ''
    $resumedSession = ''
    $sandboxVal = $script:Sandbox
    if ($script:Mode -eq 'resume') {
      $recordSession = $script:SessionId
      $resumedSession = $script:SessionId
      if (-not $script:SandboxSet) { $sandboxVal = '' }
    } elseif ($script:Mode -eq 'review') {
      $sandboxVal = 'read-only'
    }
    $promptChars = 0
    $promptPreview = ''
    if ($script:HasPrompt -and $script:PromptFile -and (Test-Path -LiteralPath $script:PromptFile -PathType Leaf)) {
      $promptChars = ([System.IO.File]::ReadAllText($script:PromptFile, $utf8NoBom)).Length
      $promptPreview = Get-PromptPreview $script:PromptFile
    }
    $logRef = if ($script:ActiveLogFile) { $script:ActiveLogFile } elseif ($script:LogUserSet) { $script:LogFile } else { '' }
    $activeRec = [ordered]@{
      schema_version              = 1
      run_id                      = $script:RunId
      status                      = 'running'
      started_at                  = $script:StartedAt
      wrapper_pid                 = [int]$PID
      child_pid                      = [int]$ChildPid
      caller                         = $caller
      antigravity_conversation_id    = $agyConv
      antigravity_conversation_title = $script:AgyConvTitle
      antigravity_trajectory_id      = $agyTraj
      antigravity_project_id         = $agyProj
      claude_session_id              = $ccSession
      claude_session_title           = $script:CcSessionTitle
      claude_entrypoint              = $ccEntry
      mode                           = $script:Mode
      scene                          = $script:Scene
      label                          = $script:Label
      requested_model                = $script:Model
      effective_model             = $script:Model
      requested_effort            = $script:Effort
      effective_effort            = $script:Effort
      sandbox                     = $sandboxVal
      worktree                    = [bool]$script:Worktree
      review_flag                 = $reviewFlagStr
      repo_root                   = $repoRoot
      cwd                         = $callerCwd
      effective_cwd               = $callerCwd
      git_branch                  = $gitBranch
      git_head                    = $gitHead
      session_id                  = $recordSession
      resumed_session_id          = $resumedSession
      prompt_chars                = $promptChars
      prompt_preview              = $promptPreview
      prompt_file                 = $script:ActivePromptFile
      log_file                    = $logRef
      err_file                    = $script:ActiveErrFile
    }
    $jsonLine = $activeRec | ConvertTo-Json -Depth 4 -Compress
    $tmpFile = Join-Path $script:ActiveBase ('.' + $script:RunId + '.json.tmp')
    $destFile = Join-Path $script:ActiveBase ($script:RunId + '.json')
    $script:ActiveTmpFile = $tmpFile
    [System.IO.File]::WriteAllText($tmpFile, $jsonLine + "`n", $utf8NoBom)
    Move-Item -LiteralPath $tmpFile -Destination $destFile -Force
    $script:ActiveTmpFile = ''
    $script:ActiveRecordFile = $destFile
  } catch {
    if ($script:ActiveTmpFile -and (Test-Path -LiteralPath $script:ActiveTmpFile -PathType Leaf)) {
      try { Remove-Item -LiteralPath $script:ActiveTmpFile -Force -ErrorAction SilentlyContinue } catch {}
    }
    $script:ActiveTmpFile = ''
  }
}

function Record-Audit {
  param([string]$NormStatus, [int]$ExitCode)

  $script:ReportOutFile = $script:OutFile
  $script:ReportLogFile = $script:LogFile

  if ($script:AuditMode -eq 'off' -or -not $script:AuditDir) {
    return
  }

  try {
    if (-not (Test-Path -LiteralPath $script:AuditDir -PathType Container)) {
      [void](New-Item -ItemType Directory -Path $script:AuditDir -Force)
    }

    $monthPart = if ($script:StartedAt.Length -ge 7) { $script:StartedAt.Substring(0, 7) } else { 'unknown' }
    $runDir = ''
    $savedPrompt = ''
    $savedOut = ''
    $savedLog = ''
    $saveRawLog = ($script:AuditRawLog -eq 'always') -or ($script:AuditRawLog -eq 'on-error' -and $ExitCode -ne 0)

    if ($script:AuditMode -eq 'full') {
      $runsBase = Join-Path $script:AuditDir 'runs'
      $monthBase = Join-Path $runsBase $monthPart
      if ((Test-IsReparsePoint $runsBase) -or (Test-IsReparsePoint $monthBase)) {
        throw 'refusing to write snapshots through symlink/junction under runs/'
      }
      $runDir = Join-Path $monthBase $script:RunId
      [void](New-Item -ItemType Directory -Path $runDir -Force)
      if ($script:HasPrompt -and $script:PromptFile -and (Test-Path -LiteralPath $script:PromptFile -PathType Leaf) -and ((Get-Item -LiteralPath $script:PromptFile).Length -gt 0)) {
        $destPrompt = Join-Path $runDir 'prompt.txt'
        Copy-Item -LiteralPath $script:PromptFile -Destination $destPrompt -Force
        $savedPrompt = $destPrompt
      }
      if ($script:RunOutFile -and (Test-Path -LiteralPath $script:RunOutFile -PathType Leaf) -and ((Get-Item -LiteralPath $script:RunOutFile).Length -gt 0)) {
        $destOut = Join-Path $runDir 'output.md'
        Copy-Item -LiteralPath $script:RunOutFile -Destination $destOut -Force
        $savedOut = $destOut
      }
      if ($saveRawLog -and $script:LogReady -and $script:LogFile -and (Test-Path -LiteralPath $script:LogFile -PathType Leaf)) {
        $destLog = Join-Path $runDir 'raw.log'
        Copy-Item -LiteralPath $script:LogFile -Destination $destLog -Force
        $savedLog = $destLog
      }
    }

    $agyConv = Get-EnvString 'ANTIGRAVITY_CONVERSATION_ID'
    $agyTraj = Get-EnvString 'ANTIGRAVITY_TRAJECTORY_ID'
    $agyProj = Get-EnvString 'ANTIGRAVITY_PROJECT_ID'
    $ccSession = Get-EnvString 'CLAUDE_CODE_SESSION_ID'
    $ccEntry = Get-EnvString 'CLAUDE_CODE_ENTRYPOINT'
    $caller = Get-CallerKind
    # If the start-time lookup did not yet observe an official annotations.title, retry once before persisting.
    if ($NormStatus -ne 'interrupted' -and -not $script:AgyConvTitleFinal) {
      Update-AntigravityConversationTitle
    }
    if ($NormStatus -ne 'interrupted') {
      Update-ClaudeSessionTitle
    }

    $callerCwd = if ($script:Mode -eq 'resume' -and -not $script:CwdSet) { '' } else { $script:Cwd }
    $effectiveCwd = if ($script:ExtractedWorkdir) { $script:ExtractedWorkdir } else { $callerCwd }

    $gitProbeDir = if ($callerCwd) { $callerCwd } elseif ($effectiveCwd -and (Test-Path -LiteralPath $effectiveCwd -PathType Container)) { $effectiveCwd } else { '' }
    $repoRoot = ''
    $gitBranch = ''
    $gitHead = ''
    if ($gitProbeDir) {
      $rawRoot = Invoke-GitQuery $gitProbeDir @('rev-parse', '--show-toplevel')
      if ($rawRoot) {
        $resolvedRoot = Resolve-ExistingDir $rawRoot
        $repoRoot = if ($resolvedRoot) { $resolvedRoot } else { $rawRoot }
      }
      $gitBranch = Invoke-GitQuery $gitProbeDir @('rev-parse', '--abbrev-ref', 'HEAD')
      $gitHead = Invoke-GitQuery $gitProbeDir @('rev-parse', '--short', 'HEAD')
    }

    $reviewFlagStr = if ($script:ReviewSelector.Count -gt 0) { ($script:ReviewSelector -join ' ') } else { '' }
    $recordSession = $script:ExtractedSession
    $resumedSession = ''
    if ($script:Mode -eq 'resume') {
      $resumedSession = $script:SessionId
      if (-not $recordSession) { $recordSession = $script:SessionId }
    }

    $promptChars = 0
    $promptPreview = ''
    if ($script:HasPrompt -and $script:PromptFile -and (Test-Path -LiteralPath $script:PromptFile -PathType Leaf)) {
      $promptChars = ([System.IO.File]::ReadAllText($script:PromptFile, $utf8NoBom)).Length
      $promptPreview = Get-PromptPreview $script:PromptFile
    }
    $outputChars = 0
    if ($script:RunOutFile -and (Test-Path -LiteralPath $script:RunOutFile -PathType Leaf)) {
      $outputChars = ([System.IO.File]::ReadAllText($script:RunOutFile, $utf8NoBom)).Length
    }

    $recordOutFile = $savedOut
    $recordLogFile = $savedLog
    if ($script:AuditMode -eq 'index') {
      if ($script:OutUserSet -and $script:OutWritten) { $recordOutFile = $script:OutFile }
      if ($script:LogUserSet -and $script:LogReady) { $recordLogFile = $script:LogFile }
    }

    $record = [ordered]@{
      schema_version              = 1
      run_id                      = $script:RunId
      started_at                  = $script:StartedAt
      finished_at                 = $script:FinishedAt
      duration_ms                    = $script:DurationMs
      caller                         = $caller
      antigravity_conversation_id    = $agyConv
      antigravity_conversation_title = $script:AgyConvTitle
      antigravity_trajectory_id      = $agyTraj
      antigravity_project_id         = $agyProj
      claude_session_id              = $ccSession
      claude_session_title           = $script:CcSessionTitle
      claude_entrypoint              = $ccEntry
      mode                           = $script:Mode
      scene                          = $script:Scene
      label                          = $script:Label
      requested_model                = $script:Model
      effective_model             = $script:EffectiveModel
      requested_effort            = $script:Effort
      effective_effort            = $script:EffectiveEffort
      sandbox                     = $script:EffectiveSandbox
      worktree                    = [bool]$script:Worktree
      review_flag                 = $reviewFlagStr
      repo_root                   = $repoRoot
      cwd                         = $callerCwd
      effective_cwd               = $effectiveCwd
      git_branch                  = $gitBranch
      git_head                    = $gitHead
      session_id                  = $recordSession
      resumed_session_id          = $resumedSession
      status                      = $NormStatus
      exit_code                   = $ExitCode
      tokens_used                 = $script:TokensUsedInt
      prompt_chars                = $promptChars
      output_chars                = $outputChars
      prompt_preview              = $promptPreview
      run_dir                     = $runDir
      prompt_file                 = $savedPrompt
      out_file                    = $recordOutFile
      log_file                    = $recordLogFile
    }

    $jsonLine = $record | ConvertTo-Json -Depth 4 -Compress
    $auditFile = Join-Path $script:AuditDir 'audit.jsonl'
    if (-not (Append-AuditLine $auditFile $jsonLine)) {
      throw 'timed out acquiring append handle for audit.jsonl'
    }

    if ($script:AuditMode -eq 'full') {
      if (-not $script:OutUserSet) {
        $script:CleanupFiles.Add($script:OutFile)
        $script:ReportOutFile = $savedOut
      }
      if (-not $script:LogUserSet) {
        $script:CleanupFiles.Add($script:LogFile)
        $script:ReportLogFile = $savedLog
      }
      if ($script:AuditRetentionDays -gt 0) {
        Prune-ExpiredRuns (Join-Path $script:AuditDir 'runs') $script:AuditRetentionDays
      }
    }
  } catch {
    [Console]::Error.WriteLine("warning: codex-worker failed to write audit record to $($script:AuditDir); continuing ($($_.Exception.Message))")
  }
}

function Emit-Report {
  param([string]$StatusLabel, [int]$ExitCode)

  $reportCwd = if ($script:Cwd) { $script:Cwd } else { (Get-Location).ProviderPath }

  if ($script:ExtractedWorkdir) {
    $reportCwd = $script:ExtractedWorkdir
  } elseif ($script:Mode -eq 'resume' -and -not $script:CwdSet) {
    $reportCwd = '(session default)'
  }

  [Console]::Out.WriteLine("status: $StatusLabel (exit $ExitCode)")
  [Console]::Out.WriteLine("mode: $($script:Mode)")
  if ($script:Scene) { [Console]::Out.WriteLine("scene: $($script:Scene)") }
  if ($script:Label) { [Console]::Out.WriteLine("label: $($script:Label)") }
  if ($script:RunId) { [Console]::Out.WriteLine("run_id: $($script:RunId)") }
  if ($script:EffectiveModel) { [Console]::Out.WriteLine("model: $($script:EffectiveModel)") }
  if ($script:EffectiveEffort) { [Console]::Out.WriteLine("effort: $($script:EffectiveEffort)") }
  [Console]::Out.WriteLine("duration_ms: $($script:DurationMs)")
  [Console]::Out.WriteLine("cwd: $reportCwd")
  if ($script:ExtractedSession) { [Console]::Out.WriteLine("session_id: $($script:ExtractedSession)") }
  if ($script:TokensUsed) { [Console]::Out.WriteLine("tokens_used: $($script:TokensUsed)") }
  if ($script:ReportLogFile) { [Console]::Out.WriteLine("log_file: $($script:ReportLogFile)") }
  if ($script:ReportOutFile) { [Console]::Out.WriteLine("out_file: $($script:ReportOutFile)") }

  if ($ExitCode -ne 0 -and $reportCwd -and (Test-Path -LiteralPath $reportCwd -PathType Container)) {
    $gitCmd = Get-Command git -ErrorAction SilentlyContinue
    if ($gitCmd) {
      try {
        $gitOut = & git -C $reportCwd status --short 2>$null
        if ($gitOut) {
          $topLines = @($gitOut | Select-Object -First 20)
          if ($topLines.Count -gt 0) {
            [Console]::Out.WriteLine('--- WORKTREE CHANGES ---')
            foreach ($gl in $topLines) { [Console]::Out.WriteLine($gl) }
          }
        }
      } catch {}
    }
  }

  [Console]::Out.WriteLine('--- FINAL REPORT ---')
  if ($script:RunOutFile -and (Test-Path -LiteralPath $script:RunOutFile -PathType Leaf) -and ((Get-Item -LiteralPath $script:RunOutFile).Length -gt 0)) {
    $reportText = [System.IO.File]::ReadAllText($script:RunOutFile, $utf8NoBom)
    [Console]::Out.Write($reportText)
    if (-not $reportText.EndsWith("`n")) { [Console]::Out.WriteLine() }
  } elseif ($script:LogReady -and $script:LogFile -and (Test-Path -LiteralPath $script:LogFile -PathType Leaf)) {
    [Console]::Out.WriteLine('(no -o final message written; tail of raw log:)')
    $tailLines = [System.IO.File]::ReadAllLines($script:LogFile, $utf8NoBom) | Select-Object -Last 40
    foreach ($tl in $tailLines) { [Console]::Out.WriteLine($tl) }
  } else {
    [Console]::Out.WriteLine('(interrupted before Codex started)')
  }

  if ($ExitCode -ne 0 -and $script:LogReady -and $script:LogFile -and (Test-Path -LiteralPath $script:LogFile -PathType Leaf)) {
    [Console]::Out.WriteLine('--- ERROR LOG TAIL ---')
    $errTail = [System.IO.File]::ReadAllLines($script:LogFile, $utf8NoBom) | Select-Object -Last 40
    foreach ($el in $errTail) { [Console]::Out.WriteLine($el) }
  }
}

function Finalize-Run {
  param([string]$StatusLabel, [string]$NormStatus, [int]$ExitCode)
  if ($script:Finalized) { return }
  $script:Finalized = $true
  $nowUtc = [DateTime]::UtcNow
  $script:FinishedAt = $nowUtc.ToString('yyyy-MM-ddTHH:mm:ssZ')
  if (-not $script:StartedAt) { $script:StartedAt = $script:FinishedAt }
  if (-not $script:RunId) {
    $script:RunId = $nowUtc.ToString('yyyyMMddTHHmmssZ') + '_' + [System.Guid]::NewGuid().ToString('N').Substring(0, 8)
  }
  if ($null -ne $script:Stopwatch) {
    $script:Stopwatch.Stop()
    $script:DurationMs = [long]$script:Stopwatch.ElapsedMilliseconds
  }
  Extract-LogMetadata
  Record-Audit $NormStatus $ExitCode
  # Remove active marker only after audit.jsonl has been appended to avoid a flicker gap in the UI.
  Clear-ActiveRun
  Emit-Report $StatusLabel $ExitCode
}

# Parse CLI arguments manually to keep exact --flag parity with run_codex.sh.
$argCount = $args.Count
$i = 0
while ($i -lt $argCount) {
  $opt = [string]$args[$i]
  switch ($opt) {
    '--mode' {
      if ($i + 1 -ge $argCount -or [string]::IsNullOrEmpty([string]$args[$i + 1])) { Fail-Arg 'error: missing value for --mode' }
      $script:Mode = [string]$args[$i + 1]
      $i += 2
    }
    '--scene' {
      if ($i + 1 -ge $argCount -or [string]::IsNullOrEmpty([string]$args[$i + 1])) { Fail-Arg 'error: missing value for --scene' }
      $script:Scene = [string]$args[$i + 1]
      $i += 2
    }
    '--label' {
      if ($i + 1 -ge $argCount -or [string]::IsNullOrEmpty([string]$args[$i + 1])) { Fail-Arg 'error: missing value for --label' }
      $script:Label = [string]$args[$i + 1]
      $i += 2
    }
    '--cwd' {
      if ($i + 1 -ge $argCount -or [string]::IsNullOrEmpty([string]$args[$i + 1])) { Fail-Arg 'error: missing value for --cwd' }
      $script:Cwd = [string]$args[$i + 1]
      $script:CwdSet = $true
      $i += 2
    }
    '--model' {
      if ($i + 1 -ge $argCount -or [string]::IsNullOrEmpty([string]$args[$i + 1])) { Fail-Arg 'error: missing value for --model' }
      $script:Model = [string]$args[$i + 1]
      $script:ModelCliSet = $true
      $i += 2
    }
    '--effort' {
      if ($i + 1 -ge $argCount -or [string]::IsNullOrEmpty([string]$args[$i + 1])) { Fail-Arg 'error: missing value for --effort' }
      $script:Effort = [string]$args[$i + 1]
      $script:EffortCliSet = $true
      $i += 2
    }
    '--sandbox' {
      if ($i + 1 -ge $argCount -or [string]::IsNullOrEmpty([string]$args[$i + 1])) { Fail-Arg 'error: missing value for --sandbox' }
      $script:Sandbox = [string]$args[$i + 1]
      $script:SandboxSet = $true
      $i += 2
    }
    '--worktree' {
      $script:Worktree = $true
      $i += 1
    }
    '--add-dir' {
      if ($i + 1 -ge $argCount -or [string]::IsNullOrEmpty([string]$args[$i + 1])) { Fail-Arg 'error: missing value for --add-dir' }
      $script:AddDirs.Add([string]$args[$i + 1])
      $i += 2
    }
    '--session' {
      $val = if ($i + 1 -lt $argCount) { [string]$args[$i + 1] } else { '' }
      if ($val -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') {
        Fail-Arg "error: invalid --session value '$val' (expected an 8-4-4-4-12 hex UUID)"
      }
      $script:SessionId = $val
      $i += 2
    }
    '--review-flag' {
      if ($script:ReviewSelector.Count -gt 0) {
        Fail-Arg 'error: --review-flag may only be specified once'
      }
      if ($i + 1 -ge $argCount -or [string]::IsNullOrEmpty([string]$args[$i + 1])) {
        Fail-Arg 'error: missing value for --review-flag'
      }
      $flag = [string]$args[$i + 1]
      $i += 2
      switch ($flag) {
        '--uncommitted' {
          $script:ReviewSelector.Add('--uncommitted')
        }
        { $_ -eq '--base' -or $_ -eq '--commit' } {
          if ($i -ge $argCount -or [string]::IsNullOrEmpty([string]$args[$i]) -or ([string]$args[$i]).StartsWith('-')) {
            Fail-Arg "error: missing or invalid argument for $flag"
          }
          $script:ReviewSelector.Add($flag)
          $script:ReviewSelector.Add([string]$args[$i])
          $i += 1
        }
        default {
          Fail-Arg "error: unsupported --review-flag '$flag' (expected --uncommitted, --base <branch>, or --commit <sha>)"
        }
      }
    }
    '--out' {
      if ($i + 1 -ge $argCount -or [string]::IsNullOrEmpty([string]$args[$i + 1])) { Fail-Arg 'error: missing value for --out' }
      $script:OutFile = [string]$args[$i + 1]
      $script:OutUserSet = $true
      $i += 2
    }
    '--log' {
      if ($i + 1 -ge $argCount -or [string]::IsNullOrEmpty([string]$args[$i + 1])) { Fail-Arg 'error: missing value for --log' }
      $script:LogFile = [string]$args[$i + 1]
      $i += 2
    }
    '--prompt' {
      if ($i + 1 -ge $argCount -or [string]::IsNullOrEmpty([string]$args[$i + 1])) { Fail-Arg 'error: missing value for --prompt' }
      $script:Prompt = [string]$args[$i + 1]
      $script:PromptSet = $true
      $i += 2
    }
    '--require-git-repo' {
      $script:SkipGitCheck = $false
      $i += 1
    }
    { $_ -eq '-h' -or $_ -eq '--help' } {
      Show-Usage
      exit 0
    }
    default {
      [Console]::Error.WriteLine("Unknown option: $opt")
      [Console]::Error.WriteLine((Show-Usage))
      exit 2
    }
  }
}

if ($script:Label) {
  $script:Label = Format-SingleLineText $script:Label 120
}

$codexCmd = Resolve-CodexCommand
if ($null -eq $codexCmd) {
  Fail-Arg 'error: codex CLI not found in PATH' 127
}

if ($script:Mode -notin @('exec', 'resume', 'review')) {
  Fail-Arg "error: unsupported --mode '$($script:Mode)' (expected exec, resume, or review)"
}

if ($script:Worktree -and $script:Mode -ne 'exec') {
  Fail-Arg 'error: --worktree is only supported in --mode exec'
}

if ($script:AddDirs.Count -gt 0 -and $script:Mode -ne 'exec') {
  Fail-Arg 'error: --add-dir is only supported in --mode exec'
}

if ($script:ReviewSelector.Count -gt 0 -and $script:Mode -ne 'review') {
  Fail-Arg 'error: --review-flag is only supported in --mode review'
}

if ($script:Mode -eq 'resume') {
  if (-not $script:SessionId) {
    Fail-Arg 'error: --session <id> is required for --mode resume (prevents Codex --last from silently starting a new thread when no matching session exists)'
  }
} elseif ($script:SessionId) {
  Fail-Arg 'error: --session is only supported in --mode resume'
}

$termGraceRaw = if (Test-Path Env:CODEX_WORKER_TERM_GRACE_MS) { [string]$env:CODEX_WORKER_TERM_GRACE_MS } else { '3000' }
if ($termGraceRaw -eq '') { $termGraceRaw = '3000' }
$termGraceTrimmed = $termGraceRaw -replace '^0+', ''
if ($termGraceTrimmed -eq '') { $termGraceTrimmed = '0' }
$termGraceMs = 0
if ($termGraceTrimmed -notmatch '^\d{1,10}$' -or -not [int]::TryParse($termGraceTrimmed, [ref]$termGraceMs) -or $termGraceMs -lt 0) {
  Fail-Arg 'error: CODEX_WORKER_TERM_GRACE_MS must be an integer from 0 to 2147483647'
}

if ($script:CwdSet) {
  $resolvedCwd = Resolve-ExistingDir $script:Cwd
  if (-not $resolvedCwd) {
    Fail-Arg "error: --cwd directory does not exist: $($script:Cwd)"
  }
  $script:Cwd = $resolvedCwd
} else {
  $script:Cwd = Resolve-ExistingDir (Get-Location).ProviderPath
}

if ($script:Sandbox -notin @('read-only', 'workspace-write', 'danger-full-access')) {
  Fail-Arg "error: unsupported --sandbox '$($script:Sandbox)' (expected read-only|workspace-write|danger-full-access)"
}

$sceneDefaultEffort = ''
if ($script:Scene) {
  switch ($script:Scene) {
    'plan' { $sceneDefaultEffort = 'xhigh' }
    'backend' { $sceneDefaultEffort = 'high' }
    'review.l1' { $sceneDefaultEffort = 'high' }
    'review.l2' { $sceneDefaultEffort = 'xhigh' }
    'review.l3' { $sceneDefaultEffort = 'max' }
    'imagegen' { $sceneDefaultEffort = 'medium' }
    default {
      Fail-Arg "error: unsupported --scene '$($script:Scene)' (expected plan|backend|review.l1|review.l2|review.l3|imagegen)"
    }
  }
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
$cfgDefaultModel = Get-ConfigValue $cfgTable 'default' 'model'
$cfgDefaultEffort = Get-ConfigValue $cfgTable 'default' 'effort'
$cfgSceneModel = if ($script:Scene) { Get-ConfigValue $cfgTable $script:Scene 'model' } else { '' }
$cfgSceneEffort = if ($script:Scene) { Get-ConfigValue $cfgTable $script:Scene 'effort' } else { '' }
$cfgAuditMode = Get-ConfigValue $cfgTable 'audit' 'mode'
$cfgAuditRawLog = Get-ConfigValue $cfgTable 'audit' 'raw_log'
$cfgAuditRetention = Get-ConfigValue $cfgTable 'audit' 'retention_days'
$cfgAuditDir = Get-ConfigValue $cfgTable 'audit' 'dir'

$envAuditMode = Get-EnvString 'CODEX_WORKER_AUDIT'
if ($envAuditMode) { $script:AuditMode = $envAuditMode }
elseif ($cfgAuditMode) { $script:AuditMode = $cfgAuditMode }
if ($script:AuditMode -notin @('off', 'index', 'full')) {
  Fail-Arg "error: unsupported audit mode '$($script:AuditMode)' (expected off|index|full)"
}

$envAuditRawLog = Get-EnvString 'CODEX_WORKER_AUDIT_RAW_LOG'
if ($envAuditRawLog) { $script:AuditRawLog = $envAuditRawLog }
elseif ($cfgAuditRawLog) { $script:AuditRawLog = $cfgAuditRawLog }
if ($script:AuditRawLog -notin @('always', 'on-error', 'never')) {
  Fail-Arg "error: unsupported audit raw_log '$($script:AuditRawLog)' (expected always|on-error|never)"
}

$rawRetention = Get-EnvString 'CODEX_WORKER_AUDIT_RETENTION_DAYS'
if (-not $rawRetention) { $rawRetention = $cfgAuditRetention }
if ($rawRetention) {
  $trimmedRet = $rawRetention -replace '^0+', ''
  if ($trimmedRet -eq '') { $trimmedRet = '0' }
  $parsedRet = 0
  if ($trimmedRet -notmatch '^\d{1,6}$' -or -not [int]::TryParse($trimmedRet, [ref]$parsedRet) -or $parsedRet -lt 0) {
    Fail-Arg 'error: audit retention_days must be a non-negative integer'
  }
  $script:AuditRetentionDays = $parsedRet
}

if ($script:AuditMode -ne 'off') {
  $rawAuditDir = Get-EnvString 'CODEX_WORKER_AUDIT_DIR'
  if (-not $rawAuditDir) { $rawAuditDir = $cfgAuditDir }
  if (-not $rawAuditDir -and $userHome) {
    $rawAuditDir = Join-Path $userHome '.codex-worker'
  }
  if ($rawAuditDir) {
    $expandedAuditDir = Expand-UserHomePath $rawAuditDir $userHome
    $resolvedExistingAudit = Resolve-ExistingDir $expandedAuditDir
    $script:AuditDir = if ($resolvedExistingAudit) { $resolvedExistingAudit } else { Resolve-TargetFilePath $expandedAuditDir }
  }
}

if (-not $script:ModelCliSet) {
  if ($cfgSceneModel) {
    $script:Model = $cfgSceneModel
  } elseif ($env:CODEX_WORKER_MODEL) {
    $script:Model = [string]$env:CODEX_WORKER_MODEL
  } elseif ($cfgDefaultModel) {
    $script:Model = $cfgDefaultModel
  }
}

if (-not $script:EffortCliSet) {
  if ($cfgSceneEffort) {
    $script:Effort = $cfgSceneEffort
  } elseif ($env:CODEX_WORKER_EFFORT) {
    $script:Effort = [string]$env:CODEX_WORKER_EFFORT
  } elseif ($cfgDefaultEffort) {
    $script:Effort = $cfgDefaultEffort
  } elseif ($sceneDefaultEffort) {
    $script:Effort = $sceneDefaultEffort
  }
}

if ($script:Effort -and $script:Effort -notin @('low', 'medium', 'high', 'xhigh', 'max', 'ultra')) {
  Fail-Arg "error: unsupported --effort '$($script:Effort)' (expected low|medium|high|xhigh|max|ultra)"
}

if ($script:Model -and ($script:Model.Contains("`n") -or $script:Model.Contains("`r"))) {
  Fail-Arg 'error: --model cannot contain newlines'
}

$tmpBaseRaw = if ($env:TMPDIR) { [string]$env:TMPDIR } else { [System.IO.Path]::GetTempPath() }
$tmpBase = Resolve-ExistingDir $tmpBaseRaw
if (-not $tmpBase) {
  Fail-Arg "error: temporary directory does not exist: $tmpBaseRaw"
}

# Capture prompt into a temp file to avoid CLI flag injection and command-line length limits.
$promptFile = New-TempFilePath $tmpBase 'codex-prompt'
$script:CleanupFiles.Add($promptFile)
$hasPrompt = $false

if ($script:PromptSet) {
  [System.IO.File]::WriteAllText($promptFile, $script:Prompt, $utf8NoBom)
  if ((Get-Item -LiteralPath $promptFile).Length -gt 0) {
    $hasPrompt = $true
  }
} elseif ([Console]::IsInputRedirected) {
  $inStream = [Console]::OpenStandardInput()
  $ms = New-Object System.IO.MemoryStream
  try {
    $inStream.CopyTo($ms)
    $rawBytes = $ms.ToArray()
  } finally {
    $ms.Dispose()
  }
  # Strip leading UTF-8 BOM(s) (EF BB BF) that Windows PowerShell hosts may prepend to redirected stdin.
  $offset = 0
  while (($offset + 3) -le $rawBytes.Length -and
         $rawBytes[$offset] -eq 0xEF -and
         $rawBytes[$offset + 1] -eq 0xBB -and
         $rawBytes[$offset + 2] -eq 0xBF) {
    $offset += 3
  }
  $remaining = $rawBytes.Length - $offset
  if ($remaining -gt 0) {
    $fs = [System.IO.File]::Open($promptFile, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write)
    try {
      $fs.Write($rawBytes, $offset, $remaining)
    } finally {
      $fs.Dispose()
    }
    $hasPrompt = $true
  }
}

$script:PromptFile = $promptFile
$script:HasPrompt = $hasPrompt

if ($script:Mode -eq 'review') {
  if ($script:ReviewSelector.Count -gt 0 -and $hasPrompt) {
    $selStr = $script:ReviewSelector -join ' '
    Fail-Arg "error: codex exec review does not allow combining --review-flag ($selStr) with a custom prompt; omit --prompt for built-in scoped review, omit --review-flag for custom review instructions, or use --mode exec --sandbox read-only for scoped custom audits"
  }
  if ($script:ReviewSelector.Count -eq 0 -and -not $hasPrompt) {
    $script:ReviewSelector.Add('--uncommitted')
  }
} else {
  if (-not $hasPrompt) {
    Fail-Arg "error: non-empty --prompt or stdin prompt is required for --mode $($script:Mode)"
  }
}

if ($script:OutUserSet) {
  $outAbs = Resolve-TargetFilePath $script:OutFile
  if (Test-Path -LiteralPath $outAbs -PathType Container) {
    Fail-Arg "error: --out must be a file path, not a directory: $($script:OutFile)"
  }
  $outParent = Split-Path -Path $outAbs -Parent
  if ($outParent -and -not (Test-Path -LiteralPath $outParent)) {
    [void](New-Item -ItemType Directory -Path $outParent -Force)
  }
  $script:OutFile = Resolve-TargetFilePath $outAbs
  if (Test-Path -LiteralPath $script:OutFile -PathType Container) {
    Fail-Arg "error: --out must be a file path, not a directory: $($script:OutFile)"
  }
  $script:RunOutFile = New-TempFilePath $tmpBase 'codex-run-out'
  $script:CleanupFiles.Add($script:RunOutFile)
} else {
  $script:OutFile = New-TempFilePath $tmpBase 'codex-out'
  $script:RunOutFile = $script:OutFile
}

$logUserSet = $false
if (-not $script:LogFile) {
  $script:LogFile = New-TempFilePath $tmpBase 'codex-log'
} else {
  $logUserSet = $true
  $script:LogUserSet = $true
  $logAbs = Resolve-TargetFilePath $script:LogFile
  if (Test-Path -LiteralPath $logAbs -PathType Container) {
    Fail-Arg "error: --log must be a file path, not a directory: $($script:LogFile)"
  }
  $logParent = Split-Path -Path $logAbs -Parent
  if ($logParent -and -not (Test-Path -LiteralPath $logParent)) {
    [void](New-Item -ItemType Directory -Path $logParent -Force)
  }
  $script:LogFile = Resolve-TargetFilePath $logAbs
  if (Test-Path -LiteralPath $script:LogFile -PathType Container) {
    Fail-Arg "error: --log must be a file path, not a directory: $($script:LogFile)"
  }
}

# Guard against --out and --log colliding via identical path, case-insensitive alias,
# symlink/junction (existing or dangling), or hardlink before truncating LogFile.
$finalOut = Resolve-PhysicalPath $script:OutFile
$finalLog = Resolve-PhysicalPath $script:LogFile
if ($script:OutFile.Equals($script:LogFile, [System.StringComparison]::OrdinalIgnoreCase) -or
    $finalOut.Equals($finalLog, [System.StringComparison]::OrdinalIgnoreCase)) {
  Fail-Arg "error: --out and --log must point to different files ($finalOut)"
}
if ((Test-Path -LiteralPath $script:OutFile -PathType Leaf) -and
    (Test-Path -LiteralPath $script:LogFile -PathType Leaf) -and
    (Test-SameFileId $script:OutFile $script:LogFile)) {
  Fail-Arg "error: --out and --log resolve to the same file ($($script:OutFile))"
}
if ($logUserSet -and -not (Get-Item -LiteralPath $script:LogFile -Force -ErrorAction SilentlyContinue)) {
  [System.IO.File]::WriteAllBytes($script:LogFile, [byte[]]@())
  if ((Test-Path -LiteralPath $script:OutFile -PathType Leaf) -and (Test-SameFileId $script:OutFile $script:LogFile)) {
    Remove-Item -LiteralPath $script:LogFile -Force -ErrorAction SilentlyContinue
    Fail-Arg "error: --out and --log resolve to the same file on this filesystem ($($script:OutFile))"
  }
}

$commonOpts = New-Object System.Collections.Generic.List[string]
if ($script:SkipGitCheck) { $commonOpts.Add('--skip-git-repo-check') }
$commonOpts.Add('-o')
$commonOpts.Add($script:RunOutFile)
if ($script:Model) {
  $commonOpts.Add('-m')
  $commonOpts.Add($script:Model)
}
if ($script:Effort) {
  $commonOpts.Add('-c')
  $commonOpts.Add("model_reasoning_effort=`"$($script:Effort)`"")
}

$codexArgs = New-Object System.Collections.Generic.List[string]
$codexArgs.Add('exec')
$codexArgs.Add('--color')
$codexArgs.Add('never')

switch ($script:Mode) {
  'exec' {
    foreach ($o in $commonOpts) { $codexArgs.Add($o) }
    $codexArgs.Add('-s')
    $codexArgs.Add($script:Sandbox)
    $codexArgs.Add('-C')
    $codexArgs.Add($script:Cwd)
    if ($script:Worktree) { $codexArgs.Add('--worktree') }
    foreach ($d in $script:AddDirs) {
      $codexArgs.Add('--add-dir')
      $resolvedAddDir = Resolve-ExistingDir $d
      if ($resolvedAddDir) { $codexArgs.Add($resolvedAddDir) } else { $codexArgs.Add((Resolve-TargetFilePath $d)) }
    }
    $codexArgs.Add('-')
  }
  'resume' {
    if ($script:CwdSet) {
      $codexArgs.Add('-C')
      $codexArgs.Add($script:Cwd)
    }
    if ($script:SandboxSet) {
      $codexArgs.Add('-s')
      $codexArgs.Add($script:Sandbox)
    }
    $codexArgs.Add('resume')
    foreach ($o in $commonOpts) { $codexArgs.Add($o) }
    $codexArgs.Add($script:SessionId)
    $codexArgs.Add('-')
  }
  'review' {
    # Enforce strict read-only sandbox before subcommand so user config cannot grant write access.
    $codexArgs.Add('-s')
    $codexArgs.Add('read-only')
    $codexArgs.Add('review')
    foreach ($o in $commonOpts) { $codexArgs.Add($o) }
    # Override review_model too when --model is specified so local config cannot silently escalate tiers.
    if ($script:Model) {
      $escapedModel = ConvertTo-TomlEscapedString $script:Model
      $codexArgs.Add('-c')
      $codexArgs.Add("review_model=`"$escapedModel`"")
    }
    foreach ($s in $script:ReviewSelector) { $codexArgs.Add($s) }
    if ($hasPrompt) { $codexArgs.Add('-') }
  }
}

$psi = New-Object System.Diagnostics.ProcessStartInfo
$psi.WorkingDirectory = $script:Cwd
$psi.UseShellExecute = $false
$psi.CreateNoWindow = $true
$psi.RedirectStandardInput = $true
$psi.RedirectStandardOutput = $true
$psi.RedirectStandardError = $true
$psi.StandardOutputEncoding = $utf8NoBom
$psi.StandardErrorEncoding = $utf8NoBom
$psi.EnvironmentVariables['CODEX_WORKER_ACTIVE'] = '1'

$cmdExt = [System.IO.Path]::GetExtension($codexCmd.Source).ToLowerInvariant()
if ($cmdExt -eq '.cmd' -or $cmdExt -eq '.bat') {
  $psi.FileName = if ($env:ComSpec) { $env:ComSpec } else { 'cmd.exe' }
  $quotedArgs = @($codexArgs | ForEach-Object { Quote-CmdArg $_ })
  $innerCmd = '"{0}" {1}' -f $codexCmd.Source, ($quotedArgs -join ' ')
  $psi.Arguments = '/d /s /c "' + $innerCmd + '"'
} elseif ($cmdExt -eq '.ps1') {
  $psExe = if ($PSVersionTable.PSEdition -eq 'Core') { 'pwsh.exe' } else { 'powershell.exe' }
  $psi.FileName = $psExe
  # Use -EncodedCommand with single-quoted literals to avoid Windows PowerShell 5.1's
  # `-File` bug on bare '-' arguments and CommandLineToArgvW double-quote stripping.
  $escapedScript = $codexCmd.Source.Replace("'", "''")
  $escapedArgs = @($codexArgs | ForEach-Object { "'" + ([string]$_).Replace("'", "''") + "'" })
  $psCommand = "`$ProgressPreference = 'SilentlyContinue'; `$global:LASTEXITCODE = 0; & '$escapedScript' " + ($escapedArgs -join ' ') + '; if ($null -ne $LASTEXITCODE) { exit $LASTEXITCODE }'
  $encodedCmd = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($psCommand))
  $psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -EncodedCommand $encodedCmd"
} else {
  $psi.FileName = $codexCmd.Source
  $psi.Arguments = ($codexArgs | ForEach-Object { Quote-Win32Arg $_ }) -join ' '
}

$proc = New-Object System.Diagnostics.Process
$proc.StartInfo = $psi

$errTempFile = New-TempFilePath $tmpBase 'codex-err'
$script:CleanupFiles.Add($errTempFile)

$outStream = $null
$errStream = $null
$stdoutTask = $null
$stderrTask = $null
$exitCode = 1
$interrupted = $false

$startUtc = [DateTime]::UtcNow
$script:StartedAt = $startUtc.ToString('yyyy-MM-ddTHH:mm:ssZ')
$script:RunId = $startUtc.ToString('yyyyMMddTHHmmssZ') + '_' + [System.Guid]::NewGuid().ToString('N').Substring(0, 8)
$script:Stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
Initialize-ActiveFiles
if ($script:ActiveErrFile) {
  if ($errTempFile -and (Test-Path -LiteralPath $errTempFile -PathType Leaf)) {
    try { Remove-Item -LiteralPath $errTempFile -Force -ErrorAction SilentlyContinue } catch {}
  }
  $errTempFile = $script:ActiveErrFile
  $script:CleanupFiles.Add($errTempFile)
}

try {
  $outStream = New-Object System.IO.FileStream(
    $script:LogFile,
    [System.IO.FileMode]::Create,
    [System.IO.FileAccess]::Write,
    [System.IO.FileShare]::ReadWrite
  )
  $errStream = New-Object System.IO.FileStream(
    $errTempFile,
    [System.IO.FileMode]::Create,
    [System.IO.FileAccess]::Write,
    [System.IO.FileShare]::ReadWrite
  )
  $script:LogReady = $true

  [void]$proc.Start()

  # Use pure .NET CopyToAsync so both streams drain concurrently without PS runspace threading issues.
  $stdoutTask = $proc.StandardOutput.BaseStream.CopyToAsync($outStream)
  $stderrTask = $proc.StandardError.BaseStream.CopyToAsync($errStream)

  $stdinBase = $proc.StandardInput.BaseStream
  if ($hasPrompt) {
    $promptBytes = [System.IO.File]::ReadAllBytes($promptFile)
    $stdinBase.Write($promptBytes, 0, $promptBytes.Length)
    $stdinBase.Flush()
  }
  # Close BaseStream directly so StreamWriter never flushes a UTF-8 BOM preamble into stdin.
  $stdinBase.Close()

  # Register active run after async pipe draining starts and stdin closes so git queries never stall the child.
  Write-ActiveRecord -ChildPid $proc.Id

  # Poll WaitForExit in short slices so Ctrl+C / pipeline stop interrupts promptly in PowerShell.
  while (-not $proc.WaitForExit(100)) {
    # Yield to PowerShell runtime for cancellation handling.
  }
  $exitCode = $proc.ExitCode
} catch [System.Management.Automation.PipelineStoppedException] {
  $interrupted = $true
  $exitCode = 130
} finally {
  if ($proc -and -not $proc.HasExited) {
    $interrupted = $true
    $exitCode = 130
    Stop-ProcessTree -ProcessId $proc.Id -GraceMs $termGraceMs
    try { [void]$proc.WaitForExit(2000) } catch {}
  }
  if ($stdoutTask) { try { [void]$stdoutTask.Wait(2000) } catch {} }
  if ($stderrTask) { try { [void]$stderrTask.Wait(2000) } catch {} }
  if ($errStream) { try { $errStream.Flush(); $errStream.Dispose() } catch {} }
  if ($outStream) {
    try {
      if ((Test-Path -LiteralPath $errTempFile -PathType Leaf) -and ((Get-Item -LiteralPath $errTempFile).Length -gt 0)) {
        $errBytes = [System.IO.File]::ReadAllBytes($errTempFile)
        $outStream.Write($errBytes, 0, $errBytes.Length)
      }
      $outStream.Flush()
      $outStream.Dispose()
    } catch {}
  }
  if ($proc) { try { $proc.Dispose() } catch {} }
}

if ($interrupted) {
  Finalize-Run 'interrupted (SIGINT)' 'interrupted' $exitCode
  Invoke-Cleanup
  exit $exitCode
}

if ($script:OutUserSet -and $exitCode -eq 0 -and (Test-Path -LiteralPath $script:RunOutFile -PathType Leaf) -and ((Get-Item -LiteralPath $script:RunOutFile).Length -gt 0)) {
  Copy-Item -LiteralPath $script:RunOutFile -Destination $script:OutFile -Force
  $script:OutWritten = $true
}

$statusLabel = if ($exitCode -eq 0) { 'ok' } else { 'failed' }
Finalize-Run $statusLabel $statusLabel $exitCode
Invoke-Cleanup

if ($exitCode -ne 0) {
  exit $exitCode
}
