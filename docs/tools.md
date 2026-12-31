# コマンド

`Import-Module .\HomesKZ` で読み込み、HomesKZ2 を操作するデスクトップの Windows PowerShell 5.1 から実行します。失敗したときは例外を投げます（[困ったとき](#困ったとき)）。

- 確認した版は Ver.5.16A（HomesKZ2.exe 5.1.6.1）と Ver.5.20（5.2.0.0）です。Ver.5.16A で確認したのは、物件の操作・IFC・壁量計算・偏心率・梁せい計算・許容応力度計算など初めのコマンドで、図の編集などの後から加えたコマンドは Ver.5.20 だけで確認しています。表示倍率は 100 % と 125 % で確認しました。
- どの順に実行するかは [目的ごとの手順](guide.md) にあります。
- 引数の詳しい説明は `Get-Help <コマンド> -Full` で読めます。
- コマンドが画面をどう操作するかは [画面の手順（開発者向け）](screens.md) にあります。

## 共通の引数と約束

- **`-Path`**: 絶対パスか、PowerShell の今のフォルダからの相対パスです。出力先のフォルダは先に作っておきます。同じ名前のファイルがあると例外になり、`-Force` を付けると置き換えます。
- **`-ProcessId`**: HomesKZ2 が複数動いているときに、使うものを指定します。
- **`-TimeoutSeconds`**: 1 つの画面（帳票では PDF ができるまで）を待つ秒数です。大きな物件で時間切れになるときに増やします。
- **`-WhatIf`・`-Confirm`**: `Get-` で始まるものと `Open-HkzProject` を除く全てのコマンドで使えます。`-WhatIf` は引数だけを確かめ、HomesKZ2 を操作せずに、何をするかを表示します。物件の状態（指定した位置に梁があるかなど）は確かめません。何も付けなければ、確認なしで実行します。
- **`-GridX`・`-GridY`**: 図の上の点です。2 点目は `-ToGridX`・`-ToGridY` です。[図の位置の指定](#図の位置の指定) を見てください。`Add-HkzBoardWall`・`Add-HkzBeam`・`Add-HkzRoof`・`Add-HkzParapet` の以前の名前 `-FromX`・`-FromY`・`-ToX`・`-ToY` も使えます。
- コマンドは変更を保存しません。残すには `Save-HkzProject` を実行します。

表の「引数」の列では、`-ProcessId`・`-TimeoutSeconds`・`-WhatIf`・`-Confirm` を省いています。

## 物件を開く・保存する・閉じる

| コマンド | 引数 | 結果 |
| --- | --- | --- |
| `Open-HkzProject` | `-Path`: .HK5 のパス、`-Exe`: HomesKZ2.exe（省略可） | `ProcessId`・`Path`・`Title`（メインの窓のタイトル） |
| `Save-HkzProject` | `-Path`: 名前を付けて保存するときの .HK5 のパス（省略すると開いたファイルに上書き保存）、`-Force` | `Path`・`Title` |
| `Close-HkzProject` | `-DiscardChanges` | `ProcessId` |

- `Open-HkzProject` は約 30 秒かかります。HomesKZ2.exe が `C:\HomesKZ\HomesKZ2.exe` 以外にあるときは、`-Exe` か環境変数 `HKZ_EXE` で指定します。
- `Save-HkzProject` に `-Path` を付けないと、開いたファイルに確認なしで上書きします。IFC から読み込んだデータと新規のデータには、まだファイルが無いので `-Path` が要ります。
- 保存先に `C:\Users` の下など、エクスプローラーで名前が訳されて見えるフォルダや隠しフォルダは選べません。`C:\work` のような普通のフォルダを使ってください。選んだフォルダは、HomesKZ2 の次の保存先としても残ります。
- `Close-HkzProject` は、保存していない変更があると閉じずに例外にします。捨ててよければ `-DiscardChanges` を付けます。

## IFC を読み込む・出力する

| コマンド | 引数 | 結果 |
| --- | --- | --- |
| `Import-HkzIfc` | `-Path`: .ifc のパス、`-Storeys`: 階数 1〜3（省略すると `-Levels` か IFC の階の名前から決める）、`-Levels`: 高さごとの階の名前（[IFC に求められること](#ifc-に求められること)）、`-Beams`（IFC の梁を読み込む）、`-IntoCurrentPlan`（開いている物件の選択中のプランに読み込む）、`-DiscardChanges` | `Path`・`Storeys`（読み込んだ階数）・`Beams`（IFC の `IfcBeam` の数。`-Beams` が無ければ 0）・`Title` |
| `Export-HkzIfc` | `-Path`: .ifc のパス（フォルダは既存）、`-AllowUncalculated`（未計算の部位があっても出力する）、`-Force` | `Path`・`Length` |
| `Get-HkzIfcBeam` | `-Path`: `Export-HkzIfc` で出した .ifc（HomesKZ2 は使わない） | 梁ごとに `Name`（例 `木梁:軒桁:1_1_0`）・`Part`（部位）・`Id`・`StartX`・`StartY`・`EndX`・`EndY`（中心線の両端のグリッド番号）・`Length`・`Width`・`Depth`・`Top`・`Bottom`（mm。IFC の原点からの高さ） |

- `Import-HkzIfc` は、新しいデータを作って読み込みます（元の物件のファイルは変わりません）。`-IntoCurrentPlan` を付けると、開いている物件の選択中のプランの内容を **確認なしで置き換え** ます。[実行すると消えるもの](guide.md#実行すると消えるものリセットされるもの) を先に読んでください。
- `Export-HkzIfc` は、梁せいなどが未計算だと例外にします。`-AllowUncalculated` を付ければ出力しますが、未計算の梁が IFC から抜けたり、梁せいが変わったりします。
- 物件の伏図を開いた後、HomesKZ2 を閉じずに梁のある IFC を読むと、`Export-HkzIfc` が「IFCファイルの出力に失敗しました。」になります。やり直しても直らないので、HomesKZ2 を閉じて開き直し、伏図を開く前に IFC を読んでください。
- IFC の基礎（`IfcFooting`）は、位置だけが基礎梁として入ります。幅・高さ・天端は無視され、全体の初期値になります。`Set-HkzFoundationSpec` か `Set-HkzFoundation` で設定してください。
- Vectorworks で読み込むときの設定は、まだ確認していません。

### IFC に求められること

自分の CAD から書き出した IFC を `Import-HkzIfc` で読むときの条件です。

**必ず要るもの**

- **形式は IFC2x3** です。
- **通り芯（`IfcGrid`）が 1 つだけ** あること。無いと HomesKZ2 が読み込まず、2 つ以上あると `ArgumentException` になります。
- **高さごとの階（`IfcBuildingStorey`）** があること。階数によって次の数が要り、上の階ほど高くなければなりません（同じ高さも不可）。
- **階の名前が次の表と違うときは、`-Levels` で対応を指定** すること。

| 階数 | 要る高さと、`-Levels` を省略したときに使う階の名前 |
| --- | --- |
| 1 | 土台天端=`FD`、1階床=`1F`、1階小屋梁天端=`RF` |
| 2 | 土台天端=`FD`、1階床=`1F`、2階床梁天端=`2B`、2階床=`2F`、2階小屋梁天端=`RF` |
| 3 | 土台天端=`FD`、1階床=`1F`、2階床梁天端=`2B`、2階床=`2F`、3階床梁天端=`3B`、3階床=`3F`、3階小屋梁天端=`RF` |

たとえば、IFC の階の名前が「土台」「1階」「2階梁」「2階」「小屋」の 2 階建てでは、次のようにします。`=` の左は HomesKZ2 の画面の見出しなので変えられません。右に IFC の階の名前を書きます。

```powershell
Import-HkzIfc C:\work\house.ifc -Storeys 2 -Levels @{
    '土台天端' = '土台'; '1階床' = '1階'; '2階床梁天端' = '2階梁'; '2階床' = '2階'; '2階小屋梁天端' = '小屋'
}
```

`-Levels` を省略して名前が合わないときは、IFC の階の名前を並べた例外になります。HomesKZ2 を操作せずに確かめるだけなら、`-WhatIf` を付けます。

```powershell
Import-HkzIfc C:\work\house.ifc -WhatIf
# IFC の階の名前は 土台, 1階, 2階梁, 2階, 小屋 で、既定の名前（…）がありません。-Levels を、… のように指定してください
```

`-Storeys` を省略すると、`-Levels` か、IFC の階の名前（上の表の名前が全て揃うか）から階数を決めます。どの高さにも使わない階があると、その名前を警告に出します。

**図の編集のコマンドも使うとき**

- **通り芯が X・Y とも 910 mm ごとに 2 本以上** あること。[図の位置の指定](#図の位置の指定) で使うグリッド番号は通り芯 1 本ごとに 1 増えるのに、コマンドはどの番号の間も 910 mm として位置を計算するためです。910 mm でない間隔があると、**その先では例外にならずに別の場所に部材が入ります**。`Import-HkzIfc` は、910 mm でない間隔を見つけると警告します。
- 通り芯から外れた柱・壁・梁があっても、通り芯は足さずに 910 mm のままにします（[グリッドから外れた位置の部材](#グリッドから外れた位置の部材)）。

**梁も読むとき（`-Beams`）**

- 梁（`IfcBeam`）の形は、断面（幅 × 梁せい）の長方形を材軸の方向に押し出したものにします。長さ × 幅の長方形を上へ押し出した形だと、警告なしに誤った断面で入ります。
- 梁は、それが支える床・屋根の階に所属（`IfcRelContainedInSpatialStructure`）させます。2 階床の梁は「2階床」の階、3 階床の梁は「3階床」の階、最上階の小屋の梁は「○階小屋梁天端」の階です。1 つ下の階に所属していると、下の階の伏図に入ります。
- 「小屋梁」「土台」「母屋」のように名前で部位が分かる要素は、`-Beams` の有無によらず、その部位で読まれます。`-Beams` を付けないと、ほかの名前の `IfcBeam` は読まれません（警告が出ます）。

**屋根も読むとき**

- 陸屋根は、名前に「屋根」を含む勾配 0 の `IfcSlab`（`.ROOF.`）を、最上階の「○階小屋梁天端」の階に所属させます。下の階に所属させると「見付面積の計算が行えませんでした。…」が出て、許容応力度計算に進めないことがあります。
- 読み込んだ後に、`Set-HkzRoofSetting` で屋根勾配と屋根面ピーク風力係数も入れます。

**直した IFC を読み直すとき**

- HomesKZ2 は、直前に読んだ IFC の要素の階を、終了するまで覚えています。同じ建物の IFC を直して読み直すときは、先に HomesKZ2 を閉じて開き直してください。

## 計算と帳票

| コマンド | 引数 | 結果 |
| --- | --- | --- |
| `Invoke-HkzCalc` | `-Calculation`: `壁量計算`（既定）・`偏心率`・`四分割法`・`偏心率・四分割法`・`柱小径`・`接合部`・`耐震等級`・`性能表示壁量計算`・`性能表示偏心率`・`性能表示四分割法`・`性能表示偏心率・四分割法`・`床倍率`・`性能表示接合部` | `Calculation`（`建築基準法 壁量計算` など）・`Table`・`Title`・`Notices`（判定表と一緒に出て OK で閉じたお知らせの文。空白・改行は 1 つの空白にまとめ、同じ文は 1 つ） |
| `Export-HkzReport` | `-Path`: .pdf のパス（フォルダは既存）、`-Calculation`: `Invoke-HkzCalc` と同じ、`-PlanLayout`（`縦`・`横`・`縦階別`・`横階別`）・`-PlanPaperSize`（`A4`・`A3`）・`-PlanScale`（`自動`・`1/100` など）・`-ElevationLayout`（`縦`・`横`）・`-ElevationPaperSize`、`-Force` | `Path`・`Length` |
| `Export-HkzPermitReport` | `-Path`: .pdf のパス（フォルダは既存）、`-Include`: 出力する帳票の名前（省略すると画面の選択のまま）、`-AllowUnset`: 未設定の項目があっても出力する、`-Force` | `Path`・`Length`・`Reports`（出力した帳票の名前） |
| `Invoke-HkzBeamCalc` | `-ResetManualDepth`（手入力の梁せいをリセット。省略すると残す） | `Total`・`NG`・`OverRatio`（検定結果一覧の件数。一覧が無いデータでは空）・`ManualDepth`・`Title` |
| `Export-HkzBeamReport` | `-Path`: .pdf のパス、`-Report`: `計算書`（既定）・`計算結果一覧表`、`-All`（計算書を「すべて印刷」で）、`-Force`（計算書では前回の分割の `<名前>_N.pdf` も消す） | `Path`・`Length`・`Paths`（書かれた全てのファイル。計算書が分割されたときは `<名前>_2.pdf` などが続く） |
| `Invoke-HkzAllowableStressCalc` | `-CautionsChecked`（「設計者にて注意項目を確認済」をオンにする） | `Errors`・`Cautions`（入力不備チェックの件数）・`CautionItems`（注意の項目: `Number`・`Text`・`Place`）・`Total`・`NG`・`OverRatio`・`Title` |
| `Export-HkzAllowableStressReport` | `-Path`: .pdf のパス、`-Force` | `Path`・`Length` |

- 判定の結果（「適合」など）は返しません。帳票の PDF で確かめてください。計算の中身の確認は設計者が行います（[設計](design.md#計算結果の扱い)）。梁せい計算と許容応力度計算は、検定の件数と NG の件数を返します。
- PDF を出力すると、HomesKZ2 が既定のビューアでその PDF を開きます。閉じるのは利用者です。
- 3 階建てでは、建築基準法・住宅性能表示の計算と確認申請の図書は使えません（HomesKZ2 の制限）。`Invoke-HkzCalc`・`Export-HkzReport`・`Export-HkzPermitReport` は例外になります。許容応力度計算を使ってください。
- `Invoke-HkzCalc -Calculation 耐震等級` は、画面に入るだけで許容応力度計算の結果をリセットします。許容応力度計算の計算書を先に出してください。
- `柱小径` は、「検討方法」の「③ 柱の負担面積」で判定します。
- 帳票の用紙（`-PlanScale` など）は、HomesKZ2 自身の既定値としても残り、ほかの物件の帳票にも使われます。元に戻すには、元の値を指定してもう一度出力します。
- `Export-HkzPermitReport` は、「居室毎の機械換気設備」などに未設定の項目があると例外にします。未設定のまま出してよいと設計者が判断したときに `-AllowUnset` を付けます。`-Include` に使える名前は「計算条件」「床面積・見付面積計算表」「階の床面積に乗ずる数値」「壁量計算表 兼 耐力壁図」「四分割法」「柱頭柱脚金物算定」「柱の小径」「基礎」「換気・採光計算表」などで、物件の設定によって変わります。無い名前を指定すると、例外に一覧が出ます。
- `Export-HkzBeamReport 計算結果一覧表` には、Windows の「Microsoft Print to PDF」が要ります。枚数の多い計算書は HomesKZ2 が複数のファイルに分けるので、`Paths` を見てください。
- 時間の目安: 判定は約 20 秒、壁量計算の帳票は約 45 秒、梁せい計算書は約 5 分（3 階建てでは 10 分ほど）、許容応力度計算の計算書は約 6 分です。

`Invoke-HkzAllowableStressCalc` は、計算の前に「入力不備チェック」を読みます。

- 【不備】があると、項目の番号・内容・場所を書いた例外になります。何も計算しません。
- 【注意】があると、内容を確かめるまで計算しません。例外に書かれた項目を設計者が確かめてから、`-CautionsChecked` を付けて実行します。
- 項目を読む 10 秒ほどの間は、HomesKZ2 でキーを押さず、ほかのアプリでコピーもしないでください（表をクリップボード経由で読むため。前の文字は戻します）。

## 設定と自動入力

| コマンド | 引数 | 結果 |
| --- | --- | --- |
| `Set-HkzClearHeight` | `-Storey1`・`-Storey2`・`-Storey3`: 1〜3 階の横架材間内法寸法（mm。どれか 1 つ以上。建物に無い階は `ArgumentException`） | `Storey1`・`Storey2`・`Storey3`（開き直して読んだ値） |
| `Set-HkzSiteCondition` | `-SeismicZone`: 地震地域係数 Z（1.0・0.9・0.8・0.7 はラジオ、ほかは任意入力。小数 2 桁まで）、`-WindSpeed`: 基準風速 V0（m/s、一覧の値）、`-SnowDepth`: 垂直積雪量（cm）（どれか 1 つ以上） | 指定した項目（開き直して確かめた値） |
| `Set-HkzDesignerInfo` | `-Line1`・`-Line2`: 幅の広い 2 行（事務所名・登録番号・氏名など）、`-PostalCode`、`-Address`、`-Phone`、`-Url`（省略した欄はそのまま。改行は不可）、`-ShowInFooter`（フッターに表示する。`-ShowInFooter:$false` で表示しない。省略するとそのまま） | 6 つの欄の値と `ShowInFooter` |
| `Set-HkzLoadSetting` | `-DeadLoadPattern`: 部位 → 荷重パターン の hashtable | `DeadLoadPattern` |
| `Set-HkzExternalForce` | `-AverageHeight`: 建物の最高高さと軒高さの平均（m）、`-TerrainCategory`: 地表面粗度区分 1〜4（Ⅰ〜Ⅳ）（どちらか 1 つ以上。高さが未設定の新しいデータでは `-AverageHeight` も要る） | `AverageHeight`・`TerrainCategory`（HomesKZ2 が保った値） |
| `Set-HkzRoofSetting` | `-RoofingSpec`: 屋根葺き材の仕様、`-UpliftCapacity`: 短期許容引き上げ荷重（N/㎡）、`-Pitch`: 検定に使う屋根勾配（寸）、`-VergeEnd`・`-VergeTop`: 屋根面ピーク風力係数の「けらば先端」「けらば頂部」（`存在する`・`存在しない`）（どれか 1 つ以上） | `RoofingSpec`・`UpliftCapacity`・`Pitch`・`VergeEnd`・`VergeTop` のうち指定したもの |
| `Set-HkzFoundationSpec` | `-ShearRebarTie`: `フックあり`・`ユニット鉄筋等`・`設計者判断`・`フックなし`、`-BearingCapacity`: 地盤の長期許容応力度 qa（kN/㎡）、`-SlabRebarShort`・`-SlabRebarLong`: 底盤の補強筋の径（`D13` など）、`-SlabRebarShortPitch`・`-SlabRebarLongPitch`: そのピッチ（mm）、`-BeamWidth`: 基礎梁幅 b・`-AboveGroundHeight`: 地上高さ Dg（立上りの高さ）・`-SlabThickness`: 底盤厚 d・`-SlabAboveGround`: 底盤地上高さ dh・`-EmbedmentDepth`: 根入れ深さ Df（外周部）・`-CoverAboveGround`: かぶり厚さ dt（立上がり部分）・`-CoverInGround`: かぶり厚さ fdt（接地部分）（mm）（どれか 1 つ以上を指定） | 指定した項目の、開き直して読んだ値 |
| `Set-HkzBeamMinDepth` | `-MinDepth`: 部位と、梁せいの最低値（mm の数値か `'無し'`）。`@{ '軒桁' = 120; '胴差' = 120 }` | `MinDepth` |
| `Invoke-HkzAutoInput` | `-Target`: `構造区画`・`基礎伏図`・`梁伏図`・`屋根`、`-Plan`: `梁伏図` の伏図 `2階床`（既定）・`3階床`・`3階小屋`（伏図ごとに 1 回。3 階建てでは 3 つとも、2 階建てでは 2階床 と 3階床（2 階の小屋）が要る）、`-Replace`（`基礎伏図` だけ。既にある伏図を消して入れ直す。IFC から読んだデータには伏図があることがあり、付けないと例外） | `Target`・`Title` |

- 計算の済んだ物件で設定を変えると、梁せい計算や許容応力度計算の結果がリセットされます。HomesKZ2 が知らせを出したときは、警告に出します。
- `Set-HkzLoadSetting` の部位は、屋根・軒天・天井・外壁・床・間仕切壁・外部袖壁・バルコニー腰壁・バルコニー床 などの画面の見出しです。荷重パターンは画面の一覧の項目と同じ文字で指定します。無い名前を指定すると、例外に一覧が出ます。単位荷重を数値で入れることはできません。
- `Set-HkzDesignerInfo -ShowInFooter` は物件ではなく HomesKZ2 の設定です。以後に開く全ての物件に効き、保存せずに閉じても残ります。
- `Set-HkzRoofSetting` の `-VergeEnd`・`-VergeTop` は、屋根があるときだけ指定できます。屋根があると、これを入れるまでほかの項目も変えられません。
- `Invoke-HkzAutoInput 基礎伏図` のアンカーボルトは、土台の上にだけ入ります。土台が無いと 0 本ですが、例外にはなりません。`Export-HkzIfc` の IFC で本数を確かめてください。
- `Invoke-HkzAutoInput` は、今の構造区画・屋根などを消して入れ直します（[実行すると消えるもの](guide.md#実行すると消えるものリセットされるもの)）。梁の架け方は設計で決めるものなので、`梁伏図` の自動入力ではなく、`Add-HkzBeam` か `Import-HkzIfc -Beams` で入れることを勧めます。

## 図の位置の指定

CAD 入力の図と伏図のコマンドは、位置を **グリッド番号** で指定します。図の上端・左端に出る番号で、910 mm ごとに 1 増え、横（`-GridX`）は右へ、縦（`-GridY`）は下へ増えます。41.5 のような小数は、番号の間の位置です。

- 通り名（X1・Y1 など）とグリッド番号の対応は、`Get-HkzGridLine` で読みます。通り芯の原点が X・Y とも「左下」の物件だけに対応しています。
- IFC から読んだデータでは、左端・上端の通り芯が番号 10 になります。
- モジュールが 910 mm の物件だけに対応しています。通り芯の間隔が 910 mm でない所があると、その先は別の場所を指します（[IFC に求められること](#ifc-に求められること)）。
- 壁や梁を選ぶ点は、端や交点から離れた所にします。交点では、別の壁や梁が選ばれることがあります。
- 編集の後の確かめで例外になったときも、図が変わっていることがあります。`Undo-HkzEdit` で戻します。

## CAD 入力の図の編集

| コマンド | 引数 | 結果 |
| --- | --- | --- |
| `Get-HkzGridLine` | — | 通り芯ごとに `Axis`（X・Y）・`Index`・`Name`（X1 など）・`Grid`（グリッド番号） |
| `Undo-HkzEdit` | — | `Undone`・`Title` |
| `Add-HkzBoardWall` | `-Storey`、`-GridX`・`-GridY`・`-ToGridX`・`-ToGridY`: 壁の両端（柱の位置。横か縦の壁）、`-Face`: 面材の側 `上`・`下`（横の壁）・`左`・`右`（縦の壁）、`-Row`: 「壁材種」の表の行（1 から） | `Storey`・`GridX`・`GridY`・`ToGridX`・`ToGridY`・`Face`・`Row` |
| `Set-HkzBrace` | `-Storey`、`-GridX`・`-GridY`: 筋かいの上の点、`-Type`: `シングル`・`ダブル` | `Storey`・`GridX`・`GridY`・`Type` |
| `Remove-HkzBearingWall` | `-Storey`: 1〜3、`-GridX`・`-GridY`: 耐力壁の上の、端から離れた点（グリッド番号。41.5 など）、`-Face`: 面材の側 `上`・`下`・`左`・`右` | `Storey`・`GridX`・`GridY`・`Removed` |
| `Move-HkzOpening` | `-Storey`、`-GridX`・`-GridY`: 開口の上の点、`-ToGridX`・`-ToGridY`: その点の移動先（差の分だけ動く） | 指定の値 |
| `Resize-HkzOpening` | `-Storey`、`-GridX`・`-GridY`: 動かす端の近くの開口の中の点、`-ToGridX`・`-ToGridY`: 端の新しい位置 | 指定の値 |
| `Add-HkzDimensionPoint` | `-Storey`、`-GridX`・`-GridY`: 寸法線の端点・分割点、`-Distance`: mm、`-Direction`: `上`・`下`（「上に」「下に」）など | 指定の値 |
| `Get-HkzColumn` | `-Storey`: 1〜3、`-GridX`・`-GridY`: 柱の中心（グリッド番号） | `Storey`・`GridX`・`GridY`・`Width`・`Depth`（mm）・`Species`・`Material`・`Grade`・`AutoBuckling`（座屈長さの自動設定値 mm）・`ManualBuckling`（手入力値の欄）・`Buckling`（使う方）・`BucklingSource`（`自動設定値`・`手入力値`） |
| `Set-HkzColumnBuckling` | `-Storey`、`-GridX`・`-GridY`、`-Length`: 座屈長さ mm（手入力値）または `-Auto`（自動設定値に戻す） | `Storey`・`GridX`・`GridY`・`Buckling`・`BucklingSource` |
| `Add-HkzColumn` | `-Storey`、`-GridX`・`-GridY`: 柱を置く点（グリッド番号かその半分） | `Storey`・`GridX`・`GridY`・`Added` |
| `Remove-HkzAtticStorage` | `-Storey`、`-GridX`・`-GridY`: 小屋裏収納の中の点 | `Storey`・`GridX`・`GridY`・`Removed` |
| `Add-HkzRoof` | `-Storey`: 1〜3、`-GridX`・`-GridY`・`-ToGridX`・`-ToGridY`: 屋根面の長方形の 2 つの角（グリッド番号。整数か半分。縦横とも 1 マス以上）、`-Pitch`: 勾配（寸。0〜10 の 0.5 ごと、既定 0 = 陸屋根）、`-Rise`: 登る側 `上`（既定）・`下`・`左`・`右` | 指定の値 |
| `Add-HkzParapet` | `-Storey`: 1〜3、`-GridX`・`-GridY`・`-ToGridX`・`-ToGridY`: 始点と終点（グリッド番号。整数か半分）、`-Height`: 上端高さ（立ち上がり高さ）mm（1〜10000） | 指定の値 |
| `Remove-HkzParapet` | `-Storey`、`-GridX`・`-GridY`: パラペットの線の上の点 | `Storey`・`GridX`・`GridY`・`Removed` |
| `Add-HkzHorizontalBrace` | `-Storey`、`-Point`: 火打構面の角の点（x1, y1, x2, y2, …。3 点以上、順に） | `Storey`・`Point`・`Added` |
| `Add-HkzAdditionalLoad` | `-Storey`: 1〜3、`-Kind`: `Line`（線荷重 N/m）・`Point`（点荷重 N）、`-Load`: 追加荷重（0 以外、±10,000,000 まで、小数 3 桁まで）、`-Member`: 荷重を受ける部材 1〜3（①〜③）、`-SeismicLayer`: 地震力に算入する層 `A`・`B`・`C`（Ａ〜Ｃ）、`-Point`: x1, y1, x2, y2（線）・x, y（点）。塔屋の重さなど | 指定の値と `MemberText`・`SeismicLayerText`（選んだラジオの文。階によって指す部材・層が変わる）・`Added` |

- `Undo-HkzEdit` は 1 回で 1 つの編集を戻します。編集の直後、別の画面に移る前に実行してください。計算結果のリセットは戻りません。
- `Add-HkzBoardWall` の `-Row` は、「壁材種」の表の上からの行の数です。行の名前はコマンドから読めないので、画面で数えます。
- `Set-HkzBrace` は、既にある筋かいのシングル・ダブルを変えるだけです。
- `Get-HkzColumn`・`Set-HkzColumnBuckling` は、「必要壁量・柱の小径算定」の条件が未設定の物件（IFC から読んだだけのデータなど）と、3 階建てでは使えません。
- `Add-HkzRoof` は軒の出の無い屋根を入れます。`Undo-HkzEdit` では、1 つの屋根を消すのに 3 回かかります。
- `Add-HkzParapet` は屋根の上にだけ入ります。高さを変えるには、消してから入れ直します。
- `Add-HkzHorizontalBrace` を `Undo-HkzEdit` で戻すのは、ほかの図の編集の前に行ってください。
- `Add-HkzAdditionalLoad` は、塔屋の重さなどを入れるのに使います。塔屋そのものを入力する手段はありません。

### パラペットの荷重

HomesKZ2 は、パラペットを次のように計算に入れます。

- 最も高いパラペットの上端まで、見付面積が増えます。
- 長さ × 高さ ×「外部袖壁」の単位荷重が、その階の重量に自動で入ります。**同じ重さを `Add-HkzAdditionalLoad` で足すと二重になります。**
- そのため、「外部袖壁」の固定荷重が必須になります。`Set-HkzLoadSetting -DeadLoadPattern @{ '外部袖壁' = '外部袖壁（窯業系サイディング）' }` のように入れます。
- 入れた高さはコマンドで読めません。計算書の見付面積と重量で確かめてください。

### グリッドから外れた位置の部材

通り芯から 105 mm ずらした柱・壁・梁（三重壁など）は、図のクリックでは入れられません。

1. 通り芯は 910 mm 間隔のまま、柱・壁・直上の梁だけをずらした IFC を作り、`Import-HkzIfc -Beams` で読みます。
2. 耐力壁は、小数のグリッド番号で入れます。グリッド 12 から 105 mm の位置は `12 + 105 / 910` です。

```powershell
Add-HkzBoardWall -Storey 1 -GridX (12 + 105 / 910) -GridY 14 -ToGridX (12 + 105 / 910) -ToGridY (14 - 600 / 910) -Face 右 -Row 1
```

隣の壁が近いと、入れた後の確かめが隣の壁を見ることがあります。計算書の耐力壁の表で、位置と倍率を確かめてください。

## 伏図の梁

| コマンド | 引数 | 結果 |
| --- | --- | --- |
| `Get-HkzBeam` | `-Plan`: `2階小屋`・`2階床`・`1階床`（2 階建て）、`3階小屋`・`3階床`・`2階床`（3 階建て。許容応力度計算の側の伏図を使う）、`-GridX`・`-GridY`: 梁の上の、端と他の梁から離れた点（グリッド番号） | `Plan`・`GridX`・`GridY`・`Part`（部位）・`Width`（梁幅 mm）・`AutoDepth`（自動算定値。梁せい計算の前は空）・`EditDepth`（編集値）・`Depth`（使う方）・`DepthSource`（`自動算定値`・`編集値`）・`Species`（樹種名）・`Material`・`Grade`・`Note` |
| `Add-HkzBeam` | `-Plan`: `2階小屋`・`2階床`（平屋・2 階建て）、`3階小屋`・`3階床`・`2階床`（3 階建て）、`-GridX`・`-GridY`・`-ToGridX`・`-ToGridY`: 始点と終点（グリッド番号。整数か半分）、`-Offset`: 天端の高さ（基準高さから mm。下は負、既定 0）、`-End`: 端部の勝ち負け `両端負け`（既定）・`両端勝ち`・`始点勝ち`・`終点勝ち` | `Plan`・`GridX`・`GridY`・`ToGridX`・`ToGridY`・`Offset`・`End`・`Part`（部位）・`Width`・`SnapsToRoof`（「端部を屋根に吸着する」がオンか） |
| `Remove-HkzBeam` | `-Plan`（`Add-HkzBeam` と同じ）、`-GridX`・`-GridY`: 梁の上の、端と他の梁から離れた点 | `Plan`・`GridX`・`GridY`・`Part`・`Width`（消した梁） |
| `Set-HkzBeamLevel` | `-Plan`、`-GridX`・`-GridY`、`-Offset`: 基準高さからの mm（負は下、正は上、0 で基準高さ） | `Plan`・`GridX`・`GridY`・`Part`・`Offset` |
| `Switch-HkzBeamJoint` | `-Plan`: `2階床`（2 階建て）、`3階小屋`・`3階床`・`2階床`（3 階建て）。`2階小屋` と平屋の `2階床` も指定できるが未確認、`-GridX`・`-GridY`: 梁の交点か、梁の端の近く（グリッド番号） | `Plan`・`GridX`・`GridY` |

- 図の位置の指定は CAD 入力の図と同じです。梁の線のすぐ近く（1/100 で 7 px ほど）を指定します。
- `Get-HkzBeam` は天端の高さを返しません。天端の高さと梁の一覧は、`Export-HkzIfc` で出した IFC を `Get-HkzIfcBeam` で読みます。先に `Invoke-HkzBeamCalc` を行ってください（未計算の梁は IFC から抜けることがあります）。
- `Add-HkzBeam` で、ほかの梁を横切ると、その位置で分かれて入ります。端を受ける柱や梁が無くても、HomesKZ2 は何も言わずに入れます。梁幅・樹種は選べません。
- `Remove-HkzBeam` は、横切って分かれた梁ではクリックした側だけ、継手のある通しの梁では全長を消します。
- `Switch-HkzBeamJoint` は、1 回ごとに次の状態へ進みます。今の勝ち負けは読めないので、画面で確かめてください。
- ［1階床］の梁（土台・大引）と母屋は扱えません。平屋の小屋梁は `2階床` で指定します。

## 基礎伏図

| コマンド | 引数 | 結果 |
| --- | --- | --- |
| `Add-HkzFoundationBeam` | `-GridX`・`-GridY`・`-ToGridX`・`-ToGridY`: 始点と終点（グリッド番号。整数か半分。斜めも可） | `GridX`・`GridY`・`ToGridX`・`ToGridY` |
| `Remove-HkzFoundationBeam` | `-GridX`・`-GridY`・`-ToGridX`・`-ToGridY`: 消す部分の両端（同上） | `GridX`・`GridY`・`ToGridX`・`ToGridY` |
| `Get-HkzFoundation` | `-GridX`・`-GridY`: 基礎梁の線の上の点か、底盤の区画の中の点 | `GridX`・`GridY`・`Kind`（`基礎梁`・`底盤`・`布基礎`）・`RebarSource`（配筋に使う値。`編集値`・`自動算定値`）と、`Set-HkzFoundation` の引数と同じ名前の値。`Calculated` で始まるものは自動算定値 |
| `Set-HkzFoundation` | `-GridX`・`-GridY`（同上）。基礎梁と布基礎: `-BeamWidth`（幅 b）・`-AboveGroundHeight`（地上高さ Dg）・`-EmbedmentDepth`（根入れ深さ Df）・`-TopRebar`・`-BottomRebar`（主筋。`3-D16, 2-D13` のように 1 段目、2 段目）・`-ShearRebar`（径）・`-ShearRebarPitch`。底盤: `-SlabThickness`（厚さ d）・`-SlabAboveGround`（地上高さ dh）・`-SlabRebarShort`・`-SlabRebarLong`（径）・`-SlabRebarShortPitch`・`-SlabRebarLongPitch`。布基礎はほかに `-FootingWidth`（底盤幅 B）と `-SlabThickness`。寸法とピッチは mm。`-UseCalculated`: 配筋を自動算定値に戻す（どれか 1 つ以上を指定） | 設定の後に開き直して読んだ値（`Get-HkzFoundation` と同じ） |
| `Merge-HkzFoundationSlab` | `-GridX`・`-GridY`・`-ToGridX`・`-ToGridY`: 隣り合う 2 つの底盤の区画の中の点 | `GridX`・`GridY`・`ToGridX`・`ToGridY` |
| `Split-HkzFoundationSlab` | `-GridX`・`-GridY`: 合成した区画の中の点 | `GridX`・`GridY` |
| `Add-HkzAnchorBolt` | `-GridX`・`-GridY`: 基準の点（基礎梁の線の上。整数か半分）、`-Direction`: 図の上での向き `上`・`下`・`左`・`右`、`-Distance`: 基準の点からの mm、`-Kind`: `M12`・`M16` | 引数の値と、`BoltGridX`・`BoltGridY`（入れた位置） |
| `Remove-HkzAnchorBolt` | `-GridX`・`-GridY`: アンカーボルトの位置。`-Direction` と `-Distance` を付けると、`Add-HkzAnchorBolt` と同じ基準の点 | `BoltGridX`・`BoltGridY` |

- どれも自動入力を使わず、1 つずつ入れます。構造区画も要りません。全体の寸法と配筋は、先に `Set-HkzFoundationSpec` で設定します。
- べた基礎の底盤を 1 枚ずつ描く操作は、HomesKZ2 にありません。基礎梁で囲んだ所が底盤の区画になります。
- `Set-HkzFoundation` で主筋かピッチを指定すると、その部位の配筋は全て編集値になります。指定していない配筋も自動算定値を使わなくなるので、警告に出る値を確かめてください。
- `Set-HkzFoundation` で変えた部位は、後の `Set-HkzFoundationSpec` では変わりません。変えていない項目も、そのときの値のまま残ります。
- 交差する基礎梁を追加するか底盤の区画を合成すると、基礎梁の個別の設定が初期値に戻ることがあります。配置と合成を終えてから `Set-HkzFoundation` を行ってください。
- 底盤の区画を合成するか分けると、その区画の寸法と配筋は初期値に戻ります。底盤の境の基礎梁を消して入れ直したときも同じです。
- 基礎梁を消すと、その上のアンカーボルトも消えます。
- `Add-HkzAnchorBolt`・`Remove-HkzAnchorBolt` は、図の縮尺が 1/100 より小さい（1/200 など）と例外になります。`Remove-HkzAnchorBolt` は、指定した位置から約 100 mm 以内にある別のものが消えても見分けられません。
- 斜めの基礎梁の上のアンカーボルト、独立基礎、人通口、床束は扱えません。

## 占有

HomesKZ2 は 1 つの画面しか持たないため、同時に操作できるコマンドは 1 つだけです。別の PowerShell でコマンドが動いている間に実行すると、待たずに例外になります。前のコマンドが終わってから、やり直してください。物件を開いてから閉じるまでの一連の操作は、呼び出し元が順に実行してください。

コマンドの実行中は、HomesKZ2 の画面も手で操作しないでください。

## 実行環境

- **ログオンしている利用者のデスクトップで実行してください。** ssh、サービス、タスク スケジューラの「ユーザーがログオンしているかどうかにかかわらず実行する」では、HomesKZ2 の窓を操作できません。
- **表示倍率は 100 % か 125 %** で確認しています。モジュールは読み込むときに、画面の倍率に影響されないように PowerShell を設定します。そのため、新しい PowerShell を開いて、最初に `Import-Module` してください。読み込むときに「表示倍率が 100 % ではなく…」の警告が出たら、PowerShell を開き直します。
- HomesKZ2 の起動ライセンス（USB キーかネットワークキー）が要ります。

## 困ったとき

例外の文には、起きたことと、分かるものは対処を日本語で書いています。よく出るものは次のとおりです。

| 例外・警告の文 | 原因と対処 |
| --- | --- |
| `このシステムではスクリプトの実行が無効になっているため…` | PowerShell の実行ポリシーです。README の「セットアップ」を見てください |
| `HomesKZ2.exe が見つかりません` | HomesKZ2.exe の場所が既定と違います。`-Exe` か環境変数 `HKZ_EXE` で指定します |
| `HomesKZ2 がライセンスを見つけられませんでした` | USB キーを挿すか、ネットワークキーにつながるようにし、HomesKZ2 を閉じてからやり直します |
| `HomesKZ2 は、サインインした利用者のデスクトップで動かす必要があります` | デスクトップの無いセッションで実行しています（[実行環境](#実行環境)） |
| `HomesKZ2 が起動していません（メインの窓がありません）` | 物件が開かれていません。`Open-HkzProject` で開きます。HomesKZ2 が見えているのに出るときは、PowerShell が別のセッションか別の利用者で動いています |
| `HomesKZ2 が … 個動いています` | HomesKZ2 が複数動いています。`-ProcessId` で選ぶか、1 つだけ残して閉じます |
| `HomesKZ2 は、別の HomesKZ のコマンドが操作中です` | ほかの PowerShell でコマンドが動いています。終わるのを待ってやり直します |
| `HomesKZ2 のメッセージ: …`・`HomesKZ2 が「…」と尋ねたため止めました` | HomesKZ2 がメッセージを出したため止まりました。`…` がその文です。文に従って入力を直します。メッセージは既に閉じています |
| 「このデータを復元しますか？」を含む例外 | 前回 HomesKZ2 が異常終了しています。復元するかを画面で選んでから、物件を開き直します |
| 「ライセンス認証が解除されました。…」を含む例外 | 原因は分かっていません。必要なら保存し、HomesKZ2 を閉じて開き直すと使えました |
| `… 秒以内に…ませんでした` など、時間切れの例外 | 物件が大きいときは `-TimeoutSeconds` を増やします。例外に書かれた窓が HomesKZ2 に残っていれば、画面で閉じます |
| `HomesKZ2 の画面を操作できませんでした` | 画面が想定と違います。HomesKZ2 で開いている設定の窓やメッセージを閉じ、図や設定が途中まで変わっていないかを確かめてからやり直します。確認していない版や、100 %・125 % 以外の表示倍率でも起こります。「詳細:」の後の英語は、見つからなかった画面の部品などで、開発者向けです |
| 「壁量計算や柱の小径判定のための条件が未設定です。…」 | IFC から読んだだけのデータです。画面の「建物概要」の「必要壁量・柱の小径算定」で設定します（コマンドはありません） |
| 「建物及び設計概要が未設定です。…」 | 許容応力度計算の画面の［建物及び設計概要］で入力します（コマンドはありません）。もう一度実行すると計算書が出ることがありますが、概要は入力されていません |
| `許容応力度計算の入力に、不備（【不備】）が … 件` | 例外に書かれた入力不備を直します（[目的ごとの手順](guide.md)） |

原因が分からないときは、`-Verbose` を付けて実行すると、どこまで進んだかが分かります。物件の内容を含めずに、issue で知らせてください。
