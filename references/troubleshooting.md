# 障害切り分けと再発防止

最初に状態を `verified`、`implemented but unverified`、`blocked`、`hypothesis` のいずれかに分ける。ファイルが存在すること、HTTP 200、`colab new` が返ったことだけでは実運用成功とは呼ばない。

## よくある症状

| 症状 | まず確認 | 正しい処置 |
|---|---|---|
| `colab` が見つからない | 新しいPowerShellで `Get-Command colab.exe`、`colab version` | `bootstrap.ps1`後に新しいshellを開く。WSLへ切り替えない |
| `rclone` が見つからない | `Get-Command rclone.exe`、`rclone version` | `bootstrap.ps1`を再実行し、新しいshellを開く |
| `.env` の値が反映されない | スキル直下の`.env`、キー名、明示引数 | `.env`のキーを確認する。明示した`-RemoteName`等は`.env`より優先される |
| `.env` の構文エラー | `key=value`形式、未閉じ引用符、不要な行 | `.env.example`に合わせ、秘密値を置かずに修正する |
| `COLAB_TOKEN_PATH`でエラー | Colab CLIの`--help`と標準パス | token保存先はColab CLI側の標準パスから変更できない。`.env`には標準パスを記載する |
| tokenがない | `Test-Path $env:USERPROFILE\.config\colab-cli\token.json` | `colab --auth=oauth2 sessions`を一度だけ実行。token内容は読まない |
| `sessions` が0件 | `No active sessions found on server` | 認証済みなら正常。セッションがないことと認証失敗を混同しない |
| rcloneが認可URLを出す | `rclone config create`の出力 | 人間が既存ブラウザで一度だけ承認する。スクリプトは新規タブを開かない |
| `drivemount` がブラウザ認証待ち | ColabのDriveFS経路を使用している | ブラウザ禁止条件ではその経路を完了扱いにしない。rclone remoteを使う |
| remote既存エラー | `rclone listremotes` | `-Force`を使う前にremote名が本当に自分のものか確認。別remoteを削除しない |
| Drive folderが見えない | `rclone lsd remote:`、スペル、Drive権限 | remoteのGoogleアカウント、scope、フォルダ名を確認。A100へ進まない |
| FUSE mountが20秒で起きない | result JSONの`fuse_helpers`と`log_tail` | 1回だけログを確認。`fuse3`導入やruntime状態を直してから判断する。無限pollingしない |
| `ffmpeg/ffprobe`がない | CPU runtimeのコマンド存在 | smokeは`blocked`。H3本番を代用にしない |
| `colab exec`が非ゼロ | 直後の終了コードとコマンド出力 | downloadや再試行を自動開始しない。対象sessionを停止し、原因を保存 |
| MP4があるが再生できない | `ffprobe`のcodec、幅、高さ、尺、代表フレーム | MP4実物を再検査する。ファイル名や拡張子だけで成功と呼ばない |
| CUを知りたい | `capacity.ps1`の`NOT_READ_BY_CLI` | CLIが返さないことを明示。Drive容量やGPU時間をCUと換算しない |
| 別セッションが残っている | `colab sessions`の名前 | `stop-owned-session.ps1`へ自分の完全一致名だけ渡す。全停止しない |
| 同じ名前で開始できない | `sessions`の完全な一覧 | 既存名を再利用せず、別の固有名を付ける |

## 失敗時の順番

1. その時点のPowerShell出力、session名、remote名、result JSONパスを保存する。秘密値は除く。
2. `colab exec`の終了コードを確認する。非ゼロなら成果物downloadを開始しない。
3. 自分が作ったsessionだけを停止する。停止後に同名が消えたか一度だけ再確認する。
4. `inspect.ps1`で別セッションとremoteの状態を読み直す。
5. 原因が認証、権限、runtime、FUSE、codec、容量のどれかに分類できてから、修正後に一回だけ再実行する。

同じ条件での自動リトライ、別A100の追加起動、PowerShellの無期限待機、全session停止は禁止する。

## 認証の境界

次の三つを別の証拠として扱う。

- Colab CLI `token.json`: Colab APIでsessionを作れる証拠。
- rclone `rclone.conf`: rcloneがDrive APIへアクセスできる証拠。
- Colab runtime内の実mount/read/write: 新しく作ったruntimeでDriveを実際に使えた証拠。

一つ目だけ、二つ目だけ、またはHTTP成功だけで三つ目を推定しない。runtimeを作り直した場合は、新runtimeでmount/read/writeを再確認する。

## Windowsについて

公式Colab CLIのREADMEがWindowsを公式対応外としているため、別PCでPowerShellネイティブ経路が失敗しても「設定が一つ足りない」と決めつけない。`colab version`、`colab sessions`、実行時のエラー、OS、CLI版を記録し、未検証のままWSLや別の認証方式へ拡張しない。
