# ゼロベース構築手順

この手順は、別のWindows PCでこのスキルを初めて使うときの順番を固定する。実行場所は通常のWindows PowerShellであり、WSLではない。

## 0. 前提確認

必要なものは、Windows 10/11、Microsoft Store版App Installerに含まれる `winget`、Colabを使うGoogleアカウント、Driveへ書き込める権限、Google Cloudプロジェクトを作成できる権限である。GPUやColab Compute UnitはCPU検証には不要である。

`winget` がない場合は、Microsoft StoreのApp Installerを更新してからPowerShellを開き直す。PowerShellの実行ポリシーでスクリプトが止まる場合だけ、現在のプロセスに限定して次を実行する。

```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass
```

スキルのインストール先を確認する。ユーザー名はPCごとに異なる。

```powershell
$skillRoot = Join-Path $env:USERPROFILE '.codex\skills\colab-drive-cli-ops'
Test-Path -LiteralPath $skillRoot
```

別PCへ移すときは、このskill rootを`SKILL.md`だけでなく、`agents`、`scripts`、`references`を含めて丸ごと`%USERPROFILE%\.codex\skills\colab-drive-cli-ops`へコピーする。認証ファイルや生成物はコピーしない。スキルを配置した後にCodexを再起動またはスキル一覧を再読込する。

スキル直下の`.env`を、そのPCの非秘密設定として編集する。`.env.example`を基準にし、remote名、Driveフォルダ、rclone版、任意の成果物保存先だけを記載する。

```powershell
Get-Content -LiteralPath (Join-Path $skillRoot '.env')
```

`token.json`、OAuth client secret、refresh token、`rclone.conf`の内容は`.env`へ入れない。`-RemoteName`、`-DriveFolder`、`-RcloneVersion`などの明示引数を渡した場合は、その実行だけ`.env`より優先される。

認証ファイルはパスだけを`.env`へ置ける。`COLAB_TOKEN_PATH`はColab CLI標準パスの表示用で、標準以外へ変更するとエラーになる。`RCLONE_CONFIG_PATH`と`RCLONE_CLIENT_JSON_PATH`は`%USERPROFILE%`や`%APPDATA%`を展開して解決するため、ユーザー名を直書きせずに済む。

## 1. CLIを導入する

管理者権限を要求しない通常のPowerShellで実行する。

```powershell
& "$skillRoot\scripts\bootstrap.ps1"
```

このスクリプトは、なければ `winget` で `uv` と `rclone` を導入し、`uv tool install --upgrade google-colab-cli` を実行し、設定ディレクトリを作る。インストール後はPATHを読み直すため、新しいWindows PowerShellを開く。

```powershell
colab version
rclone version
& "$skillRoot\scripts\bootstrap.ps1" -CheckOnly
```

現行環境での目安は `google-colab-cli 0.6.0`、`rclone 1.75.x` だが、別PCでは新しい版になり得る。バージョンを固定する必要がある場合は、実行前に変更理由と互換性を記録する。

## 2. Colab CLI OAuthを一度だけ行う

```powershell
colab --auth=oauth2 sessions
```

URLが表示された場合は、ユーザーが既存のブラウザタブで一度だけ承認する。Codexやスクリプトは新しいタブを開かない。承認後、PowerShellに戻って同じコマンドを再実行し、`No active sessions found on server` が出れば「認証済みで、現在セッションはない」という意味である。

CLIのrefresh tokenは次に保存される。

```text
%USERPROFILE%\.config\colab-cli\token.json
```

このファイルをColab VM、Drive、Git、バックアップ共有へコピーしない。PC移行時は移行先でOAuthをやり直すのが安全であり、tokenをチャットやUSBへ持ち出さない。

## 3. Drive用OAuth clientを一度だけ作る

Google Cloud Consoleで次を行う。

1. 専用のGoogle Cloud projectを作成する。
2. Google Drive APIを有効化する。
3. Google Auth PlatformのBranding/Audienceを設定する。Externalの場合は自分のGoogleアカウントをTest userに追加する。
4. OAuth Clientを `Desktop app` として作成する。
5. ダウンロードしたclient JSONを、Git管理外のローカル保護フォルダへ置く。

既存プロジェクトやclientを別PCに無断で流用しない。Drive scopeは通常 `drive` を使う。より狭い権限にできる場合は設計を変えずに `drive.file` 等を選べるが、既存の任意フォルダをmountして読む用途では権限不足になり得る。

公式の準拠先:

- [Google Drive APIを有効化する](https://cloud.google.com/apis/docs/getting-started)
- [Google Drive API Python quickstart](https://developers.google.com/workspace/drive/api/quickstart/python)
- [Drive APIのOAuth scope](https://developers.google.com/drive/api/guides/api-specific-auth)

## 4. rclone remoteを作る

client JSONの中身を表示せず、`.env`の`RCLONE_CLIENT_JSON_PATH`からファイルパスを読む。

```powershell
& "$skillRoot\scripts\configure-rclone-remote.ps1"
```

初回はrcloneが認可URLを表示する。これも既存ブラウザでユーザーが一度だけ承認する。承認後の認証情報はWindows側の次のファイルに保存される。

```text
%APPDATA%\rclone\rclone.conf
```

このファイルは秘密情報である。スクリプトはclient secretやtokenを出力しないが、起動中のプロセス引数を監視するツールがある環境では実行しない。認証後はclient JSONとrclone configを厳格なACLのローカル領域に置く。

作成直後に次を実行する。

```powershell
& "$skillRoot\scripts\inspect.ps1"
& "$skillRoot\scripts\capacity.ps1"
```

`remote_present=true`、`rclone_config_present=true`、Drive quotaのJSONが読めることを確認する。Drive容量が読めても、Colab mountやCU残高が確認できたことにはならない。

## 5. CPUだけで実測する

検証前に既存セッション一覧を目視し、今回の名前が使われていないことを確認する。スクリプトは同名なら開始を拒否する。

```powershell
$verifyDir = Join-Path (Get-Location) 'colab-drive-artifacts\mount-verify'
& "$skillRoot\scripts\verify-drive-mount.ps1" `
  -SessionName 'drive-cli-mount-verify-01' `
  -OutputDir $verifyDir
```

指定フォルダが存在しない場合、検証スクリプトがその名前の空フォルダをDriveに作る。成功条件は、`status=VERIFIED`、`gpu=CPU`、`browser_used=false`、指定Driveフォルダが見える、probeのwrite/read/deleteが成功、`unmounted=true`、最後に同名セッションが存在しない、である。別のColabセッションがある場合でも、それを止めたことを意味しない。

次に生成からDrive readbackまでを確認する。

```powershell
$smokeDir = Join-Path (Get-Location) 'colab-drive-artifacts\generation-smoke'
& "$skillRoot\scripts\generate-smoke.ps1" `
  -SessionName 'drive-cli-generation-smoke-01' `
  -OutputDir $smokeDir
```

これはH3ではなく、CPUで30フレームの小さなH.264 MP4を作る接続テストである。`generation-smoke-result.json`、MP4の存在、codec、幅、高さ、尺、Drive readback、unmount、対象session消滅を確認する。成功していない状態で本番A100へ進まない。

## 6. 日常運用

開始前:

```powershell
& "$skillRoot\scripts\inspect.ps1"
& "$skillRoot\scripts\capacity.ps1"
```

作業中は、必ずジョブごとに固有のsession名を使う。Colab runtimeへのファイル転送は `colab upload`、実行は `colab exec`、結果取得は `colab download` とし、失敗時は後続downloadを自動で呼ばない。Drive mountを使うジョブは設定ファイルを一時転送し、ジョブのfinallyで削除する。

終了時:

```powershell
& "$skillRoot\scripts\stop-owned-session.ps1" -SessionName 'drive-cli-generation-smoke-01'
```

自分が作った名前だけを渡す。別スレッド・別ユーザーのセッション名を推測して止めない。
