#Requires -Version 5.1
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$RootDir = (Resolve-Path (Join-Path $PSScriptRoot '..')).ProviderPath
$Wrapper = Join-Path $RootDir 'skills\codex-worker\scripts\run_codex.ps1'
$SkillFile = Join-Path $RootDir 'skills\codex-worker\SKILL.md'
$PsExe = if ($PSVersionTable.PSEdition -eq 'Core') { 'pwsh.exe' } else { 'powershell.exe' }

$TmpBase = [System.IO.Path]::GetTempPath().TrimEnd('\')
$TmpRoot = Join-Path $TmpBase ('acw-ps-test.' + [System.Guid]::NewGuid().ToString('N').Substring(0, 8))
[void](New-Item -ItemType Directory -Path $TmpRoot -Force)

$script:Pass = 0
$script:Fail = 0

function Assert-Contains {
  param([string]$Haystack, [string]$Needle, [string]$Label)
  if ($null -ne $Haystack -and $Haystack.Contains($Needle)) {
    $script:Pass++
  } else {
    [Console]::Error.WriteLine("FAIL: $Label (expected to find: $Needle)")
    [Console]::Error.WriteLine('--- actual output ---')
    [Console]::Error.WriteLine($Haystack)
    $script:Fail++
  }
}

function Assert-NotContains {
  param([string]$Haystack, [string]$Needle, [string]$Label)
  if ($null -ne $Haystack -and $Haystack.Contains($Needle)) {
    [Console]::Error.WriteLine("FAIL: $Label (did not expect to find: $Needle)")
    [Console]::Error.WriteLine('--- actual output ---')
    [Console]::Error.WriteLine($Haystack)
    $script:Fail++
  } else {
    $script:Pass++
  }
}

function Assert-Eq {
  param([string]$Actual, [string]$Expected, [string]$Label)
  if ($Actual -ceq $Expected) {
    $script:Pass++
  } else {
    [Console]::Error.WriteLine("FAIL: $Label (expected '$Expected', got '$Actual')")
    $script:Fail++
  }
}

function Assert-Line {
  param([string]$Haystack, [string]$ExpectedLine, [string]$Label)
  $lines = @($Haystack -split "\r?\n")
  if ($lines -ccontains $ExpectedLine) {
    $script:Pass++
  } else {
    [Console]::Error.WriteLine("FAIL: $Label (expected exact line: $ExpectedLine)")
    [Console]::Error.WriteLine('--- actual output ---')
    [Console]::Error.WriteLine($Haystack)
    $script:Fail++
  }
}

function Assert-NotLine {
  param([string]$Haystack, [string]$ForbiddenLine, [string]$Label)
  $lines = @($Haystack -split "\r?\n")
  if ($lines -ccontains $ForbiddenLine) {
    [Console]::Error.WriteLine("FAIL: $Label (did not expect exact line: $ForbiddenLine)")
    [Console]::Error.WriteLine('--- actual output ---')
    [Console]::Error.WriteLine($Haystack)
    $script:Fail++
  } else {
    $script:Pass++
  }
}

function Assert-AdjacentArgs {
  param([string]$File, [string]$First, [string]$Second, [string]$Label)
  $lines = [System.IO.File]::ReadAllLines($File, $utf8NoBom)
  $found = $false
  $a = "ARG=$First"
  $b = "ARG=$Second"
  for ($idx = 1; $idx -lt $lines.Count; $idx++) {
    if ($lines[$idx - 1] -ceq $a -and $lines[$idx] -ceq $b) {
      $found = $true
      break
    }
  }
  if ($found) {
    $script:Pass++
  } else {
    [Console]::Error.WriteLine("FAIL: $Label (expected adjacent args: $First -> $Second)")
    [Console]::Error.WriteLine(($lines -join "`n"))
    $script:Fail++
  }
}

function Invoke-Wrapper {
  param(
    [string[]]$WrapperArgs,
    [hashtable]$EnvOverrides = @{},
    [string]$WorkingDir = $TmpRoot,
    [string]$StdinText = $null,
    [byte[]]$StdinBytes = $null
  )
  $psi = New-Object System.Diagnostics.ProcessStartInfo
  $psi.FileName = $PsExe
  $psi.WorkingDirectory = $WorkingDir
  $psi.UseShellExecute = $false
  $psi.CreateNoWindow = $true
  $psi.RedirectStandardInput = $true
  $psi.RedirectStandardOutput = $true
  $psi.RedirectStandardError = $true
  $psi.StandardOutputEncoding = $utf8NoBom
  $psi.StandardErrorEncoding = $utf8NoBom

  # Default test isolation: contain temp files and disable host ~/.codex-worker/config.toml and audit ledger.
  $psi.EnvironmentVariables['TMPDIR'] = $TmpRoot
  $psi.EnvironmentVariables['CODEX_WORKER_CONFIG'] = ''
  $psi.EnvironmentVariables['CODEX_WORKER_AUDIT'] = 'off'
  $psi.EnvironmentVariables['CODEX_WORKER_AUDIT_DIR'] = (Join-Path $TmpRoot 'audit-isolated')
  $psi.EnvironmentVariables['CODEX_WORKER_ACTIVE'] = '0'
  $psi.EnvironmentVariables.Remove('CODEX_WORKER_MODEL')
  $psi.EnvironmentVariables.Remove('CODEX_WORKER_EFFORT')
  $psi.EnvironmentVariables.Remove('CODEX_WORKER_AUDIT_RAW_LOG')
  $psi.EnvironmentVariables.Remove('CODEX_WORKER_AUDIT_RETENTION_DAYS')
  # Isolate caller detection from the host agent running this test (e.g. Claude Code or Antigravity).
  foreach ($k in @('CLAUDECODE', 'CLAUDE_CODE_SESSION_ID', 'CLAUDE_CODE_ENTRYPOINT', 'CLAUDE_CONFIG_DIR', 'ANTIGRAVITY_AGENT', 'ANTIGRAVITY_CONVERSATION_ID', 'ANTIGRAVITY_TRAJECTORY_ID', 'ANTIGRAVITY_PROJECT_ID', 'ANTIGRAVITY_LS_ADDRESS', 'ANTIGRAVITY_CSRF_TOKEN')) {
    $psi.EnvironmentVariables.Remove($k)
  }

  foreach ($k in $EnvOverrides.Keys) {
    $v = $EnvOverrides[$k]
    if ($null -eq $v) {
      $psi.EnvironmentVariables.Remove($k)
    } else {
      $psi.EnvironmentVariables[$k] = [string]$v
    }
  }

  $allArgs = New-Object System.Collections.Generic.List[string]
  $allArgs.Add('-NoProfile')
  $allArgs.Add('-ExecutionPolicy')
  $allArgs.Add('Bypass')
  $allArgs.Add('-File')
  $allArgs.Add($Wrapper)
  foreach ($a in $WrapperArgs) { $allArgs.Add($a) }

  $quoted = @($allArgs | ForEach-Object {
    $s = [string]$_
    if ($s.Length -eq 0) { '""' }
    elseif ($s -notmatch '[\s"]') { $s }
    else {
      $sb = New-Object System.Text.StringBuilder
      [void]$sb.Append('"')
      $bs = 0
      for ($k = 0; $k -lt $s.Length; $k++) {
        $ch = $s[$k]
        if ($ch -eq '\') { $bs++ }
        elseif ($ch -eq '"') {
          if ($bs -gt 0) { [void]$sb.Append('\', $bs * 2) }
          [void]$sb.Append('\"')
          $bs = 0
        } else {
          if ($bs -gt 0) { [void]$sb.Append('\', $bs) }
          [void]$sb.Append($ch)
          $bs = 0
        }
      }
      if ($bs -gt 0) { [void]$sb.Append('\', $bs * 2) }
      [void]$sb.Append('"')
      $sb.ToString()
    }
  })
  $psi.Arguments = $quoted -join ' '

  $p = New-Object System.Diagnostics.Process
  $p.StartInfo = $psi
  [void]$p.Start()
  $outTask = $p.StandardOutput.ReadToEndAsync()
  $errTask = $p.StandardError.ReadToEndAsync()
  $stdinBase = $p.StandardInput.BaseStream
  if ($null -ne $StdinBytes) {
    $stdinBase.Write($StdinBytes, 0, $StdinBytes.Length)
    $stdinBase.Flush()
  } elseif ($null -ne $StdinText) {
    $bytes = $utf8NoBom.GetBytes($StdinText)
    $stdinBase.Write($bytes, 0, $bytes.Length)
    $stdinBase.Flush()
  }
  $stdinBase.Close()
  $p.WaitForExit()
  $stdout = $outTask.GetAwaiter().GetResult()
  $stderr = $errTask.GetAwaiter().GetResult()
  $rc = $p.ExitCode
  $p.Dispose()
  return [PSCustomObject]@{
    ExitCode = $rc
    Stdout   = $stdout
    Stderr   = $stderr
    Combined = $stdout + $stderr
  }
}

try {
  $FakeBin = Join-Path $TmpRoot 'bin'
  $WorkRepo = Join-Path $TmpRoot 'repo'
  $CallerDir = Join-Path $TmpRoot 'caller'
  $ExtraDir = Join-Path $TmpRoot 'extra'
  $DashDir = Join-Path $CallerDir '-'
  [void](New-Item -ItemType Directory -Path $FakeBin, $WorkRepo, $CallerDir, $ExtraDir, $DashDir -Force)

  $mockCodexPs1 = Join-Path $FakeBin 'codex.ps1'
  $mockCodexBody = @'
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$argsLog = $env:MOCK_CODEX_ARGS_FILE
$stdinLog = $env:MOCK_CODEX_STDIN_FILE
$lines = New-Object System.Collections.Generic.List[string]
$lines.Add('PWD=' + (Get-Location).ProviderPath)

$outPath = ''
$prev = ''
$readStdin = $false
foreach ($a in $args) {
  $s = [string]$a
  $lines.Add('ARG=' + $s)
  if ($prev -eq '-o') { $outPath = $s }
  if ($s -eq '-') { $readStdin = $true }
  $prev = $s
}
if ($argsLog) {
  [System.IO.File]::WriteAllLines($argsLog, $lines, $utf8NoBom)
}
if ($readStdin -and $stdinLog) {
  $inStream = [Console]::OpenStandardInput()
  $ms = New-Object System.IO.MemoryStream
  try {
    $inStream.CopyTo($ms)
    [System.IO.File]::WriteAllBytes($stdinLog, $ms.ToArray())
  } finally {
    $ms.Dispose()
  }
}

[Console]::Out.WriteLine('[mcp-noise] connecting to noisy server...')
[Console]::Out.WriteLine('[hook-noise] session hook initialized')
$wd = if ($env:MOCK_CODEX_WORKDIR) { $env:MOCK_CODEX_WORKDIR } else { (Get-Location).ProviderPath }
[Console]::Out.WriteLine("workdir: $wd")
[Console]::Out.WriteLine('session id: 11111111-2222-3333-4444-555555555555')

if ($env:MOCK_CODEX_NESTED_WRAPPER) {
  $nestedWrapper = $env:MOCK_CODEX_NESTED_WRAPPER
  $env:MOCK_CODEX_NESTED_WRAPPER = ''
  $psExe = if ($PSVersionTable.PSEdition -eq 'Core') { 'pwsh.exe' } else { 'powershell.exe' }
  $nestedOut = & $psExe -NoProfile -ExecutionPolicy Bypass -File $nestedWrapper --prompt 'Nested task' 2>&1
  $nestedRc = $LASTEXITCODE
  foreach ($nl in $nestedOut) { [Console]::Out.WriteLine([string]$nl) }
  [Console]::Out.WriteLine("nested exit: $nestedRc")
}

if ($env:MOCK_CODEX_PROMPT_TOKENS_NOISE -eq '1') {
  [Console]::Out.WriteLine('tokens used')
  [Console]::Out.WriteLine('the reported count')
}
[Console]::Out.WriteLine('tokens used')
[Console]::Out.WriteLine('12,345')

if ($env:MOCK_CODEX_FAIL -eq '1') {
  [Console]::Error.WriteLine('fatal: simulated codex failure')
  exit 17
}

if ($outPath) {
  [System.IO.File]::WriteAllText($outPath, "CLEAN REPORT BODY`n", $utf8NoBom)
}
exit 0
'@
  [System.IO.File]::WriteAllText($mockCodexPs1, $mockCodexBody, $utf8NoBom)

  $testPath = "$FakeBin;$env:PATH"
  Write-Output "Running offline tests for run_codex.ps1 ($($PSVersionTable.PSEdition) $($PSVersionTable.PSVersion))..."

  # 1. exec mode: --color never, noise isolation, session_id/tokens extraction, relative & dash-prefixed paths
  $args1 = Join-Path $TmpRoot 'args1.txt'
  $stdin1 = Join-Path $TmpRoot 'stdin1.txt'
  $res1 = Invoke-Wrapper -WorkingDir $CallerDir -EnvOverrides @{
    PATH = $testPath
    MOCK_CODEX_ARGS_FILE = $args1
    MOCK_CODEX_STDIN_FILE = $stdin1
    MOCK_CODEX_PROMPT_TOKENS_NOISE = '1'
  } -WrapperArgs @(
    '--mode', 'exec',
    '--sandbox', 'read-only',
    '--model', 'gpt-6.2-sol',
    '--effort', 'high',
    '--worktree',
    '--cwd', $WorkRepo,
    '--add-dir', '..\extra',
    '--out', '-out\report.md',
    '--log', '-logs\raw.log',
    '--prompt', '--help or - Audit this'
  )
  $args1Content = [System.IO.File]::ReadAllText($args1, $utf8NoBom)
  Assert-Eq "$($res1.ExitCode)" '0' 'exec exits 0'
  Assert-Contains $res1.Stdout 'status: ok (exit 0)' 'exec status ok'
  Assert-Contains $res1.Stdout 'session_id: 11111111-2222-3333-4444-555555555555' 'exec extracts session_id'
  Assert-Contains $res1.Stdout 'tokens_used: 12,345' 'exec extracts last valid numeric tokens_used'
  Assert-Contains $res1.Stdout 'CLEAN REPORT BODY' 'exec prints clean -o report'
  Assert-NotContains $res1.Stdout '[mcp-noise]' 'exec isolates MCP noise out of stdout'
  Assert-Contains $args1Content "PWD=$WorkRepo" 'exec runs inside --cwd'
  Assert-AdjacentArgs $args1 '--color' 'never' 'exec passes --color never'
  Assert-AdjacentArgs $args1 '-m' 'gpt-6.2-sol' 'exec passes -m gpt-6.2-sol'
  Assert-AdjacentArgs $args1 '-c' 'model_reasoning_effort="high"' 'exec passes quoted effort'
  Assert-Contains $args1Content 'ARG=--worktree' 'exec passes --worktree'
  Assert-AdjacentArgs $args1 '-s' 'read-only' 'exec passes -s read-only'
  Assert-AdjacentArgs $args1 '--add-dir' $ExtraDir 'exec resolves --add-dir relative to caller'
  Assert-Line $args1Content 'ARG=-' 'exec passes - so dash-prefixed prompts are not parsed as flags'
  Assert-Eq ([System.IO.File]::ReadAllText($stdin1, $utf8NoBom)) '--help or - Audit this' 'dash-prefixed prompt forwarded via stdin'
  Assert-Eq ([System.IO.File]::ReadAllText((Join-Path $CallerDir '-out\report.md'), $utf8NoBom).Trim()) 'CLEAN REPORT BODY' 'dash-prefixed relative --out resolves cleanly'
  Assert-Contains ([System.IO.File]::ReadAllText((Join-Path $CallerDir '-logs\raw.log'), $utf8NoBom)) '[mcp-noise]' 'dash-prefixed relative --log resolves cleanly'

  # 1b. --cwd literally named '-' (use .\- on PS 5.1 since powershell.exe -File rejects bare '-')
  $args1c = Join-Path $TmpRoot 'args1c.txt'
  $dashArg = if ($PSVersionTable.PSEdition -eq 'Core') { '-' } else { '.\-' }
  $res1c = Invoke-Wrapper -WorkingDir $CallerDir -EnvOverrides @{
    PATH = $testPath
    MOCK_CODEX_ARGS_FILE = $args1c
  } -WrapperArgs @('--cwd', $dashArg, '--prompt', 'Dash directory check')
  Assert-Contains ([System.IO.File]::ReadAllText($args1c, $utf8NoBom)) "PWD=$DashDir" "--cwd '$dashArg' resolves literal directory"
  Assert-Contains $res1c.Stdout 'status: ok (exit 0)' "--cwd '$dashArg' succeeds"

  # 2. resume mode: requires --session, passes -C/-s before subcommand, env defaults, stdin prompt
  $args2 = Join-Path $TmpRoot 'args2.txt'
  $stdin2 = Join-Path $TmpRoot 'stdin2.txt'
  $res2 = Invoke-Wrapper -StdinText 'Trim bloated tests' -EnvOverrides @{
    PATH = $testPath
    MOCK_CODEX_ARGS_FILE = $args2
    MOCK_CODEX_STDIN_FILE = $stdin2
    CODEX_WORKER_MODEL = 'gpt-6.2-sol'
    CODEX_WORKER_EFFORT = 'medium'
  } -WrapperArgs @(
    '--mode', 'resume',
    '--session', '11111111-2222-3333-4444-555555555555',
    '--cwd', $WorkRepo,
    '--sandbox', 'read-only'
  )
  $args2Content = [System.IO.File]::ReadAllText($args2, $utf8NoBom)
  Assert-Contains $res2.Stdout 'mode: resume' 'resume mode header'
  Assert-AdjacentArgs $args2 '--color' 'never' 'resume passes --color never'
  Assert-AdjacentArgs $args2 '-C' $WorkRepo 'resume passes -C before subcommand when --cwd set'
  Assert-AdjacentArgs $args2 '-s' 'read-only' 'resume passes -s read-only when --sandbox set'
  Assert-Contains $args2Content 'ARG=resume' 'resume subcommand'
  Assert-AdjacentArgs $args2 '11111111-2222-3333-4444-555555555555' '-' 'resume passes session id and stdin marker'
  Assert-AdjacentArgs $args2 '-m' 'gpt-6.2-sol' 'env CODEX_WORKER_MODEL applies'
  Assert-AdjacentArgs $args2 '-c' 'model_reasoning_effort="medium"' 'env CODEX_WORKER_EFFORT applies'
  Assert-Eq ([System.IO.File]::ReadAllText($stdin2, $utf8NoBom)) 'Trim bloated tests' 'stdin prompt forwarded in resume'

  # 2b. resume without --session or non-UUID --session is rejected
  $resNoSess = Invoke-Wrapper -EnvOverrides @{ PATH = $testPath } -WrapperArgs @('--mode', 'resume', '--cwd', $WorkRepo, '--prompt', 'Continue')
  Assert-Eq "$($resNoSess.ExitCode)" '2' 'resume without --session fails fast with exit 2'
  Assert-Contains $resNoSess.Combined '--session <id> is required' 'resume missing-session error is clear'

  $resBadSess = Invoke-Wrapper -EnvOverrides @{ PATH = $testPath } -WrapperArgs @('--mode', 'resume', '--session', 'abc-123', '--prompt', 'Continue')
  Assert-Eq "$($resBadSess.ExitCode)" '2' 'resume rejects a non-UUID --session'
  Assert-Contains $resBadSess.Combined 'expected an 8-4-4-4-12 hex UUID' 'resume invalid-session error is clear'

  # 3. resume without --cwd omits -C and reports actual workdir from Codex log
  $args2b = Join-Path $TmpRoot 'args2b.txt'
  $res2b = Invoke-Wrapper -EnvOverrides @{
    PATH = $testPath
    MOCK_CODEX_ARGS_FILE = $args2b
    MOCK_CODEX_WORKDIR = 'C:\original\session\repo'
  } -WrapperArgs @('--mode', 'resume', '--session', 'ABCDEF01-2222-3333-4444-555555555555', '--prompt', 'Check status')
  Assert-NotContains ([System.IO.File]::ReadAllText($args2b, $utf8NoBom)) 'ARG=-C' 'resume without --cwd does not force -C'
  Assert-Contains $res2b.Stdout 'cwd: C:\original\session\repo' 'resume reports workdir from Codex output'

  # 4. review mode (scoped): omits prompt, enforces -s read-only, overrides review_model
  $args3 = Join-Path $TmpRoot 'args3.txt'
  $res3 = Invoke-Wrapper -EnvOverrides @{
    PATH = $testPath
    MOCK_CODEX_ARGS_FILE = $args3
  } -WrapperArgs @(
    '--mode', 'review',
    '--model', 'gpt-6.2-sol',
    '--effort', 'xhigh',
    '--cwd', $WorkRepo,
    '--review-flag', '--base', 'main'
  )
  $args3Content = [System.IO.File]::ReadAllText($args3, $utf8NoBom)
  Assert-Contains $res3.Stdout 'mode: review' 'scoped review mode header'
  Assert-AdjacentArgs $args3 '--color' 'never' 'review passes --color never'
  Assert-AdjacentArgs $args3 '-s' 'read-only' 'review enforces -s read-only before subcommand'
  Assert-Contains $args3Content 'ARG=review' 'review subcommand'
  Assert-AdjacentArgs $args3 '-c' 'review_model="gpt-6.2-sol"' 'review overrides review_model when --model is set'
  Assert-AdjacentArgs $args3 '--base' 'main' 'review passes --base main'
  Assert-NotLine $args3Content 'ARG=--uncommitted' 'review omits --uncommitted when --base is set'
  Assert-NotLine $args3Content 'ARG=-' 'scoped review does not pass prompt arg'

  # 5. review mode (custom prompt only, no --review-flag)
  $args3b = Join-Path $TmpRoot 'args3b.txt'
  $stdin3b = Join-Path $TmpRoot 'stdin3b.txt'
  $res3b = Invoke-Wrapper -EnvOverrides @{
    PATH = $testPath
    MOCK_CODEX_ARGS_FILE = $args3b
    MOCK_CODEX_STDIN_FILE = $stdin3b
  } -WrapperArgs @(
    '--mode', 'review',
    '--model', 'gpt-6.2-sol',
    '--effort', 'xhigh',
    '--cwd', $WorkRepo,
    '--prompt', 'Audit contract drift'
  )
  $args3bContent = [System.IO.File]::ReadAllText($args3b, $utf8NoBom)
  Assert-Contains $res3b.Stdout 'status: ok (exit 0)' 'custom prompt review succeeds'
  Assert-NotLine $args3bContent 'ARG=--uncommitted' 'custom prompt review omits --uncommitted'
  Assert-Line $args3bContent 'ARG=-' 'custom prompt review reads prompt from stdin'
  Assert-Eq ([System.IO.File]::ReadAllText($stdin3b, $utf8NoBom)) 'Audit contract drift' 'custom review prompt forwarded'

  # 6. review mode rejects combining --review-flag with --prompt
  $resConflict = Invoke-Wrapper -EnvOverrides @{ PATH = $testPath } -WrapperArgs @(
    '--mode', 'review', '--cwd', $WorkRepo, '--review-flag', '--uncommitted', '--prompt', 'Audit'
  )
  Assert-Eq "$($resConflict.ExitCode)" '2' 'review rejects combining --review-flag and --prompt'
  Assert-Contains $resConflict.Combined 'does not allow combining --review-flag' 'review conflict prints actionable message'

  # 7. failed run preserves existing --out; --out/--log collisions via direct, case-alias, hardlink, directory
  $staleOut = Join-Path $TmpRoot 'stale.md'
  [System.IO.File]::WriteAllText($staleOut, "STALE PRIOR REPORT`n", $utf8NoBom)
  $args4 = Join-Path $TmpRoot 'args4.txt'
  $res4 = Invoke-Wrapper -EnvOverrides @{
    PATH = $testPath
    MOCK_CODEX_ARGS_FILE = $args4
    MOCK_CODEX_FAIL = '1'
  } -WrapperArgs @('--cwd', $WorkRepo, '--out', $staleOut, '--prompt', 'Trigger error')
  Assert-Eq "$($res4.ExitCode)" '17' 'propagates codex non-zero exit code'
  Assert-Contains $res4.Stdout 'status: failed (exit 17)' 'prints failed status'
  Assert-NotContains $res4.Stdout 'STALE PRIOR REPORT' 'failed run never prints stale --out content'
  Assert-Contains $res4.Stdout 'simulated codex failure' 'prints error log tail on failure'
  Assert-Eq ([System.IO.File]::ReadAllText($staleOut, $utf8NoBom).Trim()) 'STALE PRIOR REPORT' 'failed run does not corrupt pre-existing --out'

  $hardLog = Join-Path $TmpRoot 'hard-log.log'
  $null = & cmd.exe /d /c "mklink /H `"$hardLog`" `"$staleOut`"" 2>&1

  $resSame = Invoke-Wrapper -EnvOverrides @{ PATH = $testPath } -WrapperArgs @('--cwd', $WorkRepo, '--out', (Join-Path $TmpRoot 'same.txt'), '--log', (Join-Path $TmpRoot 'same.txt'), '--prompt', 'hi')
  $resCase = Invoke-Wrapper -EnvOverrides @{ PATH = $testPath } -WrapperArgs @('--cwd', $WorkRepo, '--out', (Join-Path $TmpRoot 'CaseFile.txt'), '--log', (Join-Path $TmpRoot 'casefile.txt'), '--prompt', 'hi')
  $resHard = Invoke-Wrapper -EnvOverrides @{ PATH = $testPath } -WrapperArgs @('--cwd', $WorkRepo, '--out', $staleOut, '--log', $hardLog, '--prompt', 'hi')
  $resDir = Invoke-Wrapper -EnvOverrides @{ PATH = $testPath } -WrapperArgs @('--cwd', $WorkRepo, '--out', $WorkRepo, '--prompt', 'hi')
  Assert-Eq "$($resSame.ExitCode)" '2' 'rejects identical --out and --log'
  Assert-Eq "$($resCase.ExitCode)" '2' 'rejects case-insensitive alias --out and --log'
  Assert-Eq "$($resHard.ExitCode)" '2' 'rejects hardlink --log sharing file id with --out'
  Assert-Eq "$($resDir.ExitCode)" '2' 'rejects directory path passed to --out'
  Assert-Eq ([System.IO.File]::ReadAllText($staleOut, $utf8NoBom).Trim()) 'STALE PRIOR REPORT' 'collision checks do not truncate existing --out'

  # 8. relative TMPDIR resolves cleanly when --cwd differs
  $argsTmp = Join-Path $TmpRoot 'args_tmp.txt'
  $resTmp = Invoke-Wrapper -WorkingDir $CallerDir -EnvOverrides @{
    TMPDIR = '.'
    PATH = $testPath
    MOCK_CODEX_ARGS_FILE = $argsTmp
  } -WrapperArgs @('--cwd', $WorkRepo, '--prompt', 'Relative tmpdir check')
  Assert-Contains $resTmp.Stdout 'CLEAN REPORT BODY' 'relative TMPDIR still captures -o report across --cwd'

  # 9. nested wrapper invocation is rejected by inherited CODEX_WORKER_ACTIVE=1
  $nestedLog = Join-Path $TmpRoot 'nested.log'
  $resNested = Invoke-Wrapper -EnvOverrides @{
    PATH = $testPath
    MOCK_CODEX_ARGS_FILE = (Join-Path $TmpRoot 'nested.args')
    MOCK_CODEX_NESTED_WRAPPER = $Wrapper
  } -WrapperArgs @('--cwd', $WorkRepo, '--log', $nestedLog, '--prompt', 'Outer task')
  $nestedLogContent = [System.IO.File]::ReadAllText($nestedLog, $utf8NoBom)
  Assert-Contains $resNested.Stdout 'status: ok (exit 0)' 'outer worker succeeds'
  Assert-Contains $nestedLogContent 'nested exit: 2' 'nested worker exits 2'
  Assert-Contains $nestedLogContent 'nested run_codex.ps1 invocation is not allowed' 'nested worker error is clear'

  # 10. argument validation
  $resEffort = Invoke-Wrapper -EnvOverrides @{ PATH = $testPath } -WrapperArgs @('--cwd', $WorkRepo, '--effort', 'turbo', '--prompt', 'hi')
  $resSandbox = Invoke-Wrapper -EnvOverrides @{ PATH = $testPath } -WrapperArgs @('--cwd', $WorkRepo, '--sandbox', 'bogus', '--prompt', 'hi')
  $resWt = Invoke-Wrapper -EnvOverrides @{ PATH = $testPath } -WrapperArgs @('--mode', 'review', '--worktree', '--cwd', $WorkRepo)
  $resDup = Invoke-Wrapper -EnvOverrides @{ PATH = $testPath } -WrapperArgs @('--mode', 'review', '--review-flag', '--base', 'main', '--review-flag', '--uncommitted', '--cwd', $WorkRepo)
  $resBadBase = Invoke-Wrapper -EnvOverrides @{ PATH = $testPath } -WrapperArgs @('--mode', 'review', '--review-flag', '--base', '-h', '--cwd', $WorkRepo)
  Assert-Eq "$($resEffort.ExitCode)" '2' 'rejects invalid --effort with exit 2'
  Assert-Contains $resEffort.Combined 'unsupported --effort' 'prints effort error message'
  Assert-Eq "$($resSandbox.ExitCode)" '2' 'rejects invalid --sandbox with exit 2'
  Assert-Contains $resSandbox.Combined 'unsupported --sandbox' 'prints sandbox error message'
  Assert-Eq "$($resWt.ExitCode)" '2' 'rejects --worktree outside exec mode'
  Assert-Eq "$($resDup.ExitCode)" '2' 'rejects duplicate --review-flag'
  Assert-Eq "$($resBadBase.ExitCode)" '2' 'rejects flag-like value for --base'

  # 10b. --scene and ~/.codex-worker/config.toml resolution, priority, comments, CRLF, and validation
  $cfgFile = Join-Path $TmpRoot 'config.toml'
  $cfgText = @"
# Global and per-scene config
[default]
model = "cfg-default-model" # inline comment
effort = ""

[plan]
model = "gpt-plan"
effort = "max" # override built-in xhigh

[backend]
model = 'gpt-backend'
effort = ""

[review.l1]
model = "gpt-l1"
effort = medium # unquoted with comment

[review.l2]
model = "gpt-l2"

[review.l3]
model = "gpt-l3"

[imagegen]
model = ""
"@
  [System.IO.File]::WriteAllText($cfgFile, $cfgText, $utf8NoBom)

  $argsCfgPlan = Join-Path $TmpRoot 'args_cfg_plan.txt'
  $resCfgPlan = Invoke-Wrapper -EnvOverrides @{
    PATH = $testPath
    MOCK_CODEX_ARGS_FILE = $argsCfgPlan
    CODEX_WORKER_CONFIG = $cfgFile
  } -WrapperArgs @('--scene', 'plan', '--cwd', $WorkRepo, '--prompt', 'Design schema')
  Assert-Contains $resCfgPlan.Stdout 'scene: plan' 'report prints active scene'
  Assert-AdjacentArgs $argsCfgPlan '-m' 'gpt-plan' 'config.toml [plan] model applies'
  Assert-AdjacentArgs $argsCfgPlan '-c' 'model_reasoning_effort="max"' 'config.toml [plan] effort overrides built-in xhigh'

  $argsCfgBe = Join-Path $TmpRoot 'args_cfg_be.txt'
  $resCfgBe = Invoke-Wrapper -EnvOverrides @{
    PATH = $testPath
    MOCK_CODEX_ARGS_FILE = $argsCfgBe
    CODEX_WORKER_CONFIG = $cfgFile
  } -WrapperArgs @('--scene', 'backend', '--cwd', $WorkRepo, '--prompt', 'Build API')
  Assert-AdjacentArgs $argsCfgBe '-m' 'gpt-backend' 'single-quoted [backend] model applies'
  Assert-AdjacentArgs $argsCfgBe '-c' 'model_reasoning_effort="high"' 'backend falls back to built-in high effort'

  $argsCfgL1 = Join-Path $TmpRoot 'args_cfg_l1.txt'
  $resCfgL1 = Invoke-Wrapper -EnvOverrides @{
    PATH = $testPath
    MOCK_CODEX_ARGS_FILE = $argsCfgL1
    CODEX_WORKER_CONFIG = $cfgFile
  } -WrapperArgs @('--mode', 'review', '--scene', 'review.l1', '--cwd', $WorkRepo, '--review-flag', '--uncommitted')
  Assert-AdjacentArgs $argsCfgL1 '-m' 'gpt-l1' 'config.toml [review.l1] model applies'
  Assert-AdjacentArgs $argsCfgL1 '-c' 'review_model="gpt-l1"' 'config.toml [review.l1] also overrides review_model'
  Assert-AdjacentArgs $argsCfgL1 '-c' 'model_reasoning_effort="medium"' 'unquoted [review.l1] effort with comment applies'

  $argsCfgL2 = Join-Path $TmpRoot 'args_cfg_l2.txt'
  $resCfgL2 = Invoke-Wrapper -EnvOverrides @{
    PATH = $testPath
    MOCK_CODEX_ARGS_FILE = $argsCfgL2
    CODEX_WORKER_CONFIG = $cfgFile
  } -WrapperArgs @('--mode', 'review', '--scene', 'review.l2', '--cwd', $WorkRepo, '--review-flag', '--uncommitted')
  Assert-AdjacentArgs $argsCfgL2 '-m' 'gpt-l2' 'config.toml [review.l2] model applies'
  Assert-AdjacentArgs $argsCfgL2 '-c' 'model_reasoning_effort="xhigh"' 'review.l2 falls back to built-in xhigh'

  $argsCfgL3 = Join-Path $TmpRoot 'args_cfg_l3.txt'
  $resCfgL3 = Invoke-Wrapper -EnvOverrides @{
    PATH = $testPath
    MOCK_CODEX_ARGS_FILE = $argsCfgL3
    CODEX_WORKER_CONFIG = $cfgFile
  } -WrapperArgs @('--scene', 'review.l3', '--sandbox', 'read-only', '--cwd', $WorkRepo, '--prompt', 'Final gate')
  Assert-AdjacentArgs $argsCfgL3 '-m' 'gpt-l3' 'config.toml [review.l3] model applies'
  Assert-AdjacentArgs $argsCfgL3 '-c' 'model_reasoning_effort="max"' 'review.l3 falls back to built-in max'

  $argsCfgImg = Join-Path $TmpRoot 'args_cfg_img.txt'
  $resCfgImg = Invoke-Wrapper -EnvOverrides @{
    PATH = $testPath
    MOCK_CODEX_ARGS_FILE = $argsCfgImg
    CODEX_WORKER_CONFIG = $cfgFile
  } -WrapperArgs @('--scene', 'imagegen', '--cwd', $WorkRepo, '--prompt', 'Draw hero')
  Assert-AdjacentArgs $argsCfgImg '-m' 'cfg-default-model' 'empty [imagegen] model falls back to [default]'
  Assert-AdjacentArgs $argsCfgImg '-c' 'model_reasoning_effort="medium"' 'imagegen falls back to built-in medium'

  $argsCfgEnv = Join-Path $TmpRoot 'args_cfg_env.txt'
  $resCfgEnv = Invoke-Wrapper -EnvOverrides @{
    PATH = $testPath
    MOCK_CODEX_ARGS_FILE = $argsCfgEnv
    CODEX_WORKER_CONFIG = $cfgFile
    CODEX_WORKER_MODEL = 'env-model'
    CODEX_WORKER_EFFORT = 'low'
  } -WrapperArgs @('--scene', 'imagegen', '--cwd', $WorkRepo, '--prompt', 'Env beats default')
  Assert-AdjacentArgs $argsCfgEnv '-m' 'env-model' 'env CODEX_WORKER_MODEL beats [default] model'
  Assert-AdjacentArgs $argsCfgEnv '-c' 'model_reasoning_effort="low"' 'env CODEX_WORKER_EFFORT beats built-in scene default'

  $argsCfgCli = Join-Path $TmpRoot 'args_cfg_cli.txt'
  $resCfgCli = Invoke-Wrapper -EnvOverrides @{
    PATH = $testPath
    MOCK_CODEX_ARGS_FILE = $argsCfgCli
    CODEX_WORKER_CONFIG = $cfgFile
  } -WrapperArgs @('--scene', 'plan', '--model', 'cli-model', '--effort', 'high', '--cwd', $WorkRepo, '--prompt', 'CLI wins')
  Assert-AdjacentArgs $argsCfgCli '-m' 'cli-model' 'CLI --model overrides config.toml [plan]'
  Assert-AdjacentArgs $argsCfgCli '-c' 'model_reasoning_effort="high"' 'CLI --effort overrides config.toml [plan]'

  $badCfg = Join-Path $TmpRoot 'bad-config.toml'
  [System.IO.File]::WriteAllText($badCfg, "[plan]`neffort = `"turbo`"`n", $utf8NoBom)
  $resBadScene = Invoke-Wrapper -EnvOverrides @{ PATH = $testPath } -WrapperArgs @('--scene', 'unknown', '--cwd', $WorkRepo, '--prompt', 'hi')
  $resBadCfg = Invoke-Wrapper -EnvOverrides @{ PATH = $testPath; CODEX_WORKER_CONFIG = $badCfg } -WrapperArgs @('--scene', 'plan', '--cwd', $WorkRepo, '--prompt', 'hi')
  Assert-Eq "$($resBadScene.ExitCode)" '2' 'rejects unsupported --scene with exit 2'
  Assert-Contains $resBadScene.Combined 'unsupported --scene' 'prints scene error message'
  Assert-Eq "$($resBadCfg.ExitCode)" '2' 'rejects invalid effort from config.toml with exit 2'
  Assert-Contains $resBadCfg.Combined 'unsupported --effort' 'prints effort validation error for config.toml'

  # 10c. .cmd shim resolution respects PATH directory order and forwards args cleanly
  $cmdBin = Join-Path $TmpRoot 'cmd-bin'
  [void](New-Item -ItemType Directory -Path $cmdBin -Force)
  $cmdArgsFile = Join-Path $TmpRoot 'cmd_args.txt'
  $mockCmdBody = @"
@echo off
echo ARGS=%* > "%MOCK_CMD_ARGS_FILE%"
echo session id: 22222222-2222-3333-4444-555555555555
echo tokens used
echo 456
exit /b 0
"@
  [System.IO.File]::WriteAllText((Join-Path $cmdBin 'codex.cmd'), $mockCmdBody, [System.Text.Encoding]::ASCII)
  $resCmdShim = Invoke-Wrapper -EnvOverrides @{
    PATH = "$cmdBin;$testPath"
    MOCK_CMD_ARGS_FILE = $cmdArgsFile
  } -WrapperArgs @('--cwd', $WorkRepo, '--model', 'gpt-cmd', '--effort', 'high', '--prompt', 'hello cmd')
  Assert-Eq "$($resCmdShim.ExitCode)" '0' '.cmd shim invocation exits 0'
  Assert-Contains $resCmdShim.Stdout 'session_id: 22222222-2222-3333-4444-555555555555' '.cmd shim takes PATH precedence over later .ps1'
  Assert-Contains ([System.IO.File]::ReadAllText($cmdArgsFile, $utf8NoBom)) 'model_reasoning_effort' '.cmd shim receives -c effort arg'

  # 10d. UTF-8 BOM on redirected stdin is stripped cleanly (BOM-only treated as empty; BOM+text stripped)
  $bomOnly = [byte[]]@(0xEF, 0xBB, 0xBF)
  $argsBomReview = Join-Path $TmpRoot 'args_bom_review.txt'
  $resBomReview = Invoke-Wrapper -StdinBytes $bomOnly -EnvOverrides @{
    PATH = $testPath
    MOCK_CODEX_ARGS_FILE = $argsBomReview
  } -WrapperArgs @('--mode', 'review', '--cwd', $WorkRepo, '--review-flag', '--uncommitted')
  Assert-Eq "$($resBomReview.ExitCode)" '0' 'BOM-only stdin does not conflict with --review-flag'

  $bomPromptBytes = $bomOnly + $utf8NoBom.GetBytes('BOM prefixed prompt')
  $argsBomPrompt = Join-Path $TmpRoot 'args_bom_prompt.txt'
  $stdinBomPrompt = Join-Path $TmpRoot 'stdin_bom_prompt.txt'
  $resBomPrompt = Invoke-Wrapper -StdinBytes $bomPromptBytes -EnvOverrides @{
    PATH = $testPath
    MOCK_CODEX_ARGS_FILE = $argsBomPrompt
    MOCK_CODEX_STDIN_FILE = $stdinBomPrompt
  } -WrapperArgs @('--cwd', $WorkRepo)
  Assert-Eq "$($resBomPrompt.ExitCode)" '0' 'BOM-prefixed stdin succeeds'
  $rawForwarded = [System.IO.File]::ReadAllBytes($stdinBomPrompt)
  $expectedForwarded = $utf8NoBom.GetBytes('BOM prefixed prompt')
  Assert-Eq ([BitConverter]::ToString($rawForwarded)) ([BitConverter]::ToString($expectedForwarded)) 'leading UTF-8 BOM stripped cleanly without re-adding BOM'

  # 10e. --label is sanitized to a single line, printed in wrapper report, and not forwarded to codex
  $argsLabel = Join-Path $TmpRoot 'args_label.txt'
  $resLabel = Invoke-Wrapper -EnvOverrides @{
    PATH = $testPath
    MOCK_CODEX_ARGS_FILE = $argsLabel
  } -WrapperArgs @('--scene', 'backend', '--label', "  Backend:`n  billing`tservice  ", '--cwd', $WorkRepo, '--prompt', 'Label test')
  Assert-Eq "$($resLabel.ExitCode)" '0' '--label invocation exits 0'
  Assert-Contains $resLabel.Stdout 'label: Backend: billing service' 'wrapper prints sanitized single-line label'
  Assert-NotContains ([System.IO.File]::ReadAllText($argsLabel, $utf8NoBom)) '--label' 'wrapper does not forward --label to codex CLI'
  $resEmptyLabel = Invoke-Wrapper -EnvOverrides @{ PATH = $testPath } -WrapperArgs @('--label', '', '--cwd', $WorkRepo, '--prompt', 'hi')
  Assert-Eq "$($resEmptyLabel.ExitCode)" '2' 'rejects empty --label with exit 2'
  Assert-Contains $resEmptyLabel.Combined 'missing value for --label' 'prints missing value error for --label'

  # 10f. Host fallback records caller=other and Claude Code session title is read fail-open from CLAUDE_CONFIG_DIR
  $hostAuditDir = Join-Path $TmpRoot 'audit-host-meta'
  $argsOther = Join-Path $TmpRoot 'args_other.txt'
  $resOther = Invoke-Wrapper -EnvOverrides @{
    PATH                   = $testPath
    MOCK_CODEX_ARGS_FILE   = $argsOther
    CODEX_WORKER_AUDIT     = 'full'
    CODEX_WORKER_AUDIT_DIR = $hostAuditDir
  } -WrapperArgs @('--scene', 'plan', '--cwd', $WorkRepo, '--prompt', 'No host env run')
  Assert-Eq "$($resOther.ExitCode)" '0' 'no-host-env audit run exits 0'
  $otherLedger = [System.IO.File]::ReadAllText((Join-Path $hostAuditDir 'audit.jsonl'), $utf8NoBom)
  Assert-Contains $otherLedger '"caller":"other"' 'run with no host env records caller=other'
  Assert-Contains $otherLedger '"claude_session_title":""' 'non-Claude run records empty claude_session_title'

  $ccCfgDir = Join-Path $TmpRoot 'fake-claude'
  $ccUuid1 = '11111111-aaaa-bbbb-cccc-111111111111'
  $ccProjDir = Join-Path $ccCfgDir 'projects\proj-one'
  [void](New-Item -ItemType Directory -Path $ccProjDir -Force)
  [System.IO.File]::WriteAllText(
    (Join-Path $ccProjDir "$ccUuid1.jsonl"),
    ("{`"type`":`"ai-title`",`"aiTitle`":`"Wrapper AI Title`",`"sessionId`":`"$ccUuid1`"}`n"),
    $utf8NoBom
  )
  $argsCcTitle = Join-Path $TmpRoot 'args_cc_title.txt'
  $resCcTitle = Invoke-Wrapper -EnvOverrides @{
    PATH                   = $testPath
    MOCK_CODEX_ARGS_FILE   = $argsCcTitle
    CODEX_WORKER_AUDIT     = 'full'
    CODEX_WORKER_AUDIT_DIR = $hostAuditDir
    CLAUDECODE             = '1'
    CLAUDE_CODE_SESSION_ID = $ccUuid1
    CLAUDE_CONFIG_DIR      = $ccCfgDir
  } -WrapperArgs @('--scene', 'review.l1', '--cwd', $WorkRepo, '--prompt', 'Claude title run')
  Assert-Eq "$($resCcTitle.ExitCode)" '0' 'Claude title run exits 0'
  $ccTitleLedger = [System.IO.File]::ReadAllText((Join-Path $hostAuditDir 'audit.jsonl'), $utf8NoBom)
  Assert-Contains $ccTitleLedger '"claude_session_title":"Wrapper AI Title"' 'run_codex.ps1 records claude_session_title from CLAUDE_CONFIG_DIR'

  # 11. Agent Skills spec guard: SKILL.md frontmatter description must be <= 1024 characters
  $skillLines = [System.IO.File]::ReadAllLines($SkillFile, $utf8NoBom)
  $fm = 0
  $inDesc = $false
  $descParts = New-Object System.Collections.Generic.List[string]
  foreach ($sl in $skillLines) {
    if ($sl -eq '---') { $fm++; continue }
    if ($fm -eq 1 -and $sl -match '^description:') { $inDesc = $true; continue }
    if ($fm -eq 1 -and $inDesc -and $sl -match '^\s+') {
      $descParts.Add($sl.Trim())
      continue
    }
    if ($fm -eq 1 -and $inDesc) { $inDesc = $false }
  }
  $descLen = ($descParts -join ' ').Length
  if ($descLen -gt 0 -and $descLen -le 1024) {
    $script:Pass++
  } else {
    [Console]::Error.WriteLine("FAIL: SKILL.md description length ($descLen) must be between 1 and 1024 chars")
    $script:Fail++
  }

  Write-Output "Passed: $($script:Pass), Failed: $($script:Fail)"
  if ($script:Fail -gt 0) {
    exit 1
  }
} finally {
  if (Test-Path -LiteralPath $TmpRoot) {
    Remove-Item -LiteralPath $TmpRoot -Recurse -Force -ErrorAction SilentlyContinue
  }
}
