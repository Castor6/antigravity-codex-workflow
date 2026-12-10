#Requires -Version 5.1
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Offline end-to-end tests for codex-worker audit recording (run_codex.ps1)
# and audit inspection / aggregation / pruning (audit_codex.ps1).
# Compatible with Windows PowerShell 5.1 and PowerShell 7+.

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$RootDir = (Resolve-Path (Join-Path $PSScriptRoot '..')).ProviderPath
$Wrapper = Join-Path $RootDir 'skills\codex-worker\scripts\run_codex.ps1'
$Auditor = Join-Path $RootDir 'skills\codex-worker\scripts\audit_codex.ps1'
$PsExe = if ($PSVersionTable.PSEdition -eq 'Core') { 'pwsh.exe' } else { 'powershell.exe' }

$TmpBase = [System.IO.Path]::GetTempPath().TrimEnd('\')
$TmpRoot = Join-Path $TmpBase ('acw-ps-audit-test.' + [System.Guid]::NewGuid().ToString('N').Substring(0, 8))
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

function Assert-PathExists {
  param([string]$PathValue, [string]$Label)
  if ($PathValue -and (Test-Path -LiteralPath $PathValue)) {
    $script:Pass++
  } else {
    [Console]::Error.WriteLine("FAIL: $Label (expected path to exist: $PathValue)")
    $script:Fail++
  }
}

function Assert-PathMissing {
  param([string]$PathValue, [string]$Label)
  if (-not $PathValue -or -not (Test-Path -LiteralPath $PathValue)) {
    $script:Pass++
  } else {
    [Console]::Error.WriteLine("FAIL: $Label (expected path not to exist: $PathValue)")
    $script:Fail++
  }
}

function Quote-Arg {
  param([string]$s)
  if ($s.Length -eq 0) { return '""' }
  if ($s -notmatch '[\s"]') { return $s }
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
  return $sb.ToString()
}

function Invoke-Script {
  param(
    [string]$ScriptPath,
    [string[]]$ScriptArgs,
    [hashtable]$EnvOverrides = @{},
    [string]$WorkingDir = $TmpRoot,
    [string]$StdinText = $null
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

  $psi.EnvironmentVariables['CODEX_WORKER_CONFIG'] = ''
  $psi.EnvironmentVariables['CODEX_WORKER_ACTIVE'] = '0'
  foreach ($k in @('CODEX_WORKER_MODEL', 'CODEX_WORKER_EFFORT', 'CODEX_WORKER_AUDIT', 'CODEX_WORKER_AUDIT_RAW_LOG', 'CODEX_WORKER_AUDIT_RETENTION_DAYS', 'CODEX_WORKER_AUDIT_DIR', 'ANTIGRAVITY_AGENT', 'ANTIGRAVITY_CONVERSATION_ID', 'ANTIGRAVITY_TRAJECTORY_ID', 'ANTIGRAVITY_PROJECT_ID', 'ANTIGRAVITY_LS_ADDRESS', 'ANTIGRAVITY_CSRF_TOKEN', 'CLAUDECODE', 'CLAUDE_CODE_SESSION_ID', 'CLAUDE_CODE_ENTRYPOINT', 'CLAUDE_CONFIG_DIR')) {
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
  foreach ($a in @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $ScriptPath)) { $allArgs.Add($a) }
  foreach ($a in $ScriptArgs) { $allArgs.Add($a) }
  $psi.Arguments = (@($allArgs | ForEach-Object { Quote-Arg $_ })) -join ' '

  $p = New-Object System.Diagnostics.Process
  $p.StartInfo = $psi
  [void]$p.Start()
  $outTask = $p.StandardOutput.ReadToEndAsync()
  $errTask = $p.StandardError.ReadToEndAsync()
  $stdinBase = $p.StandardInput.BaseStream
  if ($null -ne $StdinText) {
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

function Extract-Header {
  param([string]$Text, [string]$Key)
  foreach ($ln in ($Text -split "\r?\n")) {
    if ($ln -match ("^" + [regex]::Escape($Key) + ":\s*(.+)$")) {
      return $Matches[1].Trim()
    }
  }
  return ''
}

function Invoke-GitQuiet {
  param([string[]]$GitArgs, [string]$EmptyConfigPath)
  $prevEap = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  $savedEnv = @{}
  foreach ($k in @('GIT_DIR', 'GIT_WORK_TREE', 'GIT_INDEX_FILE', 'GIT_OBJECT_DIRECTORY', 'GIT_ALTERNATE_OBJECT_DIRECTORIES', 'GIT_COMMON_DIR', 'GIT_CONFIG_PARAMETERS', 'GIT_CONFIG_COUNT', 'GIT_CONFIG_NOSYSTEM', 'GIT_CONFIG_GLOBAL')) {
    if (Test-Path "Env:$k") { $savedEnv[$k] = (Get-Item "Env:$k").Value } else { $savedEnv[$k] = $null }
    Remove-Item "Env:$k" -ErrorAction SilentlyContinue
  }
  $env:GIT_CONFIG_NOSYSTEM = '1'
  $env:GIT_CONFIG_GLOBAL = $EmptyConfigPath
  try {
    $null = & git @GitArgs 2>&1
    return ($LASTEXITCODE -eq 0)
  } catch {
    return $false
  } finally {
    foreach ($k in $savedEnv.Keys) {
      if ($null -eq $savedEnv[$k]) { Remove-Item "Env:$k" -ErrorAction SilentlyContinue }
      else { Set-Item "Env:$k" -Value $savedEnv[$k] }
    }
    $ErrorActionPreference = $prevEap
  }
}

try {
  $RunTmp = Join-Path $TmpRoot 'run-tmp'
  $FakeBin = Join-Path $TmpRoot 'bin'
  $RepoA = Join-Path $TmpRoot 'repo-alpha'
  $RepoASub = Join-Path $RepoA 'subdir'
  $RepoB = Join-Path $TmpRoot 'repo-beta'
  $AuditDir = Join-Path $TmpRoot 'audit-home'
  $EmptyHooks = Join-Path $TmpRoot 'empty-hooks'
  $EmptyGitCfg = Join-Path $TmpRoot 'empty-gitconfig'
  [void](New-Item -ItemType Directory -Path $RunTmp, $FakeBin, $RepoASub, $RepoB, $EmptyHooks -Force)
  [System.IO.File]::WriteAllText($EmptyGitCfg, '', $utf8NoBom)

  $gitReady = $false
  $gitCmd = Get-Command git -ErrorAction SilentlyContinue
  if ($gitCmd) {
    $okA1 = Invoke-GitQuiet @('-C', $RepoA, 'init', '-q') $EmptyGitCfg
    $okA2 = Invoke-GitQuiet @('-C', $RepoA, 'config', 'user.email', 'test@example.com') $EmptyGitCfg
    $okA3 = Invoke-GitQuiet @('-C', $RepoA, 'config', 'user.name', 'Test') $EmptyGitCfg
    [System.IO.File]::WriteAllText((Join-Path $RepoA 'README.md'), "alpha`n", $utf8NoBom)
    $okA4 = Invoke-GitQuiet @('-C', $RepoA, 'add', 'README.md') $EmptyGitCfg
    $okA5 = Invoke-GitQuiet @('-C', $RepoA, '-c', 'commit.gpgsign=false', '-c', "core.hooksPath=$EmptyHooks", 'commit', '-q', '-m', 'init alpha') $EmptyGitCfg

    $okB1 = Invoke-GitQuiet @('-C', $RepoB, 'init', '-q') $EmptyGitCfg
    $okB2 = Invoke-GitQuiet @('-C', $RepoB, 'config', 'user.email', 'test@example.com') $EmptyGitCfg
    $okB3 = Invoke-GitQuiet @('-C', $RepoB, 'config', 'user.name', 'Test') $EmptyGitCfg
    [System.IO.File]::WriteAllText((Join-Path $RepoB 'README.md'), "beta`n", $utf8NoBom)
    $okB4 = Invoke-GitQuiet @('-C', $RepoB, 'add', 'README.md') $EmptyGitCfg
    $okB5 = Invoke-GitQuiet @('-C', $RepoB, '-c', 'commit.gpgsign=false', '-c', "core.hooksPath=$EmptyHooks", 'commit', '-q', '-m', 'init beta') $EmptyGitCfg
    $gitReady = ($okA1 -and $okA2 -and $okA3 -and $okA4 -and $okA5 -and $okB1 -and $okB2 -and $okB3 -and $okB4 -and $okB5)
  }

  $mockCodexPs1 = Join-Path $FakeBin 'codex.ps1'
  $mockCodexBody = @'
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$outPath = ''
$prev = ''
$readStdin = $false
foreach ($a in $args) {
  $s = [string]$a
  if ($prev -eq '-o') { $outPath = $s }
  if ($s -eq '-') { $readStdin = $true }
  $prev = $s
}
if ($readStdin) {
  $inStream = [Console]::OpenStandardInput()
  $buf = New-Object byte[] 4096
  while ($inStream.Read($buf, 0, $buf.Length) -gt 0) {}
}

$wd = if ($env:MOCK_CODEX_WORKDIR) { $env:MOCK_CODEX_WORKDIR } else { (Get-Location).ProviderPath }
$mod = if ($env:MOCK_CODEX_MODEL) { $env:MOCK_CODEX_MODEL } else { 'gpt-6.2-sol' }
$sb = if ($env:MOCK_CODEX_SANDBOX) { $env:MOCK_CODEX_SANDBOX } else { 'read-only' }
$eff = if ($env:MOCK_CODEX_EFFORT) { $env:MOCK_CODEX_EFFORT } else { 'xhigh' }
$sess = if ($env:MOCK_CODEX_SESSION) { $env:MOCK_CODEX_SESSION } else { '11111111-2222-3333-4444-555555555555' }
$toks = if ($env:MOCK_CODEX_TOKENS) { $env:MOCK_CODEX_TOKENS } else { '20,000' }
$body = if ($env:MOCK_CODEX_OUTPUT) { $env:MOCK_CODEX_OUTPUT } else { 'DEFAULT AUDIT OUTPUT' }

[Console]::Out.WriteLine('[mcp-noise] connecting...')
[Console]::Out.WriteLine("workdir: $wd")
[Console]::Out.WriteLine("model: $mod")
[Console]::Out.WriteLine("sandbox: $sb")
[Console]::Out.WriteLine("reasoning effort: $eff")
[Console]::Out.WriteLine("session id: $sess")
[Console]::Out.WriteLine('tokens used')
[Console]::Out.WriteLine($toks)

if ($env:MOCK_CODEX_FAIL -eq '1') {
  [Console]::Error.WriteLine('fatal: simulated audit error')
  exit 17
}

if ($outPath) {
  [System.IO.File]::WriteAllText($outPath, ($body + "`n"), $utf8NoBom)
}
exit 0
'@
  [System.IO.File]::WriteAllText($mockCodexPs1, $mockCodexBody, $utf8NoBom)
  $testPath = "$FakeBin;$($env:PATH)"

  Write-Output 'Running offline tests for audit recording & audit_codex.ps1...'

  # 1. Antigravity-triggered exec run with UTF-8 Chinese prompt & special chars
  $conv1 = 'aaaaaaaa-1111-2222-3333-444444444444'
  $sess1 = '11111111-2222-3333-4444-555555555555'
  $chinesePrompt = "Offline sync design: `"quotes`"\backslash`nLine 2`tDEEP_PROMPT_TOKEN_ALPHA"
  $r1 = Invoke-Script -ScriptPath $Wrapper -StdinText $chinesePrompt -EnvOverrides @{
    PATH                        = $testPath
    TMPDIR                      = $RunTmp
    CODEX_WORKER_AUDIT          = 'full'
    CODEX_WORKER_AUDIT_RAW_LOG  = 'on-error'
    CODEX_WORKER_AUDIT_DIR      = $AuditDir
    ANTIGRAVITY_AGENT           = '1'
    ANTIGRAVITY_CONVERSATION_ID = $conv1
    ANTIGRAVITY_TRAJECTORY_ID   = 'traj-100'
    ANTIGRAVITY_PROJECT_ID      = 'proj-alpha'
    MOCK_CODEX_MODEL            = 'gpt-6.2-sol'
    MOCK_CODEX_EFFORT           = 'xhigh'
    MOCK_CODEX_SESSION          = $sess1
    MOCK_CODEX_TOKENS           = '20,000'
    MOCK_CODEX_OUTPUT           = 'PLAN REPORT: DEEP_OUTPUT_MARKER_OMEGA'
  } -ScriptArgs @('--mode', 'exec', '--scene', 'plan', '--sandbox', 'read-only', '--cwd', $RepoA)

  $runId1 = Extract-Header $r1.Stdout 'run_id'
  $outFile1 = Extract-Header $r1.Stdout 'out_file'
  $runDir1 = Split-Path -Path $outFile1 -Parent
  Assert-Eq "$($r1.ExitCode)" '0' 'run 1 exits 0'
  Assert-Contains $r1.Stdout 'model: gpt-6.2-sol' 'run 1 emits effective model'
  Assert-Contains $r1.Stdout 'effort: xhigh' 'run 1 emits effective effort'
  Assert-Contains $r1.Stdout 'duration_ms:' 'run 1 emits duration_ms'
  Assert-NotContains $r1.Stdout 'log_file:' 'ok run with raw_log=on-error omits deleted temp log_file'
  Assert-Contains $outFile1 (Join-Path $AuditDir 'runs') 'default out_file relocated to audit snapshot'
  Assert-PathExists (Join-Path $AuditDir 'audit.jsonl') 'audit.jsonl created'
  Assert-PathExists (Join-Path $runDir1 'prompt.txt') 'prompt.txt created'
  Assert-PathExists $outFile1 'output.md created'
  Assert-PathMissing (Join-Path $runDir1 'raw.log') 'raw.log skipped on ok run under raw_log=on-error'
  Assert-Eq ([System.IO.File]::ReadAllText((Join-Path $runDir1 'prompt.txt'), $utf8NoBom)) $chinesePrompt 'prompt.txt preserves content verbatim'
  $strayTmp = @(Get-ChildItem -LiteralPath $RunTmp -Filter 'codex-*' -ErrorAction SilentlyContinue)
  Assert-Eq "$($strayTmp.Count)" '0' 'zero stray codex-* temp files left in TMPDIR on mode=full'

  # 2. Resume run on SAME session_id (cumulative 20,000 -> 35,000)
  $r2 = Invoke-Script -ScriptPath $Wrapper -EnvOverrides @{
    PATH                        = $testPath
    TMPDIR                      = $RunTmp
    CODEX_WORKER_AUDIT          = 'full'
    CODEX_WORKER_AUDIT_RAW_LOG  = 'on-error'
    CODEX_WORKER_AUDIT_DIR      = $AuditDir
    ANTIGRAVITY_AGENT           = '1'
    ANTIGRAVITY_CONVERSATION_ID = $conv1
    MOCK_CODEX_MODEL            = 'gpt-6.2-sol'
    MOCK_CODEX_EFFORT           = 'medium'
    MOCK_CODEX_SESSION          = $sess1
    MOCK_CODEX_TOKENS           = '35,000'
    MOCK_CODEX_OUTPUT           = 'TRIMMED BACKEND OUTPUT'
  } -ScriptArgs @('--mode', 'resume', '--scene', 'backend', '--session', $sess1, '--cwd', $RepoA, '--effort', 'medium', '--prompt', 'Trim redundant null-checks')
  $runId2 = Extract-Header $r2.Stdout 'run_id'
  Assert-Eq "$($r2.ExitCode)" '0' 'resumed run 2 exits 0'

  # 3. Other caller L3 run in RepoB
  $sess2 = '22222222-2222-3333-4444-555555555555'
  $r3 = Invoke-Script -ScriptPath $Wrapper -EnvOverrides @{
    PATH                       = $testPath
    TMPDIR                     = $RunTmp
    CODEX_WORKER_AUDIT         = 'full'
    CODEX_WORKER_AUDIT_RAW_LOG = 'on-error'
    CODEX_WORKER_AUDIT_DIR     = $AuditDir
    MOCK_CODEX_MODEL           = 'gpt-6.2-astra'
    MOCK_CODEX_EFFORT          = 'max'
    MOCK_CODEX_SESSION         = $sess2
    MOCK_CODEX_TOKENS          = '10,000'
    MOCK_CODEX_OUTPUT          = 'L3 RELEASE GATE PASSED'
  } -ScriptArgs @('--mode', 'exec', '--scene', 'review.l3', '--sandbox', 'read-only', '--cwd', $RepoB, '--prompt', 'Final release gate audit')
  $runId3 = Extract-Header $r3.Stdout 'run_id'
  Assert-Eq "$($r3.ExitCode)" '0' 'other caller L3 run 3 exits 0'

  # 4. Failed run preserves raw.log under raw_log=on-error
  $sess3 = '33333333-2222-3333-4444-555555555555'
  $r4 = Invoke-Script -ScriptPath $Wrapper -EnvOverrides @{
    PATH                        = $testPath
    TMPDIR                      = $RunTmp
    CODEX_WORKER_AUDIT          = 'full'
    CODEX_WORKER_AUDIT_RAW_LOG  = 'on-error'
    CODEX_WORKER_AUDIT_DIR      = $AuditDir
    ANTIGRAVITY_AGENT           = '1'
    ANTIGRAVITY_CONVERSATION_ID = 'bbbbbbbb-1111-2222-3333-444444444444'
    MOCK_CODEX_MODEL            = 'gpt-6.2-sol'
    MOCK_CODEX_EFFORT           = 'xhigh'
    MOCK_CODEX_SESSION          = $sess3
    MOCK_CODEX_TOKENS           = '4,000'
    MOCK_CODEX_FAIL             = '1'
  } -ScriptArgs @('--mode', 'exec', '--scene', 'review.l2', '--sandbox', 'read-only', '--cwd', $RepoA, '--prompt', 'Audit failing run')
  $runId4 = Extract-Header $r4.Stdout 'run_id'
  $logFile4 = Extract-Header $r4.Stdout 'log_file'
  Assert-Eq "$($r4.ExitCode)" '17' 'failed run propagates exit 17'
  Assert-Contains $logFile4 (Join-Path $AuditDir 'runs') 'failed run saves raw.log in audit snapshot'
  Assert-PathExists $logFile4 'failed raw.log exists'
  Assert-Contains ([System.IO.File]::ReadAllText($logFile4, $utf8NoBom)) 'simulated audit error' 'failed raw.log captures stderr'

  # 5. audit_codex.ps1 --recent, filters, --grep, --json
  $rec = Invoke-Script -ScriptPath $Auditor -ScriptArgs @('--dir', $AuditDir, '--recent', '10')
  Assert-Eq "$($rec.ExitCode)" '0' '--recent exits 0'
  Assert-Contains $rec.Stdout $runId1 '--recent lists run 1'
  Assert-Contains $rec.Stdout $runId4 '--recent lists run 4'
  Assert-Contains $rec.Stdout 'repo-alpha' '--recent displays repo basename'
  Assert-Contains $rec.Stdout 'aaaaaaaa' '--recent shows short Antigravity conv ID'
  Assert-Contains $rec.Stdout 'Showing 4 of 4 matching run(s)' '--recent shows accurate counts'

  $recJson = Invoke-Script -ScriptPath $Auditor -ScriptArgs @('--dir', $AuditDir, '--recent', '2', '--json')
  $jsonLines = @($recJson.Stdout.Trim() -split "\r?\n")
  Assert-Eq "$($jsonLines.Count)" '2' '--recent 2 --json returns 2 JSONL lines'
  Assert-Contains $recJson.Stdout $runId4 '--recent 2 --json includes newest run'

  $repoDirect = Invoke-Script -ScriptPath $Auditor -ScriptArgs @('--dir', $AuditDir, '--repo', $RepoA, '--recent', '20')
  Assert-Contains $repoDirect.Stdout $runId1 '--repo matches repo-alpha runs'
  Assert-NotContains $repoDirect.Stdout $runId3 '--repo excludes repo-beta runs'

  if ($gitReady) {
    $repoSub = Invoke-Script -ScriptPath $Auditor -ScriptArgs @('--dir', $AuditDir, '--repo', $RepoASub, '--recent', '20')
    Assert-Contains $repoSub.Stdout $runId1 '--repo from subdir resolves git root and matches repo-alpha runs'
    Assert-NotContains $repoSub.Stdout $runId3 '--repo from subdir excludes repo-beta runs'
  }

  $convRes = Invoke-Script -ScriptPath $Auditor -ScriptArgs @('--dir', $AuditDir, '--conversation', $conv1, '--recent', '20')
  Assert-Contains $convRes.Stdout 'Showing 2 of 2 matching run(s)' '--conversation filters accurately'

  $sessRes = Invoke-Script -ScriptPath $Auditor -ScriptArgs @('--dir', $AuditDir, '--session', $sess1, '--recent', '20')
  Assert-Contains $sessRes.Stdout 'Showing 2 of 2 matching run(s)' '--session matches exec + resume runs'

  $otherRes = Invoke-Script -ScriptPath $Auditor -ScriptArgs @('--dir', $AuditDir, '--caller', 'other', '--recent', '20')
  Assert-Contains $otherRes.Stdout $runId3 '--caller other matches other run'
  Assert-Contains $otherRes.Stdout 'Showing 1 of 1 matching run(s)' '--caller other excludes antigravity runs'

  $manBad = Invoke-Script -ScriptPath $Auditor -ScriptArgs @('--dir', $AuditDir, '--caller', 'manual', '--recent', '5')
  Assert-Eq "$($manBad.ExitCode)" '2' '--caller manual is rejected with exit 2'
  Assert-Contains $manBad.Combined 'expected antigravity|claude-code|other' '--caller manual error lists other'

  $grepP = Invoke-Script -ScriptPath $Auditor -ScriptArgs @('--dir', $AuditDir, '--grep', 'deep_prompt_token_alpha', '--recent', '20')
  Assert-Contains $grepP.Stdout $runId1 '--grep matches prompt.txt case-insensitively'
  $grepO = Invoke-Script -ScriptPath $Auditor -ScriptArgs @('--dir', $AuditDir, '--grep', 'DEEP_OUTPUT_MARKER_OMEGA', '--recent', '20')
  Assert-Contains $grepO.Stdout $runId1 '--grep matches output.md'

  # 6. --stats & --stats --json (deduped = 20k + 15k + 10k + 4k = 49,000; raw = 69,000)
  $stats = Invoke-Script -ScriptPath $Auditor -ScriptArgs @('--dir', $AuditDir, '--stats')
  Assert-Eq "$($stats.ExitCode)" '0' '--stats exits 0'
  Assert-Contains $stats.Stdout 'Matching runs   : 4 (ok: 3, failed: 1, interrupted: 0; success rate: 75.0%)' '--stats reports status counts'
  Assert-Contains $stats.Stdout 'Unique sessions : 3 (resumed runs: 1)' '--stats reports unique sessions and resumes'
  Assert-Contains $stats.Stdout 'Frontier L3 runs: 1' '--stats reports Frontier L3 runs'
  Assert-Contains $stats.Stdout 'Callers         : antigravity=3, claude-code=0, other=1' '--stats reports callers'
  Assert-Contains $stats.Stdout 'Tokens (deduped): 49,000 (raw sum: 69,000)' '--stats deduplicates resumed session tokens'

  $statsJsonRes = Invoke-Script -ScriptPath $Auditor -ScriptArgs @('--dir', $AuditDir, '--stats', '--json')
  $statsObj = $statsJsonRes.Stdout | ConvertFrom-Json
  Assert-Eq "$($statsObj.matching_runs)" '4' '--stats --json matching_runs'
  Assert-Eq "$($statsObj.deduped_tokens)" '49000' '--stats --json deduped_tokens'
  Assert-Eq "$($statsObj.raw_tokens)" '69000' '--stats --json raw_tokens'
  Assert-Eq "$($statsObj.by_scene.backend.deduped_tokens)" '15000' '--stats --json attributes resume delta to backend'

  # 7. --show exact, unique prefix, failed raw log tail, ambiguous prefix, missing id
  $show1 = Invoke-Script -ScriptPath $Auditor -ScriptArgs @('--dir', $AuditDir, '--show', $runId1)
  Assert-Eq "$($show1.ExitCode)" '0' '--show exact exits 0'
  Assert-Contains $show1.Stdout "antigravity    : conversation://$conv1" '--show prints conversation:// URI'
  Assert-Contains $show1.Stdout 'DEEP_PROMPT_TOKEN_ALPHA' '--show prints full prompt.txt'
  Assert-Contains $show1.Stdout 'DEEP_OUTPUT_MARKER_OMEGA' '--show prints full output.md'

  $show4 = Invoke-Script -ScriptPath $Auditor -ScriptArgs @('--dir', $AuditDir, '--show', $runId4)
  Assert-Contains $show4.Stdout '--- RAW LOG TAIL' '--show prints raw log tail for failed run'
  Assert-Contains $show4.Stdout 'simulated audit error' '--show raw log includes stderr'

  $showPref = Invoke-Script -ScriptPath $Auditor -ScriptArgs @('--dir', $AuditDir, '--show', $runId1.Substring(0, 20))
  Assert-Eq "$($showPref.ExitCode)" '0' '--show unique prefix exits 0'
  Assert-Contains $showPref.Stdout "run_id         : $runId1" '--show unique prefix resolves run'

  $showAmbig = Invoke-Script -ScriptPath $Auditor -ScriptArgs @('--dir', $AuditDir, '--show', $runId1.Substring(0, 4))
  Assert-Eq "$($showAmbig.ExitCode)" '2' '--show ambiguous prefix exits 2'
  Assert-Contains $showAmbig.Combined 'ambiguous run_id prefix' '--show ambiguity error is clear'

  $showMiss = Invoke-Script -ScriptPath $Auditor -ScriptArgs @('--dir', $AuditDir, '--show', 'nonexistent-run')
  Assert-Eq "$($showMiss.ExitCode)" '1' '--show missing run_id exits 1'

  # 7b. Claude Code caller detection, filters, stats, and --show (separate ledger keeps earlier counts intact)
  $ccAudit = Join-Path $TmpRoot 'audit-cc'
  $ccSess1 = 'dddddddd-1111-2222-3333-444444444444'
  $ccSess2 = 'eeeeeeee-1111-2222-3333-444444444444'
  $ccBaseEnv = @{
    PATH                       = $testPath
    TMPDIR                     = $RunTmp
    CODEX_WORKER_AUDIT         = 'full'
    CODEX_WORKER_AUDIT_RAW_LOG = 'on-error'
    CODEX_WORKER_AUDIT_DIR     = $ccAudit
  }
  $ccEnv1 = $ccBaseEnv.Clone()
  $ccEnv1['CLAUDECODE'] = '1'
  $ccEnv1['CLAUDE_CODE_SESSION_ID'] = $ccSess1
  $ccEnv1['CLAUDE_CODE_ENTRYPOINT'] = 'cli'
  $ccEnv1['MOCK_CODEX_SESSION'] = '77777777-2222-3333-4444-555555555555'
  $cc1 = Invoke-Script -ScriptPath $Wrapper -EnvOverrides $ccEnv1 -ScriptArgs @('--mode', 'exec', '--scene', 'review.l1', '--sandbox', 'read-only', '--cwd', $RepoA, '--prompt', 'CC review pass')
  Assert-Eq "$($cc1.ExitCode)" '0' 'Claude Code run exits 0'
  $ccRun1 = Extract-Header $cc1.Stdout 'run_id'

  # Nested hosts: Claude Code launched under Antigravity is the innermost caller and wins.
  $ccEnv2 = $ccBaseEnv.Clone()
  $ccEnv2['CLAUDE_CODE_SESSION_ID'] = $ccSess2
  $ccEnv2['ANTIGRAVITY_AGENT'] = '1'
  $ccEnv2['ANTIGRAVITY_CONVERSATION_ID'] = 'ffffffff-1111-2222-3333-444444444444'
  $ccEnv2['MOCK_CODEX_SESSION'] = '88888888-2222-3333-4444-555555555555'
  $cc2 = Invoke-Script -ScriptPath $Wrapper -EnvOverrides $ccEnv2 -ScriptArgs @('--mode', 'exec', '--scene', 'review.l1', '--sandbox', 'read-only', '--cwd', $RepoA, '--prompt', 'Nested host pass')
  $ccRun2 = Extract-Header $cc2.Stdout 'run_id'

  $ccEnv3 = $ccBaseEnv.Clone()
  $ccEnv3['MOCK_CODEX_SESSION'] = '99999999-2222-3333-4444-555555555555'
  $cc3 = Invoke-Script -ScriptPath $Wrapper -EnvOverrides $ccEnv3 -ScriptArgs @('--mode', 'exec', '--scene', 'review.l1', '--sandbox', 'read-only', '--cwd', $RepoA, '--prompt', 'Other pass')
  $ccRun3 = Extract-Header $cc3.Stdout 'run_id'

  $ccRecs = @{}
  foreach ($ln in [System.IO.File]::ReadAllLines((Join-Path $ccAudit 'audit.jsonl'), $utf8NoBom)) {
    if ($ln.Trim()) { $o = $ln | ConvertFrom-Json; $ccRecs[[string]$o.run_id] = $o }
  }
  Assert-Eq "$($ccRecs[$ccRun1].caller)" 'claude-code' 'CLAUDECODE=1 records caller=claude-code'
  Assert-Eq "$($ccRecs[$ccRun1].claude_session_id)" $ccSess1 'Claude Code session id is recorded'
  Assert-Eq "$($ccRecs[$ccRun1].claude_entrypoint)" 'cli' 'Claude Code entrypoint is recorded'
  Assert-Eq "$($ccRecs[$ccRun2].caller)" 'claude-code' 'Claude Code wins over inherited Antigravity env'
  Assert-Eq "$($ccRecs[$ccRun2].antigravity_conversation_id)" 'ffffffff-1111-2222-3333-444444444444' 'inherited Antigravity id is still recorded'
  Assert-Eq "$($ccRecs[$ccRun3].caller)" 'other' 'no host env records caller=other'

  $ccCaller = Invoke-Script -ScriptPath $Auditor -ScriptArgs @('--dir', $ccAudit, '--caller', 'claude-code', '--recent', '20')
  Assert-Contains $ccCaller.Stdout 'Showing 2 of 2 matching run(s)' '--caller claude-code filters Claude Code runs'
  Assert-NotContains $ccCaller.Stdout $ccRun3 '--caller claude-code excludes other runs'
  Assert-Contains $ccCaller.Stdout 'eeeeeeee' '--recent CONV column prefers the Claude Code session when nested'

  $ccConv = Invoke-Script -ScriptPath $Auditor -ScriptArgs @('--dir', $ccAudit, '--conversation', $ccSess1, '--recent', '20')
  Assert-Contains $ccConv.Stdout 'Showing 1 of 1 matching run(s)' '--conversation matches a Claude Code session id'
  Assert-Contains $ccConv.Stdout $ccRun1 '--conversation returns the matching Claude Code run'

  $ccStats = Invoke-Script -ScriptPath $Auditor -ScriptArgs @('--dir', $ccAudit, '--stats')
  Assert-Contains $ccStats.Stdout 'Callers         : antigravity=0, claude-code=2, other=1' '--stats counts Claude Code callers'
  Assert-Contains $ccStats.Stdout 'Conversations   : 2 unique host conversation(s)' '--stats counts Claude Code sessions as host conversations'
  $ccStatsObj = (Invoke-Script -ScriptPath $Auditor -ScriptArgs @('--dir', $ccAudit, '--stats', '--json')).Stdout | ConvertFrom-Json
  Assert-Eq "$($ccStatsObj.claude_code_runs)" '2' '--stats --json reports claude_code_runs'
  Assert-Eq "$($ccStatsObj.other_runs)" '1' '--stats --json reports other_runs alongside claude_code_runs'

  $ccShow = Invoke-Script -ScriptPath $Auditor -ScriptArgs @('--dir', $ccAudit, '--show', $ccRun1)
  Assert-Contains $ccShow.Stdout 'caller         : claude-code' '--show prints claude-code caller'
  Assert-Contains $ccShow.Stdout 'claude-code    : cd "' '--show prefixes the resume command with the project directory'
  Assert-Contains $ccShow.Stdout "claude --resume $ccSess1" '--show prints the claude --resume command'
  Assert-Contains $ccShow.Stdout 'cc_entrypoint  : cli' '--show prints the Claude Code entrypoint'
  Assert-NotContains $ccShow.Stdout 'conversation://' '--show omits conversation:// for Claude Code-only runs'

  $ccBad = Invoke-Script -ScriptPath $Auditor -ScriptArgs @('--dir', $ccAudit, '--caller', 'bogus', '--recent', '5')
  Assert-Eq "$($ccBad.ExitCode)" '2' '--caller rejects unknown values'
  Assert-Contains $ccBad.Combined 'expected antigravity|claude-code|other' '--caller error lists antigravity|claude-code|other'

  # 8. --prune --dry-run and real --prune
  $oldRunDir = Join-Path $AuditDir 'runs\2020-01\20200101T000000Z_old00001'
  [void](New-Item -ItemType Directory -Path $oldRunDir -Force)
  [System.IO.File]::WriteAllText((Join-Path $oldRunDir 'prompt.txt'), "old prompt`n", $utf8NoBom)

  $pruneNoDays = Invoke-Script -ScriptPath $Auditor -ScriptArgs @('--dir', $AuditDir, '--prune')
  Assert-Eq "$($pruneNoDays.ExitCode)" '2' '--prune refuses without --days > 0'

  $pruneDry = Invoke-Script -ScriptPath $Auditor -ScriptArgs @('--dir', $AuditDir, '--prune', '--days', '30', '--dry-run')
  Assert-Eq "$($pruneDry.ExitCode)" '0' '--prune --dry-run exits 0'
  Assert-Contains $pruneDry.Stdout '[dry-run] would remove:' '--prune --dry-run previews removal'
  Assert-PathExists $oldRunDir '--prune --dry-run leaves old dir intact'

  $pruneReal = Invoke-Script -ScriptPath $Auditor -ScriptArgs @('--dir', $AuditDir, '--prune', '--days', '30')
  Assert-Eq "$($pruneReal.ExitCode)" '0' '--prune exits 0'
  Assert-Contains $pruneReal.Stdout 'Pruned 1 snapshot(s)' '--prune reports pruned count'
  Assert-PathMissing $oldRunDir '--prune removes expired snapshot dir'
  Assert-PathMissing (Join-Path $AuditDir 'runs\2020-01') '--prune cleans empty month dir'
  Assert-PathExists (Join-Path $runDir1 'prompt.txt') '--prune preserves recent snapshot'
  Assert-PathExists (Join-Path $AuditDir 'audit.jsonl') '--prune preserves audit.jsonl'

  # 9. Config [audit] mode=index, raw_log=always, fail-open, and validation
  $auditDirIdx = Join-Path $TmpRoot 'audit-index'
  $cfgIdx = Join-Path $TmpRoot 'cfg-index.toml'
  [System.IO.File]::WriteAllText($cfgIdx, "[audit]`nmode = `"index`"`ndir = '$auditDirIdx'`n", $utf8NoBom)
  $rIdx = Invoke-Script -ScriptPath $Wrapper -EnvOverrides @{
    PATH                = $testPath
    TMPDIR              = $RunTmp
    CODEX_WORKER_CONFIG = $cfgIdx
  } -ScriptArgs @('--cwd', $RepoA, '--prompt', 'Index only run')
  Assert-Eq "$($rIdx.ExitCode)" '0' 'config [audit] mode=index exits 0'
  Assert-PathExists (Join-Path $auditDirIdx 'audit.jsonl') 'mode=index creates audit.jsonl'
  Assert-PathMissing (Join-Path $auditDirIdx 'runs') 'mode=index does not create runs/'

  $auditDirAlw = Join-Path $TmpRoot 'audit-always'
  $rAlw = Invoke-Script -ScriptPath $Wrapper -EnvOverrides @{
    PATH                       = $testPath
    TMPDIR                     = $RunTmp
    CODEX_WORKER_AUDIT         = 'full'
    CODEX_WORKER_AUDIT_RAW_LOG = 'always'
    CODEX_WORKER_AUDIT_DIR     = $auditDirAlw
  } -ScriptArgs @('--cwd', $RepoA, '--prompt', 'Keep raw log always')
  $logAlw = Extract-Header $rAlw.Stdout 'log_file'
  Assert-Contains $logAlw (Join-Path $auditDirAlw 'runs') 'raw_log=always saves raw.log on ok run'
  Assert-PathExists $logAlw 'raw_log=always file exists'

  $blockerFile = Join-Path $TmpRoot 'not-a-dir'
  [System.IO.File]::WriteAllText($blockerFile, "blocker`n", $utf8NoBom)
  $rFailOpen = Invoke-Script -ScriptPath $Wrapper -EnvOverrides @{
    PATH                   = $testPath
    TMPDIR                 = $RunTmp
    CODEX_WORKER_AUDIT     = 'full'
    CODEX_WORKER_AUDIT_DIR = (Join-Path $blockerFile 'sub')
  } -ScriptArgs @('--cwd', $RepoA, '--prompt', 'Must still succeed')
  Assert-Eq "$($rFailOpen.ExitCode)" '0' 'fail-open: audit write error does not fail main run'
  Assert-Contains $rFailOpen.Stdout 'DEFAULT AUDIT OUTPUT' 'fail-open: clean report still returned'
  Assert-Contains $rFailOpen.Stderr 'warning: codex-worker failed to write audit record' 'fail-open: emits stderr warning'

  $rBadMode = Invoke-Script -ScriptPath $Wrapper -EnvOverrides @{ PATH = $testPath; CODEX_WORKER_AUDIT = 'bogus' } -ScriptArgs @('--cwd', $RepoA, '--prompt', 'hi')
  $rBadRaw = Invoke-Script -ScriptPath $Wrapper -EnvOverrides @{ PATH = $testPath; CODEX_WORKER_AUDIT_RAW_LOG = 'sometimes' } -ScriptArgs @('--cwd', $RepoA, '--prompt', 'hi')
  $rBadRet = Invoke-Script -ScriptPath $Wrapper -EnvOverrides @{ PATH = $testPath; CODEX_WORKER_AUDIT_RETENTION_DAYS = '-5' } -ScriptArgs @('--cwd', $RepoA, '--prompt', 'hi')
  Assert-Eq "$($rBadMode.ExitCode)" '2' 'rejects invalid CODEX_WORKER_AUDIT'
  Assert-Eq "$($rBadRaw.ExitCode)" '2' 'rejects invalid CODEX_WORKER_AUDIT_RAW_LOG'
  Assert-Eq "$($rBadRet.ExitCode)" '2' 'rejects invalid CODEX_WORKER_AUDIT_RETENTION_DAYS'

  $emptyOut = Invoke-Script -ScriptPath $Auditor -ScriptArgs @('--dir', (Join-Path $TmpRoot 'does-not-exist'), '--recent', '10')
  Assert-Eq "$($emptyOut.ExitCode)" '0' 'missing ledger exits 0'
  Assert-Contains $emptyOut.Stdout 'No audit records found' 'missing ledger message is clear'

  # 10. Regression guards: --days on PS 7 DateTime parsing, huge --days, junction prune safety,
  #     stale --out in index mode, malformed/null JSONL rows, and Keys/Count group name collisions
  $daysStats = Invoke-Script -ScriptPath $Auditor -ScriptArgs @('--dir', $AuditDir, '--days', '7', '--stats', '--json')
  $daysObj = $daysStats.Stdout | ConvertFrom-Json
  Assert-Eq "$($daysObj.matching_runs)" '4' '--days 7 matches all 4 runs from today on PS 5.1 and PS 7+'

  $hugeDry = Invoke-Script -ScriptPath $Auditor -ScriptArgs @('--dir', $AuditDir, '--prune', '--days', '900000', '--dry-run')
  Assert-Contains $hugeDry.Stdout '0 snapshot(s) older than 900000 day(s)' '--prune --days 900000 never deletes today runs'

  $extVictim = Join-Path $TmpRoot 'external-victim'
  $extOld = Join-Path $extVictim '20200101T000000Z_victim01'
  [void](New-Item -ItemType Directory -Path $extOld -Force)
  $juncMonth = Join-Path $AuditDir 'runs\2020-02'
  [void](New-Item -ItemType Junction -Path $juncMonth -Target $extVictim)
  $pruneJunc = Invoke-Script -ScriptPath $Auditor -ScriptArgs @('--dir', $AuditDir, '--prune', '--days', '30')
  Assert-Eq "$($pruneJunc.ExitCode)" '0' '--prune skips junction month dir cleanly'
  Assert-PathExists $extOld '--prune never deletes files through a junction'
  [System.IO.Directory]::Delete($juncMonth, $false)

  $staleIdxOut = Join-Path $TmpRoot 'stale-index.md'
  [System.IO.File]::WriteAllText($staleIdxOut, "OLD REPORT`n", $utf8NoBom)
  $auditStale = Join-Path $TmpRoot 'audit-stale'
  $null = Invoke-Script -ScriptPath $Wrapper -EnvOverrides @{
    PATH                   = $testPath
    TMPDIR                 = $RunTmp
    MOCK_CODEX_FAIL        = '1'
    CODEX_WORKER_AUDIT     = 'index'
    CODEX_WORKER_AUDIT_DIR = $auditStale
  } -ScriptArgs @('--cwd', $RepoA, '--out', $staleIdxOut, '--prompt', 'Fail reuse out')
  Assert-Contains ([System.IO.File]::ReadAllText((Join-Path $auditStale 'audit.jsonl'), $utf8NoBom)) '"out_file":""' 'index mode omits stale --out on failed run'

  $badAudit = Join-Path $TmpRoot 'audit-bad'
  [void](New-Item -ItemType Directory -Path $badAudit -Force)
  $firstValid = ([System.IO.File]::ReadAllLines((Join-Path $AuditDir 'audit.jsonl'), $utf8NoBom))[0]
  $keysRec = '{"schema_version":1,"run_id":"20261202T140000Z_keys0001","started_at":"2026-12-02T14:00:00Z","finished_at":"2026-12-02T14:00:01Z","duration_ms":100,"caller":"other","antigravity_conversation_id":"","antigravity_trajectory_id":"","antigravity_project_id":"","mode":"exec","scene":"Keys","requested_model":"Keys","effective_model":"Keys","requested_effort":"high","effective_effort":"high","sandbox":"read-only","worktree":false,"review_flag":"","repo_root":"C:\\Keys","cwd":"C:\\Keys","effective_cwd":"C:\\Keys","git_branch":"","git_head":"","session_id":"55555555-2222-3333-4444-555555555555","resumed_session_id":"","status":"ok","exit_code":0,"tokens_used":100,"prompt_chars":2,"output_chars":2,"prompt_preview":"hi","run_dir":"","prompt_file":"","out_file":"","log_file":""}'
  [System.IO.File]::WriteAllLines((Join-Path $badAudit 'audit.jsonl'), @($firstValid, $keysRec, 'null', '{"run_id":"partial', 'not-json'), $utf8NoBom)
  $badStats = Invoke-Script -ScriptPath $Auditor -ScriptArgs @('--dir', $badAudit, '--stats')
  Assert-Eq "$($badStats.ExitCode)" '0' '--stats handles null/malformed rows and Keys group names without crashing'
  Assert-Contains $badStats.Stdout 'Matching runs   : 2' '--stats counts only valid object rows'
  $badStatsJson = Invoke-Script -ScriptPath $Auditor -ScriptArgs @('--dir', $badAudit, '--stats', '--json')
  Assert-Eq "$($badStatsJson.ExitCode)" '0' '--stats --json handles Keys group names cleanly'

  $wideAudit = Join-Path $TmpRoot 'audit-colwidth'
  [void](New-Item -ItemType Directory -Path $wideAudit -Force)
  $wideRec = '{"schema_version":1,"run_id":"20261202T140000Z_wide0001","started_at":"2026-12-02T14:00:00Z","finished_at":"2026-12-02T14:00:01Z","duration_ms":100,"caller":"other","antigravity_conversation_id":"","antigravity_trajectory_id":"","antigravity_project_id":"","mode":"exec","scene":"review.l2","requested_model":"","effective_model":"very-long-model-name-v2","requested_effort":"high","effective_effort":"high","sandbox":"read-only","worktree":false,"review_flag":"","repo_root":"C:\\antigravity-codex-workflow","cwd":"C:\\antigravity-codex-workflow","effective_cwd":"C:\\antigravity-codex-workflow","git_branch":"main","git_head":"abc1234","session_id":"66666666-2222-3333-4444-555555555555","resumed_session_id":"","status":"ok","exit_code":0,"tokens_used":100,"prompt_chars":2,"output_chars":2,"prompt_preview":"hi","run_dir":"","prompt_file":"","out_file":"","log_file":""}'
  [System.IO.File]::WriteAllText((Join-Path $wideAudit 'audit.jsonl'), ($wideRec + "`n"), $utf8NoBom)
  $wideOut = Invoke-Script -ScriptPath $Auditor -ScriptArgs @('--dir', $wideAudit, '--recent', '5')
  Assert-Contains $wideOut.Stdout 'antigravity-c... review.l2 very-long-m...' 'long repo/model values fit column width including ellipsis'

  # 11. --serve local dashboard: routes, snapshot reads, and security guards
  $badPort = Invoke-Script -ScriptPath $Auditor -ScriptArgs @('--dir', $AuditDir, '--serve', '--port', '70000')
  Assert-Eq "$($badPort.ExitCode)" '2' '--serve rejects --port above 65535'
  $conflict = Invoke-Script -ScriptPath $Auditor -ScriptArgs @('--dir', $AuditDir, '--serve', '--stats')
  Assert-Eq "$($conflict.ExitCode)" '2' '--serve conflicts with --stats'

  $secretFile = Join-Path $TmpRoot 'outside-secret.txt'
  [System.IO.File]::WriteAllText($secretFile, "TOP_SECRET_MARKER`n", $utf8NoBom)
  $escapeRec = '{"schema_version":1,"run_id":"20261202T150000Z_escape01","started_at":"2026-12-02T15:00:00Z","finished_at":"2026-12-02T15:00:01Z","duration_ms":100,"caller":"other","mode":"exec","scene":"plan","status":"ok","exit_code":0,"tokens_used":1,"prompt_preview":"escape","run_dir":"","prompt_file":' + ($secretFile | ConvertTo-Json) + ',"out_file":"","log_file":""}'
  [System.IO.File]::AppendAllText((Join-Path $AuditDir 'audit.jsonl'), ($escapeRec + "`n"), $utf8NoBom)

  $p1Win = Join-Path $runDir1 'prompt.txt'
  $p1Posix = if ($p1Win -match '^([A-Za-z]):\\(.*)$') { '/' + $Matches[1].ToLowerInvariant() + '/' + $Matches[2].Replace('\', '/') } else { $p1Win }
  $msysRec = '{"schema_version":1,"run_id":"20261202T150001Z_msys0001","started_at":"2026-12-02T15:00:01Z","finished_at":"2026-12-02T15:00:02Z","duration_ms":100,"caller":"other","mode":"exec","scene":"plan","status":"ok","exit_code":0,"tokens_used":1,"prompt_preview":"msys","run_dir":"","prompt_file":' + ($p1Posix | ConvertTo-Json) + ',"out_file":"","log_file":""}'
  [System.IO.File]::AppendAllText((Join-Path $AuditDir 'audit.jsonl'), ($msysRec + "`n"), $utf8NoBom)
  $ccServeRec = '{"schema_version":1,"run_id":"20261202T150002Z_cctitl01","started_at":"2026-12-02T15:00:02Z","finished_at":"2026-12-02T15:00:03Z","duration_ms":100,"caller":"claude-code","claude_session_id":"aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee","claude_session_title":"Serve Ledger Claude Title","mode":"exec","scene":"plan","status":"ok","exit_code":0,"tokens_used":1,"prompt_preview":"cc","run_dir":"","prompt_file":"","out_file":"","log_file":""}'
  [System.IO.File]::AppendAllText((Join-Path $AuditDir 'audit.jsonl'), ($ccServeRec + "`n"), $utf8NoBom)

  $probe = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
  $probe.Start()
  $servePort = ([System.Net.IPEndPoint]$probe.LocalEndpoint).Port
  $probe.Stop()

  $fakeCodexHome = Join-Path $TmpRoot 'fake-codex-home'
  # Build sessions\YYYY\MM\DD from separate parts: in a .NET format string '\' escapes the next
  # character, so 'yyyy\MM\dd' would yield e.g. '2026M12d6' and the server would never find it.
  $utcNow = [DateTime]::UtcNow
  $inv = [System.Globalization.CultureInfo]::InvariantCulture
  $todayPath = Join-Path (Join-Path $utcNow.ToString('yyyy', $inv) $utcNow.ToString('MM', $inv)) $utcNow.ToString('dd', $inv)
  $sessDayDir = Join-Path (Join-Path $fakeCodexHome 'sessions') $todayPath
  [void](New-Item -ItemType Directory -Path $sessDayDir -Force)
  $rollout1 = Join-Path $sessDayDir ("rollout-2026-12-02T14-00-00-$sess1.jsonl")
  $rolloutLines = @(
    '{"timestamp":"2026-12-02T14:00:00Z","type":"session_meta","payload":{"id":"meta","base_instructions":"BASE_INSTR_SHOULD_STRIP"}}',
    '{"timestamp":"2026-12-02T14:00:00Z","type":"world_state","payload":{"full":"WORLD_STATE_SHOULD_STRIP"}}',
    '{"timestamp":"2026-12-02T14:00:01Z","type":"event_msg","payload":{"type":"task_started","turn_id":"turn-1","model_context_window":272000}}',
    '{"timestamp":"2026-12-02T14:00:02Z","type":"response_item","payload":{"type":"reasoning","summary":[{"type":"summary_text","text":"SUMMARY_REASONING_OK"}],"encrypted_content":"ENCRYPTED_BLOB_SHOULD_STRIP"}}',
    '{"timestamp":"2026-12-02T14:00:03Z","type":"response_item","payload":{"type":"custom_tool_call","call_id":"call-1","name":"exec","input":"{\"cmd\":\"echo TRACE_CMD_OK\"}"}}',
    '{"timestamp":"2026-12-02T14:00:04Z","type":"response_item","payload":{"type":"custom_tool_call_output","call_id":"call-1","output":[{"type":"output_text","text":"TRACE_OUT_OK"}]}}',
    '{"timestamp":"2026-12-02T14:00:05Z","type":"response_item","payload":{"type":"message","role":"assistant","phase":"commentary","content":[{"type":"output_text","text":"TRACE_COMMENTARY_OK"}]}}',
    '{"timestamp":"2026-12-02T14:00:06Z","type":"token_usage_record","payload":{"thread_token_usage":{"input_tokens":1200,"cached_input_tokens":800,"output_tokens":300,"reasoning_output_tokens":150,"total_tokens":1500}}}'
  )
  [System.IO.File]::WriteAllText($rollout1, (($rolloutLines -join "`n") + "`n"), $utf8NoBom)
  [System.IO.File]::WriteAllText((Join-Path $fakeCodexHome 'config.toml'), "model = `"gpt-codex-default`"`nmodel_reasoning_effort = `"medium`"`n`n[tui]`nmodel = `"ignored`"`n", $utf8NoBom)
  [System.IO.File]::WriteAllText((Join-Path $fakeCodexHome 'models_cache.json'), '{"fetched_at":"2026-12-07T15:51:03Z","models":[{"slug":"gpt-6.2-sol","display_name":"GPT-6.2-Sol","description":"Fast","default_reasoning_level":"low","visibility":"list","supported_reasoning_levels":[{"effort":"low"},{"effort":"high"},{"effort":"ultra"}]},{"slug":"hidden-model","visibility":"hide","supported_reasoning_levels":[]}]}', $utf8NoBom)

  $serveCfgFile = Join-Path $TmpRoot 'serve-config.toml'
  $spsi = New-Object System.Diagnostics.ProcessStartInfo
  $spsi.FileName = $PsExe
  $spsi.WorkingDirectory = $TmpRoot
  $spsi.UseShellExecute = $false
  $spsi.CreateNoWindow = $true
  $spsi.RedirectStandardOutput = $true
  $spsi.RedirectStandardError = $true
  $spsi.EnvironmentVariables['CODEX_WORKER_CONFIG'] = $serveCfgFile
  $spsi.EnvironmentVariables['CODEX_HOME'] = $fakeCodexHome
  $spsi.EnvironmentVariables.Remove('CODEX_WORKER_AUDIT_DIR')
  $spsi.Arguments = (@('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $Auditor, '--dir', $AuditDir, '--serve', '--no-open', '--port', "$servePort") | ForEach-Object { Quote-Arg $_ }) -join ' '
  $serveProc = [System.Diagnostics.Process]::Start($spsi)
  $serveOutTask = $serveProc.StandardOutput.ReadToEndAsync()
  $serveErrTask = $serveProc.StandardError.ReadToEndAsync()

  function Invoke-RawHttp {
    param(
      [int]$Port,
      [string]$Path,
      [string]$Method = 'GET',
      [string]$HostHeader = '',
      [string]$ExtraHostHeader = '',
      [string[]]$ExtraHeaders = @(),
      [byte[]]$BodyBytes = $null
    )
    if (-not $HostHeader) { $HostHeader = "127.0.0.1:$Port" }
    $client = New-Object System.Net.Sockets.TcpClient
    try {
      $client.Connect('127.0.0.1', $Port)
      $client.ReceiveTimeout = 10000
      $ns = $client.GetStream()
      $sb = New-Object System.Text.StringBuilder
      [void]$sb.Append("$Method $Path HTTP/1.1`r`n")
      [void]$sb.Append("Host: $HostHeader`r`n")
      if ($ExtraHostHeader) { [void]$sb.Append("Host: $ExtraHostHeader`r`n") }
      foreach ($eh in $ExtraHeaders) { [void]$sb.Append("$eh`r`n") }
      [void]$sb.Append("Connection: close`r`n`r`n")
      $reqBytes = [System.Text.Encoding]::ASCII.GetBytes($sb.ToString())
      $ns.Write($reqBytes, 0, $reqBytes.Length)
      if ($null -ne $BodyBytes -and $BodyBytes.Length -gt 0) {
        $ns.Write($BodyBytes, 0, $BodyBytes.Length)
      }
      $ms = New-Object System.IO.MemoryStream
      $ns.CopyTo($ms)
      $raw = $utf8NoBom.GetString($ms.ToArray())
    } finally {
      $client.Close()
    }
    $sep = $raw.IndexOf("`r`n`r`n")
    $head = if ($sep -ge 0) { $raw.Substring(0, $sep) } else { $raw }
    $body = if ($sep -ge 0) { $raw.Substring($sep + 4) } else { '' }
    $code = 0
    if ($head -match '^HTTP/1\.[01] (\d{3})') { $code = [int]$Matches[1] }
    return [PSCustomObject]@{ Status = $code; Head = $head; Body = $body }
  }

  try {
    $ready = $false
    for ($w = 0; $w -lt 100 -and -not $ready; $w++) {
      try {
        if ((Invoke-RawHttp -Port $servePort -Path '/api/meta').Status -eq 200) { $ready = $true }
      } catch {
        Start-Sleep -Milliseconds 150
      }
    }
    Assert-Eq "$ready" 'True' '--serve starts and answers on 127.0.0.1'

    if ($ready) {
      $root = Invoke-RawHttp -Port $servePort -Path '/'
      Assert-Eq "$($root.Status)" '200' '--serve GET / returns 200'
      Assert-Contains $root.Body 'Codex Worker Audit' '--serve GET / returns the dashboard page'
      Assert-Contains $root.Body '<div id="root"></div>' '--serve dashboard serves the unified React UI bundle'
      Assert-Contains $root.Head "Content-Security-Policy: default-src 'none'" '--serve dashboard sends a restrictive CSP'

      $meta = Invoke-RawHttp -Port $servePort -Path '/api/meta'
      $metaObj = $meta.Body | ConvertFrom-Json
      Assert-Eq "$($metaObj.exists)" 'True' '--serve /api/meta reports ledger exists'
      Assert-Eq "$($metaObj.sessions_enabled)" 'True' '--serve /api/meta reports sessions_enabled by default'
      Assert-Eq "$($metaObj.active_supported)" 'True' '--serve /api/meta reports active_supported'
      Assert-Eq "$($metaObj.config_supported)" 'True' '--serve /api/meta reports config_supported'
      Assert-Eq "$([string]$metaObj.write_token -cmatch '^[0-9a-f]{64}$')" 'True' '--serve /api/meta exposes 64-hex write_token'
      $serveWriteToken = [string]$metaObj.write_token
      Assert-Eq "$($metaObj.server)" 'audit_codex.ps1' '--serve /api/meta identifies the server'
      Assert-Eq ([string]$metaObj.script_path).ToLowerInvariant() $Auditor.ToLowerInvariant() '--serve /api/meta reports its own script_path'
      Assert-Eq "$($metaObj.runtime)" 'powershell' '--serve /api/meta reports powershell runtime'

      $ledger = Invoke-RawHttp -Port $servePort -Path '/api/ledger'
      Assert-Contains $ledger.Head 'application/x-ndjson' '--serve /api/ledger is NDJSON'
      Assert-Contains $ledger.Body $runId1 '--serve /api/ledger includes run 1'
      Assert-Contains $ledger.Body $runId4 '--serve /api/ledger includes run 4'
      Assert-Contains $ledger.Body '"claude_session_title":"Serve Ledger Claude Title"' '--serve /api/ledger passes claude_session_title through'

      $run1 = Invoke-RawHttp -Port $servePort -Path "/api/run?id=$runId1"
      Assert-Eq "$($run1.Status)" '200' '--serve /api/run returns 200 for a known run'
      Assert-Contains $run1.Body 'DEEP_PROMPT_TOKEN_ALPHA' '--serve /api/run returns full prompt.txt'
      Assert-Contains $run1.Body 'DEEP_OUTPUT_MARKER_OMEGA' '--serve /api/run returns full output.md'

      $run4 = Invoke-RawHttp -Port $servePort -Path "/api/run?id=$runId4"
      Assert-Contains $run4.Body 'simulated audit error' '--serve /api/run returns raw.log tail for failed run'

      $escape = Invoke-RawHttp -Port $servePort -Path '/api/run?id=20261202T150000Z_escape01'
      Assert-Eq "$($escape.Status)" '200' '--serve /api/run answers for a record pointing outside the audit dir'
      Assert-NotContains $escape.Body 'TOP_SECRET_MARKER' '--serve never reads snapshot files outside the audit dir'

      $msys = Invoke-RawHttp -Port $servePort -Path '/api/run?id=20261202T150001Z_msys0001'
      Assert-Eq "$($msys.Status)" '200' '--serve /api/run reads Git Bash /c/... prompt paths'
      Assert-Contains $msys.Body 'DEEP_PROMPT_TOKEN_ALPHA' '--serve /api/run resolves Git Bash drive paths inside audit dir'

      Assert-Eq "$((Invoke-RawHttp -Port $servePort -Path '/api/run?id=..%2F..%2Fsecret').Status)" '400' '--serve rejects malformed run ids'
      Assert-Eq "$((Invoke-RawHttp -Port $servePort -Path '/api/run?id=nonexistent-run').Status)" '404' '--serve returns 404 for unknown run ids'
      Assert-Eq "$((Invoke-RawHttp -Port $servePort -Path '/api/trace?id=..%2Fsecret').Status)" '400' '--serve /api/trace rejects malformed run ids'
      Assert-Eq "$((Invoke-RawHttp -Port $servePort -Path "/api/trace?id=$runId1&offset=-1").Status)" '400' '--serve /api/trace rejects negative offset'
      Assert-Eq "$((Invoke-RawHttp -Port $servePort -Path "/api/trace?id=$runId1&offset=abc").Status)" '400' '--serve /api/trace rejects non-numeric offset'
      Assert-Eq "$((Invoke-RawHttp -Port $servePort -Path '/api/trace?id=nonexistent-run').Status)" '404' '--serve /api/trace returns 404 for unknown run ids'

      $trc1 = Invoke-RawHttp -Port $servePort -Path "/api/trace?id=$runId1"
      Assert-Eq "$($trc1.Status)" '200' '--serve /api/trace returns 200 for completed run'
      $trc1Obj = $trc1.Body | ConvertFrom-Json
      Assert-Eq "$($trc1Obj.found)" 'True' '--serve /api/trace locates rollout by session_id'
      Assert-Contains $trc1.Body 'SUMMARY_REASONING_OK' '--serve /api/trace includes reasoning summary'
      Assert-Contains $trc1.Body 'TRACE_CMD_OK' '--serve /api/trace includes tool_call input'
      Assert-Contains $trc1.Body 'TRACE_OUT_OK' '--serve /api/trace includes tool_out output'
      Assert-Contains $trc1.Body 'TRACE_COMMENTARY_OK' '--serve /api/trace includes assistant commentary'
      Assert-NotContains $trc1.Body 'ENCRYPTED_BLOB_SHOULD_STRIP' '--serve /api/trace strips encrypted_content'
      Assert-NotContains $trc1.Body 'WORLD_STATE_SHOULD_STRIP' '--serve /api/trace strips world_state'
      Assert-NotContains $trc1.Body 'BASE_INSTR_SHOULD_STRIP' '--serve /api/trace strips session_meta base_instructions'
      $trc1Same = (Invoke-RawHttp -Port $servePort -Path "/api/trace?id=$runId1&offset=$($trc1Obj.offset)").Body | ConvertFrom-Json
      Assert-Eq "$($trc1Same.unchanged)" 'True' '--serve /api/trace short-circuits when offset equals file size'

      # Active manifest discovery, dead-PID filtering, ledger dedup, live err_file header peeking, and incremental half-line trace.
      $activeDir = Join-Path $AuditDir 'active'
      [void](New-Item -ItemType Directory -Path $activeDir -Force)
      $liveId = '20261205T140000Z_liveps01'
      $liveSess = '77777777-2222-3333-4444-555555555555'
      $livePrompt = Join-Path $activeDir ($liveId + '.prompt.txt')
      $liveLog = Join-Path $activeDir ($liveId + '.log')
      $liveErr = Join-Path $activeDir ($liveId + '.err.log')
      [System.IO.File]::WriteAllText($livePrompt, "LIVE_PS_PROMPT_OK`n", $utf8NoBom)
      [System.IO.File]::WriteAllText($liveLog, "LIVE_PS_STDOUT_OK`n", $utf8NoBom)
      [System.IO.File]::WriteAllText($liveErr, "model: gpt-live-ps`nsession id: $liveSess`nLIVE_PS_STDERR_OK`n", $utf8NoBom)
      $liveManifest = ([ordered]@{
        schema_version = 1; run_id = $liveId; status = 'running'; started_at = '2026-12-05T14:00:00Z'
        wrapper_pid = [int]$PID; child_pid = [int]$PID; caller = 'antigravity'; mode = 'exec'; scene = 'backend'
        prompt_preview = 'LIVE_PS_PREVIEW'; prompt_file = $livePrompt; log_file = $liveLog; err_file = $liveErr
      } | ConvertTo-Json -Compress)
      [System.IO.File]::WriteAllText((Join-Path $activeDir ($liveId + '.json')), $liveManifest + "`n", $utf8NoBom)
      [System.IO.File]::WriteAllText((Join-Path $activeDir '20261202T150000Z_deadpid1.json'), '{"schema_version":1,"run_id":"20261202T150000Z_deadpid1","status":"running","started_at":"2026-12-02T15:00:00Z","wrapper_pid":999999,"child_pid":999999}' + "`n", $utf8NoBom)
      [System.IO.File]::WriteAllText((Join-Path $activeDir ($runId1 + '.json')), ('{"schema_version":1,"run_id":"' + $runId1 + '","status":"running","started_at":"2026-12-02T14:00:00Z","wrapper_pid":' + $PID + ',"child_pid":' + $PID + "}`n"), $utf8NoBom)
      $liveRollout = Join-Path $sessDayDir ("rollout-2026-12-05T14-00-00-$liveSess.jsonl")
      [System.IO.File]::WriteAllText($liveRollout, '{"timestamp":"2026-12-05T14:00:01Z","type":"response_item","payload":{"type":"custom_tool_call","call_id":"lc-1","name":"exec","input":"LIVE_PS_STEP_ONE"}}' + "`n" + '{"timestamp":"2026-12-05T14:00:02Z","type":"response_item","pay', $utf8NoBom)

      $act = Invoke-RawHttp -Port $servePort -Path '/api/active'
      $actObj = $act.Body | ConvertFrom-Json
      Assert-Contains $act.Body $liveId '--serve /api/active lists live active run'
      Assert-NotContains $act.Body '20261202T150000Z_deadpid1' '--serve /api/active filters dead-PID manifest'
      Assert-Eq "$($actObj.stale_count)" '1' '--serve /api/active reports stale_count'
      Assert-NotContains $act.Body $runId1 '--serve /api/active deduplicates completed run'

      $liveRun = Invoke-RawHttp -Port $servePort -Path "/api/run?id=$liveId"
      Assert-Contains $liveRun.Body 'LIVE_PS_PROMPT_OK' '--serve /api/run returns live prompt snapshot'
      Assert-Contains $liveRun.Body 'LIVE_PS_STDERR_OK' '--serve /api/run includes live stderr log'
      Assert-Contains $liveRun.Body 'LIVE_PS_STDOUT_OK' '--serve /api/run includes live stdout log'
      Assert-Contains $liveRun.Body $liveSess '--serve /api/run peeks session_id from err_file'

      $lt1 = Invoke-RawHttp -Port $servePort -Path "/api/trace?id=$liveId&offset=0"
      $lt1Obj = $lt1.Body | ConvertFrom-Json
      Assert-Contains $lt1.Body 'LIVE_PS_STEP_ONE' '--serve /api/trace reads completed live line'
      [System.IO.File]::AppendAllText($liveRollout, 'load":{"type":"custom_tool_call_output","call_id":"lc-1","output":"LIVE_PS_STEP_TWO"}}' + "`n", $utf8NoBom)
      $lt2 = Invoke-RawHttp -Port $servePort -Path "/api/trace?id=$liveId&offset=$($lt1Obj.offset)"
      Assert-NotContains $lt2.Body 'LIVE_PS_STEP_ONE' '--serve /api/trace skips already-read bytes'
      Assert-Contains $lt2.Body 'LIVE_PS_STEP_TWO' '--serve /api/trace resumes across partial trailing JSON line'
      Remove-Item -LiteralPath (Join-Path $activeDir ($liveId + '.json')), $livePrompt, $liveLog, $liveErr, (Join-Path $activeDir '20261202T150000Z_deadpid1.json'), (Join-Path $activeDir ($runId1 + '.json')), $liveRollout -Force -ErrorAction SilentlyContinue

      # --no-sessions disables rollout trace reads.
      $nsProbe = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
      $nsProbe.Start()
      $nsPort = ([System.Net.IPEndPoint]$nsProbe.LocalEndpoint).Port
      $nsProbe.Stop()
      $nsPsi = New-Object System.Diagnostics.ProcessStartInfo
      $nsPsi.FileName = $PsExe
      $nsPsi.WorkingDirectory = $TmpRoot
      $nsPsi.UseShellExecute = $false
      $nsPsi.CreateNoWindow = $true
      $nsPsi.RedirectStandardOutput = $true
      $nsPsi.RedirectStandardError = $true
      # Use whitespace because Win32 ProcessStartInfo strips empty-string env vars.
      $nsPsi.EnvironmentVariables['CODEX_WORKER_CONFIG'] = ' '
      $nsPsi.EnvironmentVariables['CODEX_HOME'] = $fakeCodexHome
      $nsPsi.EnvironmentVariables.Remove('CODEX_WORKER_AUDIT_DIR')
      $nsPsi.Arguments = (@('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $Auditor, '--dir', $AuditDir, '--serve', '--no-open', '--no-sessions', '--port', "$nsPort") | ForEach-Object { Quote-Arg $_ }) -join ' '
      $nsProc = [System.Diagnostics.Process]::Start($nsPsi)
      try {
        $nsReady = $false
        for ($w = 0; $w -lt 80 -and -not $nsReady; $w++) {
          try { if ((Invoke-RawHttp -Port $nsPort -Path '/api/meta').Status -eq 200) { $nsReady = $true } } catch { Start-Sleep -Milliseconds 120 }
        }
        Assert-Eq "$nsReady" 'True' '--serve --no-sessions starts cleanly'
        if ($nsReady) {
          $nsMeta = (Invoke-RawHttp -Port $nsPort -Path '/api/meta').Body | ConvertFrom-Json
          Assert-Eq "$($nsMeta.sessions_enabled)" 'False' '--serve --no-sessions reports sessions_enabled=False'
          $nsTrc = (Invoke-RawHttp -Port $nsPort -Path "/api/trace?id=$runId1").Body | ConvertFrom-Json
          Assert-Eq "$($nsTrc.enabled)" 'False' '--serve --no-sessions /api/trace reports enabled=False'
          Assert-Eq "$($nsTrc.reason)" 'disabled' '--serve --no-sessions /api/trace reports reason=disabled'

          # Disabled config checks (CODEX_WORKER_CONFIG="")
          $disMeta = (Invoke-RawHttp -Port $nsPort -Path '/api/meta').Body | ConvertFrom-Json
          $disCfg = (Invoke-RawHttp -Port $nsPort -Path '/api/config').Body | ConvertFrom-Json
          Assert-Eq "$($disCfg.disabled)" 'True' '--serve disabled GET /api/config reports disabled=True'
          Assert-Eq "$($disCfg.writable)" 'False' '--serve disabled GET /api/config reports writable=False'
          $disBody = $utf8NoBom.GetBytes('{"base_etag":"missing","changes":[{"section":"default","key":"model","value":"gpt-x"}]}')
          $disPost = Invoke-RawHttp -Port $nsPort -Path '/api/config' -Method 'POST' -ExtraHeaders @(
            "Origin: http://127.0.0.1:$nsPort",
            "X-CW-Write-Token: $($disMeta.write_token)",
            'Content-Type: application/json',
            "Content-Length: $($disBody.Length)"
          ) -BodyBytes $disBody
          Assert-Eq "$($disPost.Status)" '403' '--serve disabled POST /api/config returns 403'
          Assert-Eq "$(($disPost.Body | ConvertFrom-Json).code)" 'DISABLED' '--serve disabled POST /api/config returns code=DISABLED'
        }
      } finally {
        if (-not $nsProc.HasExited) { $nsProc.Kill() }
        $nsProc.WaitForExit()
        $nsProc.Dispose()
      }

      # 12b. /api/config shared fixtures + codex_defaults + models_cache + HTTP write guards
      $cfgSnap0 = Invoke-RawHttp -Port $servePort -Path '/api/config'
      Assert-Eq "$($cfgSnap0.Status)" '200' '--serve GET /api/config returns 200'
      $cfgObj0 = $cfgSnap0.Body | ConvertFrom-Json
      Assert-Eq "$($cfgObj0.codex_defaults.model)" 'gpt-codex-default' '--serve GET /api/config reads codex_defaults.model'
      Assert-Eq "$($cfgObj0.codex_defaults.effort)" 'medium' '--serve GET /api/config reads codex_defaults.effort'
      Assert-Eq "$($cfgObj0.codex_defaults.found)" 'True' '--serve GET /api/config marks codex_defaults.found=True'
      Assert-Eq "$($cfgObj0.models.Count)" '1' '--serve GET /api/config filters models to visibility=list'
      Assert-Eq "$($cfgObj0.models[0].slug)" 'gpt-6.2-sol' '--serve GET /api/config returns list-visible model slug'

      $serveOrigin = "http://127.0.0.1:$servePort"
      $fixturesDir = Join-Path $RootDir 'tests\fixtures\config-edit'
      $caseDirs = @(Get-ChildItem -LiteralPath $fixturesDir -Directory | Sort-Object Name)
      foreach ($cd in $caseDirs) {
        $cname = $cd.Name
        $inPath = Join-Path $cd.FullName 'input.toml'
        $chPath = Join-Path $cd.FullName 'changes.json'
        $expPath = Join-Path $cd.FullName 'expected.toml'
        $errPath = Join-Path $cd.FullName 'expected-error.txt'
        $hasInput = Test-Path -LiteralPath $inPath -PathType Leaf
        if ($hasInput) {
          [System.IO.File]::WriteAllBytes($serveCfgFile, [System.IO.File]::ReadAllBytes($inPath))
        } elseif (Test-Path -LiteralPath $serveCfgFile -PathType Leaf) {
          Remove-Item -LiteralPath $serveCfgFile -Force
        }
        $gRes = Invoke-RawHttp -Port $servePort -Path '/api/config'
        $gObj = $gRes.Body | ConvertFrom-Json
        if (-not $hasInput) {
          Assert-Eq "$($gObj.exists)" 'False' "fixture ${cname}: missing file exists=False"
          Assert-Eq "$($gObj.etag)" 'missing' "fixture ${cname}: missing file etag=missing"
        }
        $chJson = [System.IO.File]::ReadAllText($chPath, $utf8NoBom).Trim()
        $reqJson = '{"base_etag":' + ($gObj.etag | ConvertTo-Json) + ',"changes":' + $chJson + '}'
        $reqBytes = $utf8NoBom.GetBytes($reqJson)
        $pRes = Invoke-RawHttp -Port $servePort -Path '/api/config' -Method 'POST' -ExtraHeaders @(
          "Origin: $serveOrigin",
          "X-CW-Write-Token: $serveWriteToken",
          'Content-Type: application/json; charset=utf-8',
          "Content-Length: $($reqBytes.Length)"
        ) -BodyBytes $reqBytes
        $pObj = $pRes.Body | ConvertFrom-Json
        if (Test-Path -LiteralPath $errPath -PathType Leaf) {
          $expErr = ([System.IO.File]::ReadAllText($errPath, $utf8NoBom)).Trim()
          Assert-Eq "$($pRes.Status)" '400' "fixture ${cname}: returns 400"
          Assert-Eq "$($pObj.code)" 'INVALID_ARGUMENT' "fixture ${cname}: returns INVALID_ARGUMENT"
          Assert-Contains ([string]$pObj.error) $expErr "fixture ${cname}: error matches expected"
        } else {
          Assert-Eq "$($pRes.Status)" '200' "fixture ${cname}: returns 200"
          $actBytes = [System.IO.File]::ReadAllBytes($serveCfgFile)
          $expBytes = [System.IO.File]::ReadAllBytes($expPath)
          if ($hasInput) {
            Assert-Eq ([BitConverter]::ToString($actBytes)) ([BitConverter]::ToString($expBytes)) "fixture ${cname}: byte-for-byte match"
          } else {
            $actNorm = ($utf8NoBom.GetString($actBytes)).Replace("`r`n", "`n")
            $expNorm = ($utf8NoBom.GetString($expBytes)).Replace("`r`n", "`n")
            Assert-Eq $actNorm $expNorm "fixture ${cname}: template-seeded match"
          }
        }
      }

      # HTTP write guards & conflict cases
      [System.IO.File]::WriteAllText($serveCfgFile, "[default]`nmodel = `"base`"`n", $utf8NoBom)
      $curEtag = ((Invoke-RawHttp -Port $servePort -Path '/api/config').Body | ConvertFrom-Json).etag
      $okBody = $utf8NoBom.GetBytes(('{"base_etag":"' + $curEtag + '","changes":[{"section":"default","key":"model","value":"gpt-next"}]}'))
      $badEtagBody = $utf8NoBom.GetBytes('{"base_etag":"0000000000000000000000000000000000000000000000000000000000000000","changes":[{"section":"default","key":"model","value":"gpt-next"}]}')

      $cRes = Invoke-RawHttp -Port $servePort -Path '/api/config' -Method 'POST' -ExtraHeaders @("Origin: $serveOrigin", "X-CW-Write-Token: $serveWriteToken", 'Content-Type: application/json', "Content-Length: $($badEtagBody.Length)") -BodyBytes $badEtagBody
      Assert-Eq "$($cRes.Status)" '409' '--serve POST /api/config etag conflict returns 409'
      Assert-Eq "$(($cRes.Body | ConvertFrom-Json).code)" 'CONFLICT' '--serve POST /api/config etag conflict returns code=CONFLICT'

      $wtRes = Invoke-RawHttp -Port $servePort -Path '/api/config' -Method 'POST' -ExtraHeaders @("Origin: $serveOrigin", 'X-CW-Write-Token: wrong-token', 'Content-Type: application/json', "Content-Length: $($okBody.Length)") -BodyBytes $okBody
      Assert-Eq "$($wtRes.Status)" '403' '--serve POST /api/config rejects wrong token'
      Assert-Eq "$(($wtRes.Body | ConvertFrom-Json).code)" 'FORBIDDEN' '--serve POST /api/config wrong token returns code=FORBIDDEN'

      $woRes = Invoke-RawHttp -Port $servePort -Path '/api/config' -Method 'POST' -ExtraHeaders @('Origin: http://evil.example', "X-CW-Write-Token: $serveWriteToken", 'Content-Type: application/json', "Content-Length: $($okBody.Length)") -BodyBytes $okBody
      Assert-Eq "$($woRes.Status)" '403' '--serve POST /api/config rejects wrong Origin'
      $moRes = Invoke-RawHttp -Port $servePort -Path '/api/config' -Method 'POST' -ExtraHeaders @("X-CW-Write-Token: $serveWriteToken", 'Content-Type: application/json', "Content-Length: $($okBody.Length)") -BodyBytes $okBody
      Assert-Eq "$($moRes.Status)" '403' '--serve POST /api/config rejects missing Origin'

      $ctRes = Invoke-RawHttp -Port $servePort -Path '/api/config' -Method 'POST' -ExtraHeaders @("Origin: $serveOrigin", "X-CW-Write-Token: $serveWriteToken", 'Content-Type: text/plain', "Content-Length: $($okBody.Length)") -BodyBytes $okBody
      Assert-Eq "$($ctRes.Status)" '415' '--serve POST /api/config rejects non-JSON Content-Type'

      $bigRes = Invoke-RawHttp -Port $servePort -Path '/api/config' -Method 'POST' -ExtraHeaders @("Origin: $serveOrigin", "X-CW-Write-Token: $serveWriteToken", 'Content-Type: application/json', 'Content-Length: 17000')
      Assert-Eq "$($bigRes.Status)" '413' '--serve POST /api/config rejects >16 KiB body'

      $chkRes = Invoke-RawHttp -Port $servePort -Path '/api/config' -Method 'POST' -ExtraHeaders @("Origin: $serveOrigin", "X-CW-Write-Token: $serveWriteToken", 'Content-Type: application/json', 'Transfer-Encoding: chunked') -BodyBytes ([System.Text.Encoding]::ASCII.GetBytes("0`r`n`r`n"))
      Assert-Eq "$($chkRes.Status)" '411' '--serve POST /api/config rejects chunked body without Content-Length'

      $optCfg = Invoke-RawHttp -Port $servePort -Path '/api/config' -Method 'OPTIONS' -ExtraHeaders @("Origin: $serveOrigin")
      Assert-Eq "$($optCfg.Status)" '405' '--serve OPTIONS /api/config returns 405'
      Assert-Contains $optCfg.Head 'Allow: GET, HEAD, POST' '--serve OPTIONS /api/config sends Allow: GET, HEAD, POST'
      $optMeta = Invoke-RawHttp -Port $servePort -Path '/api/meta' -Method 'OPTIONS' -ExtraHeaders @("Origin: $serveOrigin")
      Assert-Eq "$($optMeta.Status)" '405' '--serve OPTIONS /api/meta returns 405'
      Assert-Contains $optMeta.Head 'Allow: GET, HEAD' '--serve OPTIONS /api/meta sends Allow: GET, HEAD'
      Assert-Eq "$((Invoke-RawHttp -Port $servePort -Path '/api/meta' -HostHeader "evil.example:$servePort").Status)" '403' '--serve rejects foreign Host headers (DNS rebinding guard)'
      Assert-Eq "$((Invoke-RawHttp -Port $servePort -Path '/api/meta' -HostHeader "127.0.0.1:$servePort" -ExtraHostHeader "evil.example:$servePort").Status)" '403' '--serve rejects duplicate Host headers'
      Assert-Eq "$((Invoke-RawHttp -Port $servePort -Path '/api/meta' -HostHeader "127.0.0.1:$servePort" -ExtraHostHeader "127.0.0.1:$servePort").Status)" '403' '--serve rejects two identical Host headers'
      $headBad = Invoke-RawHttp -Port $servePort -Path '/api/meta' -Method 'HEAD' -HostHeader "evil.example:$servePort"
      Assert-Eq "$($headBad.Status)" '403' '--serve HEAD rejects foreign Host headers'
      Assert-Eq "$($headBad.Body)" '' '--serve HEAD 403 sends an empty body'
      Assert-Eq "$((Invoke-RawHttp -Port $servePort -Path '/api/meta' -Method 'POST').Status)" '405' '--serve rejects non-GET methods'
      Assert-Eq "$((Invoke-RawHttp -Port $servePort -Path '/nope').Status)" '404' '--serve returns 404 for unknown paths'

      $busy = Invoke-Script -ScriptPath $Auditor -ScriptArgs @('--dir', $AuditDir, '--serve', '--no-open', '--port', "$servePort")
      Assert-Eq "$($busy.ExitCode)" '1' '--serve exits 1 when an explicit --port is busy'
      Assert-Contains $busy.Stderr 'unable to listen' '--serve busy-port error is clear'
    }
  } finally {
    if (-not $serveProc.HasExited) { $serveProc.Kill() }
    $serveProc.WaitForExit()
    $serveOut = $serveOutTask.GetAwaiter().GetResult()
    [void]$serveErrTask.GetAwaiter().GetResult()
    $serveProc.Dispose()
  }
  Assert-Contains $serveOut "Codex audit dashboard: http://127.0.0.1:$servePort/" '--serve prints the dashboard URL'

  # Single-instance reuse on default port 47815 (only when 47815 is currently unused).
  $defaultPortFree = $false
  $dpProbe = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 47815)
  try {
    $dpProbe.ExclusiveAddressUse = $true
    $dpProbe.Start()
    $defaultPortFree = $true
  } catch {
  } finally {
    try { $dpProbe.Stop() } catch {}
  }
  if ($defaultPortFree) {
    $rpsi = New-Object System.Diagnostics.ProcessStartInfo
    $rpsi.FileName = $PsExe
    $rpsi.WorkingDirectory = $TmpRoot
    $rpsi.UseShellExecute = $false
    $rpsi.CreateNoWindow = $true
    $rpsi.RedirectStandardOutput = $true
    $rpsi.RedirectStandardError = $true
    $rpsi.EnvironmentVariables['CODEX_WORKER_CONFIG'] = ''
    $rpsi.EnvironmentVariables.Remove('CODEX_WORKER_AUDIT_DIR')
    $rpsi.Arguments = (@('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $Auditor, '--dir', $AuditDir, '--serve', '--no-open') | ForEach-Object { Quote-Arg $_ }) -join ' '
    $reuseProc = [System.Diagnostics.Process]::Start($rpsi)
    $reuseOutTask = $reuseProc.StandardOutput.ReadToEndAsync()
    $reuseErrTask = $reuseProc.StandardError.ReadToEndAsync()
    try {
      $reuseReady = $false
      for ($w = 0; $w -lt 80 -and -not $reuseReady; $w++) {
        try {
          if ((Invoke-RawHttp -Port 47815 -Path '/api/meta').Status -eq 200) { $reuseReady = $true }
        } catch {
          Start-Sleep -Milliseconds 150
        }
      }
      Assert-Eq "$reuseReady" 'True' '--serve starts on default port 47815 when free'
      if ($reuseReady) {
        $secondProc = [System.Diagnostics.Process]::Start($rpsi)
        $secondOutTask = $secondProc.StandardOutput.ReadToEndAsync()
        $secondErrTask = $secondProc.StandardError.ReadToEndAsync()
        try {
          $exited = $secondProc.WaitForExit(8000)
          if (-not $exited) { $secondProc.Kill(); $secondProc.WaitForExit() }
          $secondOut = $secondOutTask.GetAwaiter().GetResult()
          [void]$secondErrTask.GetAwaiter().GetResult()
          Assert-Eq "$exited" 'True' '--serve second invocation exits promptly instead of hanging'
          if ($exited) {
            Assert-Eq "$($secondProc.ExitCode)" '0' '--serve reuses an existing instance for the same audit dir'
            Assert-Contains $secondOut 'already running: http://127.0.0.1:47815/' '--serve reports existing dashboard URL'
          }
        } finally {
          if (-not $secondProc.HasExited) { $secondProc.Kill(); $secondProc.WaitForExit() }
          $secondProc.Dispose()
        }
      }
    } finally {
      if (-not $reuseProc.HasExited) { $reuseProc.Kill() }
      $reuseProc.WaitForExit()
      [void]$reuseOutTask.GetAwaiter().GetResult()
      [void]$reuseErrTask.GetAwaiter().GetResult()
      $reuseProc.Dispose()
    }
  }

  # 13. Antigravity conversation title lookup (loopback ConversationService) and --label persistence
  $titleAuditDir = Join-Path $TmpRoot 'audit-title-label'
  $lsLogFile = Join-Path $TmpRoot 'mock-ls-calls.log'
  [System.IO.File]::WriteAllText($lsLogFile, '', $utf8NoBom)
  $lsProbe = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, 0)
  $lsProbe.Start()
  $lsPort = ([System.Net.IPEndPoint]$lsProbe.LocalEndpoint).Port
  $lsProbe.Stop()

  $mockLsScript = Join-Path $TmpRoot 'mock-ls.ps1'
  $mockLsBody = @'
param([int]$Port, [string]$LogFile)
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add("http://127.0.0.1:$Port/")
$listener.Start()
[Console]::Out.WriteLine('READY')
[Console]::Out.Flush()
$counts = @{}
try {
  while ($listener.IsListening) {
    $ctx = $listener.GetContext()
    $req = $ctx.Request
    $res = $ctx.Response
    try {
      if ($req.HttpMethod -ne 'POST' -or $req.Url.AbsolutePath -ne '/product.v1.ConversationService/GetConversation') {
        $res.StatusCode = 404
        $res.Close()
        continue
      }
      $reader = New-Object System.IO.StreamReader($req.InputStream, $utf8NoBom)
      $body = $reader.ReadToEnd()
      $reader.Dispose()
      $cid = ''
      try { $cid = [string](($body | ConvertFrom-Json).conversationId) } catch {}
      $token = [string]$req.Headers['x-antigravity-csrf-token']
      $proto = [string]$req.Headers['Connect-Protocol-Version']
      $n = if ($counts.ContainsKey($cid)) { [int]$counts[$cid] + 1 } else { 1 }
      $counts[$cid] = $n
      [System.IO.File]::AppendAllText($LogFile, "$cid|$token|$proto|$n`n", $utf8NoBom)
      if ($token -ne 'test-csrf-secret') {
        $res.StatusCode = 403
        $res.Close()
        continue
      }
      $payload = $null
      if ($cid -eq 'conv-immediate-1111') {
        $payload = @{ id = $cid; annotations = @{ title = 'Billing API Refactor' }; state = @{ summary = 'Fallback prompt summary' } }
      } elseif ($cid -eq 'conv-upgrade-2222') {
        $t = if ($n -eq 1) { '' } else { 'Final Upgraded Title' }
        $payload = @{ id = $cid; annotations = @{ title = $t }; state = @{ summary = 'First turn raw prompt summary' } }
      } else {
        $res.StatusCode = 404
        $res.Close()
        continue
      }
      $bytes = $utf8NoBom.GetBytes(($payload | ConvertTo-Json -Depth 4 -Compress))
      $res.StatusCode = 200
      $res.ContentType = 'application/json'
      $res.ContentLength64 = $bytes.Length
      $res.OutputStream.Write($bytes, 0, $bytes.Length)
      $res.Close()
    } catch {
      try { $res.Abort() } catch {}
    }
  }
} finally {
  try { $listener.Stop(); $listener.Close() } catch {}
}
'@
  [System.IO.File]::WriteAllText($mockLsScript, $mockLsBody, $utf8NoBom)

  $lsPsi = New-Object System.Diagnostics.ProcessStartInfo
  $lsPsi.FileName = $PsExe
  $lsPsi.WorkingDirectory = $TmpRoot
  $lsPsi.UseShellExecute = $false
  $lsPsi.CreateNoWindow = $true
  $lsPsi.RedirectStandardOutput = $true
  $lsPsi.RedirectStandardError = $true
  $lsPsi.Arguments = (@('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $mockLsScript, "$lsPort", $lsLogFile) | ForEach-Object { Quote-Arg $_ }) -join ' '
  $lsProc = [System.Diagnostics.Process]::Start($lsPsi)
  $lsErrTask = $lsProc.StandardError.ReadToEndAsync()
  try {
    $readyLine = $lsProc.StandardOutput.ReadLine()
    Assert-Eq "$readyLine" 'READY' 'mock ConversationService starts on loopback'
    if ($readyLine -eq 'READY') {
      # 13a. Official annotations.title fetched once at start + sanitized --label
      $t1 = Invoke-Script -ScriptPath $Wrapper -EnvOverrides @{
        PATH                        = "$FakeBin;$($env:PATH)"
        TMPDIR                      = $RunTmp
        CODEX_WORKER_AUDIT          = 'full'
        CODEX_WORKER_AUDIT_DIR      = $titleAuditDir
        ANTIGRAVITY_AGENT           = '1'
        ANTIGRAVITY_CONVERSATION_ID = 'conv-immediate-1111'
        ANTIGRAVITY_LS_ADDRESS      = "127.0.0.1:$lsPort"
        ANTIGRAVITY_CSRF_TOKEN      = 'test-csrf-secret'
      } -ScriptArgs @('--scene', 'backend', '--label', "Backend:`n  billing`trefactor", '--cwd', $RepoA, '--prompt', 'Refactor billing')
      Assert-Eq "$($t1.ExitCode)" '0' 'Antigravity title + label run exits 0'
      Assert-Contains $t1.Stdout 'label: Backend: billing refactor' 'wrapper report prints sanitized label'
      $t1RunId = Extract-Header $t1.Stdout 'run_id'
      $t1Lines = [System.IO.File]::ReadAllLines((Join-Path $titleAuditDir 'audit.jsonl'), $utf8NoBom)
      $t1Rec = ($t1Lines | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object { $_.run_id -eq $t1RunId } | Select-Object -First 1)
      Assert-Eq "$($t1Rec.antigravity_conversation_title)" 'Billing API Refactor' 'audit.jsonl stores official annotations.title'
      Assert-Eq "$($t1Rec.label)" 'Backend: billing refactor' 'audit.jsonl stores sanitized --label'
      $immCalls = @([System.IO.File]::ReadAllLines($lsLogFile, $utf8NoBom) | Where-Object { $_ -like 'conv-immediate-1111|test-csrf-secret|1|*' }).Count
      Assert-Eq "$immCalls" '1' 'ConversationService is queried once when start already got official title'

      # 13b. First-turn upgrade: fallback summary in active/*.json upgrades to annotations.title on finish
      $upgGate = Join-Path $TmpRoot 'upgrade.gate'
      $upgPsi = New-Object System.Diagnostics.ProcessStartInfo
      $upgPsi.FileName = $PsExe
      $upgPsi.WorkingDirectory = $TmpRoot
      $upgPsi.UseShellExecute = $false
      $upgPsi.CreateNoWindow = $true
      $upgPsi.RedirectStandardOutput = $true
      $upgPsi.RedirectStandardError = $true
      $upgPsi.StandardOutputEncoding = $utf8NoBom
      $upgPsi.StandardErrorEncoding = $utf8NoBom
      $upgPsi.EnvironmentVariables['PATH'] = "$FakeBin;$($env:PATH)"
      $upgPsi.EnvironmentVariables['TMPDIR'] = $RunTmp
      $upgPsi.EnvironmentVariables['CODEX_WORKER_CONFIG'] = ''
      $upgPsi.EnvironmentVariables['CODEX_WORKER_ACTIVE'] = '0'
      foreach ($ck in @('CLAUDECODE', 'CLAUDE_CODE_SESSION_ID', 'CLAUDE_CODE_ENTRYPOINT')) {
        $upgPsi.EnvironmentVariables.Remove($ck)
      }
      $upgPsi.EnvironmentVariables['CODEX_WORKER_AUDIT'] = 'full'
      $upgPsi.EnvironmentVariables['CODEX_WORKER_AUDIT_DIR'] = $titleAuditDir
      $upgPsi.EnvironmentVariables['ANTIGRAVITY_AGENT'] = '1'
      $upgPsi.EnvironmentVariables['ANTIGRAVITY_CONVERSATION_ID'] = 'conv-upgrade-2222'
      $upgPsi.EnvironmentVariables['ANTIGRAVITY_LS_ADDRESS'] = "127.0.0.1:$lsPort"
      $upgPsi.EnvironmentVariables['ANTIGRAVITY_CSRF_TOKEN'] = 'test-csrf-secret'
      $upgPsi.EnvironmentVariables['MOCK_CODEX_GATE_FILE'] = $upgGate
      $upgPsi.Arguments = (@('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $Wrapper, '--scene', 'plan', '--label', 'Plan: title upgrade check', '--cwd', $RepoA, '--prompt', 'First turn prompt') | ForEach-Object { Quote-Arg $_ }) -join ' '
      $upgProc = [System.Diagnostics.Process]::Start($upgPsi)
      $upgOutTask = $upgProc.StandardOutput.ReadToEndAsync()
      $upgErrTask = $upgProc.StandardError.ReadToEndAsync()
      $activeSeen = ''
      try {
        $activeDirPath = Join-Path $titleAuditDir 'active'
        for ($w = 0; $w -lt 100 -and -not $activeSeen; $w++) {
          if (Test-Path -LiteralPath $activeDirPath -PathType Container) {
            $jf = Get-ChildItem -LiteralPath $activeDirPath -Filter '*.json' -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($jf) {
              try { $activeSeen = [System.IO.File]::ReadAllText($jf.FullName, $utf8NoBom) } catch {}
            }
          }
          if (-not $activeSeen) { Start-Sleep -Milliseconds 50 }
        }
        [System.IO.File]::WriteAllText($upgGate, 'go', $utf8NoBom)
        [void]$upgProc.WaitForExit(15000)
        $upgOut = $upgOutTask.GetAwaiter().GetResult()
        [void]$upgErrTask.GetAwaiter().GetResult()
        $upgRunId = Extract-Header $upgOut 'run_id'
        Assert-Contains $activeSeen '"antigravity_conversation_title":"First turn raw prompt summary"' 'active record captures fallback state.summary at start'
        Assert-Contains $activeSeen '"label":"Plan: title upgrade check"' 'active record captures --label at start'
        $upgLines = [System.IO.File]::ReadAllLines((Join-Path $titleAuditDir 'audit.jsonl'), $utf8NoBom)
        $upgRec = ($upgLines | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object { $_.run_id -eq $upgRunId } | Select-Object -First 1)
        Assert-Eq "$($upgRec.antigravity_conversation_title)" 'Final Upgraded Title' 'final audit.jsonl upgrades fallback summary to official annotations.title'
        $upgCalls = @([System.IO.File]::ReadAllLines($lsLogFile, $utf8NoBom) | Where-Object { $_ -like 'conv-upgrade-2222|test-csrf-secret|1|*' }).Count
        Assert-Eq "$upgCalls" '2' 'ConversationService retries once on exit when start only saw fallback summary'

        # 13c. audit_codex --show and --grep surface agy_title and label
        $showUpg = Invoke-Script -ScriptPath $Auditor -ScriptArgs @('--dir', $titleAuditDir, '--show', $upgRunId)
        Assert-Contains $showUpg.Stdout 'agy_title      : Final Upgraded Title' '--show prints Antigravity conversation title'
        Assert-Contains $showUpg.Stdout 'label          : Plan: title upgrade check' '--show prints task label'
        $grepTitle = Invoke-Script -ScriptPath $Auditor -ScriptArgs @('--dir', $titleAuditDir, '--recent', '10', '--grep', 'Final Upgraded Title', '--json')
        Assert-Contains $grepTitle.Stdout $upgRunId '--grep matches antigravity_conversation_title'
        $grepLabel = Invoke-Script -ScriptPath $Auditor -ScriptArgs @('--dir', $titleAuditDir, '--recent', '10', '--grep', 'billing refactor', '--json')
        Assert-Contains $grepLabel.Stdout $t1RunId '--grep matches --label'
      } finally {
        if (-not $upgProc.HasExited) { try { $upgProc.Kill() } catch {} }
        $upgProc.Dispose()
      }

      # 13d. Non-loopback ANTIGRAVITY_LS_ADDRESS is rejected fail-open; Claude Code run records label with empty AGY title
      $nl = Invoke-Script -ScriptPath $Wrapper -EnvOverrides @{
        PATH                        = "$FakeBin;$($env:PATH)"
        TMPDIR                      = $RunTmp
        CODEX_WORKER_AUDIT          = 'full'
        CODEX_WORKER_AUDIT_DIR      = $titleAuditDir
        ANTIGRAVITY_AGENT           = '1'
        ANTIGRAVITY_CONVERSATION_ID = 'conv-remote-3333'
        ANTIGRAVITY_LS_ADDRESS      = 'example.com:80'
        ANTIGRAVITY_CSRF_TOKEN      = 'never-leak-token'
      } -ScriptArgs @('--scene', 'backend', '--cwd', $RepoA, '--prompt', 'Loopback guard')
      Assert-Eq "$($nl.ExitCode)" '0' 'non-loopback ANTIGRAVITY_LS_ADDRESS fails open'
      $nlRunId = Extract-Header $nl.Stdout 'run_id'
      $nlRec = ([System.IO.File]::ReadAllLines((Join-Path $titleAuditDir 'audit.jsonl'), $utf8NoBom) | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object { $_.run_id -eq $nlRunId } | Select-Object -First 1)
      Assert-Eq "$($nlRec.antigravity_conversation_title)" '' 'non-loopback ANTIGRAVITY_LS_ADDRESS records empty title'

      $ccLbl = Invoke-Script -ScriptPath $Wrapper -EnvOverrides @{
        PATH                   = "$FakeBin;$($env:PATH)"
        TMPDIR                 = $RunTmp
        CODEX_WORKER_AUDIT     = 'full'
        CODEX_WORKER_AUDIT_DIR = $titleAuditDir
        CLAUDECODE             = '1'
        CLAUDE_CODE_SESSION_ID = 'cc-label-sess-1'
      } -ScriptArgs @('--scene', 'review.l1', '--label', 'Review: auth guard', '--cwd', $RepoA, '--prompt', 'Claude Code label')
      $ccLblRunId = Extract-Header $ccLbl.Stdout 'run_id'
      $ccLblRec = ([System.IO.File]::ReadAllLines((Join-Path $titleAuditDir 'audit.jsonl'), $utf8NoBom) | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object { $_.run_id -eq $ccLblRunId } | Select-Object -First 1)
      Assert-Eq "$($ccLblRec.caller)" 'claude-code' 'Claude Code run keeps claude-code caller'
      Assert-Eq "$($ccLblRec.label)" 'Review: auth guard' 'Claude Code run records --label'
      Assert-Eq "$($ccLblRec.antigravity_conversation_title)" '' 'Claude Code run leaves antigravity_conversation_title empty'
    }
  } finally {
    if (-not $lsProc.HasExited) { try { $lsProc.Kill(); [void]$lsProc.WaitForExit(3000) } catch {} }
    try { [void]$lsErrTask.Wait(1000) } catch {}
    $lsProc.Dispose()
  }

  # 14. Claude Code session title capture (ai-title, custom-title precedence, mid-run append, sanitization, --show, --grep, --recent --json)
  $ccTitleAudit = Join-Path $TmpRoot 'audit-cc-title'
  $ccCfg = Join-Path $TmpRoot 'claude-cfg'
  $ccProjA = Join-Path $ccCfg 'projects\project-alpha'
  $ccProjB = Join-Path $ccCfg 'projects\project-beta'
  [void](New-Item -ItemType Directory -Path $ccProjA -Force)
  [void](New-Item -ItemType Directory -Path $ccProjB -Force)

  # 14a. Transcript with only ai-title: captured in both active record and final ledger
  $ccSidAi = '11111111-1111-4111-8111-111111111111'
  [System.IO.File]::WriteAllText(
    (Join-Path $ccProjA "$ccSidAi.jsonl"),
    ("{`"type`":`"user`",`"message`":`"hello`"}`n{`"type`":`"ai-title`",`"aiTitle`":`"Auto Generated Claude Title`",`"sessionId`":`"$ccSidAi`"}`n"),
    $utf8NoBom
  )
  $ccAiGate = Join-Path $TmpRoot 'cc-ai.gate'
  $ccAiPsi = New-Object System.Diagnostics.ProcessStartInfo
  $ccAiPsi.FileName = $PsExe
  $ccAiPsi.WorkingDirectory = $TmpRoot
  $ccAiPsi.UseShellExecute = $false
  $ccAiPsi.CreateNoWindow = $true
  $ccAiPsi.RedirectStandardOutput = $true
  $ccAiPsi.RedirectStandardError = $true
  $ccAiPsi.StandardOutputEncoding = $utf8NoBom
  $ccAiPsi.StandardErrorEncoding = $utf8NoBom
  $ccAiPsi.EnvironmentVariables['PATH'] = "$FakeBin;$($env:PATH)"
  $ccAiPsi.EnvironmentVariables['TMPDIR'] = $RunTmp
  $ccAiPsi.EnvironmentVariables['CODEX_WORKER_CONFIG'] = ''
  $ccAiPsi.EnvironmentVariables['CODEX_WORKER_ACTIVE'] = '0'
  foreach ($ck in @('ANTIGRAVITY_AGENT', 'ANTIGRAVITY_CONVERSATION_ID', 'ANTIGRAVITY_TRAJECTORY_ID', 'ANTIGRAVITY_PROJECT_ID', 'ANTIGRAVITY_LS_ADDRESS', 'ANTIGRAVITY_CSRF_TOKEN')) {
    $ccAiPsi.EnvironmentVariables.Remove($ck)
  }
  $ccAiPsi.EnvironmentVariables['CODEX_WORKER_AUDIT'] = 'full'
  $ccAiPsi.EnvironmentVariables['CODEX_WORKER_AUDIT_DIR'] = $ccTitleAudit
  $ccAiPsi.EnvironmentVariables['CLAUDECODE'] = '1'
  $ccAiPsi.EnvironmentVariables['CLAUDE_CODE_SESSION_ID'] = $ccSidAi
  $ccAiPsi.EnvironmentVariables['CLAUDE_CONFIG_DIR'] = $ccCfg
  $ccAiPsi.EnvironmentVariables['MOCK_CODEX_GATE_FILE'] = $ccAiGate
  $ccAiPsi.Arguments = (@('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $Wrapper, '--scene', 'plan', '--cwd', $RepoA, '--prompt', 'Claude AI title') | ForEach-Object { Quote-Arg $_ }) -join ' '
  $ccAiProc = [System.Diagnostics.Process]::Start($ccAiPsi)
  $ccAiOutTask = $ccAiProc.StandardOutput.ReadToEndAsync()
  $ccAiErrTask = $ccAiProc.StandardError.ReadToEndAsync()
  $ccActiveAi = ''
  try {
    $ccActDir = Join-Path $ccTitleAudit 'active'
    for ($w = 0; $w -lt 100 -and -not $ccActiveAi; $w++) {
      if (Test-Path -LiteralPath $ccActDir -PathType Container) {
        $jf = Get-ChildItem -LiteralPath $ccActDir -Filter '*.json' -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($jf) { try { $ccActiveAi = [System.IO.File]::ReadAllText($jf.FullName, $utf8NoBom) } catch {} }
      }
      if (-not $ccActiveAi) { Start-Sleep -Milliseconds 50 }
    }
    [System.IO.File]::WriteAllText($ccAiGate, 'go', $utf8NoBom)
    [void]$ccAiProc.WaitForExit(15000)
    $ccAiOut = $ccAiOutTask.GetAwaiter().GetResult()
    [void]$ccAiErrTask.GetAwaiter().GetResult()
    $ccAiRun = Extract-Header $ccAiOut 'run_id'
    Assert-Contains $ccActiveAi '"claude_session_title":"Auto Generated Claude Title"' 'active record captures Claude ai-title at start'
    $ccAiRec = ([System.IO.File]::ReadAllLines((Join-Path $ccTitleAudit 'audit.jsonl'), $utf8NoBom) | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object { $_.run_id -eq $ccAiRun } | Select-Object -First 1)
    Assert-Eq "$($ccAiRec.claude_session_title)" 'Auto Generated Claude Title' 'ledger record captures Claude ai-title'
  } finally {
    if (-not $ccAiProc.HasExited) { try { $ccAiProc.Kill() } catch {} }
    $ccAiProc.Dispose()
  }

  # 14b. custom-title wins over ai-title; mismatched sessionId is ignored; malformed lines skipped
  $ccSidCust = '22222222-2222-4222-8222-222222222222'
  $custLines = @(
    '{not valid json at all',
    "{`"type`":`"ai-title`",`"aiTitle`":`"Initial AI Title`",`"sessionId`":`"$ccSidCust`"}",
    "{`"type`":`"custom-title`",`"customTitle`":`"Renamed User Title`",`"sessionId`":`"$ccSidCust`"}",
    '{"type":"custom-title","customTitle":"Other Session Title","sessionId":"99999999-9999-4999-8999-999999999999"}',
    "{`"type`":`"ai-title`",`"aiTitle`":`"Later AI Title`",`"sessionId`":`"$ccSidCust`"}"
  ) -join "`n"
  [System.IO.File]::WriteAllText((Join-Path $ccProjA "$ccSidCust.jsonl"), ($custLines + "`n"), $utf8NoBom)
  $ccCust = Invoke-Script -ScriptPath $Wrapper -EnvOverrides @{
    PATH                   = "$FakeBin;$($env:PATH)"
    TMPDIR                 = $RunTmp
    CODEX_WORKER_AUDIT     = 'full'
    CODEX_WORKER_AUDIT_DIR = $ccTitleAudit
    CLAUDECODE             = '1'
    CLAUDE_CODE_SESSION_ID = $ccSidCust
    CLAUDE_CONFIG_DIR      = $ccCfg
  } -ScriptArgs @('--scene', 'backend', '--cwd', $RepoA, '--prompt', 'Claude custom title')
  Assert-Eq "$($ccCust.ExitCode)" '0' 'Claude custom title run exits 0'
  $ccCustRun = Extract-Header $ccCust.Stdout 'run_id'
  $ccCustRec = ([System.IO.File]::ReadAllLines((Join-Path $ccTitleAudit 'audit.jsonl'), $utf8NoBom) | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object { $_.run_id -eq $ccCustRun } | Select-Object -First 1)
  Assert-Eq "$($ccCustRec.claude_session_title)" 'Renamed User Title' 'custom-title wins over ai-title and ignores mismatched sessionId'

  # 14c. Title appended between start and finish is captured on ledger write
  $ccSidLate = '33333333-3333-4333-8333-333333333333'
  $ccLateTranscript = Join-Path $ccProjA "$ccSidLate.jsonl"
  [System.IO.File]::WriteAllText($ccLateTranscript, "{`"type`":`"user`",`"message`":`"first turn`"}`n", $utf8NoBom)
  $ccLateGate = Join-Path $TmpRoot 'cc-late.gate'
  $ccLatePsi = New-Object System.Diagnostics.ProcessStartInfo
  $ccLatePsi.FileName = $PsExe
  $ccLatePsi.WorkingDirectory = $TmpRoot
  $ccLatePsi.UseShellExecute = $false
  $ccLatePsi.CreateNoWindow = $true
  $ccLatePsi.RedirectStandardOutput = $true
  $ccLatePsi.RedirectStandardError = $true
  $ccLatePsi.StandardOutputEncoding = $utf8NoBom
  $ccLatePsi.StandardErrorEncoding = $utf8NoBom
  $ccLatePsi.EnvironmentVariables['PATH'] = "$FakeBin;$($env:PATH)"
  $ccLatePsi.EnvironmentVariables['TMPDIR'] = $RunTmp
  $ccLatePsi.EnvironmentVariables['CODEX_WORKER_CONFIG'] = ''
  $ccLatePsi.EnvironmentVariables['CODEX_WORKER_ACTIVE'] = '0'
  foreach ($ck in @('ANTIGRAVITY_AGENT', 'ANTIGRAVITY_CONVERSATION_ID', 'ANTIGRAVITY_TRAJECTORY_ID', 'ANTIGRAVITY_PROJECT_ID', 'ANTIGRAVITY_LS_ADDRESS', 'ANTIGRAVITY_CSRF_TOKEN')) {
    $ccLatePsi.EnvironmentVariables.Remove($ck)
  }
  $ccLatePsi.EnvironmentVariables['CODEX_WORKER_AUDIT'] = 'full'
  $ccLatePsi.EnvironmentVariables['CODEX_WORKER_AUDIT_DIR'] = $ccTitleAudit
  $ccLatePsi.EnvironmentVariables['CLAUDECODE'] = '1'
  $ccLatePsi.EnvironmentVariables['CLAUDE_CODE_SESSION_ID'] = $ccSidLate
  $ccLatePsi.EnvironmentVariables['CLAUDE_CONFIG_DIR'] = $ccCfg
  $ccLatePsi.EnvironmentVariables['MOCK_CODEX_GATE_FILE'] = $ccLateGate
  $ccLatePsi.Arguments = (@('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $Wrapper, '--scene', 'review.l1', '--cwd', $RepoA, '--prompt', 'Claude late title') | ForEach-Object { Quote-Arg $_ }) -join ' '
  $ccLateProc = [System.Diagnostics.Process]::Start($ccLatePsi)
  $ccLateOutTask = $ccLateProc.StandardOutput.ReadToEndAsync()
  $ccLateErrTask = $ccLateProc.StandardError.ReadToEndAsync()
  $ccActiveLate = ''
  try {
    $ccActDir = Join-Path $ccTitleAudit 'active'
    for ($w = 0; $w -lt 100 -and -not $ccActiveLate; $w++) {
      if (Test-Path -LiteralPath $ccActDir -PathType Container) {
        $jf = Get-ChildItem -LiteralPath $ccActDir -Filter '*.json' -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($jf) { try { $ccActiveLate = [System.IO.File]::ReadAllText($jf.FullName, $utf8NoBom) } catch {} }
      }
      if (-not $ccActiveLate) { Start-Sleep -Milliseconds 50 }
    }
    [System.IO.File]::AppendAllText($ccLateTranscript, "{`"type`":`"ai-title`",`"aiTitle`":`"Late Generated Title`",`"sessionId`":`"$ccSidLate`"}`n", $utf8NoBom)
    [System.IO.File]::WriteAllText($ccLateGate, 'go', $utf8NoBom)
    [void]$ccLateProc.WaitForExit(15000)
    $ccLateOut = $ccLateOutTask.GetAwaiter().GetResult()
    [void]$ccLateErrTask.GetAwaiter().GetResult()
    $ccLateRun = Extract-Header $ccLateOut 'run_id'
    Assert-Contains $ccActiveLate '"claude_session_title":""' 'active record has empty title before transcript title is written'
    $ccLateRec = ([System.IO.File]::ReadAllLines((Join-Path $ccTitleAudit 'audit.jsonl'), $utf8NoBom) | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object { $_.run_id -eq $ccLateRun } | Select-Object -First 1)
    Assert-Eq "$($ccLateRec.claude_session_title)" 'Late Generated Title' 'final ledger picks up title appended during run'
  } finally {
    if (-not $ccLateProc.HasExited) { try { $ccLateProc.Kill() } catch {} }
    $ccLateProc.Dispose()
  }

  # 14d. Non-UUID id, missing file, control chars & >120 chars sanitization
  $ccSidBad = 'not-a-uuid'
  [System.IO.File]::WriteAllText((Join-Path $ccProjA "$ccSidBad.jsonl"), "{`"type`":`"ai-title`",`"aiTitle`":`"Should Not Read`",`"sessionId`":`"$ccSidBad`"}`n", $utf8NoBom)
  $ccBadSid = Invoke-Script -ScriptPath $Wrapper -EnvOverrides @{
    PATH = "$FakeBin;$($env:PATH)"; TMPDIR = $RunTmp; CODEX_WORKER_AUDIT = 'full'; CODEX_WORKER_AUDIT_DIR = $ccTitleAudit
    CLAUDECODE = '1'; CLAUDE_CODE_SESSION_ID = $ccSidBad; CLAUDE_CONFIG_DIR = $ccCfg
  } -ScriptArgs @('--scene', 'review.l1', '--cwd', $RepoA, '--prompt', 'Non-UUID session')
  $ccBadSidRun = Extract-Header $ccBadSid.Stdout 'run_id'
  $ccBadSidRec = ([System.IO.File]::ReadAllLines((Join-Path $ccTitleAudit 'audit.jsonl'), $utf8NoBom) | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object { $_.run_id -eq $ccBadSidRun } | Select-Object -First 1)
  Assert-Eq "$($ccBadSidRec.claude_session_title)" '' 'non-UUID CLAUDE_CODE_SESSION_ID skips lookup'

  $ccSidMiss = '44444444-4444-4444-8444-444444444444'
  $ccMiss = Invoke-Script -ScriptPath $Wrapper -EnvOverrides @{
    PATH = "$FakeBin;$($env:PATH)"; TMPDIR = $RunTmp; CODEX_WORKER_AUDIT = 'full'; CODEX_WORKER_AUDIT_DIR = $ccTitleAudit
    CLAUDECODE = '1'; CLAUDE_CODE_SESSION_ID = $ccSidMiss; CLAUDE_CONFIG_DIR = $ccCfg
  } -ScriptArgs @('--scene', 'review.l1', '--cwd', $RepoA, '--prompt', 'Missing transcript')
  $ccMissRun = Extract-Header $ccMiss.Stdout 'run_id'
  $ccMissRec = ([System.IO.File]::ReadAllLines((Join-Path $ccTitleAudit 'audit.jsonl'), $utf8NoBom) | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object { $_.run_id -eq $ccMissRun } | Select-Object -First 1)
  Assert-Eq "$($ccMissRec.claude_session_title)" '' 'missing transcript fails open with empty title'

  $ccSidLong = '55555555-5555-4555-8555-555555555555'
  $longRaw = "Line1\n\tLine2 " + ('x' * 140)
  [System.IO.File]::WriteAllText((Join-Path $ccProjA "$ccSidLong.jsonl"), "{`"type`":`"custom-title`",`"customTitle`":`"$longRaw`",`"sessionId`":`"$ccSidLong`"}`n", $utf8NoBom)
  $ccLong = Invoke-Script -ScriptPath $Wrapper -EnvOverrides @{
    PATH = "$FakeBin;$($env:PATH)"; TMPDIR = $RunTmp; CODEX_WORKER_AUDIT = 'full'; CODEX_WORKER_AUDIT_DIR = $ccTitleAudit
    CLAUDECODE = '1'; CLAUDE_CODE_SESSION_ID = $ccSidLong; CLAUDE_CONFIG_DIR = $ccCfg
  } -ScriptArgs @('--scene', 'review.l1', '--cwd', $RepoA, '--prompt', 'Long control title')
  $ccLongRun = Extract-Header $ccLong.Stdout 'run_id'
  $ccLongRec = ([System.IO.File]::ReadAllLines((Join-Path $ccTitleAudit 'audit.jsonl'), $utf8NoBom) | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object { $_.run_id -eq $ccLongRun } | Select-Object -First 1)
  Assert-Contains ([string]$ccLongRec.claude_session_title) 'Line1 Line2 ' 'control chars in claude_session_title are collapsed to single line'
  Assert-Eq "$(([string]$ccLongRec.claude_session_title).Length)" '120' 'overlong claude_session_title is truncated to 120 chars'

  # 14e. --show prints cc_title, --grep matches it, --recent --json passes it through
  $showCcCust = Invoke-Script -ScriptPath $Auditor -ScriptArgs @('--dir', $ccTitleAudit, '--show', $ccCustRun)
  Assert-Contains $showCcCust.Stdout 'cc_title       : Renamed User Title' '--show prints cc_title'
  $grepCcTitle = Invoke-Script -ScriptPath $Auditor -ScriptArgs @('--dir', $ccTitleAudit, '--recent', '10', '--grep', 'renamed user title', '--json')
  Assert-Contains $grepCcTitle.Stdout $ccCustRun '--grep matches claude_session_title case-insensitively'
  Assert-Contains $grepCcTitle.Stdout '"claude_session_title":"Renamed User Title"' '--recent --json preserves claude_session_title'

  Write-Output "Passed: $($script:Pass), Failed: $($script:Fail)"
  if ($script:Fail -gt 0) { exit 1 }
} finally {
  if (Test-Path -LiteralPath $TmpRoot) {
    Remove-Item -LiteralPath $TmpRoot -Recurse -Force -ErrorAction SilentlyContinue
  }
}
