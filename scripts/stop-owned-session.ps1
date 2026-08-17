[CmdletBinding(SupportsShouldProcess)]
param(
  [Parameter(Mandatory)][string]$SessionName
)

. (Join-Path $PSScriptRoot 'common.ps1')
Assert-SafeName -Name $SessionName
$colab = Resolve-ColabCommand
$sessions = Get-ColabSessionsText -ColabPath $colab

if (-not (Test-ColabSessionPresent -SessionsText $sessions -SessionName $SessionName)) {
  [ordered]@{ status = 'ABSENT'; session = $SessionName; stopped = $false } | ConvertTo-Json
  return
}

if ($PSCmdlet.ShouldProcess($SessionName, 'Stop the exact named Colab session')) {
  & $colab --auth=oauth2 stop -s $SessionName
  if ($LASTEXITCODE -ne 0) { throw "colab stop failed ($LASTEXITCODE) for exact session '$SessionName'" }
}

Start-Sleep -Seconds 2
Assert-ColabSessionAbsent -ColabPath $colab -SessionName $SessionName
[ordered]@{ status = 'STOPPED'; session = $SessionName; stopped = $true; unrelated_sessions_touched = $false } | ConvertTo-Json
