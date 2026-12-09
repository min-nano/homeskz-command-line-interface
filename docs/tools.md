# ツール

`hkz call <ツール> [<引数の JSON>]` で呼び出します。一覧は `hkz tools` でも取得できます（`status` が `todo` のものは未実装で、`not_implemented` を返します）。表は `bridge/HkzBridge.psm1` の `$script:Tools` と対応しており、変更する場合は両方を直します。

| ツール | 種類 | 状態 | 引数 | 結果 |
| --- | --- | --- | --- | --- |
| `ping` | read | 実装済み | なし | `bridge_version`・`protocol`・`pid`・`powershell`・`homeskz_running` |
| `tools` | read | 実装済み | なし | `protocol`・`tools`（`name`・`kind`・`status`・`description`） |
| `app.open` | app | 実装済み※ | `path`: .HK5 の絶対パス | `pid`・`path` |
| `ui.read` | read | 実装済み | `window`※2 | `hkz-ui.ps1 read` の出力 |
| `ui.tabs` | read | 実装済み | `window`※2 | `hkz-ui.ps1 tabs` の出力 |
| `ui.tab` | ui | 実装済み | `name`: タブの見出し、`window`※2 | `hkz-ui.ps1 tab` の出力 |
| `ui.press` | ui | 実装済み | `name`: ボタンの文字、`window`※2 | `hkz-ui.ps1 press` の出力 |
| `ui.press_at` | ui | 実装済み | `panel`: パネルの大きさ（`"<幅>x<高さ>"`）、`width`: ボタンの幅（整数）、`offset`: パネルの中での位置（`"<x>,<y>"`。省略可）、`window`※2 | `hkz-ui.ps1 press-at` の出力 |
| `ui.menu` | ui | 実装済み | `path`: メニューの名前の配列（`>` を含まない）、`window`※2 | `hkz-ui.ps1 menu` の出力 |
| `ui.set_text` | ui | 実装済み | `name`: 入力欄の見出し（ラベルの文字）、`text`: 入れる文字、`window`※2 | `hkz-ui.ps1 set-text` の出力 |
| `ui.select` | ui | 実装済み | `name`: 選択肢の見出し（ラベルの文字）、`item`: 選ぶ項目、`window`※2 | `hkz-ui.ps1 select` の出力 |
| `ifc.import` | ui | TODO | `path`: .ifc | 未定 |
| `calc.run` | ui | TODO | なし | 未定 |
| `report.export_pdf` | ui | TODO | `to`: .pdf | 未定 |
| `ifc.export` | ui | TODO | `to`: .ifc | 未定 |

種類: `read` は何も変更しない、`ui` は HomesKZ2 の画面を操作する、`app` は HomesKZ2 を起動・終了する。

※ `app.open` は Ver.5.16A で、ブリッジ経由で物件を開けることを確認済みです。

※2 `window` は省略できます。操作する HomesKZ2 の窓を、タイトルの一部で指定します（ダイアログなど）。省略すると、HomesKZ2 の表示されている窓のうち最初に見つかったものです。

`ui.*` は全て Ver.5.16A で、ブリッジ経由で確認済みです（[「IFC読込」の手順](#ifc読込の手順確認済みの範囲)）。

## `app.open`

```powershell
'{"path":"C:\\work\\sample.HK5"}' | hkz call app.open -
# {"pid":5678,"path":"C:\\work\\sample.HK5"}
```

- HomesKZ2 は、引数の末尾に空白があると例外で終了します。そのため、前後に空白のあるパスは `invalid_args` で拒否します。
- 相対パス・拡張子が `.HK5` 以外・存在しないファイルも `invalid_args` です。
- HomesKZ2.exe の場所は、ブリッジの `-HomesKZExe`（環境変数 `HKZ_EXE`）で変更できます。既定は `C:\HomesKZ\HomesKZ2.exe` です。
- 起動を待ちません。開き終わったかは、`ui.read` などで呼び出し元が確認します。起動画面（「起動ライセンス選択」）では［起動］を `ui.press_at`（`{"panel":"974x83","width":190,"window":"ようこそ"}`、Ver.5.16A・表示倍率 100%）で押します。開き終わると「データを開きました。」の窓が出るので `ui.press`（`{"name":"OK"}`）で閉じます。
- HomesKZ2 の起動のコマンドラインは `"<HomesKZ2.exe>" "<パス>"` ちょうどにします。Windows PowerShell 5.1 の `Start-Process` は末尾に空白を付けるため使いません（HomesKZ2 が「パスに無効な文字が含まれています」で終了する）。

## 「IFC読込」の手順（確認済みの範囲）

Ver.5.16A で、自作の IFC2x3（通り芯 2×2・壁 4・柱 4）を、次の手順で「IFC読込設定」の OK まで進められることを確認しました。

```powershell
$OutputEncoding = New-Object System.Text.UTF8Encoding $false
'{"path":["ファイル(F)","IFCファイル読込"]}' | hkz call ui.menu -            # completed:false（ダイアログが開いたまま）
'{"name":"OK","window":"IFC読込について"}' | hkz call ui.press -             # 説明の窓を閉じる
'{"name":"ファイル名(&N):","text":"C:\\work\\box.ifc","window":"IFCファイル読込"}' | hkz call ui.set_text -
'{"name":"開く(&O)","window":"IFCファイル読込"}' | hkz call ui.press -
'{"name":"平屋","window":"IFC読込設定"}' | hkz call ui.press -
'{"name":"天端の基準を選択","window":"IFC読込設定"}' | hkz call ui.tab -
'{"name":"土台天端","item":"FD(GLから400mm)","window":"IFC読込設定"}' | hkz call ui.select -
'{"name":"1階床","item":"1F(GLから450mm)","window":"IFC読込設定"}' | hkz call ui.select -
'{"name":"1階小屋梁天端","item":"RF(GLから3200mm)","window":"IFC読込設定"}' | hkz call ui.select -
'{"name":"OK","window":"IFC読込設定"}' | hkz call ui.press -
```

分かったこと:

- IFC に通り芯（`IfcGrid`）が無いと「IFCファイル内に通り芯(IfcGrid)が存在しません。」で読み込めない。
- 高さは、IFC の階（`IfcBuildingStorey`）から選ぶ。選択肢は「<階の名前>(GLから<高さ>mm)」。平屋では「土台天端」「1階床」「1階小屋梁天端」の 3 つが要り、上の階ほど高くなければならない（同じ高さだと「高さ設定が適切でない箇所があります」）。そのため IFC には、土台天端・1階床・小屋梁天端に当たる 3 つの階を作る。
- 「エンティティごとの読込先設定」の表で、`IfcGrid` の「読込先部位」の既定は「読み込まない」。このままでは OK で「通り芯として読み込むエンティティが設定されていません。」となる。この表は UI Automation・MSAA に中身を公開しておらず、`hkz-ui.ps1` ではまだ操作できない（[ロードマップ](roadmap.md)）。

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
hkz-ui.ps1 press-at -Panel <幅>x<高さ> -Width <幅> [-Offset <x>,<y>] [-Window <タイトルの一部>]
hkz-ui.ps1 menu     -Path <メニュー>[><項目>...] [-Window <タイトルの一部>]
hkz-ui.ps1 set-text -Name <見出し> -Text <文字> [-Window <タイトルの一部>]
hkz-ui.ps1 select   -Name <見出し> -Item <項目> [-Window <タイトルの一部>]
```

| サブコマンド | 動作 | 結果 |
| --- | --- | --- |
| `read` | 窓の表示されている文字（STATIC）・ボタン（BUTTON）と、ステータスバーを読む | `title`・`windows`（HomesKZ2 の窓のタイトルの一覧）・`status`・`labels`・`buttons`（`text`・`enabled`） |
| `tabs` | 表示されているタブコントロールの見出しを読む | `count`・`current`・`labels` |
| `tab` | タブを切り替える。`TCM_SETCURFOCUS` で切り替わらなければ、`TCM_SETCURSEL` と `TCN_SELCHANGE` の通知で切り替える | `index`・`current`・`method`・`panelChanged` |
| `press` | 文字が完全に一致する、表示されていて有効なボタンを 1 つだけ押す（MSAA の既定の動作。できなければ `BM_CLICK`） | `hwnd`・`method`・`completed`※ |
| `press-at` | 文字のない画像ボタンを、親のパネルの大きさとボタンの幅（同じものが複数あればパネルの左上からの位置 `-Offset` も）で 1 つに特定して押す。見つからない・複数あるときは、候補の位置をエラーに書く | `offset`・`hwnd`・`method`・`completed`※ |
| `menu` | メニューバーの項目を、名前（完全一致）でたどって選ぶ | `path`・`completed`※ |
| `set-text` | 見出し（文字が完全に一致するラベル）の右か下にある、最も近い入力欄に文字を入れる（`WM_SETTEXT`。ファイルの選択画面のようにコンボボックスの中の入力欄も対象） | `hwnd`・`text`（入れた後の文字） |
| `select` | 見出しの右か下にある、最も近いコンボボックスの項目を選ぶ（`CB_SETCURSEL` と、利用者が選んだときと同じ `CBN_SELCHANGE`・`CBN_SELENDOK` の通知） | `index`・`items`・`completed`※ |

※ `completed` が `false` のときは、HomesKZ2 が操作に応えてモーダルの窓（ダイアログ・メッセージ）を開いたまま、まだ処理を終えていないことを表します。HomesKZ2 はモーダルの窓が閉じるまで操作から戻らないので、`hkz-ui.ps1` は 2 秒だけ待って結果を返します。開いた窓は `read` で確かめます。

- 標準出力に JSON を 1 行だけ書きます（UTF-8）。
  - 成功: 結果を書き、終了コード 0
  - 失敗: `{"error":{"code":"...","message":"..."}}` を書き、終了コード 1。`code` は[通信規則のエラーコード](protocol.md#エラーコード)から選びます（不明なら `tool_failed`）
- HomesKZ2 のプロセスの窓だけを操作します。座標を指定したクリックは行いません。
- 見つからない・複数ある・無効なボタンは押さずに `tool_failed` を返します。引数の不足は `invalid_args` です。
- ブリッジは 1 回の操作ごとに、自身と同じ PowerShell（`powershell.exe` または `pwsh.exe`）の子プロセスで実行します。45 秒で終わらなければ子プロセスを止めて `tool_failed` を返します（後の要求を止めないため）。

これまでに分かっている画面の性質（Ver.5.16A）:

- 入力画面のタブは Win32 のタブコントロールで、見出しは Win32 で読み、`TCM_SETCURFOCUS` で切り替えられる
- ボタンは MSAA の既定の動作で押せる
- 起動画面のボタンは文字のない画像ボタンなので、パネルの大きさとボタンの幅で判別する（`press-at`）
- ライセンスが見つからないと、起動画面（タイトル「ホームズ君「構造EX」 へようこそ」）に「起動ライセンス選択」と「選択可能なライセンスが見つかりませんでした。」が表示され、入力画面に進まない
- 入力画面のメニューは名前で特定できる
- メインの画面（物件を開いた後）のボタンは全て文字のない画像ボタンで、同じ大きさのものが多い（`press-at` の `-Offset` で区別する）
- ファイルの選択画面（コモンダイアログ）は、UI Automation で子孫をたどると非常に遅い（シェルの一覧を含むため）。`read` はステータスバーを窓の直下だけで探し、`set-text` は Win32 で探す
