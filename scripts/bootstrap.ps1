[CmdletBinding()]
param(
  [switch]$CheckOnly
)

$ErrorActionPreference = 'Stop'
$nativeWindows = $env:OS -eq 'Windows_NT'
if (-not $nativeWindows) { throw 'This bootstrap is for native Windows PowerShell only. Do not run it in WSL.' }
. (Join-Path $PSScriptRoot 'common.ps1')

function Resolve-Uv {
  $command = Get-Command uv.exe -ErrorAction SilentlyContinue
  if ($null -ne $command) { return $command.Source }
  $candidates = @(
    (Join-Path $env:USERPROFILE '.local\bin\uv.exe'),
    (Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links\uv.exe')
  )
  foreach ($candidate in $candidates) {
    if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
  }
  return $null
}

function Resolve-Rclone {
  $command = Get-Command rclone.exe -ErrorAction SilentlyContinue
  if ($null -ne $command) { return $command.Source }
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
  return $null
}

function Install-WingetPackage {
  param([Parameter(Mandatory)][string]$Id)
  if ($CheckOnly) { return }
  winget install --id $Id --exact --accept-source-agreements --accept-package-agreements
  if ($LASTEXITCODE -ne 0) { throw "winget failed for $Id ($LASTEXITCODE)" }
}

if ($null -eq (Get-Command winget.exe -ErrorAction SilentlyContinue)) {
  throw 'winget.exe was not found. Install/update App Installer from Microsoft Store, then rerun.'
}

$uvPath = Resolve-Uv
if ($null -eq $uvPath) {
  Install-WingetPackage -Id 'astral-sh.uv'
  $uvPath = Resolve-Uv
  if ($null -eq $uvPath) { throw 'uv was installed but is not visible in this PowerShell. Open a new PowerShell window and rerun.' }
}

if (-not $CheckOnly) {
  & $uvPath tool update-shell | Out-Host
  & $uvPath tool install --upgrade google-colab-cli
  if ($LASTEXITCODE -ne 0) { throw "uv tool install failed ($LASTEXITCODE)" }
}

$rclonePath = Resolve-Rclone
if ($null -eq $rclonePath) {
  Install-WingetPackage -Id 'Rclone.Rclone'
  $rclonePath = Resolve-Rclone
  if ($null -eq $rclonePath) { throw 'rclone was installed but could not be located. Open a new PowerShell window and rerun.' }
}

$colabPath = Get-Command colab.exe -ErrorAction SilentlyContinue
if ($null -eq $colabPath) {
  $candidate = Join-Path $env:USERPROFILE '.local\bin\colab.exe'
  if (Test-Path -LiteralPath $candidate -PathType Leaf) { $colabPath = Get-Item -LiteralPath $candidate }
}

$colabPathText = $null
if ($null -ne $colabPath) {
  $colabPathText = if ($colabPath.PSObject.Properties.Name -contains 'Path' -and -not [string]::IsNullOrWhiteSpace([string]$colabPath.Path)) {
    [string]$colabPath.Path
  } else {
    [string]$colabPath.Source
  }
}

if (-not $CheckOnly) {
  New-Item -ItemType Directory -Force -Path (Split-Path -Parent (Get-ColabTokenPath)) | Out-Null
  New-Item -ItemType Directory -Force -Path (Split-Path -Parent (Get-RcloneConfigPath)) | Out-Null
}

$report = [ordered]@{
  status = if ($null -ne $colabPath -and $null -ne $rclonePath) { 'READY' } else { 'REQUIRES_NEW_SHELL' }
  platform = 'Windows native PowerShell'
  wsl_used = $false
  colab_path = $colabPathText
  rclone_path = $rclonePath
  colab_token_path = Get-ColabTokenPath
  rclone_config_path = Get-RcloneConfigPath
  next = @(
    'Open a new native PowerShell window after installation.',
    'Run: colab version',
    'Run: rclone version',
    'Complete one-time Colab OAuth with: colab --auth=oauth2 sessions',
    'Configure the independent Drive client with configure-rclone-remote.ps1.'
  )
}
$report | ConvertTo-Json -Depth 5
