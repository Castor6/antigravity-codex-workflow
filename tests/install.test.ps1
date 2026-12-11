#Requires -Version 5.1
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Offline test suite for install.ps1.
# Compatible with Windows PowerShell 5.1 and PowerShell 7+.

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$RootDir = (Resolve-Path (Join-Path $PSScriptRoot '..')).ProviderPath
$Installer = Join-Path $RootDir 'install.ps1'
$PsExe = if ($PSVersionTable.PSEdition -eq 'Core') { 'pwsh.exe' } else { 'powershell.exe' }

$TmpBase = [System.IO.Path]::GetTempPath().TrimEnd('\')
$TmpRoot = Join-Path $TmpBase ('acw-ps-install-test.' + [System.Guid]::NewGuid().ToString('N').Substring(0, 8))
[void](New-Item -ItemType Directory -Path $TmpRoot -Force)

$FakeHome = Join-Path $TmpRoot 'home'
$FakeConfigDir = Join-Path $FakeHome '.codex-worker'
[void](New-Item -ItemType Directory -Path $FakeConfigDir -Force)
[System.IO.File]::WriteAllText((Join-Path $FakeConfigDir 'config.toml'), "[default]`nmodel = `"user-pinned`"`n", $utf8NoBom)
[System.IO.File]::WriteAllText((Join-Path $FakeConfigDir 'audit.jsonl'), "{`"run_id`":`"existing`"}`n", $utf8NoBom)

$script:Pass = 0
$script:Fail = 0

function Assert-Eq {
  param([string]$Actual, [string]$Expected, [string]$Label)
  if ($Actual -ceq $Expected) {
    $script:Pass++
  } else {
    [Console]::Error.WriteLine("FAIL: $Label (expected '$Expected', got '$Actual')")
    $script:Fail++
  }
}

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

function Assert-PathExists {
  param([string]$PathValue, [string]$Label)
  if (Test-Path -LiteralPath $PathValue) {
    $script:Pass++
  } else {
    [Console]::Error.WriteLine("FAIL: $Label (expected path to exist: $PathValue)")
    $script:Fail++
  }
}

function Assert-PathMissing {
  param([string]$PathValue, [string]$Label)
  if (-not (Test-Path -LiteralPath $PathValue)) {
    $script:Pass++
  } else {
    [Console]::Error.WriteLine("FAIL: $Label (expected path not to exist: $PathValue)")
    $script:Fail++
  }
}

function Invoke-Installer {
  param([string[]]$InstallerArgs)
  $psi = New-Object System.Diagnostics.ProcessStartInfo
  $psi.FileName = $PsExe
  $psi.WorkingDirectory = $TmpRoot
  $psi.UseShellExecute = $false
  $psi.CreateNoWindow = $true
  $psi.RedirectStandardOutput = $true
  $psi.RedirectStandardError = $true
  $psi.StandardOutputEncoding = $utf8NoBom
  $psi.StandardErrorEncoding = $utf8NoBom

  # Redirect HOME / USERPROFILE to the isolated test directory.
  $psi.EnvironmentVariables['USERPROFILE'] = $FakeHome
  $psi.EnvironmentVariables['HOME'] = $FakeHome
  $psi.EnvironmentVariables['TMP'] = $TmpRoot
  $psi.EnvironmentVariables['TEMP'] = $TmpRoot
  foreach ($k in @('ACW_REPO','ACW_REF','ACW_TARGET','ACW_SOURCE','ACW_ARCHIVE','ACW_PLUGIN','ACW_SKILL_ONLY','ACW_LINK','ACW_SKIP_TESTS','ACW_FORCE','ACW_UNINSTALL','ANTIGRAVITY_CSRF_TOKEN','ANTIGRAVITY_LS_ADDRESS')) {
    $psi.EnvironmentVariables[$k] = ''
  }

  $argParts = New-Object System.Collections.Generic.List[string]
  foreach ($a in @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $Installer)) {
    $argParts.Add(('"' + $a.Replace('"', '\"') + '"'))
  }
  foreach ($a in $InstallerArgs) {
    $argParts.Add(('"' + $a.Replace('"', '\"') + '"'))
  }
  $psi.Arguments = ($argParts -join ' ')

  $proc = [System.Diagnostics.Process]::Start($psi)
  $stdoutTask = $proc.StandardOutput.ReadToEndAsync()
  $stderrTask = $proc.StandardError.ReadToEndAsync()
  $proc.WaitForExit()
  $out = $stdoutTask.GetAwaiter().GetResult()
  $err = $stderrTask.GetAwaiter().GetResult()
  return [pscustomobject]@{
    ExitCode = $proc.ExitCode
    Stdout = $out
    Stderr = $err
    Combined = ($out + $err)
  }
}

try {
  # Build GitHub-style zip archives containing the Antigravity plugin files, skill, and offline wrapper tests.
  $archiveStageParent = Join-Path $TmpRoot 'archive-stage'
  $archiveStage = Join-Path $archiveStageParent 'codex-worker-main'
  [void](New-Item -ItemType Directory -Path (Join-Path $archiveStage '.antigravity-plugin') -Force)
  [void](New-Item -ItemType Directory -Path (Join-Path $archiveStage '.claude-plugin') -Force)
  [void](New-Item -ItemType Directory -Path (Join-Path $archiveStage 'assets') -Force)
  [void](New-Item -ItemType Directory -Path (Join-Path $archiveStage 'scripts') -Force)
  [void](New-Item -ItemType Directory -Path (Join-Path $archiveStage 'skills') -Force)
  [void](New-Item -ItemType Directory -Path (Join-Path $archiveStage 'tests') -Force)
  Copy-Item -LiteralPath (Join-Path $RootDir '.antigravity-plugin\plugin.json') -Destination (Join-Path $archiveStage '.antigravity-plugin\plugin.json') -Force
  Copy-Item -LiteralPath (Join-Path $RootDir '.claude-plugin\plugin.json') -Destination (Join-Path $archiveStage '.claude-plugin\plugin.json') -Force
  Copy-Item -LiteralPath (Join-Path $RootDir 'mcp_config.json') -Destination (Join-Path $archiveStage 'mcp_config.json') -Force
  Copy-Item -LiteralPath (Join-Path $RootDir 'README.md') -Destination (Join-Path $archiveStage 'README.md') -Force
  Copy-Item -LiteralPath (Join-Path $RootDir 'assets\logo.svg') -Destination (Join-Path $archiveStage 'assets\logo.svg') -Force
  Copy-Item -LiteralPath (Join-Path $RootDir 'scripts\mcp-server.mjs') -Destination (Join-Path $archiveStage 'scripts\mcp-server.mjs') -Force
  Copy-Item -LiteralPath (Join-Path $RootDir 'scripts\audit-app.html') -Destination (Join-Path $archiveStage 'scripts\audit-app.html') -Force
  Copy-Item -LiteralPath (Join-Path $RootDir 'skills\codex-worker') -Destination (Join-Path $archiveStage 'skills\codex-worker') -Recurse -Force
  Copy-Item -LiteralPath (Join-Path $RootDir 'tests\run_codex.test.ps1') -Destination (Join-Path $archiveStage 'tests\run_codex.test.ps1') -Force
  Copy-Item -LiteralPath (Join-Path $RootDir 'tests\audit_codex.test.ps1') -Destination (Join-Path $archiveStage 'tests\audit_codex.test.ps1') -Force
  Copy-Item -LiteralPath (Join-Path $RootDir 'tests\fixtures') -Destination (Join-Path $archiveStage 'tests\fixtures') -Recurse -Force

  $archiveV1 = Join-Path $TmpRoot 'repo-v1.zip'
  Compress-Archive -Path $archiveStage -DestinationPath $archiveV1 -Force

  [System.IO.File]::WriteAllText((Join-Path $archiveStage 'skills\codex-worker\VERSION.txt'), "v2-marker`n", $utf8NoBom)
  $archiveV2 = Join-Path $TmpRoot 'repo-v2.zip'
  Compress-Archive -Path $archiveStage -DestinationPath $archiveV2 -Force

  # Build a mock source repo whose offline self-test fails.
  $failSrc = Join-Path $TmpRoot 'fail-src'
  [void](New-Item -ItemType Directory -Path (Join-Path $failSrc 'skills\codex-worker\scripts') -Force)
  [void](New-Item -ItemType Directory -Path (Join-Path $failSrc 'tests') -Force)
  [System.IO.File]::WriteAllText((Join-Path $failSrc 'skills\codex-worker\SKILL.md'), "---`nname: codex-worker`n---`n", $utf8NoBom)
  [System.IO.File]::WriteAllText((Join-Path $failSrc 'tests\run_codex.test.ps1'), "[Console]::Error.WriteLine('simulated test failure'); exit 1`n", $utf8NoBom)

  # 1. --help exits 0 and prints usage
  $res = Invoke-Installer @('--help')
  Assert-Eq "$($res.ExitCode)" '0' 'help exits 0'
  Assert-Contains $res.Combined 'Usage: install.ps1 [OPTIONS]' 'help prints usage'

  # 2. Fresh archive install defaults to Antigravity plugin target (with real offline self-test enabled)
  $defaultTarget = Join-Path $FakeHome '.gemini\config\plugins\codex-worker'
  $res = Invoke-Installer @('--archive', $archiveV1)
  Assert-Eq "$($res.ExitCode)" '0' 'fresh archive install exits 0'
  Assert-Contains $res.Combined 'Running offline self-test...' 'fresh install runs offline self-test'
  Assert-Contains $res.Combined "Installed: $defaultTarget" 'fresh install targets ~/.gemini/config/plugins/codex-worker'
  Assert-PathExists (Join-Path $defaultTarget '.antigravity-plugin\plugin.json') 'Antigravity plugin.json installed'
  Assert-PathExists (Join-Path $defaultTarget 'mcp_config.json') 'mcp_config.json installed'
  Assert-PathExists (Join-Path $defaultTarget 'README.md') 'README.md installed'
  Assert-PathExists (Join-Path $defaultTarget 'assets\logo.svg') 'logo.svg installed'
  Assert-PathExists (Join-Path $defaultTarget 'scripts\mcp-server.mjs') 'mcp-server.mjs installed'
  Assert-PathExists (Join-Path $defaultTarget 'scripts\audit-app.html') 'audit-app.html installed'
  Assert-PathExists (Join-Path $defaultTarget 'skills\codex-worker\SKILL.md') 'plugin SKILL.md installed'
  Assert-PathExists (Join-Path $defaultTarget 'skills\codex-worker\scripts\run_codex.ps1') 'plugin run_codex.ps1 installed'
  Assert-PathExists (Join-Path $defaultTarget 'skills\codex-worker\scripts\audit_codex.ps1') 'plugin audit_codex.ps1 installed'
  Assert-PathExists (Join-Path $defaultTarget '.codex-worker-install.json') 'install metadata written'
  Assert-Contains ([System.IO.File]::ReadAllText((Join-Path $defaultTarget '.codex-worker-install.json'), $utf8NoBom)) '"mode": "plugin"' 'plugin marker records plugin mode'
  Assert-PathMissing (Join-Path $defaultTarget '.claude-plugin') 'plugin install excludes .claude-plugin'
  Assert-PathMissing (Join-Path $defaultTarget 'tests') 'plugin install excludes tests'
  Assert-PathMissing (Join-Path $FakeHome '.agents') 'never creates ~/.agents'

  # 3. Managed plugin update without --force replaces files cleanly and leaves no leftovers
  $res = Invoke-Installer @('--archive', $archiveV2, '--skip-tests')
  Assert-Eq "$($res.ExitCode)" '0' 'managed update exits 0'
  Assert-Contains $res.Combined "Updated: $defaultTarget" 'second install reports update'
  Assert-Contains $res.Combined 'codex-worker_audit' 'plugin update prints MCP refresh note'
  Assert-PathExists (Join-Path $defaultTarget 'skills\codex-worker\VERSION.txt') 'updated file present'
  $leftovers = @(Get-ChildItem -LiteralPath (Join-Path $FakeHome '.gemini\config\plugins') -Force -Filter '.codex-worker.*')
  Assert-Eq "$($leftovers.Count)" '0' 'no leftover staging or backup directories'

  # 4. Uninstall managed plugin preserves ~/.codex-worker/config.toml
  $res = Invoke-Installer @('--uninstall')
  Assert-Eq "$($res.ExitCode)" '0' 'uninstall exits 0'
  Assert-Contains $res.Combined "Uninstalled: $defaultTarget" 'uninstall removes managed plugin dir'
  Assert-PathMissing $defaultTarget 'target directory removed'
  Assert-PathExists (Join-Path $FakeConfigDir 'config.toml') 'user config.toml preserved on uninstall'
  Assert-PathExists (Join-Path $FakeConfigDir 'audit.jsonl') 'user audit.jsonl preserved on uninstall'

  # 5. Idempotent uninstall on missing target exits 0
  $res = Invoke-Installer @('--uninstall')
  Assert-Eq "$($res.ExitCode)" '0' 'idempotent uninstall exits 0'
  Assert-Contains $res.Combined 'Nothing to uninstall' 'idempotent uninstall message'

  # 5b. --skill-only installs standalone skill into ~/.gemini/config/skills/codex-worker
  $skillDefaultTarget = Join-Path $FakeHome '.gemini\config\skills\codex-worker'
  $res = Invoke-Installer @('--skill-only', '--archive', $archiveV1, '--skip-tests')
  Assert-Eq "$($res.ExitCode)" '0' '--skill-only exits 0'
  Assert-Contains $res.Combined "Installed: $skillDefaultTarget" '--skill-only targets ~/.gemini/config/skills/codex-worker'
  Assert-PathExists (Join-Path $skillDefaultTarget 'SKILL.md') 'standalone SKILL.md installed'
  Assert-PathMissing (Join-Path $skillDefaultTarget 'mcp_config.json') 'standalone skill excludes mcp_config.json'
  Assert-Contains ([System.IO.File]::ReadAllText((Join-Path $skillDefaultTarget '.codex-worker-install.json'), $utf8NoBom)) '"mode": "skill"' 'skill marker records skill mode'
  $res = Invoke-Installer @('--skill-only', '--uninstall')
  Assert-Eq "$($res.ExitCode)" '0' '--skill-only --uninstall exits 0'
  Assert-PathMissing $skillDefaultTarget 'standalone skill dir removed'

  # 5c. --plugin with custom --target installs plugin layout there
  $customPluginTarget = Join-Path $TmpRoot 'custom-plugin\codex-worker'
  $res = Invoke-Installer @('--plugin', '--target', $customPluginTarget, '--archive', $archiveV1, '--skip-tests')
  Assert-Eq "$($res.ExitCode)" '0' '--plugin --target exits 0'
  Assert-PathExists (Join-Path $customPluginTarget '.antigravity-plugin\plugin.json') 'custom plugin target has plugin.json'
  Assert-PathExists (Join-Path $customPluginTarget 'skills\codex-worker\SKILL.md') 'custom plugin target has SKILL.md'

  # 6. Refuses to overwrite or uninstall an unmanaged directory without --force
  $unmanagedTarget = Join-Path $TmpRoot 'custom-target\codex-worker'
  [void](New-Item -ItemType Directory -Path $unmanagedTarget -Force)
  $customFile = Join-Path $unmanagedTarget 'custom.txt'
  [System.IO.File]::WriteAllText($customFile, "keep-me`n", $utf8NoBom)

  $res = Invoke-Installer @('--archive', $archiveV1, '--target', $unmanagedTarget, '--skip-tests')
  Assert-Eq "$($res.ExitCode)" '1' 'refuses overwriting unmanaged dir without --force'
  Assert-Contains $res.Combined 'non-managed directory' 'explains non-managed directory error'
  Assert-PathExists $customFile 'unmanaged files left untouched'

  $res = Invoke-Installer @('--uninstall', '--target', $unmanagedTarget)
  Assert-Eq "$($res.ExitCode)" '1' 'refuses uninstalling unmanaged dir without --force'
  Assert-PathExists $customFile 'unmanaged files preserved on rejected uninstall'

  $res = Invoke-Installer @('--archive', $archiveV1, '--target', $unmanagedTarget, '--skip-tests', '--force')
  Assert-Eq "$($res.ExitCode)" '0' '--force replaces unmanaged dir'
  Assert-Contains $res.Combined "Replaced: $unmanagedTarget" '--force reports Replaced'
  Assert-PathExists (Join-Path $unmanagedTarget 'SKILL.md') 'SKILL.md installed after --force'
  Assert-PathMissing $customFile 'old unmanaged file replaced'

  # 7. Failing offline self-test aborts before touching target
  $failTarget = Join-Path $TmpRoot 'fail-target\codex-worker'
  $res = Invoke-Installer @('--source', $failSrc, '--target', $failTarget)
  Assert-Eq "$($res.ExitCode)" '1' 'failing self-test aborts install'
  Assert-Contains $res.Combined 'offline self-test failed' 'prints self-test failure message'
  Assert-PathMissing $failTarget 'target untouched when self-test fails'

  # 8. --link mode creates a Junction in skill mode; rejected in plugin mode on Windows
  $localSrc = Join-Path $TmpRoot 'local-repo'
  [void](New-Item -ItemType Directory -Path (Join-Path $localSrc '.antigravity-plugin') -Force)
  [void](New-Item -ItemType Directory -Path (Join-Path $localSrc 'scripts') -Force)
  [void](New-Item -ItemType Directory -Path (Join-Path $localSrc 'skills') -Force)
  Copy-Item -LiteralPath (Join-Path $RootDir '.antigravity-plugin\plugin.json') -Destination (Join-Path $localSrc '.antigravity-plugin\plugin.json') -Force
  Copy-Item -LiteralPath (Join-Path $RootDir 'mcp_config.json') -Destination (Join-Path $localSrc 'mcp_config.json') -Force
  Copy-Item -LiteralPath (Join-Path $RootDir 'scripts\mcp-server.mjs') -Destination (Join-Path $localSrc 'scripts\mcp-server.mjs') -Force
  Copy-Item -LiteralPath (Join-Path $RootDir 'scripts\audit-app.html') -Destination (Join-Path $localSrc 'scripts\audit-app.html') -Force
  Copy-Item -LiteralPath (Join-Path $RootDir 'skills\codex-worker') -Destination (Join-Path $localSrc 'skills\codex-worker') -Recurse -Force
  $linkTarget = Join-Path $TmpRoot 'link-target\codex-worker'

  $res = Invoke-Installer @('--source', $localSrc, '--target', $linkTarget, '--link', '--skip-tests')
  Assert-Eq "$($res.ExitCode)" '0' 'link mode exits 0'
  Assert-Contains $res.Combined "Installed (junction): $linkTarget" 'link mode creates junction'
  Assert-PathMissing (Join-Path $localSrc 'skills\codex-worker\.codex-worker-install.json') 'link mode does not dirty source repo'

  $res = Invoke-Installer @('--source', $localSrc, '--target', $linkTarget, '--link', '--skip-tests')
  Assert-Eq "$($res.ExitCode)" '0' 'repeated link mode exits 0'
  Assert-Contains $res.Combined "Already linked: $linkTarget" 'repeated link mode is idempotent'

  $res = Invoke-Installer @('--uninstall', '--target', $linkTarget)
  Assert-Eq "$($res.ExitCode)" '0' 'uninstall junction exits 0'
  Assert-Contains $res.Combined "Uninstalled junction/symlink: $linkTarget" 'uninstall removes junction'
  Assert-PathMissing $linkTarget 'junction removed'
  Assert-PathExists (Join-Path $localSrc 'skills\codex-worker\SKILL.md') 'uninstalling junction preserves source repo files'

  $res = Invoke-Installer @('--plugin', '--source', $localSrc, '--link', '--skip-tests')
  Assert-Eq "$($res.ExitCode)" '2' 'plugin --link rejected on Windows'
  Assert-Contains $res.Combined 'ignores Windows junctions' 'explains Windows plugin junction limitation'

  # 9. Scriptblock / iex execution mode does not terminate the host shell
  $sbTarget = Join-Path $TmpRoot 'scriptblock-target\codex-worker'
  $sbCmd = "& ([scriptblock]::Create((Get-Content -LiteralPath '$Installer' -Raw))) --archive '$archiveV1' --target '$sbTarget' --skip-tests; Write-Output 'HOST_SURVIVED'"
  $psi = New-Object System.Diagnostics.ProcessStartInfo
  $psi.FileName = $PsExe
  $psi.WorkingDirectory = $TmpRoot
  $psi.UseShellExecute = $false
  $psi.CreateNoWindow = $true
  $psi.RedirectStandardOutput = $true
  $psi.RedirectStandardError = $true
  $psi.StandardOutputEncoding = $utf8NoBom
  $psi.StandardErrorEncoding = $utf8NoBom
  $psi.EnvironmentVariables['USERPROFILE'] = $FakeHome
  $psi.EnvironmentVariables['HOME'] = $FakeHome
  $psi.EnvironmentVariables['ANTIGRAVITY_CSRF_TOKEN'] = ''
  $psi.EnvironmentVariables['ANTIGRAVITY_LS_ADDRESS'] = ''
  $psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -Command `"$sbCmd`""
  $proc = [System.Diagnostics.Process]::Start($psi)
  $sbOut = $proc.StandardOutput.ReadToEnd() + $proc.StandardError.ReadToEnd()
  $proc.WaitForExit()
  Assert-Eq "$($proc.ExitCode)" '0' 'scriptblock execution exits 0'
  Assert-Contains $sbOut 'HOST_SURVIVED' 'scriptblock execution does not kill host shell'
  Assert-PathExists (Join-Path $sbTarget 'SKILL.md') 'scriptblock execution installed SKILL.md'

  # 10. Invalid flags and unsafe targets rejected with exit code 2
  $res = Invoke-Installer @('--plugin', '--skill-only', '--archive', $archiveV1, '--skip-tests')
  Assert-Eq "$($res.ExitCode)" '2' '--plugin and --skill-only rejected'

  $res = Invoke-Installer @('--archive', $archiveV1, '--skill-only', '--link', '--skip-tests')
  Assert-Eq "$($res.ExitCode)" '2' '--link with --archive rejected'

  $res = Invoke-Installer @('--target', $FakeHome, '--archive', $archiveV1, '--skip-tests')
  Assert-Eq "$($res.ExitCode)" '2' 'unsafe target HOME rejected'

  $res = Invoke-Installer @('--target', (Join-Path $FakeHome '.gemini\config\plugins'), '--archive', $archiveV1, '--skip-tests')
  Assert-Eq "$($res.ExitCode)" '2' 'unsafe target plugins root rejected'

  $res = Invoke-Installer @('--target', (Join-Path $FakeHome '.gemini\config\skills'), '--archive', $archiveV1, '--skip-tests')
  Assert-Eq "$($res.ExitCode)" '2' 'unsafe target skills root rejected'

  $res = Invoke-Installer @('--target', (Join-Path $FakeHome '.claude\skills'), '--archive', $archiveV1, '--skip-tests')
  Assert-Eq "$($res.ExitCode)" '2' 'unsafe target Claude Code skills root rejected'

  $res = Invoke-Installer @('--target', (Join-Path $localSrc 'skills\codex-worker'), '--source', $localSrc, '--skip-tests')
  Assert-Eq "$($res.ExitCode)" '2' 'target equal to source skill dir rejected'

  $res = Invoke-Installer @('--plugin', '--target', $localSrc, '--source', $localSrc, '--skip-tests')
  Assert-Eq "$($res.ExitCode)" '2' 'target equal to source repo dir rejected'

  $res = Invoke-Installer @('--repo', 'bad repo!', '--ref', 'main', '--skip-tests')
  Assert-Eq "$($res.ExitCode)" '2' 'invalid --repo rejected'

  $res = Invoke-Installer @('--ref', '../bad', '--skip-tests')
  Assert-Eq "$($res.ExitCode)" '2' 'invalid --ref rejected'
} finally {
  if (Test-Path -LiteralPath $TmpRoot) {
    Remove-Item -LiteralPath $TmpRoot -Recurse -Force -ErrorAction SilentlyContinue
  }
}

Write-Output "PASS: $($script:Pass), FAIL: $($script:Fail)"
if ($script:Fail -ne 0) { exit 1 }
