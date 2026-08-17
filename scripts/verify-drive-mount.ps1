[CmdletBinding()]
param(
  [string]$RemoteName = '',
  [string]$SessionName = 'colab-drive-mount-verify',
  [string]$OutputDir = '',
  [string]$DriveFolder = '',
  [string]$RcloneVersion = ''
)

. (Join-Path $PSScriptRoot 'common.ps1')
$RemoteName = if ([string]::IsNullOrWhiteSpace($RemoteName)) {
  Get-ColabDriveCliOpsRequiredConfigValue -Name 'COLAB_DRIVE_REMOTE'
} else { $RemoteName }
$DriveFolder = if ([string]::IsNullOrWhiteSpace($DriveFolder)) {
  Get-ColabDriveCliOpsRequiredConfigValue -Name 'COLAB_DRIVE_FOLDER'
} else { $DriveFolder }
$RcloneVersion = if ([string]::IsNullOrWhiteSpace($RcloneVersion)) {
  Get-ColabDriveCliOpsRequiredConfigValue -Name 'COLAB_RCLONE_VERSION'
} else { $RcloneVersion }
if ([string]::IsNullOrWhiteSpace($OutputDir)) {
  $artifactRoot = Get-ColabDriveCliOpsConfigValue -Name 'COLAB_ARTIFACT_ROOT' -Default ''
  $OutputDir = if ([string]::IsNullOrWhiteSpace($artifactRoot)) {
    Join-Path (Get-Location) 'colab-drive-artifacts\mount-verify'
  } else {
    Join-Path $artifactRoot 'mount-verify'
  }
}
Assert-SafeName -Name $RemoteName
Assert-SafeName -Name $SessionName
if ($DriveFolder -notmatch '^[A-Za-z0-9][A-Za-z0-9._/-]{0,127}$' -or $DriveFolder.Contains('..')) {
  throw "Unsafe Drive folder: $DriveFolder"
}
$colab = Resolve-ColabCommand
$rclone = Resolve-RcloneCommand
$configPath = Get-RcloneConfigPath
$localResultPath = Join-Path $OutputDir 'verify-result.json'
$remoteConfigPath = '/content/rclone.conf'
$remoteResultPath = '/content/rclone/verify-result.json'
$sessionActive = $false
$driveFolderPy = $DriveFolder.Replace("'", "\\'")

if (-not (Test-Path -LiteralPath $configPath -PathType Leaf)) { throw "rclone config not found: $configPath" }
New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null
if (Test-Path -LiteralPath $localResultPath -PathType Leaf) { Remove-Item -LiteralPath $localResultPath -Force }
Assert-ColabSessionAbsent -ColabPath $colab -SessionName $SessionName

try {
  Invoke-ColabCli -ColabPath $colab -Arguments @('new', '-s', $SessionName)
  $sessionActive = $true
  Invoke-ColabCli -ColabPath $colab -Arguments @('upload', '-s', $SessionName, $configPath, $remoteConfigPath)

  $remoteCode = @"
from pathlib import Path
import json
import os
import shutil
import signal
import subprocess
import time
import urllib.request
import zipfile

REMOTE = '${RemoteName}:'
CONFIG = Path('$remoteConfigPath')
RESULT = Path('$remoteResultPath')
DRIVE_FOLDER = Path('$driveFolderPy')
ROOT = Path('/content/rclone')
BIN_DIR = ROOT / 'bin'
RCLONE = BIN_DIR / 'rclone'
ZIP_PATH = ROOT / 'rclone.zip'
MOUNT = ROOT / 'drive'
LOG = ROOT / 'rclone-mount.log'
RCLONE_VERSION = '${RcloneVersion}'

result = {
    'status': 'blocked',
    'mode': 'CPU_RCLONE_FUSE_MOUNT',
    'browser_used': False,
    'gpu': 'CPU',
    'remote': REMOTE,
    'mountpoint': str(MOUNT),
    'config_transferred': CONFIG.exists(),
    'rclone_version': None,
    'expected_folder_present': False,
    'write_read_delete': False,
    'unmounted': False,
    'fuse_device': Path('/dev/fuse').exists(),
    'fuse_helpers': [],
    'mount_process_returncode': None,
    'log_tail': None,
}
proc = None
mounted = False
probe = None

def command_exists(name):
    return shutil.which(name) is not None

def cleanup_mount():
    global mounted
    if mounted:
        for command in ('fusermount3', 'fusermount'):
            if command_exists(command):
                subprocess.run([command, '-u', str(MOUNT)], timeout=10, check=False,
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                if not os.path.ismount(MOUNT):
                    break
        mounted = False
    result['unmounted'] = not os.path.ismount(MOUNT)

try:
    ROOT.mkdir(parents=True, exist_ok=True)
    BIN_DIR.mkdir(parents=True, exist_ok=True)
    if not RCLONE.exists():
        url = f'https://downloads.rclone.org/v{RCLONE_VERSION}/rclone-v{RCLONE_VERSION}-linux-amd64.zip'
        urllib.request.urlretrieve(url, ZIP_PATH)
        with zipfile.ZipFile(ZIP_PATH) as archive:
            member = next(name for name in archive.namelist() if name.endswith('/rclone'))
            with archive.open(member) as source, RCLONE.open('wb') as target:
                shutil.copyfileobj(source, target)
        RCLONE.chmod(0o700)
    version = subprocess.run([str(RCLONE), 'version'], check=True, capture_output=True,
                             text=True, timeout=30)
    result['rclone_version'] = version.stdout.splitlines()[0] if version.stdout else 'unknown'

    if not command_exists('fusermount3'):
        subprocess.run(['apt-get', 'update'], check=True, timeout=120,
                       stdout=subprocess.DEVNULL, stderr=subprocess.STDOUT)
        subprocess.run(['apt-get', 'install', '-y', 'fuse3'], check=True, timeout=120,
                       stdout=subprocess.DEVNULL, stderr=subprocess.STDOUT)
    if not command_exists('fusermount3'):
        raise RuntimeError('fusermount3 is unavailable after installing fuse3')
    result['fuse_helpers'] = [name for name in ('fusermount3', 'fusermount') if shutil.which(name)]

    MOUNT.mkdir(parents=True, exist_ok=True)
    log_handle = LOG.open('w', encoding='utf-8')
    proc = subprocess.Popen([
        str(RCLONE), 'mount', REMOTE, str(MOUNT), '--config', str(CONFIG),
        '--vfs-cache-mode', 'full', '--vfs-cache-max-size', '1G',
        '--dir-cache-time', '30s', '--poll-interval', '0',
        '--log-file', str(LOG), '--log-level', 'INFO',
    ], stdout=log_handle, stderr=subprocess.STDOUT, start_new_session=True)
    for _ in range(20):
        if os.path.ismount(MOUNT):
            mounted = True
            break
        if proc.poll() is not None:
            raise RuntimeError(f'rclone mount exited early with code {proc.returncode}')
        time.sleep(1)
    log_handle.close()
    if not mounted:
        raise RuntimeError('rclone mount did not become a mountpoint within 20 seconds')

    probe_folder = MOUNT / DRIVE_FOLDER
    probe_folder.mkdir(parents=True, exist_ok=True)
    result['expected_folder_present'] = probe_folder.is_dir()
    if not result['expected_folder_present']:
        raise RuntimeError(f'Expected Drive folder {DRIVE_FOLDER.as_posix()} was not visible')
    probe = probe_folder / f'.codex-rclone-mount-verify-{os.getpid()}.txt'
    if probe.exists():
        raise RuntimeError(f'Probe already exists: {probe.name}')
    probe.write_text('colab-drive-cli-verify\n', encoding='utf-8')
    result['write_read_delete'] = probe.read_text(encoding='utf-8') == 'colab-drive-cli-verify\n'
    probe.unlink()
    result['write_read_delete'] = result['write_read_delete'] and not probe.exists()
    if not result['write_read_delete']:
        raise RuntimeError('Drive write/read/delete did not round-trip')
    result['status'] = 'verified'
except Exception as exc:
    result['error'] = str(exc)
finally:
    if probe is not None and probe.exists():
        probe.unlink(missing_ok=True)
    if LOG.exists():
        result['log_tail'] = LOG.read_text(encoding='utf-8', errors='replace')[-6000:]
    if proc is not None:
        result['mount_process_returncode'] = proc.poll()
    cleanup_mount()
    if proc is not None and proc.poll() is None:
        proc.terminate()
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            proc.kill()
    CONFIG.unlink(missing_ok=True)
    ZIP_PATH.unlink(missing_ok=True)
    RESULT.write_text(json.dumps(result, ensure_ascii=False, indent=2), encoding='utf-8')

print(json.dumps({
    'status': result.get('status'),
    'mode': result.get('mode'),
    'browser_used': result.get('browser_used'),
    'gpu': result.get('gpu'),
    'expected_folder_present': result.get('expected_folder_present'),
    'write_read_delete': result.get('write_read_delete'),
    'unmounted': result.get('unmounted'),
    'error': result.get('error'),
}, ensure_ascii=False))
"@

  $remoteCode | & $colab --auth=oauth2 exec -s $SessionName --timeout 180
  if ($LASTEXITCODE -ne 0) { throw "colab exec failed ($LASTEXITCODE); no result download attempted." }
  Invoke-ColabCli -ColabPath $colab -Arguments @('download', '-s', $SessionName, $remoteResultPath, $localResultPath)
  $result = Get-Content -LiteralPath $localResultPath -Raw | ConvertFrom-Json
  if ([string]$result.status -ne 'verified') { throw "Mount verification failed: $($result.error)" }

  [ordered]@{
    status = 'VERIFIED'
    mode = 'CPU_RCLONE_FUSE_MOUNT'
    browser_used = [bool]$result.browser_used
    session = $SessionName
    remote = $RemoteName
    gpu = [string]$result.gpu
    mountpoint = [string]$result.mountpoint
    expected_folder_present = [bool]$result.expected_folder_present
    write_read_delete = [bool]$result.write_read_delete
    unmounted = [bool]$result.unmounted
    result_path = $localResultPath
  } | ConvertTo-Json -Depth 8
}
finally {
  if ($sessionActive) {
    & $colab --auth=oauth2 stop -s $SessionName
    if ($LASTEXITCODE -ne 0) { Write-Error "Failed to stop owned session '$SessionName' ($LASTEXITCODE)" }
  }
}

Assert-ColabSessionAbsent -ColabPath $colab -SessionName $SessionName
Write-Output '[colab] Owned verification session is absent; unrelated sessions were not stopped.'
