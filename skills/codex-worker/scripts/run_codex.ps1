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
$script:RunOutFile = ''
$script:LogFile = ''
$script:Prompt = ''
$script:PromptSet = $false
$script:AddDirs = New-Object System.Collections.Generic.List[string]
$script:CleanupFiles = New-Object System.Collections.Generic.List[string]
$script:LogReady = $false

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

function Invoke-Cleanup {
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

function Emit-Report {
  param([string]$StatusLabel, [int]$ExitCode)

  $extractedSession = ''
  $extractedWorkdir = ''
  $tokensUsed = ''
  $reportCwd = if ($script:Cwd) { $script:Cwd } else { (Get-Location).ProviderPath }

  if ($script:LogReady -and $script:LogFile -and (Test-Path -LiteralPath $script:LogFile -PathType Leaf)) {
    $logLines = [System.IO.File]::ReadAllLines($script:LogFile, $utf8NoBom)
    $prev = ''
    foreach ($ln in $logLines) {
      if (-not $extractedSession -and $ln -match '^session id:\s*(.+)$') {
        $extractedSession = $Matches[1].Trim()
      }
      if (-not $extractedWorkdir -and $ln -match '^workdir:\s*(.+)$') {
        $extractedWorkdir = $Matches[1].Trim()
      }
      if ($prev -eq 'tokens used' -and $ln -match '^\s*([0-9][0-9,]*)\s*$') {
        $tokensUsed = $Matches[1].Trim()
      }
      $prev = $ln
    }
  }

  if ($extractedWorkdir) {
    $reportCwd = $extractedWorkdir
  } elseif ($script:Mode -eq 'resume' -and -not $script:CwdSet) {
    $reportCwd = '(session default)'
  }

  [Console]::Out.WriteLine("status: $StatusLabel (exit $ExitCode)")
  [Console]::Out.WriteLine("mode: $($script:Mode)")
  if ($script:Scene) { [Console]::Out.WriteLine("scene: $($script:Scene)") }
  [Console]::Out.WriteLine("cwd: $reportCwd")
  if ($extractedSession) { [Console]::Out.WriteLine("session_id: $extractedSession") }
  if ($tokensUsed) { [Console]::Out.WriteLine("tokens_used: $tokensUsed") }
  if ($script:LogFile) { [Console]::Out.WriteLine("log_file: $($script:LogFile)") }
  if ($script:OutFile) { [Console]::Out.WriteLine("out_file: $($script:OutFile)") }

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

$configFile = ''
if (Test-Path Env:CODEX_WORKER_CONFIG) {
  $configFile = [string]$env:CODEX_WORKER_CONFIG
} else {
  $userHome = [Environment]::GetFolderPath('UserProfile')
  if (-not $userHome) { $userHome = $HOME }
  if ($userHome) {
    $configFile = Join-Path $userHome '.codex-worker\config.toml'
  }
}

$cfgTable = Read-ConfigToml $configFile
$cfgDefaultModel = Get-ConfigValue $cfgTable 'default' 'model'
$cfgDefaultEffort = Get-ConfigValue $cfgTable 'default' 'effort'
$cfgSceneModel = if ($script:Scene) { Get-ConfigValue $cfgTable $script:Scene 'model' } else { '' }
$cfgSceneEffort = if ($script:Scene) { Get-ConfigValue $cfgTable $script:Scene 'effort' } else { '' }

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
  Emit-Report 'interrupted (SIGINT)' $exitCode
  Invoke-Cleanup
  exit $exitCode
}

if ($script:OutUserSet -and $exitCode -eq 0 -and (Test-Path -LiteralPath $script:RunOutFile -PathType Leaf) -and ((Get-Item -LiteralPath $script:RunOutFile).Length -gt 0)) {
  Copy-Item -LiteralPath $script:RunOutFile -Destination $script:OutFile -Force
}

$statusLabel = if ($exitCode -eq 0) { 'ok' } else { 'failed' }
Emit-Report $statusLabel $exitCode
Invoke-Cleanup

if ($exitCode -ne 0) {
  exit $exitCode
}
