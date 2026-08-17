[CmdletBinding()]
param(
  [string]$ClientJsonPath = '',
  [string]$RemoteName = '',
  [string]$Scope = '',
  [switch]$Force
)

. (Join-Path $PSScriptRoot 'common.ps1')
$ClientJsonPath = if ([string]::IsNullOrWhiteSpace($ClientJsonPath)) {
  Get-ColabDriveCliOpsRequiredConfigValue -Name 'RCLONE_CLIENT_JSON_PATH'
} else { $ClientJsonPath }
$ClientJsonPath = Resolve-ColabDriveCliOpsConfiguredPath -Value $ClientJsonPath
$RemoteName = if ([string]::IsNullOrWhiteSpace($RemoteName)) {
  Get-ColabDriveCliOpsRequiredConfigValue -Name 'COLAB_DRIVE_REMOTE'
} else { $RemoteName }
$Scope = if ([string]::IsNullOrWhiteSpace($Scope)) {
  Get-ColabDriveCliOpsConfigValue -Name 'COLAB_DRIVE_SCOPE' -Default 'drive'
} else { $Scope }
Assert-SafeName -Name $RemoteName
if ($Scope -notin @('drive', 'drive.readonly', 'drive.file')) {
  throw "Unsupported Drive scope: $Scope"
}
$rclone = Resolve-RcloneCommand
$configPath = Get-RcloneConfigPath

if (-not (Test-Path -LiteralPath $ClientJsonPath -PathType Leaf)) { throw "Client JSON not found: $ClientJsonPath" }
$client = Get-Content -LiteralPath $ClientJsonPath -Raw | ConvertFrom-Json
$installed = $client.installed
if ($null -eq $installed -or [string]::IsNullOrWhiteSpace([string]$installed.client_id) -or [string]::IsNullOrWhiteSpace([string]$installed.client_secret)) {
  throw 'Client JSON must contain installed.client_id and installed.client_secret.'
}
if (-not (Test-Path -LiteralPath (Split-Path -Parent $configPath) -PathType Container)) {
  New-Item -ItemType Directory -Path (Split-Path -Parent $configPath) -Force | Out-Null
}

$existing = @(& $rclone --config $configPath listremotes)
if ($existing -contains ($RemoteName + ':')) {
  if (-not $Force) { throw "Remote already exists: $RemoteName. Use -Force only when you intend to replace this exact remote." }
  & $rclone --config $configPath config delete $RemoteName
  if ($LASTEXITCODE -ne 0) { throw "Could not delete the exact remote: $RemoteName" }
}

Write-Host 'Starting the one-time Google OAuth flow. The URL printed by rclone must be approved by the intended Drive account.' -ForegroundColor Yellow
Write-Host 'Do not paste client secrets or token contents into chat, logs, Git, or Drive.' -ForegroundColor Yellow

$firstLines = [System.Collections.Generic.List[string]]::new()
& $rclone --config $configPath config create $RemoteName drive `
  client_id ([string]$installed.client_id) `
  client_secret ([string]$installed.client_secret) `
  scope $Scope config_is_local true --non-interactive 2>&1 |
  ForEach-Object { $line = [string]$_; [void]$firstLines.Add($line); Write-Output $line }
$firstExit = $LASTEXITCODE
if ($firstExit -ne 0) { throw "rclone OAuth setup failed ($firstExit). Inspect the non-secret error above." }

$firstText = $firstLines -join "`n"
$stateMatch = [regex]::Match($firstText, '"State"\s*:\s*"([^"]*)"')
$state = if ($stateMatch.Success) { $stateMatch.Groups[1].Value } else { '' }
if (-not [string]::IsNullOrWhiteSpace($state)) {
  if ($state -ne 'teamdrive_ok') {
    throw "Unexpected rclone configuration state '$state'. Stop and inspect before answering any further question."
  }
  & $rclone --config $configPath config create $RemoteName drive --continue --state $state --result false --non-interactive
  if ($LASTEXITCODE -ne 0) { throw "rclone configuration continuation failed ($LASTEXITCODE)" }
}

$remote = $RemoteName + ':'
$lsdText = @(& $rclone --config $configPath lsd --max-depth 1 $remote 2>&1)
if ($LASTEXITCODE -ne 0) { throw "Drive listing failed after OAuth: $($lsdText -join ' ')" }
$sharedWarning = ($lsdText -join "`n") -match '(?i)shared Google Drive client_id|shared.*client_id.*retir'
$about = & $rclone --config $configPath about $remote --json | Out-String | ConvertFrom-Json

[ordered]@{
  status = if ($sharedWarning) { 'WARNING_SHARED_CLIENT' } else { 'READY' }
  remote = $RemoteName
  scope = $Scope
  drive_listing_exit_code = 0
  shared_client_warning = $sharedWarning
  quota = $about
  client_values_printed = $false
  next = 'Run verify-drive-mount.ps1 before any GPU/A100 workload.'
} | ConvertTo-Json -Depth 8
