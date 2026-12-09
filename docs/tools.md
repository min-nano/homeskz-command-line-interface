# コマンド

`Import-Module .\HomesKZ` で読み込みます。Windows PowerShell 5.1 で、HomesKZ2 を操作するデスクトップのセッションから実行してください。失敗したときは例外を投げます。

| コマンド | 状態 | 引数 | 結果 |
| --- | --- | --- | --- |
| `Open-HkzProject` | 実装済み（Ver.5.16A で確認） | `-Path`: .HK5 の絶対パス、`-Exe`: HomesKZ2.exe（省略可）、`-TimeoutSeconds`: 画面ごとの待ち時間（既定 120） | `ProcessId`・`Path`・`Title`（メインの窓のタイトル） |
| `Import-HkzIfc` | TODO | `-Path`: .ifc | 未定 |
| `Invoke-HkzCalc` | TODO | なし | 未定 |
| `Export-HkzReport` | TODO | `-Path`: .pdf | 未定 |

TODO のコマンドは、実機で手順を確認するまで `NotImplementedException` を投げます（[ロードマップ](roadmap.md)）。コマンドの一覧は `HomesKZ.psd1` の `FunctionsToExport` と対応しており、変更する場合は両方を直します。

## `Open-HkzProject`

```powershell
Open-HkzProject C:\work\sample.HK5 -Verbose
# VERBOSE: started HomesKZ2 (process 5678)
# VERBOSE: pressed ［起動］
# VERBOSE: closed 「データを開きました。」
```

1. HomesKZ2.exe を `"<HomesKZ2.exe>" "<パス>"` ちょうどのコマンドラインで起動する。Windows PowerShell 5.1 の `Start-Process` は末尾に空白を付けるため使わない（HomesKZ2 が「パスに無効な文字が含まれています」で終了する）。
2. 起動画面（タイトルに「ようこそ」を含む窓）で、文字のない画像ボタン［起動］を押す。パネル 974×83 の中の幅 190 のボタン（Ver.5.16A・表示倍率 100%）。
3. 「データを開きました。」で始まるメッセージの OK を押す。

- HomesKZ2 は、引数の前後に空白があると例外で終了します。そのため、前後に空白のあるパスは `ArgumentException` で拒否します。相対パス・拡張子が `.HK5` 以外・存在しないファイルも同じです。
- HomesKZ2.exe の場所は `-Exe`、または環境変数 `HKZ_EXE` で変更できます。既定は `C:\HomesKZ\HomesKZ2.exe` です。
- 画面が待ち時間内に出ないときは、そのとき表示されていた HomesKZ2 の窓（タイトルと最初のラベル）を例外のメッセージに書きます。たとえば、前回 HomesKZ2 が異常終了していると「前回「構造EX」が異常終了した際のデータが残されています。このデータを復元しますか？」が先に出ます。

## 「IFC読込」の手順（確認済みの範囲）

Ver.5.16A で、自作の IFC2x3（通り芯 2×2・壁 4・柱 4）を、次の手順で「IFC読込設定」の OK の手前まで進められることを確認しました。内部の関数で書いています（[手順を調べる](#手順を調べる)）。

```powershell
& (Get-Module HomesKZ) {
    $main = @(Get-HkzTopWindow -Title '[sample.HK5]')[0]
    Invoke-HkzMenu $main 'ファイル(F)', 'IFCファイル読込'                  # 完了しない（ダイアログが開いたまま）
    Invoke-HkzButton (Wait-HkzWindow -Title 'IFC読込について') 'OK'        # 説明の窓を閉じる
    $open = Wait-HkzWindow -Title 'IFCファイル読込'
    Set-HkzFieldText $open 'ファイル名(&N):' 'C:\work\box.ifc'
    Invoke-HkzButton $open '開く(&O)'
    $set = Wait-HkzWindow -Title 'IFC読込設定'
    Invoke-HkzButton $set '平屋'
    Select-HkzTab $set '天端の基準を選択'
    Select-HkzFieldItem $set '土台天端' 'FD(GLから400mm)'
    Select-HkzFieldItem $set '1階床' '1F(GLから450mm)'
    Select-HkzFieldItem $set '1階小屋梁天端' 'RF(GLから3200mm)'
    # ここで「エンティティごとの読込先設定」の表の IfcGrid を「通り芯」にする必要がある（未解決）
}
```

分かったこと:

- IFC に通り芯（`IfcGrid`）が無いと「IFCファイル内に通り芯(IfcGrid)が存在しません。」で読み込めない。
- 高さは、IFC の階（`IfcBuildingStorey`）から選ぶ。選択肢は「<階の名前>(GLから<高さ>mm)」。平屋では「土台天端」「1階床」「1階小屋梁天端」の 3 つが要り、上の階ほど高くなければならない（同じ高さだと「高さ設定が適切でない箇所があります」）。そのため IFC には、土台天端・1階床・小屋梁天端に当たる 3 つの階を作る。
- 「エンティティごとの読込先設定」の表で、`IfcGrid` の「読込先部位」の既定は「読み込まない」。このままでは OK で「通り芯として読み込むエンティティが設定されていません。」となる。この表は独自に描画されており、UI Automation・MSAA に中身を公開していないので、まだ操作できない（[ロードマップ](roadmap.md)）。

## 手順を調べる

画面の操作は、モジュールの内部の関数で行います（[設計](design.md#画面の操作内部の関数)）。新しいコマンドの手順を調べるときは、モジュールの中で直接呼び出せます。

```powershell
Import-Module .\HomesKZ -Force
& (Get-Module HomesKZ) { Get-HkzTopWindow | ForEach-Object { Read-HkzWindow $_ } }
```

| 関数 | 動作 | 結果 |
| --- | --- | --- |
| `Get-HkzTopWindow [-Title <タイトルの一部>] [-ProcessId <n>]` | HomesKZ2 の表示されている窓を探す | `Hwnd`・`Title`・`ProcessId` |
| `Wait-HkzWindow [-Title <タイトルの一部>] [-Label <ラベルの先頭>] [-ProcessId <n>] [-TimeoutSeconds <n>]` | 窓が出るまで 0.5 秒ごとに探す | 窓 |
| `Read-HkzWindow <窓>` | 窓の表示されている文字（STATIC）・ボタン（BUTTON）と、ステータスバーを読む | `Title`・`Status`・`Labels`・`Buttons`（`Text`・`Enabled`） |
| `Invoke-HkzButton <窓> <文字>` | 文字が完全に一致する、表示されていて有効なボタンを 1 つだけ押す（MSAA の既定の動作。できなければ `BM_CLICK`） | `Method`・`Completed`※ |
| `Invoke-HkzButtonAt <窓> -PanelWidth -PanelHeight -Width [-Offset x,y]` | 文字のない画像ボタンを、親のパネルの大きさとボタンの幅（同じものが複数あればパネルの左上からの位置も）で 1 つに特定して押す。見つからない・複数あるときは、候補の位置を例外に書く | `Method`・`Completed`※ |
| `Invoke-HkzMenu <窓> <名前>, <名前>...` | メニューバーの項目を、名前（完全一致）でたどって選ぶ | 完了したか※ |
| `Select-HkzTab <窓> <見出し>` | タブを切り替える。`TCM_SETCURFOCUS` で切り替わらなければ、`TCM_SETCURSEL` と `TCN_SELCHANGE` の通知で切り替える | なし |
| `Set-HkzFieldText <窓> <見出し> <文字>` | 見出し（文字が完全に一致するラベル）の右か下にある、最も近い入力欄に文字を入れる（`WM_SETTEXT`。ファイルの選択画面のようにコンボボックスの中の入力欄も対象） | なし |
| `Select-HkzFieldItem <窓> <見出し> <項目>` | 見出しの右か下にある、最も近いコンボボックスの項目を選ぶ（`CB_SETCURSEL` と、利用者が選んだときと同じ `CBN_SELCHANGE`・`CBN_SELENDOK` の通知） | 完了したか※ |

※ 完了しなかった（`false`）ときは、HomesKZ2 が操作に応えてモーダルの窓（ダイアログ・メッセージ）を開いたまま、まだ処理を終えていないことを表します。HomesKZ2 はモーダルの窓が閉じるまで操作から戻らないので、2 秒だけ待って戻ります。開いた窓は `Get-HkzTopWindow` で確かめます。

- HomesKZ2 のプロセスの窓だけを操作します。座標を指定したクリックは行いません。
- 見つからない・複数ある・無効な部品は操作せずに例外を投げます。

これまでに分かっている画面の性質（Ver.5.16A）:

- 入力画面のタブは Win32 のタブコントロールで、見出しは Win32 で読み、`TCM_SETCURFOCUS` で切り替えられる
- ボタンは MSAA の既定の動作で押せる
- 起動画面のボタンは文字のない画像ボタンなので、パネルの大きさとボタンの幅で判別する
- ライセンスが見つからないと、起動画面（タイトル「ホームズ君「構造EX」 へようこそ」）に「起動ライセンス選択」と「選択可能なライセンスが見つかりませんでした。」が表示され、入力画面に進まない
- メッセージの窓は、本文の全体を 1 つのラベルに持つ（「データを開きました。」の後に改行とファイル名が続く）
- 入力画面のメニューは名前で特定できる
- メインの画面（物件を開いた後）のボタンは全て文字のない画像ボタンで、同じ大きさのものが多い（`-Offset` で区別する）
- WinForms の窓では、ラベルと入力欄の並び順が対応しないので、位置（右か下で最も近いもの）で対応づける
- ファイルの選択画面（コモンダイアログ）は、UI Automation で子孫をたどると非常に遅い（シェルの一覧を含むため）。ステータスバーは窓の直下だけで探し、入力欄は Win32 で探す
- メインの窓を閉じる（`WM_CLOSE`）と「ホームズ君 構造EXを終了します。よろしいですか？」が出る（保存していない変更がない場合。変更がある場合は未確認）
