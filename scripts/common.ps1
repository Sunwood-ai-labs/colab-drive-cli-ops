Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:ColabDriveCliOpsSkillRoot = Split-Path -Parent $PSScriptRoot
$script:ColabDriveCliOpsEnvPath = Join-Path $script:ColabDriveCliOpsSkillRoot '.env'
$script:ColabDriveCliOpsEnvLoaded = $false
$script:ColabDriveCliOpsEnv = @{}
$script:ColabDriveCliOpsAllowedEnvNames = @(
  'COLAB_DRIVE_REMOTE',
  'COLAB_DRIVE_SCOPE',
  'COLAB_DRIVE_FOLDER',
  'COLAB_DRIVE_OUTPUT_FOLDER',
  'COLAB_RCLONE_VERSION',
  'COLAB_ARTIFACT_ROOT',
  'COLAB_TOKEN_PATH',
  'RCLONE_CONFIG_PATH',
  'RCLONE_CLIENT_JSON_PATH'
)

function Import-ColabDriveCliOpsEnv {
  if ($script:ColabDriveCliOpsEnvLoaded) { return }

  if (Test-Path -LiteralPath $script:ColabDriveCliOpsEnvPath -PathType Leaf) {
    $lineNumber = 0
    foreach ($line in Get-Content -LiteralPath $script:ColabDriveCliOpsEnvPath) {
      $lineNumber++
      $trimmed = ([string]$line).Trim()
      if ([string]::IsNullOrWhiteSpace($trimmed) -or $trimmed.StartsWith('#')) { continue }
      if ($trimmed -notmatch '^(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*)$') {
        throw "Invalid .env syntax at $($script:ColabDriveCliOpsEnvPath):$lineNumber"
      }

      $name = $Matches[1]
      if ($name -notin $script:ColabDriveCliOpsAllowedEnvNames) {
        throw "Unsupported or secret-like .env key '$name'. Allowed non-secret keys: $($script:ColabDriveCliOpsAllowedEnvNames -join ', ')"
      }
      $value = $Matches[2].Trim()
      if ($value.Length -ge 2) {
        $first = $value.Substring(0, 1)
        $last = $value.Substring($value.Length - 1, 1)
        if (($first -eq '"' -and $last -eq '"') -or ($first -eq "'" -and $last -eq "'")) {
          $value = $value.Substring(1, $value.Length - 2)
        }
      }
      $script:ColabDriveCliOpsEnv[$name] = $value
    }
  }

  $script:ColabDriveCliOpsEnvLoaded = $true
}

function Get-ColabDriveCliOpsConfigValue {
  param(
    [Parameter(Mandatory)][string]$Name,
    [AllowNull()][string]$Default = $null
  )

  Import-ColabDriveCliOpsEnv
  if ($script:ColabDriveCliOpsEnv.ContainsKey($Name)) {
    return [string]$script:ColabDriveCliOpsEnv[$Name]
  }

  $processValue = [Environment]::GetEnvironmentVariable($Name, 'Process')
  if (-not [string]::IsNullOrWhiteSpace($processValue)) { return $processValue }
  return $Default
}

function Get-ColabDriveCliOpsRequiredConfigValue {
  param([Parameter(Mandatory)][string]$Name)
  $value = Get-ColabDriveCliOpsConfigValue -Name $Name -Default ''
  if ([string]::IsNullOrWhiteSpace($value)) {
    throw "Missing required setting '$Name'. Set it in $script:ColabDriveCliOpsEnvPath or pass the corresponding script parameter."
  }
  return $value
}

function Get-ColabDriveCliOpsEnvPath {
  return $script:ColabDriveCliOpsEnvPath
}

function Resolve-ColabCommand {
  $command = Get-Command colab.exe -ErrorAction SilentlyContinue
  if ($null -ne $command) {
    if (-not [string]::IsNullOrWhiteSpace([string]$command.Source)) { return $command.Source }
    return $command.Path
  }

  $candidate = Join-Path $env:USERPROFILE '.local\bin\colab.exe'
  if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
  throw 'colab.exe was not found. Run bootstrap.ps1, then open a new native PowerShell window.'
}

function Resolve-RcloneCommand {
  $command = Get-Command rclone.exe -ErrorAction SilentlyContinue
  if ($null -ne $command) {
    if (-not [string]::IsNullOrWhiteSpace([string]$command.Source)) { return $command.Source }
    return $command.Path
  }

  $candidates = @(
    (Join-Path $env:USERPROFILE '.local\bin\rclone.exe'),
    (Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links\rclone.exe')
  )
  foreach ($candidate in $candidates) {
    if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
  }

  $packageRoot = Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Packages'
  if (Test-Path -LiteralPath $packageRoot -PathType Container) {
    $found = Get-ChildItem -LiteralPath $packageRoot -Filter 'rclone.exe' -File -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -ne $found) { return $found.FullName }
  }
  throw 'rclone.exe was not found. Run bootstrap.ps1, then open a new native PowerShell window.'
}

function Get-ColabConfigPath {
  return (Join-Path $env:USERPROFILE '.config\colab-cli')
}

function Resolve-ColabDriveCliOpsConfiguredPath {
  param([Parameter(Mandatory)][string]$Value)
  $expanded = [Environment]::ExpandEnvironmentVariables($Value)
  if ([IO.Path]::IsPathRooted($expanded)) { return $expanded }
  return (Join-Path $script:ColabDriveCliOpsSkillRoot $expanded)
}

function Get-ColabTokenPath {
  $defaultPath = Join-Path (Get-ColabConfigPath) 'token.json'
  $configured = Get-ColabDriveCliOpsConfigValue -Name 'COLAB_TOKEN_PATH' -Default ''
  if ([string]::IsNullOrWhiteSpace($configured)) { return $defaultPath }

  $resolved = Resolve-ColabDriveCliOpsConfiguredPath -Value $configured
  $defaultFull = [IO.Path]::GetFullPath($defaultPath)
  $resolvedFull = [IO.Path]::GetFullPath($resolved)
  if (-not [StringComparer]::OrdinalIgnoreCase.Equals($defaultFull, $resolvedFull)) {
    throw "COLAB_TOKEN_PATH must resolve to the standard Colab CLI token path '$defaultFull'. The Colab CLI does not expose a custom token path option."
  }
  return $resolvedFull
}

function Get-RcloneConfigPath {
  $configured = Get-ColabDriveCliOpsConfigValue -Name 'RCLONE_CONFIG_PATH' -Default ''
  if (-not [string]::IsNullOrWhiteSpace($configured)) {
    return (Resolve-ColabDriveCliOpsConfiguredPath -Value $configured)
  }
  return (Join-Path $env:APPDATA 'rclone\rclone.conf')
}

function Assert-SafeName {
  param([Parameter(Mandatory)][string]$Name)
  if ($Name -notmatch '^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$') {
    throw "Unsafe session/remote name: $Name"
  }
}

function Invoke-ColabCli {
  param(
    [Parameter(Mandatory)][string]$ColabPath,
    [Parameter(Mandatory)][string[]]$Arguments
  )
  & $ColabPath --auth=oauth2 @Arguments
  if ($LASTEXITCODE -ne 0) {
    throw "colab command failed ($LASTEXITCODE): $($Arguments -join ' ')"
  }
}

function Get-ColabSessionsText {
  param([Parameter(Mandatory)][string]$ColabPath)
  $text = & $ColabPath --auth=oauth2 sessions 2>&1
  if ($LASTEXITCODE -ne 0) { throw 'Unable to query Colab sessions.' }
  return (@($text) -join "`n")
}

function Test-ColabSessionPresent {
  param(
    [Parameter(Mandatory)][string]$SessionsText,
    [Parameter(Mandatory)][string]$SessionName
  )
  $escaped = [regex]::Escape($SessionName)
  return $SessionsText -match "(?m)^.*$escaped.*$"
}

function Assert-ColabSessionAbsent {
  param(
    [Parameter(Mandatory)][string]$ColabPath,
    [Parameter(Mandatory)][string]$SessionName
  )
  $sessions = Get-ColabSessionsText -ColabPath $ColabPath
  if (Test-ColabSessionPresent -SessionsText $sessions -SessionName $SessionName) {
    throw "Session name is already active; refusing to reuse or stop it: $SessionName"
  }
}

function Test-JsonFile {
  param([Parameter(Mandatory)][string]$Path)
  try {
    Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -ErrorAction Stop | Out-Null
    return $true
  }
  catch { return $false }
}
