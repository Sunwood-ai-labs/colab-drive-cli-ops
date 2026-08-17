# colab-drive-cli-ops

Windows-native PowerShell workflow for operating Google Colab and Google Drive from the CLI after the one-time OAuth setup.

This repository contains a Codex skill. It keeps the Colab OAuth token and rclone configuration on the local Windows machine, mounts Drive inside the Colab runtime when needed, and provides bounded CPU-only verification before an H3/A100 experiment.

## What it covers

- `uv` / `google-colab-cli` / `rclone` bootstrap
- one-time OAuth setup using an existing browser
- CLI session inspection and per-session cleanup
- Drive mount, write/read/delete, and unmount verification on CPU
- a short H.264 MP4 generation smoke test with Drive readback
- Drive capacity inspection and H3/A100 operation guidance

## Important limits

- The initial Google OAuth consent still requires a human in an existing browser. After setup, the documented workflow is CLI-only and does not open a new browser tab.
- The Windows route is experimental. The official `google-colab-cli` documentation may describe Linux/macOS only, so another PC must be verified rather than assumed to work.
- The CPU MP4 smoke test is a connectivity test, not a MiniMax-H3 generation result.
- Colab CLI does not expose a Compute Unit balance; the skill reports that limitation instead of inventing a cost value.
- Do not start an A100 or other paid GPU for environment connectivity checks.

## Install the skill

Copy this directory, including `agents`, `scripts`, and `references`, to:

```text
%USERPROFILE%\.codex\skills\colab-drive-cli-ops
```

Then copy `.env.example` to `.env` and edit only non-secret settings such as the rclone remote name, Drive folders, and artifact root. Keep OAuth tokens, client secrets, refresh tokens, and `rclone.conf` outside this repository.

## First verification

Run these commands from a native Windows PowerShell:

```powershell
$skillRoot = Join-Path $env:USERPROFILE '.codex\skills\colab-drive-cli-ops'
& "$skillRoot\scripts\bootstrap.ps1"
& "$skillRoot\scripts\inspect.ps1"
& "$skillRoot\scripts\capacity.ps1"
& "$skillRoot\scripts\verify-drive-mount.ps1" -SessionName 'drive-cli-mount-verify-01'
& "$skillRoot\scripts\generate-smoke.ps1" -SessionName 'drive-cli-generation-smoke-01'
```

Read [SKILL.md](SKILL.md) first. It defines the acceptance evidence, safe session naming, OAuth handling, and stop conditions. The detailed references cover zero-base setup, troubleshooting, and H3/A100 operation.
