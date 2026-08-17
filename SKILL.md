---
name: colab-drive-cli-ops
description: Use when a Windows-native PowerShell workflow must bootstrap and operate Google Colab from the CLI, keep the Colab OAuth token local, connect a Colab runtime to Google Drive without copying the whole Drive locally, verify CPU-only mount/read/write behavior, run a bounded generation smoke test, or prepare a cost-controlled H3/A100 job. Use for zero-base setup on another PC, browserless-after-one-time-OAuth operation, session cleanup, quota inspection, and troubleshooting.
---

# Colab Drive CLI Ops

このスキルは、WindowsネイティブPowerShellから `google-colab-cli` と `rclone` を使い、Colab VM上でDriveをオンデマンド利用する運用を組み立てる。初回のGoogle OAuth同意だけは人間が既存ブラウザで行う。それ以降のセッション作成、ファイル転送、実行、Drive mount、read/write、成果物取得、停止、検証はCLIで行う。

## 絶対条件

- WSL、Git Bash、Linux VM、ローカルへのDrive全コピーを使わない。対象はWindows native PowerShell。
- 公式の `google-colab-cli` READMEは現在Linux/macOSのみを案内している。Windows経路はこの環境で実測した実験的運用であり、別PCで動くことを保証しない。失敗時は `blocked` と記録し、勝手にWSLへ切り替えない。
- `%USERPROFILE%\.config\colab-cli\token.json` と `%APPDATA%\rclone\rclone.conf` の内容を表示、Git登録、Driveアップロード、チャット貼り付けしない。
- スキルフォルダ直下の `.env` にはremote名、Driveフォルダ、rclone版などの非秘密設定だけを置く。token、client secret、refresh token、`rclone.conf`の内容は置かない。
- スクリプト引数を明示した場合は引数を優先し、未指定時は `.env`、プロセス環境変数、安全な既定値の順で解決する。
- 検証はCPUセッションだけで行う。A100や有料GPUを起動して疎通確認しない。
- `colab sessions` の全停止を使わない。作成した固有名だけを止め、既存の別セッションを保持する。
- `verified` は実物のファイル、codec、解像度、尺、Drive readback、アンマウント、対象セッション消滅を確認した場合だけ使う。
- CU残高はColab CLIから取得できない。Drive容量、GPU種別、実行時間をCU残高の代わりに報告しない。

## 標準フロー

1. `.env` を確認し、別PCではremote名・Driveフォルダ・rclone版などの非秘密値だけを編集する。
2. `scripts/bootstrap.ps1` で `uv`、`google-colab-cli`、`rclone` を導入する。
3. 新しいPowerShellで `colab version` と `rclone version` を確認する。
4. 初回だけ `colab --auth=oauth2 sessions` を実行し、表示されたURLをユーザーが既存ブラウザで承認する。Colabの `token.json` はWindowsに残す。
5. Google CloudでDrive APIとDesktop OAuth clientを一度だけ用意し、`scripts/configure-rclone-remote.ps1` でrclone remoteを作る。ここも同意画面だけ人間操作であり、スキルはブラウザを開かない。
6. `scripts/inspect.ps1` と `scripts/capacity.ps1` で認証、remote、Drive容量、既存セッションを読む。
7. `scripts/verify-drive-mount.ps1` をCPUで実行し、Colab VM内のFUSE mount、指定フォルダ、書込→読戻し→削除、unmountを確認する。
8. `scripts/generate-smoke.ps1` をCPUで実行し、短いH.264 MP4を生成、Driveへ保存、API経由でサイズをreadback、ローカルへdownloadする。
9. ここまでが `VERIFIED` になってから、必要なH3/A100ジョブを実行する。詳細は [references/h3-operation.md](references/h3-operation.md) を読む。
10. 終了時は `scripts/stop-owned-session.ps1 -SessionName <作成した名前>` を使い、対象名だけが消えたことを再確認する。

## スクリプトの使い分け

- `bootstrap.ps1`: ゼロベース導入。`-CheckOnly` は環境の存在確認だけ。
- `inspect.ps1`: tokenの存在、rclone configの存在、remote、Drive容量、Colabセッションを秘密値なしで表示。
- `configure-rclone-remote.ps1`: 指定したDesktop OAuth JSONから、指定したremoteだけを作成。既存remoteは `-Force` がない限り変更しない。
- `capacity.ps1`: DriveのTotal/Used/Freeを取得。CUは `NOT_READ_BY_CLI` と明示。
- `verify-drive-mount.ps1`: CPU限定のmount/read/write/delete/unmount検証。configは一時転送し、remote側で削除する。
- `generate-smoke.ps1`: CPU限定の手続き的な短いMP4生成とDrive readback。H3本番生成ではない。
- `stop-owned-session.ps1`: 指定名が存在する場合だけ停止。名前が違うセッションは触らない。

## `.env` 設定

スキル直下の `.env` を設定の正本とする。標準キーは `COLAB_DRIVE_REMOTE`、`COLAB_DRIVE_SCOPE`、`COLAB_DRIVE_FOLDER`、`COLAB_DRIVE_OUTPUT_FOLDER`、`COLAB_RCLONE_VERSION`、標準tokenパスの表示用 `COLAB_TOKEN_PATH`、`RCLONE_CONFIG_PATH`、Drive用OAuth JSONのパス `RCLONE_CLIENT_JSON_PATH`、任意のローカル成果物ルート `COLAB_ARTIFACT_ROOT` である。パス値は `%USERPROFILE%` / `%APPDATA%` を含められる。`.env.example` を別PCの初期テンプレートとして使う。認証情報はこのファイルへ移さない。

## 実行時の受入契約

毎回、次の値を先に固定する。

```text
remote name        : 既存または今回作成するrclone remoteの正確な名前
session name       : この実行で作る固有名（既存名なら開始しない）
verification mode  : CPU / no browser after OAuth / no A100
Drive path         : 検証用フォルダと成果物フォルダ
completion evidence: result JSON、実ファイル、codec、寸法、尺、Drive readback、停止後のsession確認
```

実行が非ゼロ終了、remote resultが `status != verified`、対象ファイルが存在しない、または対象セッションを停止できない場合は、後続downloadや自動再試行を開始しない。原因を記録してから、同じ条件を変えずに再実行するか、別の判断を求める。

## 詳細リファレンス

- ゼロベース構築、OAuth、別PC移行: [references/zero-base.md](references/zero-base.md)
- 障害切り分けと停止条件: [references/troubleshooting.md](references/troubleshooting.md)
- H3/A100へ進むときのキャッシュ、コスト、成果物ゲート: [references/h3-operation.md](references/h3-operation.md)

## 返却形式

最終報告は、`status`（`verified` / `unverified` / `blocked`）、使ったremote名、session名、ブラウザ要否、Drive容量、実測成果物、保存先、停止確認、未確認事項を短く返す。token、client secret、rclone configの中身は返さない。
