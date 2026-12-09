# ツール

`hkz call <ツール> [<引数の JSON>]` で呼び出します。一覧は `hkz tools` でも取得できます（`status` が `todo` のものは未実装で、`not_implemented` を返します）。表は `bridge/HkzBridge.psm1` の `$script:Tools` と対応しており、変更する場合は両方を直します。

| ツール | 種類 | 状態 | 引数 | 結果 |
| --- | --- | --- | --- | --- |
| `ping` | read | 実装済み | なし | `bridge_version`・`protocol`・`pid`・`powershell`・`homeskz_running` |
| `tools` | read | 実装済み | なし | `protocol`・`tools`（`name`・`kind`・`status`・`description`） |
| `app.open` | app | 実装済み※ | `path`: .HK5 の絶対パス | `pid`・`path` |
| `ui.read` | read | 実装済み | `window`※2 | `hkz-ui.ps1 read` の出力 |
| `ui.tabs` | read | 実装済み | `window`※2 | `hkz-ui.ps1 tabs` の出力 |
| `ui.tab` | ui | 実装済み※3 | `name`: タブの見出し、`window`※2 | `hkz-ui.ps1 tab` の出力 |
| `ui.press` | ui | 実装済み※3 | `name`: ボタンの文字、`window`※2 | `hkz-ui.ps1 press` の出力 |
| `ui.press_at` | ui | 実装済み※3 | `panel`: パネルの大きさ（`"<幅>x<高さ>"`）、`width`: ボタンの幅（整数）、`window`※2 | `hkz-ui.ps1 press-at` の出力 |
| `ui.menu` | ui | 実装済み※3 | `path`: メニューの名前の配列（`>` を含まない）、`window`※2 | `hkz-ui.ps1 menu` の出力 |
| `ifc.import` | ui | TODO | `path`: .ifc | 未定 |
| `calc.run` | ui | TODO | なし | 未定 |
| `report.export_pdf` | ui | TODO | `to`: .pdf | 未定 |
| `ifc.export` | ui | TODO | `to`: .ifc | 未定 |

種類: `read` は何も変更しない、`ui` は HomesKZ2 の画面を操作する、`app` は HomesKZ2 を起動・終了する。

※ `app.open` は Ver.5.16A で、ブリッジ経由で HomesKZ2 が起動することを確認済みです（ライセンスの無い環境のため、確認できたのは「起動ライセンス選択」の画面まで）。

※2 `window` は省略できます。操作する HomesKZ2 の窓を、タイトルの一部で指定します（ダイアログなど）。省略すると、HomesKZ2 の表示されている窓のうち最初に見つかったものです。

※3 開発用の計算機で動いていた実装を取り込んだものです。ブリッジ経由での確認は `ui.read`・`ui.tabs`（失敗の報告）のみで、他はライセンスのある環境で確認します（[ロードマップ](roadmap.md)）。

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

`bridge/hkz-ui.ps1` は、HomesKZ2 の窓を Win32・UI Automation・MSAA で操作するスクリプトです。単体でも実行できます。

```
hkz-ui.ps1 read     [-Window <タイトルの一部>]
hkz-ui.ps1 tabs     [-Window <タイトルの一部>]
hkz-ui.ps1 tab      -Name <見出し> [-Window <タイトルの一部>]
hkz-ui.ps1 press    -Name <ボタンの文字> [-Window <タイトルの一部>]
hkz-ui.ps1 press-at -Panel <幅>x<高さ> -Width <幅> [-Window <タイトルの一部>]
hkz-ui.ps1 menu     -Path <メニュー>[><項目>...] [-Window <タイトルの一部>]
```

| サブコマンド | 動作 | 結果 |
| --- | --- | --- |
| `read` | 窓の表示されている文字（STATIC）・ボタン（BUTTON）と、ステータスバーを読む | `title`・`windows`（HomesKZ2 の窓のタイトルの一覧）・`status`・`labels`・`buttons`（`text`・`enabled`） |
| `tabs` | 表示されているタブコントロールの見出しを読む | `count`・`current`・`labels` |
| `tab` | タブを切り替える。`TCM_SETCURFOCUS` で切り替わらなければ、`TCM_SETCURSEL` と `TCN_SELCHANGE` の通知で切り替える | `index`・`current`・`method`・`panelChanged` |
| `press` | 文字が完全に一致する、表示されていて有効なボタンを 1 つだけ押す（MSAA の既定の動作。できなければ `BM_CLICK`） | `hwnd`・`method` |
| `press-at` | 文字のない画像ボタンを、親のパネルの大きさとボタンの幅で 1 つに特定して押す | `hwnd`・`method` |
| `menu` | メニューバーの項目を、名前（完全一致）でたどって選ぶ | `path` |

- 標準出力に JSON を 1 行だけ書きます（UTF-8）。
  - 成功: 結果を書き、終了コード 0
  - 失敗: `{"error":{"code":"...","message":"..."}}` を書き、終了コード 1。`code` は[通信規則のエラーコード](protocol.md#エラーコード)から選びます（不明なら `tool_failed`）
- HomesKZ2 のプロセスの窓だけを操作します。座標を指定したクリックは行いません。
- 見つからない・複数ある・無効なボタンは押さずに `tool_failed` を返します。引数の不足は `invalid_args` です。
- ブリッジは 1 回の操作ごとに、自身と同じ PowerShell（`powershell.exe` または `pwsh.exe`）の子プロセスで実行します。

これまでに分かっている画面の性質（Ver.5.16A）:

- 入力画面のタブは Win32 のタブコントロールで、見出しは Win32 で読み、`TCM_SETCURFOCUS` で切り替えられる
- ボタンは MSAA の既定の動作で押せる
- 起動画面のボタンは文字のない画像ボタンなので、パネルの大きさとボタンの幅で判別する（`press-at`）
- ライセンスが見つからないと、起動画面（タイトル「ホームズ君「構造EX」 へようこそ」）に「起動ライセンス選択」と「選択可能なライセンスが見つかりませんでした。」が表示され、入力画面に進まない
- 入力画面のメニューは名前で特定できる
