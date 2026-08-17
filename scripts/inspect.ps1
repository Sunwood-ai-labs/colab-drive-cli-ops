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
$tokenPath = Get-ColabTokenPath
$configPath = Get-RcloneConfigPath
$clientJsonValue = Get-ColabDriveCliOpsConfigValue -Name 'RCLONE_CLIENT_JSON_PATH' -Default ''
$clientJsonPath = if ([string]::IsNullOrWhiteSpace($clientJsonValue)) {
  $null
} else {
  Resolve-ColabDriveCliOpsConfiguredPath -Value $clientJsonValue
}

$remotes = @(& $rclone listremotes)
$remotePresent = $remotes -contains ($RemoteName + ':')
$sessions = Get-ColabSessionsText -ColabPath $colab
$about = $null
$aboutError = $null
if ($remotePresent) {
  try {
    $about = (& $rclone --config $configPath about ($RemoteName + ':') --json | Out-String | ConvertFrom-Json)
  }
  catch { $aboutError = $_.Exception.Message }
}

[ordered]@{
  status = if ($remotePresent -and $null -eq $aboutError) { 'READY' } else { 'SETUP_REQUIRED' }
  colab_version = (& $colab version | Out-String).Trim()
  colab_token_present = Test-Path -LiteralPath $tokenPath -PathType Leaf
  colab_token_path = $tokenPath
  rclone_client_json_configured = $null -ne $clientJsonPath
  rclone_client_json_present = if ($null -ne $clientJsonPath) { Test-Path -LiteralPath $clientJsonPath -PathType Leaf } else { $false }
  rclone_client_json_path = $clientJsonPath
  rclone_version = (& $rclone version | Select-Object -First 1).ToString()
  rclone_config_present = Test-Path -LiteralPath $configPath -PathType Leaf
  rclone_config_path = $configPath
  remote_name = $RemoteName
  remote_present = $remotePresent
  drive_quota = $about
  drive_quota_error = $aboutError
  active_sessions = $sessions
  compute_units = 'Not exposed by the colab CLI; do not infer CU balance from GPU-hours or Drive quota.'
  secrets_printed = $false
} | ConvertTo-Json -Depth 8
