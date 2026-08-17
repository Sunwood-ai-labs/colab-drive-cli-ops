# H3/A100へ進むときの運用

CPUのmount検証とMP4 smokeが完了した後だけ読む。本番H3生成はこのスキルのCPU smokeとは別物であり、モデルキャッシュ、入力、prompt、実行時間、出力codecを別途受入条件にする。

## コストガード

- `capacity.ps1`でDriveのFree/Used/Totalを確認する。これはストレージ容量であり、Colab CUではない。
- Colab CLIはアカウントのCU残高を返さない。CUを確認できないままA100を起動する場合は、費用・CUが未確認であることを明示する。
- CPUのverify/smokeにはA100を使わない。
- A100を起動する前に、既存のA100/有料GPUセッションがないことを名前で確認し、今回の固有session名を決める。
- 本番生成が終わったら、結果のreadbackと実測を先に行い、不要なruntimeを停止する。

## 推奨のジョブ構造

Windows側から、固有名でA100 sessionを作る例。これは本番ジョブの骨格であり、必要な場合だけ実行する。

```powershell
$skillRoot = Join-Path $env:USERPROFILE '.codex\skills\colab-drive-cli-ops'
$colab = Join-Path $env:USERPROFILE '.local\bin\colab.exe'
$session = 'h3-drive-a100-job-01'
& $colab --auth=oauth2 sessions
& $colab --auth=oauth2 new -s $session --gpu A100
```

開始直後に、実際に選ばれたGPUとruntime状態をCLI出力またはジョブ内ログへ記録する。Colab CLIがGPU種別を返さない場合は、ジョブ側で `nvidia-smi` を実行して記録する。GPUが確認できないままH3生成を成功扱いにしない。

## Driveキャッシュを直接使う

`verify-drive-mount.ps1`で使ったrclone mount経路を、H3ジョブにも同じ構造で組み込む。

1. Windows側の`rclone.conf`を、そのジョブの一時runtimeへ `colab upload` する。
2. runtime内でrclone Linux binaryを取得または既存キャッシュから再利用する。
3. `rclone mount remote: /content/drive --vfs-cache-mode full --poll-interval 0` を起動する。
4. Drive上のモデルキャッシュと入力だけをオンデマンドで読む。Drive全体をWindowsへ同期しない。
5. 出力、ログ、GPUサンプル、実測JSONをDrive上のジョブ固有フォルダへ保存する。
6. mountを外し、`rclone.conf`、zip、runtime一時ファイルを削除してから停止する。

mountのためのrclone設定はrefresh tokenを含む。共有リンク、ログ、生成物、レポートへ書き出さない。スクリプトは検証後にruntime内の設定を削除するが、プロセス異常終了時はColab runtimeが終了するまで残る可能性があるため、設定を長時間残す運用にしない。

## H3成果物のゲート

最低限、次を一つのジョブmanifestへ保存する。

```text
input image path and SHA256
prompt file and prompt version
shot 1..7 / timecode / audio specification
model and cache path
GPU type and measured runtime
output path and SHA256
MP4/WebM codec, width, height, duration, frame rate
representative frames or contact sheet
Drive readback result
session stop result
```

「生成APIが返った」「拡張子がmp4」「ローカルにファイルがある」だけでは完了にしない。実出力を`ffprobe`で読み、代表フレームを確認し、Drive側のreadbackを行う。ユーザーへ共有する場合は、ローカルパスだけでなく、実際に検証したTailnet HTTPS URLを別の共有ゲートで確認する。

## 停止

```powershell
& "$skillRoot\scripts\stop-owned-session.ps1" -SessionName 'h3-drive-a100-job-01'
```

同名sessionが消えたことを確認してから、実行結果を `verified` または `unverified` として報告する。別のsessionを止める必要がある場合は、所有者と目的を確認してから別途判断する。
