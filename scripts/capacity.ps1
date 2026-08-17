[CmdletBinding()]
param(
  [string]$RemoteName = ''
)

. (Join-Path $PSScriptRoot 'common.ps1')
$RemoteName = if ([string]::IsNullOrWhiteSpace($RemoteName)) {
  Get-ColabDriveCliOpsRequiredConfigValue -Name 'COLAB_DRIVE_REMOTE'
} else { $RemoteName }
Assert-SafeName -Name $RemoteName
$colab = Resolve-ColabCommand
$rclone = Resolve-RcloneCommand
$configPath = Get-RcloneConfigPath
$remote = $RemoteName + ':'

if (-not (Test-Path -LiteralPath $configPath -PathType Leaf)) { throw "rclone config not found: $configPath" }
$quota = & $rclone --config $configPath about $remote --json | Out-String | ConvertFrom-Json
$sessions = Get-ColabSessionsText -ColabPath $colab

[ordered]@{
  status = 'VERIFIED'
  remote = $RemoteName
  drive_quota = $quota
  active_sessions = $sessions
  colab_compute_units = 'NOT_READ_BY_CLI'
  compute_unit_note = 'The CLI exposes session lifecycle, not an account CU balance. Do not substitute GPU-hours or Drive quota for CU.'
  a100_started_by_this_script = $false
  secrets_printed = $false
} | ConvertTo-Json -Depth 8
