# ツール

`hkz call <ツール> [<引数の JSON>]` で呼び出します。一覧は `hkz tools` でも取得できます（`status` が `todo` のものは未実装で、`not_implemented` を返します）。表は `bridge/HkzBridge.psm1` の `$script:Tools` と対応しており、変更する場合は両方を直します。

| ツール | 種類 | 状態 | 引数 | 結果 |
| --- | --- | --- | --- | --- |
| `ping` | read | 実装済み | なし | `bridge_version`・`protocol`・`pid`・`powershell`・`homeskz_running` |
| `tools` | read | 実装済み | なし | `protocol`・`tools`（`name`・`kind`・`status`・`description`） |
| `app.open` | app | 実装済み※ | `path`: .HK5 の絶対パス | `pid`・`path` |
| `ui.read` | read | `hkz-ui.ps1` 待ち | なし | `hkz-ui.ps1 read` の出力 |
| `ui.tabs` | read | `hkz-ui.ps1` 待ち | なし | `hkz-ui.ps1 tabs` の出力 |
| `ui.tab` | ui | `hkz-ui.ps1` 待ち | `name`: タブの見出し | `hkz-ui.ps1 tab` の出力 |
| `ui.press` | ui | `hkz-ui.ps1` 待ち | `name`: ボタンの名前（MSAA） | `hkz-ui.ps1 press` の出力 |
| `ui.press_at` | ui | `hkz-ui.ps1` 待ち | `x`・`y`: 整数 | `hkz-ui.ps1 press-at` の出力 |
| `ui.menu` | ui | `hkz-ui.ps1` 待ち | `path`: メニューの名前の配列 | `hkz-ui.ps1 menu` の出力 |
| `ifc.import` | ui | TODO | `path`: .ifc | 未定 |
| `calc.run` | ui | TODO | なし | 未定 |
| `report.export_pdf` | ui | TODO | `to`: .pdf | 未定 |
| `ifc.export` | ui | TODO | `to`: .ifc | 未定 |

種類: `read` は何も変更しない、`ui` は HomesKZ2 の画面を操作する、`app` は HomesKZ2 を起動・終了する。

※ `app.open` は `"C:\HomesKZ\HomesKZ2.exe" "<パス>"` で開けることを Ver.5.16A で手作業で確認済みですが、ブリッジ経由ではまだ確認していません。

## `app.open`

```powershell
'{"path":"C:\\work\\sample.HK5"}' | hkz call app.open -
# {"pid":5678,"path":"C:\\work\\sample.HK5"}
```

- HomesKZ2 は、引数の末尾に空白があると例外で終了します。そのため、前後に空白のあるパスは `invalid_args` で拒否します。
- 相対パス・拡張子が `.HK5` 以外・存在しないファイルも `invalid_args` です。
- HomesKZ2.exe の場所は、ブリッジの `-HomesKZExe`（環境変数 `HKZ_EXE`）で変更できます。既定は `C:\HomesKZ\HomesKZ2.exe` です。
- 起動を待ちません。開き終わったかは、`ui.read` などで呼び出し元が確認します。

## 日本語を含む引数

Windows PowerShell 5.1 は、外部コマンドへのパイプを既定で ASCII に変換するため、日本語が `?` になります。標準入力で日本語を渡す前に、次を実行してください（PowerShell 7 では不要です）。

```powershell
$OutputEncoding = New-Object System.Text.UTF8Encoding $false
```

## `hkz-ui.ps1` の取り決め

`bridge/hkz-ui.ps1` は、HomesKZ2 の窓を UI Automation / MSAA で操作するスクリプトです。リポジトリにあるのは**インターフェースだけを定めた仮のもの**で、全てのサブコマンドが `not_implemented` を返します。開発用の計算機で動いている実装を、今後この取り決めに合わせて取り込みます（[ロードマップ](roadmap.md)）。

```
hkz-ui.ps1 read
hkz-ui.ps1 tabs
hkz-ui.ps1 tab      -Name <見出し>
hkz-ui.ps1 press    -Name <名前>
hkz-ui.ps1 press-at -X <整数> -Y <整数>
hkz-ui.ps1 menu     -Path <メニュー>[><項目>...]
```

- 標準出力に JSON を 1 行だけ書きます。
  - 成功: 結果を書き、終了コード 0
  - 失敗: `{"error":{"code":"...","message":"..."}}` を書き、終了コード 1。`code` は[通信規則のエラーコード](protocol.md#エラーコード)から選びます（不明なら `tool_failed`）
- HomesKZ2 のプロセスの窓だけを操作します。
- ブリッジは 1 回の操作ごとに、自身と同じ PowerShell（`powershell.exe` または `pwsh.exe`）の子プロセスで実行します。

これまでに分かっている画面の性質（Ver.5.16A）:

- 入力画面のタブは Win32 のタブコントロールで、見出しは Win32 で読み、`TCM_SETCURFOCUS` で切り替えられる
- ボタンは MSAA の名前で押せる
- 起動画面のボタンは文字のない画像ボタンなので、位置と大きさで判別する（`press-at`）
- 入力画面のメニューは名前で特定できる
