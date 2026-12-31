# 目的ごとの手順

コマンドは製品の 1 つの機能を 1 回行うだけなので、順番は利用者が組み立てます。よく使う順番と、途中で消えるものをまとめます。各コマンドの引数は [コマンド](tools.md) を見てください。

例のパスや数値は、そのままでは使えません。荷重・地盤・仕様などの値は、設計者が物件ごとに決めてください。

## 既にある物件を計算して帳票を出す

```powershell
Import-Module .\HomesKZ
Open-HkzProject C:\work\sample.HK5

# 建築基準法の壁量計算と偏心率
Invoke-HkzCalc -Calculation 壁量計算
Export-HkzReport C:\work\out\wall.pdf -Calculation 壁量計算
Invoke-HkzCalc -Calculation 偏心率
Export-HkzReport C:\work\out\ecc.pdf -Calculation 偏心率

# 確認申請の計算書をまとめて
Export-HkzPermitReport C:\work\out\permit.pdf

# 梁せい計算
Invoke-HkzBeamCalc
Export-HkzBeamReport C:\work\out\beam.pdf

# Vectorworks などで使う IFC
Export-HkzIfc C:\work\out\model.ifc

Save-HkzProject
Close-HkzProject
```

- 2 階建て以下の物件の例です。3 階建てでは、壁量計算・偏心率・確認申請の図書が使えません。次の節の計算と帳票を使ってください。
- 物件が開いて計算の条件が揃っていれば、途中に画面での操作はありません。条件が足りないときは、HomesKZ2 のメッセージが例外になります。
- 許容応力度計算の計算書と耐震等級の両方が要るときは、許容応力度計算の計算書を先に出してください。

## IFC から許容応力度計算の計算書まで

先に、IFC が [求められること](tools.md#ifc-に求められること) を満たしているかを確かめてください。

```powershell
Import-Module .\HomesKZ
Open-HkzProject C:\work\any.HK5            # メインの窓を出すため。この物件のファイルは変わらない

# 1. 読み込んで、すぐに保存する
Import-HkzIfc C:\work\house.ifc -Beams -DiscardChanges
Save-HkzProject C:\work\house.HK5

# 2. 荷重・外力・屋根・基礎の仕様を入れる
Set-HkzLoadSetting -DeadLoadPattern @{ '屋根' = '屋根（瓦）'; '外壁' = '外壁（窯業系サイディング）' }   # 使う部位の全て
Set-HkzExternalForce -AverageHeight 6.5 -TerrainCategory 3
Set-HkzSiteCondition -SeismicZone 1.0 -WindSpeed 34 -SnowDepth 30
Set-HkzRoofSetting -RoofingSpec '化粧スレート' -UpliftCapacity 2000 -Pitch 4    # 屋根より先に
Set-HkzFoundationSpec -ShearRebarTie フックあり -BearingCapacity 50
Set-HkzBeamMinDepth -MinDepth @{ '軒桁' = 120; '胴差' = 120 }

# 3. 屋根と構造区画
Invoke-HkzAutoInput 屋根                    # 陸屋根は Add-HkzRoof か、IFC の IfcSlab で
Set-HkzRoofSetting -VergeEnd 存在しない -VergeTop 存在しない                     # 屋根ができた後に
Invoke-HkzAutoInput 構造区画

# 4. 耐力壁と火打構面を 1 つずつ
Get-HkzGridLine                              # 通り名とグリッド番号の対応
Add-HkzBoardWall -Storey 1 -GridX 10 -GridY 10 -ToGridX 12 -ToGridY 10 -Face 下 -Row 1
Add-HkzHorizontalBrace -Storey 1 -Point 10, 10, 14, 10, 14, 14, 10, 14

# 5. 基礎（構造区画の後に）
Invoke-HkzAutoInput 基礎伏図 -Replace

# 6. 計算する。不備や注意があれば、項目を書いた例外になる
Invoke-HkzBeamCalc
Invoke-HkzAllowableStressCalc
Invoke-HkzAllowableStressCalc -CautionsChecked    # 注意の項目を設計者が確かめた後に

# 7. 帳票
Export-HkzAllowableStressReport C:\work\out\stress.pdf
Export-HkzBeamReport C:\work\out\beam.pdf
Save-HkzProject
```

- 全てのコマンドをこの例のとおりに続けて確認したものではありません。実機で通したのは、自作の陸屋根の 3 階建て（屋根は IFC の `IfcSlab`）を、読込 → 荷重 → 外力 → 屋根の設定 → 基礎の仕様 → 梁せいの最低値 → 構造区画 → 耐力壁 → 基礎伏図 → 梁せい計算 → 許容応力度計算（`-CautionsChecked`）の順に行ったものです。ほかのコマンドは 1 つずつ確認しています。
- `Invoke-HkzAllowableStressCalc` が入力不備の例外になったら、書かれた項目を直してもう一度実行します。どのコマンドでも直せない項目は、画面で入力してください。
- **2 階建てと 3 階建ての違い**: 3 階建ての梁せいの帳票は、許容応力度計算が済んでいないと出せません。`Invoke-HkzBeamCalc` → `Invoke-HkzAllowableStressCalc` → `Export-HkzBeamReport` の順にします。3 階建てでは、許容応力度計算の後に `Invoke-HkzBeamCalc` をやり直すことはできません（図を編集して結果がリセットされれば、また計算できます）。
- 梁を IFC から読まないときは、`Add-HkzBeam` で 1 本ずつ入れます。

### 自動入力を使わないとき

`Invoke-HkzAutoInput` の結果は、設計の意図と合わないことがあります。自分で決めたものを入れるときは、上の手順を次のように変えます。この順番で通して確認したものではありません。

- **構造区画**: 製品の操作マニュアルでは、構造区画が要るのは伏図の自動入力を使うときだけです。このモジュールで、構造区画を入れずに許容応力度計算まで通した確認はまだしていません。
- **梁**: IFC から読む（`Import-HkzIfc -Beams`）か、`Add-HkzBeam` で 1 本ずつ入れます。
- **屋根**: `Add-HkzRoof` で入れます。陸屋根は IFC の `IfcSlab` からも読めます。
- **基礎伏図**: `Set-HkzFoundationSpec` で全体の寸法と配筋を決め、次の例のように 1 つずつ入れます。合成すると寸法と配筋が初期値に戻るので、`Set-HkzFoundation` は合成の後にします。

```powershell
Set-HkzFoundationSpec -ShearRebarTie フックあり -BearingCapacity 50 -BeamWidth 150 -SlabThickness 150

# 基礎梁: 外周と、中の 1 本
Add-HkzFoundationBeam -GridX 10 -GridY 10 -ToGridX 16 -ToGridY 10
Add-HkzFoundationBeam -GridX 16 -GridY 10 -ToGridX 16 -ToGridY 16
Add-HkzFoundationBeam -GridX 16 -GridY 16 -ToGridX 10 -ToGridY 16
Add-HkzFoundationBeam -GridX 10 -GridY 16 -ToGridX 10 -ToGridY 10
Add-HkzFoundationBeam -GridX 13 -GridY 10 -ToGridX 13 -ToGridY 16

# 違う寸法と配筋にする部位
Set-HkzFoundation -GridX 13 -GridY 12.5 -BeamWidth 180 -TopRebar 3-D16 -BottomRebar 3-D16 -ShearRebarPitch 200
Set-HkzFoundation -GridX 14.5 -GridY 12.5 -SlabRebarShort D13 -SlabRebarShortPitch 150 -SlabRebarLongPitch 200

# アンカーボルト: 柱の位置からの向きと距離で
Add-HkzAnchorBolt -GridX 10 -GridY 10 -Direction 右 -Distance 200 -Kind M12
```

### 画面で行う必要があるもの

まだコマンドが無いので、HomesKZ2 の画面で入力します。

- 許容応力度計算の計算書に要る［建物及び設計概要］。未設定だと、1 回目の `Export-HkzAllowableStressReport` が例外になります
- 壁量計算・偏心率・柱の小径に要る、「建物概要」の「必要壁量・柱の小径算定」の条件。IFC から読んだだけのデータでは未設定で、`Invoke-HkzCalc` が「壁量計算や柱の小径判定のための条件が未設定です。…」の例外になります
- 地盤種別・計算ルート・建物の用途
- 独立基礎、人通口、床束、斜めの基礎梁の上のアンカーボルト
- 固定荷重の単位荷重の数値、梁の樹種と幅、床の水平構面の仕様、吹抜け、1 か所で 7.0 倍を超える耐力壁の扱い

## IFC を直して読み直す

`Import-HkzIfc -IntoCurrentPlan` で読み直すと、後から入れたものの多くが消えます。IFC で直すものを全て直してから読み、耐力壁などはその後に入れてください。

1. `Save-HkzProject` で保存し、`Close-HkzProject` で HomesKZ2 を閉じます（前の IFC の階が残るのを避けるため）。
2. `Open-HkzProject` で開き直します。プランが複数あるときは、読み込むプランを画面で選びます。開いた直後はプラン 1 です。
3. `Import-HkzIfc C:\work\house2.ifc -Beams -IntoCurrentPlan` で読み込みます。
4. 次の順に入れ直します。
   1. `Set-HkzClearHeight`（変えていたとき）と `Set-HkzRoofSetting -Pitch`（屋根の違う IFC にしたときは `-VergeEnd`・`-VergeTop` も）
   2. 手で入れた屋根とパラペット（`Add-HkzRoof`・`Add-HkzParapet`）
   3. `Invoke-HkzAutoInput 構造区画`
   4. 耐力壁（`Add-HkzBoardWall`・`Set-HkzBrace`）、線荷重（`Add-HkzAdditionalLoad`）、梁の勝ち負け（`Switch-HkzBeamJoint`）
   5. `Invoke-HkzAutoInput 基礎伏図 -Replace`
5. 計算をやり直します。ステータスバーに「済」と出ていても、前の計算の結果です。

うまくいかなかったときは、保存せずに閉じれば（`Close-HkzProject -DiscardChanges`）元の物件に戻ります。

## 実行すると消えるもの・リセットされるもの

| コマンド | 消えるもの・リセットされるもの |
| --- | --- |
| `Import-HkzIfc` | 開いている物件の、保存していない変更（`-DiscardChanges` を付けたとき。付けなければ例外） |
| `Import-HkzIfc -IntoCurrentPlan` | 選択中のプランの内容の全て。後から入れた面材の耐力壁・屋根・パラペットは消え、屋根勾配・横架材間内法寸法・構造区画・線荷重・勝ち負け・梁せいの自動算定値は、消えるか IFC の値に戻る。固定荷重、平均高さ・粗度区分、地域係数・風速・積雪、屋根葺き材、基礎の仕様・寸法、軒桁・胴差の梁せいの最低値は残る |
| `Invoke-HkzAutoInput 構造区画` | 今の構造区画の全て |
| `Invoke-HkzAutoInput 基礎伏図 -Replace` | 今の基礎伏図（手で入れたアンカーボルトも） |
| `Invoke-HkzAutoInput 屋根` | 手で入れた屋根の全て |
| `Invoke-HkzCalc -Calculation 耐震等級`（帳票も） | 許容応力度計算の結果 |
| `Invoke-HkzBeamCalc` | 基礎と許容応力度計算の結果。`-ResetManualDepth` では手入力の梁せいも |
| 基礎伏図のコマンド（`Get-HkzFoundation` も） | 梁せい計算の後などに、構造計算の結果（基礎伏図を開くときに HomesKZ2 がリセットし、警告が出る） |
| 図の編集・設定のコマンド | 梁せい計算・許容応力度計算の結果。`Undo-HkzEdit` で図を戻しても、結果は戻らない |
| `Close-HkzProject -DiscardChanges` | 保存していない変更の全て |
| `Save-HkzProject` | `-Path` が無いと、開いたファイルの前の内容（確認なしで上書き） |
| `Set-HkzDesignerInfo -ShowInFooter`、`Export-HkzReport` の用紙の指定 | HomesKZ2 自身の設定が変わり、ほかの物件にも効く |
