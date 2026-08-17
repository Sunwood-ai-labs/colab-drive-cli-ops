[CmdletBinding()]
param(
  [string]$RemoteName = '',
  [string]$SessionName = 'colab-drive-generation-smoke',
  [string]$OutputDir = '',
  [string]$DriveFolder = '',
  [string]$DriveOutputFolder = '',
  [string]$RcloneVersion = ''
)

. (Join-Path $PSScriptRoot 'common.ps1')
$RemoteName = if ([string]::IsNullOrWhiteSpace($RemoteName)) {
  Get-ColabDriveCliOpsRequiredConfigValue -Name 'COLAB_DRIVE_REMOTE'
} else { $RemoteName }
$DriveFolder = if ([string]::IsNullOrWhiteSpace($DriveFolder)) {
  Get-ColabDriveCliOpsRequiredConfigValue -Name 'COLAB_DRIVE_FOLDER'
} else { $DriveFolder }
$DriveOutputFolder = if ([string]::IsNullOrWhiteSpace($DriveOutputFolder)) {
  Get-ColabDriveCliOpsRequiredConfigValue -Name 'COLAB_DRIVE_OUTPUT_FOLDER'
} else { $DriveOutputFolder }
$RcloneVersion = if ([string]::IsNullOrWhiteSpace($RcloneVersion)) {
  Get-ColabDriveCliOpsRequiredConfigValue -Name 'COLAB_RCLONE_VERSION'
} else { $RcloneVersion }
if ([string]::IsNullOrWhiteSpace($OutputDir)) {
  $artifactRoot = Get-ColabDriveCliOpsConfigValue -Name 'COLAB_ARTIFACT_ROOT' -Default ''
  $OutputDir = if ([string]::IsNullOrWhiteSpace($artifactRoot)) {
    Join-Path (Get-Location) 'colab-drive-artifacts\generation-smoke'
  } else {
    Join-Path $artifactRoot 'generation-smoke'
  }
}
Assert-SafeName -Name $RemoteName
Assert-SafeName -Name $SessionName
if ($DriveFolder -notmatch '^[A-Za-z0-9][A-Za-z0-9._/-]{0,127}$' -or $DriveFolder.Contains('..')) {
  throw "Unsafe Drive folder: $DriveFolder"
}
if ($DriveOutputFolder -notmatch '^[A-Za-z0-9][A-Za-z0-9._/-]{0,127}$' -or $DriveOutputFolder.Contains('..')) {
  throw "Unsafe Drive output folder: $DriveOutputFolder"
}
if ($RcloneVersion -notmatch '^\d+\.\d+\.\d+$') { throw "Invalid rclone version: $RcloneVersion" }

$colab = Resolve-ColabCommand
$configPath = Get-RcloneConfigPath
$remoteConfigPath = '/content/rclone.conf'
$remoteResultPath = '/content/rclone/generation-smoke-result.json'
$remoteVideoPath = '/content/rclone/generation-smoke.mp4'
$localResultPath = Join-Path $OutputDir 'generation-smoke-result.json'
$localVideoPath = Join-Path $OutputDir 'generation-smoke.mp4'
$sessionActive = $false

if (-not (Test-Path -LiteralPath $configPath -PathType Leaf)) {
  throw "rclone config not found: $configPath"
}
New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null
foreach ($path in @($localResultPath, $localVideoPath)) {
  if (Test-Path -LiteralPath $path -PathType Leaf) { Remove-Item -LiteralPath $path -Force }
}

$driveFolderPy = $DriveFolder.Replace("'", "\\'")
$driveOutputFolderPy = $DriveOutputFolder.Replace("'", "\\'")

try {
  Invoke-ColabCli -ColabPath $colab -Arguments @('new', '-s', $SessionName)
  $sessionActive = $true
  Invoke-ColabCli -ColabPath $colab -Arguments @('upload', '-s', $SessionName, $configPath, $remoteConfigPath)

  $remoteCode = @"
from pathlib import Path
import json
import os
import shutil
import subprocess
import time
import urllib.request
import zipfile

REMOTE = '${RemoteName}:'
CONFIG = Path('$remoteConfigPath')
RESULT = Path('$remoteResultPath')
LOCAL_VIDEO = Path('$remoteVideoPath')
ROOT = Path('/content/rclone')
BIN_DIR = ROOT / 'bin'
RCLONE = BIN_DIR / 'rclone'
ZIP_PATH = ROOT / 'rclone.zip'
MOUNT = ROOT / 'drive'
LOG = ROOT / 'rclone-mount.log'
RCLONE_VERSION = '${RcloneVersion}'
DRIVE_FOLDER = Path('$driveFolderPy')
DRIVE_OUTPUT_FOLDER = Path('$driveOutputFolderPy')

result = {
    'status': 'blocked',
    'mode': 'CPU_PROCEDURAL_MP4_GENERATION',
    'browser_used': False,
    'gpu': 'CPU',
    'remote': REMOTE,
    'drive_output': None,
    'drive_readback': False,
    'video_codec': None,
    'width': None,
    'height': None,
    'duration_seconds': None,
    'local_bytes': None,
    'ffmpeg': shutil.which('ffmpeg'),
    'rclone_version': None,
    'unmounted': False,
}
proc = None
mounted = False

def command_exists(name):
    return shutil.which(name) is not None

def download_binary(url, destination):
    with urllib.request.urlopen(url, timeout=60) as response, destination.open('wb') as target:
        shutil.copyfileobj(response, target)

def cleanup_mount():
    global mounted
    if mounted:
        for command in ('fusermount3', 'fusermount'):
            if command_exists(command):
                subprocess.run([command, '-u', str(MOUNT)], timeout=10,
                               check=False, stdout=subprocess.DEVNULL,
                               stderr=subprocess.DEVNULL)
                if not os.path.ismount(MOUNT):
                    break
        mounted = False
    result['unmounted'] = not os.path.ismount(MOUNT)

try:
    ROOT.mkdir(parents=True, exist_ok=True)
    BIN_DIR.mkdir(parents=True, exist_ok=True)
    if not RCLONE.exists():
        url = f'https://downloads.rclone.org/v{RCLONE_VERSION}/rclone-v{RCLONE_VERSION}-linux-amd64.zip'
        download_binary(url, ZIP_PATH)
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
    if not command_exists('ffmpeg') or not command_exists('ffprobe'):
        raise RuntimeError('ffmpeg/ffprobe is unavailable in the CPU runtime')

    MOUNT.mkdir(parents=True, exist_ok=True)
    log_handle = LOG.open('w', encoding='utf-8')
    proc = subprocess.Popen([
        str(RCLONE), 'mount', REMOTE, str(MOUNT), '--config', str(CONFIG),
        '--vfs-cache-mode', 'full', '--vfs-cache-max-size', '512M',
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

    target_dir = MOUNT / DRIVE_FOLDER / DRIVE_OUTPUT_FOLDER
    target_dir.mkdir(parents=True, exist_ok=True)
    frames = ROOT / 'generated-frames'
    frames.mkdir(parents=True, exist_ok=True)
    width, height, fps, frame_count = 320, 180, 15, 30

    for index in range(frame_count):
        progress = index / (frame_count - 1)
        bar_x = int(progress * (width - 64))
        header = f'P6\n{width} {height}\n255\n'.encode('ascii')
        pixels = bytearray()
        for y in range(height):
            for x in range(width):
                base = int(20 + 45 * y / height)
                in_bar = bar_x <= x < bar_x + 64 and 52 <= y < 128
                pixels.extend((242, 191, 59) if in_bar else (base, base + 18, base + 40))
        (frames / f'frame-{index:03d}.ppm').write_bytes(header + pixels)

    ffmpeg_run = subprocess.run([
        'ffmpeg', '-y', '-loglevel', 'error', '-framerate', str(fps),
        '-i', str(frames / 'frame-%03d.ppm'), '-c:v', 'libx264',
        '-pix_fmt', 'yuv420p', '-movflags', '+faststart', str(LOCAL_VIDEO),
    ], capture_output=True, text=True, timeout=120)
    if ffmpeg_run.returncode != 0:
        raise RuntimeError(f"ffmpeg failed: {ffmpeg_run.stderr[-2000:]}")

    probe = subprocess.run([
        'ffprobe', '-v', 'error', '-show_entries',
        'format=duration,size:stream=codec_name,width,height,r_frame_rate',
        '-of', 'json', str(LOCAL_VIDEO),
    ], check=True, capture_output=True, text=True, timeout=30)
    probe_data = json.loads(probe.stdout)
    stream = probe_data.get('streams', [{}])[0]
    result['video_codec'] = stream.get('codec_name')
    result['width'] = stream.get('width')
    result['height'] = stream.get('height')
    result['duration_seconds'] = float(probe_data.get('format', {}).get('duration', 0))
    result['local_bytes'] = LOCAL_VIDEO.stat().st_size

    target = target_dir / f'generation-smoke-{os.getpid()}.mp4'
    shutil.copy2(LOCAL_VIDEO, target)
    result['drive_output'] = f"{REMOTE}{DRIVE_FOLDER.as_posix()}/{DRIVE_OUTPUT_FOLDER.as_posix()}/{target.name}"
    remote_ref = result['drive_output']
    for _ in range(10):
        remote_check = subprocess.run([
            str(RCLONE), '--config', str(CONFIG), 'lsjson', remote_ref,
        ], capture_output=True, text=True, timeout=30)
        if remote_check.returncode == 0:
            rows = json.loads(remote_check.stdout or '[]')
            if rows and int(rows[0].get('Size', 0)) == int(result['local_bytes']):
                result['drive_readback'] = True
                break
        time.sleep(1)
    if not result['drive_readback']:
        raise RuntimeError('Generated MP4 was not visible through the Drive API readback')
    result['status'] = 'verified'
except Exception as exc:
    result['error'] = str(exc)
finally:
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
    RESULT.parent.mkdir(parents=True, exist_ok=True)
    RESULT.write_text(json.dumps(result, ensure_ascii=False, indent=2), encoding='utf-8')

print(json.dumps(result, ensure_ascii=False))
"@

  $remoteCode | & $colab --auth=oauth2 exec -s $SessionName --timeout 180
  if ($LASTEXITCODE -ne 0) {
    throw "colab exec failed ($LASTEXITCODE); result download was not attempted."
  }

  Invoke-ColabCli -ColabPath $colab -Arguments @('download', '-s', $SessionName, $remoteResultPath, $localResultPath)
  $result = Get-Content -LiteralPath $localResultPath -Raw | ConvertFrom-Json
  if ([string]$result.status -ne 'verified') { throw "Remote smoke result was not verified: $($result.error)" }
  if ([string]::IsNullOrWhiteSpace([string]$result.drive_output)) { throw 'Remote smoke result has no Drive output path.' }

  Invoke-ColabCli -ColabPath $colab -Arguments @('download', '-s', $SessionName, $remoteVideoPath, $localVideoPath)
  if (-not (Test-Path -LiteralPath $localVideoPath -PathType Leaf)) { throw 'Generated MP4 was not downloaded.' }

  [ordered]@{
    status = 'VERIFIED'
    mode = 'CPU_PROCEDURAL_MP4_GENERATION'
    browser_used = [bool]$result.browser_used
    session = $SessionName
    remote = $RemoteName
    gpu = [string]$result.gpu
    video = $localVideoPath
    bytes = (Get-Item -LiteralPath $localVideoPath).Length
    codec = [string]$result.video_codec
    width = [int]$result.width
    height = [int]$result.height
    duration_seconds = [double]$result.duration_seconds
    drive_output = [string]$result.drive_output
    drive_readback = [bool]$result.drive_readback
    unmounted = [bool]$result.unmounted
    result_path = $localResultPath
  } | ConvertTo-Json -Depth 8
}
finally {
  if ($sessionActive) {
    & $colab --auth=oauth2 stop -s $SessionName
    if ($LASTEXITCODE -ne 0) { throw "Failed to stop owned session '$SessionName' ($LASTEXITCODE)" }
  }
}

Assert-ColabSessionAbsent -ColabPath $colab -SessionName $SessionName
Write-Output '[colab] Owned smoke session is absent; unrelated sessions were not stopped.'
