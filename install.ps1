#Requires -Version 5.1
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Installer and updater for `codex-worker` on Windows:
# - Default: Antigravity plugin (~/.gemini/config/plugins/codex-worker), bundling the skill and local MCP audit UI.
# - Skill-only (--skill-only or custom --target): standalone Agent Skill for Claude Code, Cursor, OpenCode, or
#   zero-Node setups without touching ~/.agents.
# Supports remote one-liner install (`irm ... | iex`) as well as local repo install/junction.
# Compatible with Windows PowerShell 5.1 and PowerShell 7+.

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
try {
  [Console]::InputEncoding = $utf8NoBom
  [Console]::OutputEncoding = $utf8NoBom
} catch {
  # Ignore if no console handle is attached.
}

$DefaultRepo = 'Castor6/codex-worker'
$DefaultRef = 'main'
$DefaultPluginTarget = Join-Path $HOME '.gemini\config\plugins\codex-worker'
$DefaultSkillTarget = Join-Path $HOME '.gemini\config\skills\codex-worker'
$MarkerFile = '.codex-worker-install.json'
# Keep this value unchanged across the repo rename: existing installs are recognized by it.
$MarkerManagedBy = 'antigravity-codex-workflow-installer'
$AbortSentinel = 'ACW_INSTALL_ABORT'

$script:Repo = if ($env:ACW_REPO) { $env:ACW_REPO } else { $DefaultRepo }
$script:RepoSet = $false
$script:Ref = if ($env:ACW_REF) { $env:ACW_REF } else { $DefaultRef }
$script:RefSet = $false
$script:Target = if ($env:ACW_TARGET) { $env:ACW_TARGET } else { '' }
$script:TargetSet = [bool]$script:Target
$script:SourceDir = if ($env:ACW_SOURCE) { $env:ACW_SOURCE } else { '' }
$script:ArchiveFile = if ($env:ACW_ARCHIVE) { $env:ACW_ARCHIVE } else { '' }
$script:PluginMode = ($env:ACW_PLUGIN -eq '1')
$script:SkillOnly = ($env:ACW_SKILL_ONLY -eq '1')
$script:LinkMode = ($env:ACW_LINK -eq '1')
$script:SkipTests = ($env:ACW_SKIP_TESTS -eq '1')
$script:Force = ($env:ACW_FORCE -eq '1')
$script:Uninstall = ($env:ACW_UNINSTALL -eq '1')

$script:TmpWorkDir = ''
$script:StagingDir = ''
$script:BackupDir = ''
$script:ExitCode = 0

function Show-Usage {
  @'
Usage: install.ps1 [OPTIONS]

Install, update, or uninstall `codex-worker`.
By default, installs the full Antigravity plugin (skill + local MCP audit UI) into
~/.gemini/config/plugins/codex-worker without touching ~/.agents.
Pass --skill-only (or a custom --target <dir>) to install only the standalone skill
with zero Node.js dependency.

Options:
  --plugin            Install as an Antigravity plugin (default when --target is omitted)
  --skill-only        Install only the standalone skill (default target: ~/.gemini/config/skills/codex-worker)
  --target <dir>      Install directory (implies --skill-only unless --plugin is also passed)
  --ref <git-ref>     Git branch, tag, or commit SHA to download (default: main)
  --repo <owner/repo> GitHub repository (default: Castor6/codex-worker)
  --source <dir>      Install from an existing local repository checkout
  --archive <file>    Install from a local .zip archive instead of downloading
  --link              Create a Windows directory junction to local skills/codex-worker
                      (skill mode + local source only; Antigravity ignores plugin junctions on Windows)
  --skip-tests        Skip running the offline self-test before installing
  --force             Overwrite or uninstall an existing non-managed target
  --uninstall         Remove the installed plugin/skill (keeps ~/.codex-worker/config.toml)
  -h, --help          Show this help

Examples:
  # Install or update the Antigravity plugin directly from GitHub (no git clone required)
  irm https://raw.githubusercontent.com/Castor6/codex-worker/main/install.ps1 | iex

  # Install only the standalone skill (e.g. without Node.js, or into another client)
  & ([scriptblock]::Create((irm https://raw.githubusercontent.com/Castor6/codex-worker/main/install.ps1))) --skill-only
  & ([scriptblock]::Create((irm https://raw.githubusercontent.com/Castor6/codex-worker/main/install.ps1))) --target ~/.claude/skills/codex-worker

  # Pin a specific tag or branch
  & ([scriptblock]::Create((irm https://raw.githubusercontent.com/Castor6/codex-worker/main/install.ps1))) --ref v1.0.0

  # Junction from a local clone for skill development
  powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 --skill-only --link

  # Uninstall
  & ([scriptblock]::Create((irm https://raw.githubusercontent.com/Castor6/codex-worker/main/install.ps1))) --uninstall
'@
}

function Invoke-Cleanup {
  if ($script:StagingDir -and (Test-Path -LiteralPath $script:StagingDir)) {
    try { Remove-Item -LiteralPath $script:StagingDir -Recurse -Force -ErrorAction SilentlyContinue } catch {}
  }
  if ($script:BackupDir -and (Test-Path -LiteralPath $script:BackupDir)) {
    try { Remove-Item -LiteralPath $script:BackupDir -Recurse -Force -ErrorAction SilentlyContinue } catch {}
  }
  if ($script:TmpWorkDir -and (Test-Path -LiteralPath $script:TmpWorkDir)) {
    try { Remove-Item -LiteralPath $script:TmpWorkDir -Recurse -Force -ErrorAction SilentlyContinue } catch {}
  }
}

function Fail-Install {
  param([string]$Message, [int]$Code = 1)
  [Console]::Error.WriteLine("error: $Message")
  $script:ExitCode = $Code
  throw $AbortSentinel
}

function Expand-HomePath {
  param([string]$PathValue)
  if ($PathValue -eq '~') { return $HOME }
  if ($PathValue.StartsWith('~/') -or $PathValue.StartsWith('~\')) {
    return (Join-Path $HOME $PathValue.Substring(2))
  }
  return $PathValue
}

function Normalize-PathString {
  param([string]$PathValue)
  $expanded = Expand-HomePath $PathValue
  $full = [System.IO.Path]::GetFullPath($expanded)
  $root = [System.IO.Path]::GetPathRoot($full)
  if ($full.Length -gt $root.Length) {
    $full = $full.TrimEnd('\', '/')
  }
  return $full
}

function Get-ReparseTarget {
  param([string]$PathValue)
  $item = Get-Item -LiteralPath $PathValue -Force -ErrorAction SilentlyContinue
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
  if (-not $linkTarget) { return '' }
  if ($linkTarget.StartsWith('\??\')) {
    $linkTarget = $linkTarget.Substring(4)
  }
  if (-not [System.IO.Path]::IsPathRooted($linkTarget)) {
    $parent = Split-Path -Path $PathValue -Parent
    $linkTarget = Join-Path $parent $linkTarget
  }
  return (Normalize-PathString $linkTarget)
}

function Test-IsReparsePoint {
  param([string]$PathValue)
  $item = Get-Item -LiteralPath $PathValue -Force -ErrorAction SilentlyContinue
  if ($null -eq $item) { return $false }
  return (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)
}

function Remove-ReparseSafe {
  param([string]$PathValue)
  # Use .NET Directory.Delete / File.Delete so PowerShell 5.1 never recurses into a junction target.
  $item = Get-Item -LiteralPath $PathValue -Force -ErrorAction SilentlyContinue
  if ($null -eq $item) { return }
  if (($item.Attributes -band [System.IO.FileAttributes]::Directory) -ne 0) {
    [System.IO.Directory]::Delete($PathValue, $false)
  } else {
    [System.IO.File]::Delete($PathValue)
  }
}

function Test-ManagedDir {
  param([string]$DirPath)
  $markerPath = Join-Path $DirPath $MarkerFile
  if (-not (Test-Path -LiteralPath $markerPath -PathType Leaf)) { return $false }
  try {
    $raw = [System.IO.File]::ReadAllText($markerPath, $utf8NoBom)
    $parsed = $raw | ConvertFrom-Json
    return ($parsed.managed_by -ceq $MarkerManagedBy)
  } catch {
    return $false
  }
}

function Test-CodexWorkerLink {
  param([string]$LinkPath)
  if (-not (Test-IsReparsePoint $LinkPath)) { return $false }
  $candidates = @(
    (Join-Path $LinkPath 'SKILL.md'),
    (Join-Path $LinkPath 'skills\codex-worker\SKILL.md')
  )
  foreach ($skillMd in $candidates) {
    if (-not (Test-Path -LiteralPath $skillMd -PathType Leaf)) { continue }
    try {
      $lines = [System.IO.File]::ReadAllLines($skillMd, $utf8NoBom)
      foreach ($line in $lines) {
        if ($line -match '^\s*name:\s*codex-worker\s*$') {
          return $true
        }
      }
    } catch {
      continue
    }
  }
  return $false
}

function Validate-TargetPath {
  param([string]$NormTarget)
  if (-not $NormTarget) {
    Fail-Install '--target must not be empty' 2
  }
  $root = [System.IO.Path]::GetPathRoot($NormTarget)
  $homeNorm = Normalize-PathString $HOME
  $forbidden = @(
    $root,
    $homeNorm,
    (Join-Path $homeNorm '.gemini'),
    (Join-Path $homeNorm '.gemini\config'),
    (Join-Path $homeNorm '.gemini\config\skills'),
    (Join-Path $homeNorm '.gemini\config\plugins'),
    (Join-Path $homeNorm '.claude'),
    (Join-Path $homeNorm '.claude\skills')
  )
  foreach ($bad in $forbidden) {
    if ($NormTarget.Equals($bad, [System.StringComparison]::OrdinalIgnoreCase)) {
      Fail-Install "refusing unsafe --target path: $NormTarget" 2
    }
  }
}

function Validate-Repo {
  param([string]$RepoValue)
  if ($RepoValue -notmatch '^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$') {
    Fail-Install "invalid --repo value '$RepoValue' (expected owner/repo)" 2
  }
}

function Validate-Ref {
  param([string]$RefValue)
  if (-not $RefValue -or $RefValue.StartsWith('-') -or $RefValue.StartsWith('/') -or
      $RefValue.Contains('..') -or ($RefValue -notmatch '^[A-Za-z0-9._/-]+$')) {
    Fail-Install "invalid --ref value '$RefValue'" 2
  }
}

function Escape-JsonString {
  param([string]$Value)
  if ($null -eq $Value) { return '' }
  $s = $Value.Replace('\', '\\').Replace('"', '\"')
  $s = $s.Replace("`r", '\r').Replace("`n", '\n').Replace("`t", '\t')
  return $s
}

function Find-RepoRootInDir {
  param([string]$BaseDir)
  if (Test-Path -LiteralPath (Join-Path $BaseDir 'skills\codex-worker\SKILL.md') -PathType Leaf) {
    return $BaseDir
  }
  $children = Get-ChildItem -LiteralPath $BaseDir -Directory -ErrorAction SilentlyContinue
  foreach ($child in $children) {
    if (Test-Path -LiteralPath (Join-Path $child.FullName 'skills\codex-worker\SKILL.md') -PathType Leaf) {
      return $child.FullName
    }
  }
  return $null
}

function New-TempDirPath {
  param([string]$Parent, [string]$Prefix)
  return (Join-Path $Parent ($Prefix + [System.Guid]::NewGuid().ToString('N').Substring(0, 8)))
}

function Invoke-InstallerMain {
  param([object[]]$CliArgs)

  # Parse CLI arguments (supports both --flag and -Flag styles).
  $i = 0
  while ($i -lt $CliArgs.Count) {
    $arg = [string]$CliArgs[$i]
    switch -CaseSensitive ($arg) {
      { $_ -eq '--plugin' -or $_ -eq '-Plugin' } {
        $script:PluginMode = $true
        $i += 1
      }
      { $_ -eq '--skill-only' -or $_ -eq '-SkillOnly' } {
        $script:SkillOnly = $true
        $i += 1
      }
      { $_ -eq '--target' -or $_ -eq '-Target' } {
        if ($i + 1 -ge $CliArgs.Count) { Fail-Install "missing value for $arg" 2 }
        $script:Target = [string]$CliArgs[$i + 1]
        $script:TargetSet = $true
        $i += 2
      }
      { $_ -eq '--ref' -or $_ -eq '-Ref' } {
        if ($i + 1 -ge $CliArgs.Count) { Fail-Install "missing value for $arg" 2 }
        $script:Ref = [string]$CliArgs[$i + 1]
        $script:RefSet = $true
        $i += 2
      }
      { $_ -eq '--repo' -or $_ -eq '-Repo' } {
        if ($i + 1 -ge $CliArgs.Count) { Fail-Install "missing value for $arg" 2 }
        $script:Repo = [string]$CliArgs[$i + 1]
        $script:RepoSet = $true
        $i += 2
      }
      { $_ -eq '--source' -or $_ -eq '-Source' } {
        if ($i + 1 -ge $CliArgs.Count) { Fail-Install "missing value for $arg" 2 }
        $script:SourceDir = [string]$CliArgs[$i + 1]
        $i += 2
      }
      { $_ -eq '--archive' -or $_ -eq '-Archive' } {
        if ($i + 1 -ge $CliArgs.Count) { Fail-Install "missing value for $arg" 2 }
        $script:ArchiveFile = [string]$CliArgs[$i + 1]
        $i += 2
      }
      { $_ -eq '--link' -or $_ -eq '-Link' } {
        $script:LinkMode = $true
        $i += 1
      }
      { $_ -eq '--skip-tests' -or $_ -eq '-SkipTests' } {
        $script:SkipTests = $true
        $i += 1
      }
      { $_ -eq '--force' -or $_ -eq '-Force' } {
        $script:Force = $true
        $i += 1
      }
      { $_ -eq '--uninstall' -or $_ -eq '-Uninstall' } {
        $script:Uninstall = $true
        $i += 1
      }
      { $_ -eq '-h' -or $_ -eq '--help' -or $_ -eq '-Help' } {
        Show-Usage
        return
      }
      default {
        Fail-Install "unknown argument: $arg (use --help for usage)" 2
      }
    }
  }

  if ($script:PluginMode -and $script:SkillOnly) {
    Fail-Install '--plugin and --skill-only are mutually exclusive' 2
  }

  $installMode = 'plugin'
  if ($script:SkillOnly) {
    $installMode = 'skill'
  } elseif ($script:TargetSet -and (-not $script:PluginMode)) {
    $installMode = 'skill'
  }

  if (-not $script:Target) {
    if ($script:TargetSet) {
      Fail-Install '--target must not be empty' 2
    }
    $script:Target = if ($installMode -eq 'plugin') { $DefaultPluginTarget } else { $DefaultSkillTarget }
  }
  $targetPath = Normalize-PathString $script:Target
  Validate-TargetPath $targetPath

  if ($script:Uninstall) {
    $existingItem = Get-Item -LiteralPath $targetPath -Force -ErrorAction SilentlyContinue
    if ($null -eq $existingItem) {
      Write-Output "Nothing to uninstall: $targetPath does not exist."
      return
    }

    if (Test-IsReparsePoint $targetPath) {
      if ((Test-CodexWorkerLink $targetPath) -or $script:Force) {
        Remove-ReparseSafe $targetPath
        Write-Output "Uninstalled junction/symlink: $targetPath"
        Write-Output 'User config preserved (if any): %USERPROFILE%\.codex-worker\config.toml'
        return
      }
      Fail-Install "target $targetPath is an unmanaged junction/symlink; inspect it or re-run with --force" 1
    }

    if ($existingItem.PSIsContainer) {
      if ((Test-ManagedDir $targetPath) -or $script:Force) {
        Remove-Item -LiteralPath $targetPath -Recurse -Force
        Write-Output "Uninstalled: $targetPath"
        Write-Output 'User config preserved (if any): %USERPROFILE%\.codex-worker\config.toml'
        return
      }
      Fail-Install "target $targetPath is an existing non-managed directory; back it up or re-run with --force" 1
    }

    if ($script:Force) {
      Remove-Item -LiteralPath $targetPath -Force
      Write-Output "Removed file: $targetPath"
      return
    }
    Fail-Install "target $targetPath exists and is not managed by this installer; re-run with --force to remove" 1
  }

  if ($script:SourceDir -and $script:ArchiveFile) {
    Fail-Install '--source and --archive are mutually exclusive' 2
  }

  # Auto-detect local repository checkout when executed as a file from a clone,
  # unless the caller explicitly asked for a remote --ref/--repo or --archive.
  $installSourceKind = 'remote'
  $localRepoRoot = ''

  if ($script:SourceDir) {
    $resolvedSrc = Normalize-PathString $script:SourceDir
    if (-not (Test-Path -LiteralPath $resolvedSrc -PathType Container)) {
      Fail-Install "--source directory does not exist: $resolvedSrc" 2
    }
    $localRepoRoot = (Resolve-Path -LiteralPath $resolvedSrc).ProviderPath
    $installSourceKind = 'local'
  } elseif ($script:ArchiveFile) {
    $resolvedArc = Normalize-PathString $script:ArchiveFile
    if (-not (Test-Path -LiteralPath $resolvedArc -PathType Leaf)) {
      Fail-Install "--archive file does not exist: $resolvedArc" 2
    }
    $script:ArchiveFile = $resolvedArc
    $installSourceKind = 'archive'
  } elseif ((-not $script:RefSet) -and (-not $script:RepoSet) -and $PSScriptRoot) {
    if (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'skills\codex-worker\SKILL.md') -PathType Leaf) {
      $localRepoRoot = (Resolve-Path -LiteralPath $PSScriptRoot).ProviderPath
      $installSourceKind = 'local'
    }
  }

  if ($script:LinkMode -and $installMode -eq 'plugin') {
    Fail-Install '--link is not supported for Antigravity plugins on Windows (Antigravity ignores Windows junctions under plugins/); omit --link to install a copy, or run "npm run sync:local -- --dev-html" inside audit-app/ for development' 2
  }

  if ($script:LinkMode -and $installSourceKind -ne 'local') {
    Fail-Install '--link requires a local repository checkout (run .\install.ps1 --skill-only --link from a clone or pass --source <dir>)' 2
  }

  if ($installSourceKind -eq 'remote') {
    Validate-Repo $script:Repo
    Validate-Ref $script:Ref
  }

  $repoRoot = ''
  if ($installSourceKind -eq 'local') {
    $repoRoot = $localRepoRoot
    if (-not (Test-Path -LiteralPath (Join-Path $repoRoot 'skills\codex-worker\SKILL.md') -PathType Leaf)) {
      Fail-Install "local source missing skills\codex-worker\SKILL.md: $repoRoot" 2
    }
  } else {
    $tmpBase = [System.IO.Path]::GetTempPath().TrimEnd('\')
    $script:TmpWorkDir = New-TempDirPath $tmpBase 'acw-install.'
    $extractDir = Join-Path $script:TmpWorkDir 'extract'
    [void](New-Item -ItemType Directory -Path $extractDir -Force)

    $zipPath = $script:ArchiveFile
    if ($installSourceKind -eq 'remote') {
      $archiveUrl = "https://github.com/$($script:Repo)/archive/$($script:Ref).zip"
      $zipPath = Join-Path $script:TmpWorkDir 'repo.zip'
      Write-Output "Downloading $($script:Repo)@$($script:Ref)..."
      $prevProgress = $ProgressPreference
      $ProgressPreference = 'SilentlyContinue'
      try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        Invoke-WebRequest -Uri $archiveUrl -OutFile $zipPath -UseBasicParsing
      } catch {
        Fail-Install "failed to download ${archiveUrl}: $($_.Exception.Message)" 1
      } finally {
        $ProgressPreference = $prevProgress
      }
    }

    $prevProgress = $ProgressPreference
    $ProgressPreference = 'SilentlyContinue'
    try {
      Expand-Archive -LiteralPath $zipPath -DestinationPath $extractDir -Force
    } catch {
      Fail-Install "failed to extract archive ${zipPath}: $($_.Exception.Message)" 1
    } finally {
      $ProgressPreference = $prevProgress
    }

    $repoRoot = Find-RepoRootInDir $extractDir
    if (-not $repoRoot) {
      Fail-Install 'archive does not contain skills\codex-worker\SKILL.md' 1
    }
  }

  $srcRepoReal = (Resolve-Path -LiteralPath $repoRoot).ProviderPath
  $srcSkillDir = (Resolve-Path -LiteralPath (Join-Path $repoRoot 'skills\codex-worker')).ProviderPath

  if ($installMode -eq 'plugin') {
    foreach ($reqRel in @('.antigravity-plugin\plugin.json', 'mcp_config.json', 'scripts\mcp-server.mjs', 'scripts\audit-app.html')) {
      if (-not (Test-Path -LiteralPath (Join-Path $repoRoot $reqRel) -PathType Leaf)) {
        Fail-Install "source is missing required Antigravity plugin file: $reqRel" 1
      }
    }
  }

  # Prevent installing directly over the source directory itself.
  $existingItem = Get-Item -LiteralPath $targetPath -Force -ErrorAction SilentlyContinue
  if ($null -ne $existingItem -and $existingItem.PSIsContainer -and (-not (Test-IsReparsePoint $targetPath))) {
    $targetReal = (Resolve-Path -LiteralPath $targetPath).ProviderPath
    if ($targetReal.Equals($srcSkillDir, [System.StringComparison]::OrdinalIgnoreCase) -or
        $targetReal.Equals($srcRepoReal, [System.StringComparison]::OrdinalIgnoreCase)) {
      Fail-Install "--target resolves to the source directory itself: $targetReal" 2
    }
  }

  # Run zero-token offline self-test before touching the target directory.
  $testScript = Join-Path $repoRoot 'tests\run_codex.test.ps1'
  $auditTestScript = Join-Path $repoRoot 'tests\audit_codex.test.ps1'
  if ((-not $script:SkipTests) -and (Test-Path -LiteralPath $testScript -PathType Leaf)) {
    Write-Output 'Running offline self-test...'
    $psExe = if ($PSVersionTable.PSEdition -eq 'Core') { 'pwsh.exe' } else { 'powershell.exe' }
    & $psExe -NoProfile -ExecutionPolicy Bypass -File $testScript
    if ($LASTEXITCODE -ne 0) {
      Fail-Install "offline self-test failed; aborting install without modifying $targetPath" 1
    }
    if (Test-Path -LiteralPath $auditTestScript -PathType Leaf) {
      & $psExe -NoProfile -ExecutionPolicy Bypass -File $auditTestScript
      if ($LASTEXITCODE -ne 0) {
        Fail-Install "offline self-test failed; aborting install without modifying $targetPath" 1
      }
    }
  } elseif ($script:SkipTests) {
    Write-Output 'Skipping offline self-test (--skip-tests).'
  }

  # Inspect existing target before making any modifications.
  $action = 'Installed'
  $existingKind = 'none'
  if ($null -ne $existingItem) {
    if (Test-IsReparsePoint $targetPath) {
      $existingKind = 'reparse'
      if ($script:LinkMode) {
        $existingTarget = Get-ReparseTarget $targetPath
        if ($existingTarget -and $existingTarget.Equals($srcSkillDir, [System.StringComparison]::OrdinalIgnoreCase)) {
          Write-Output "Already linked: $targetPath -> $srcSkillDir"
          return
        }
      }
      if (Test-CodexWorkerLink $targetPath) {
        $action = 'Updated'
      } elseif ($script:Force) {
        $action = 'Replaced'
      } else {
        Fail-Install "existing junction/symlink at $targetPath does not point to a codex-worker skill; inspect it or re-run with --force" 1
      }
    } elseif ($existingItem.PSIsContainer) {
      $existingKind = 'dir'
      if (Test-ManagedDir $targetPath) {
        $action = 'Updated'
      } elseif ($script:Force) {
        $action = 'Replaced'
      } else {
        Fail-Install "existing non-managed directory found at $targetPath; back it up or re-run with --force" 1
      }
    } else {
      $existingKind = 'file'
      if ($script:Force) {
        $action = 'Replaced'
      } else {
        Fail-Install "existing file found at $targetPath; remove it or re-run with --force" 1
      }
    }
  }

  $targetParent = Split-Path -Path $targetPath -Parent
  [void](New-Item -ItemType Directory -Path $targetParent -Force)

  if ($script:LinkMode) {
    if ($existingKind -eq 'reparse') {
      Remove-ReparseSafe $targetPath
    } elseif ($existingKind -eq 'file') {
      Remove-Item -LiteralPath $targetPath -Force
    } elseif ($existingKind -eq 'dir') {
      Remove-Item -LiteralPath $targetPath -Recurse -Force
    }
    [void](New-Item -ItemType Junction -Path $targetPath -Target $srcSkillDir)
    Write-Output "${action} (junction): $targetPath -> $srcSkillDir"
  } else {
    $script:StagingDir = New-TempDirPath $targetParent '.codex-worker.staging.'
    if ($installMode -eq 'plugin') {
      [void](New-Item -ItemType Directory -Path (Join-Path $script:StagingDir '.antigravity-plugin') -Force)
      [void](New-Item -ItemType Directory -Path (Join-Path $script:StagingDir 'scripts') -Force)
      [void](New-Item -ItemType Directory -Path (Join-Path $script:StagingDir 'skills') -Force)
      Copy-Item -LiteralPath (Join-Path $repoRoot '.antigravity-plugin\plugin.json') -Destination (Join-Path $script:StagingDir '.antigravity-plugin\plugin.json') -Force
      Copy-Item -LiteralPath (Join-Path $repoRoot 'mcp_config.json') -Destination (Join-Path $script:StagingDir 'mcp_config.json') -Force
      Copy-Item -LiteralPath (Join-Path $repoRoot 'scripts\mcp-server.mjs') -Destination (Join-Path $script:StagingDir 'scripts\mcp-server.mjs') -Force
      Copy-Item -LiteralPath (Join-Path $repoRoot 'scripts\audit-app.html') -Destination (Join-Path $script:StagingDir 'scripts\audit-app.html') -Force
      if (Test-Path -LiteralPath (Join-Path $repoRoot 'README.md') -PathType Leaf) {
        Copy-Item -LiteralPath (Join-Path $repoRoot 'README.md') -Destination (Join-Path $script:StagingDir 'README.md') -Force
      }
      if (Test-Path -LiteralPath (Join-Path $repoRoot 'assets\logo.svg') -PathType Leaf) {
        [void](New-Item -ItemType Directory -Path (Join-Path $script:StagingDir 'assets') -Force)
        Copy-Item -LiteralPath (Join-Path $repoRoot 'assets\logo.svg') -Destination (Join-Path $script:StagingDir 'assets\logo.svg') -Force
      }
      Copy-Item -LiteralPath $srcSkillDir -Destination (Join-Path $script:StagingDir 'skills\codex-worker') -Recurse -Force
    } else {
      Copy-Item -LiteralPath $srcSkillDir -Destination $script:StagingDir -Recurse -Force
    }

    $installedAt = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    $metaRef = if ($installSourceKind -eq 'remote') { $script:Ref } else { $installSourceKind }
    $metaJson = @"
{
  "managed_by": "$(Escape-JsonString $MarkerManagedBy)",
  "mode": "$(Escape-JsonString $installMode)",
  "skill": "codex-worker",
  "repo": "$(Escape-JsonString $script:Repo)",
  "ref": "$(Escape-JsonString $metaRef)",
  "source": "$(Escape-JsonString $installSourceKind)",
  "installed_at": "$(Escape-JsonString $installedAt)"
}
"@
    [System.IO.File]::WriteAllText((Join-Path $script:StagingDir $MarkerFile), ($metaJson + "`n"), $utf8NoBom)

    if ($existingKind -eq 'reparse') {
      Remove-ReparseSafe $targetPath
      Move-Item -LiteralPath $script:StagingDir -Destination $targetPath
      $script:StagingDir = ''
    } elseif ($existingKind -eq 'file') {
      Remove-Item -LiteralPath $targetPath -Force
      Move-Item -LiteralPath $script:StagingDir -Destination $targetPath
      $script:StagingDir = ''
    } elseif ($existingKind -eq 'dir') {
      $script:BackupDir = New-TempDirPath $targetParent '.codex-worker.backup.'
      Move-Item -LiteralPath $targetPath -Destination $script:BackupDir
      try {
        Move-Item -LiteralPath $script:StagingDir -Destination $targetPath
        $script:StagingDir = ''
      } catch {
        # Roll back previous installation if swap fails.
        try { Move-Item -LiteralPath $script:BackupDir -Destination $targetPath } catch {}
        $script:BackupDir = ''
        Fail-Install "failed to move staged install into ${targetPath}: $($_.Exception.Message)" 1
      }
      Remove-Item -LiteralPath $script:BackupDir -Recurse -Force
      $script:BackupDir = ''
    } else {
      Move-Item -LiteralPath $script:StagingDir -Destination $targetPath
      $script:StagingDir = ''
    }

    Write-Output "${action}: $targetPath"
  }

  if ($installSourceKind -eq 'remote') {
    Write-Output "Source: https://github.com/$($script:Repo) (ref: $($script:Ref))"
  } elseif ($installSourceKind -eq 'archive') {
    Write-Output "Source: $($script:ArchiveFile)"
  } else {
    $srcDisplay = if ($installMode -eq 'plugin') { $srcRepoReal } else { $srcSkillDir }
    Write-Output "Source: $srcDisplay"
  }

  if ($installMode -eq 'plugin') {
    if ($null -eq (Get-Command 'node' -ErrorAction SilentlyContinue)) {
      Write-Output "Note: 'node' was not found on PATH. Install Node.js for the Antigravity MCP audit viewer, or re-run with --skill-only."
    }
    if ($action -ne 'Installed') {
      $refreshedMcp = $false
      if ($env:ANTIGRAVITY_CSRF_TOKEN) {
        $lsAddr = if ($env:ANTIGRAVITY_LS_ADDRESS) { $env:ANTIGRAVITY_LS_ADDRESS } else { 'localhost:5387' }
        if ($lsAddr -match '^(localhost|127\.0\.0\.1):[0-9]{1,5}$') {
          try {
            $req = [System.Net.HttpWebRequest]::Create("http://$lsAddr/exa.language_server_pb.LanguageServerService/RefreshMcpServers")
            $req.Method = 'POST'
            $req.Proxy = $null
            $req.Timeout = 2000
            $req.ReadWriteTimeout = 2000
            $req.ContentType = 'application/json'
            $req.Headers.Add('x-codeium-csrf-token', $env:ANTIGRAVITY_CSRF_TOKEN)
            $bodyBytes = $utf8NoBom.GetBytes('{"serverName":"codex-worker_audit"}')
            $req.ContentLength = $bodyBytes.Length
            $reqStream = $req.GetRequestStream()
            try {
              $reqStream.Write($bodyBytes, 0, $bodyBytes.Length)
            } finally {
              $reqStream.Dispose()
            }
            $resp = $req.GetResponse()
            try {
              if ([int]$resp.StatusCode -ge 200 -and [int]$resp.StatusCode -lt 300) {
                $refreshedMcp = $true
                Write-Output 'Refreshed running Antigravity MCP server: codex-worker_audit'
              }
            } finally {
              $resp.Dispose()
            }
          } catch {
            # Best-effort only; fall through to manual refresh note.
          }
        }
      }
      if (-not $refreshedMcp) {
        Write-Output "Note: if Antigravity is already running, refresh 'codex-worker_audit' in MCP Servers settings to pick up server updates."
      }
    }
  }

  if ($null -eq (Get-Command 'codex' -ErrorAction SilentlyContinue)) {
    Write-Output "Note: 'codex' CLI was not found on PATH. Install and sign in to OpenAI Codex CLI before using codex-worker."
  }
  $userConfigPath = Join-Path $HOME '.codex-worker\config.toml'
  if (-not (Test-Path -LiteralPath $userConfigPath -PathType Leaf)) {
    $exampleCfg = if ($installMode -eq 'plugin') {
      Join-Path $targetPath 'skills\codex-worker\config.example.toml'
    } else {
      Join-Path $targetPath 'config.example.toml'
    }
    Write-Output "Optional config: copy $exampleCfg to $userConfigPath to customize per-scene models/effort."
  }
}

try {
  Invoke-InstallerMain -CliArgs $args
} catch {
  if ($_.Exception.Message -ne $AbortSentinel) {
    [Console]::Error.WriteLine("error: $($_.Exception.Message)")
    if ($script:ExitCode -eq 0) { $script:ExitCode = 1 }
  }
} finally {
  Invoke-Cleanup
}

if ($PSCommandPath) {
  exit $script:ExitCode
} elseif ($script:ExitCode -ne 0) {
  $global:LASTEXITCODE = $script:ExitCode
  throw "codex-worker installer failed (exit $script:ExitCode)"
}
